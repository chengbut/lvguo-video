package com.lvguo.video.data

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import com.lvguo.video.module.ModuleJson
import org.json.JSONArray
import org.json.JSONObject
import java.net.URI
import java.security.KeyStore
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.TimeZone
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * 文件源类型：与 iOS FileSourceType / Flutter FileSourceType 一一对应
 * （name 即落盘值）。local 是 Android 独有扩展（SAF 本地目录/文件，
 * iOS 沙盒无此形态）；iOS 读到未知 type 回落 webdav，不影响其余字段。
 */
enum class FileSourceType(val rawValue: String, val label: String) {
    TIANYI("tianyi", "天翼云盘"),
    MOBILE("mobile", "中国移动云盘"),
    QUARK("quark", "夸克网盘"),
    WEBDAV("webdav", "WebDAV"),
    HTTP("http", "HTTP 拉取"),
    FTP("ftp", "FTP"),
    LOCAL("local", "本地");

    companion object {
        /** 添加表单的类型顺序（对齐 iOS FileSourceType.allCases）。 */
        val pickerOrder = listOf(TIANYI, MOBILE, QUARK, WEBDAV, HTTP, FTP)

        fun byName(name: String): FileSourceType =
            entries.firstOrNull { it.rawValue == name } ?: WEBDAV
    }
}

/** 文件源的接入方式（FileSource.mode 的两个取值，与 iOS/Dart 常量一致）。 */
object FileSourceMode {
    const val WEBDAV = "webdav"
    const val NATIVE = "native"
}

/**
 * 一个文件源：字段与 JSON 形状与 iOS FileSource.toJSON / Dart
 * FileSource.toJson 完全一致（id/name/type/server/username/password/
 * url/mode/cookie/port/path），迁移时可直接搬运。
 *
 * Android 扩展字段（iOS 读入时忽略未知键，不破坏同构）：
 * localKind（"tree"/"files"，仅 type=local）、localRoot（SAF 树 URI）、
 * localFiles（[{name,uri}] JSON 串）。
 *
 * 落盘时 password/cookie 经 AndroidKeyStore AES-GCM 加密
 * （值带 "enc:v1:" 前缀），内存模型里始终是明文；旧版明文值读入后
 * 下一次保存自动转密文。凭据绝不进设置 JSON / 备份。
 */
data class FileSource(
    val id: String,
    val name: String,
    val type: FileSourceType,
    val server: String = "",
    val username: String = "",
    val password: String = "",
    val url: String = "",
    val mode: String = FileSourceMode.WEBDAV,
    /** 原生登录凭据：天翼/夸克是 Cookie 整段；移动是 authorization 令牌。 */
    val cookie: String = "",
    val port: Int = 0,
    val path: String = "",
    val localKind: String = "",
    val localRoot: String = "",
    val localFiles: String = "",
) {
    /** 仅天翼/移动/夸克且 mode 为 native 时走原生客户端（同 iOS）。 */
    val nativeMode: Boolean
        get() = (type == FileSourceType.TIANYI ||
            type == FileSourceType.MOBILE ||
            type == FileSourceType.QUARK) && mode == FileSourceMode.NATIVE

    val usesWebDav: Boolean
        get() = !nativeMode && type != FileSourceType.HTTP &&
            type != FileSourceType.FTP && type != FileSourceType.LOCAL

    val isLocal: Boolean get() = type == FileSourceType.LOCAL

    /** 卡片第二行显示的主机（同 iOS host）。 */
    val host: String
        get() {
            if (nativeMode) {
                return when (type) {
                    FileSourceType.TIANYI -> "cloud.189.cn"
                    FileSourceType.QUARK -> "pan.quark.cn"
                    else -> "yun.139.com"
                }
            }
            if (type == FileSourceType.FTP) {
                val effective = if (port == 0) 21 else port
                return if (effective == 21) server else "$server:$effective"
            }
            if (isLocal) return if (localKind == "files") "本地文件" else "本地目录"
            val raw = if (usesWebDav) server else url
            val host = runCatching { URI(raw).host }.getOrNull()
            return if (!host.isNullOrEmpty()) host else raw
        }

    val authHeaders: Map<String, String>
        get() {
            if (username.isEmpty()) return emptyMap()
            val token = Base64.encodeToString(
                "$username:$password".toByteArray(Charsets.UTF_8),
                Base64.NO_WRAP,
            )
            return mapOf("Authorization" to "Basic $token")
        }

    /** 原生凭据宽容清洗：去掉 "Cookie:" 前缀与首尾空白/引号（同 iOS/Dart）。 */
    val credential: String
        get() {
            var value = cookie.trim()
            if (value.lowercase().startsWith("cookie:")) {
                value = value.substring(7).trim()
            }
            if (value.length >= 2 && value.startsWith("\"") &&
                value.endsWith("\"")
            ) {
                value = value.substring(1, value.length - 1).trim()
            }
            return value
        }

    /** 落盘 JSON（形状与 iOS 一致；凭据加密）。 */
    fun toJSON(): JSONObject {
        val dict = JSONObject()
            .put("id", id).put("name", name).put("type", type.rawValue)
            .put("server", server).put("username", username)
            .put("password", FileCredentialCipher.encrypt(password))
            .put("url", url).put("mode", mode)
            .put("cookie", FileCredentialCipher.encrypt(cookie))
            .put("port", port).put("path", path)
        if (localKind.isNotEmpty()) dict.put("localKind", localKind)
        if (localRoot.isNotEmpty()) dict.put("localRoot", localRoot)
        if (localFiles.isNotEmpty()) dict.put("localFiles", localFiles)
        return dict
    }

    companion object {
        fun fromJSON(dict: JSONObject): FileSource? {
            // 旧版 Android schema（kind/root/filesJson）迁移入口
            if (dict.has("kind") && !dict.has("type")) {
                return migrateLegacy(dict)
            }
            val id = ModuleJson.str(dict.opt("id"))
            if (id.isEmpty()) return null
            val mode = ModuleJson.str(dict.opt("mode"))
            return FileSource(
                id = id,
                name = ModuleJson.str(dict.opt("name")),
                type = FileSourceType.byName(ModuleJson.str(dict.opt("type"))),
                server = ModuleJson.str(dict.opt("server")),
                username = ModuleJson.str(dict.opt("username")),
                password = FileCredentialCipher.decrypt(
                    ModuleJson.str(dict.opt("password"))
                ),
                url = ModuleJson.str(dict.opt("url")),
                mode = mode.ifEmpty { FileSourceMode.WEBDAV },
                cookie = FileCredentialCipher.decrypt(
                    ModuleJson.str(dict.opt("cookie"))
                ),
                port = ModuleJson.int(dict.opt("port")),
                path = ModuleJson.str(dict.opt("path")),
                localKind = ModuleJson.str(dict.opt("localKind")),
                localRoot = ModuleJson.str(dict.opt("localRoot")),
                localFiles = ModuleJson.str(dict.opt("localFiles")),
            )
        }

        /**
         * 旧 schema 迁移（Batch 4 前 Android 自创 kind/root/filesJson）：
         * localTree → type=local/localKind=tree/localRoot=root；
         * localFiles → type=local/localKind=files/localFiles=filesJson；
         * webdav → type=webdav/server=root。id/name/账号原样保留，
         * SAF 授权按 URI 持久化不受影响。未知 kind 返回 null 跳过。
         */
        private fun migrateLegacy(dict: JSONObject): FileSource? {
            val id = ModuleJson.str(dict.opt("id"))
            if (id.isEmpty()) return null
            val name = ModuleJson.str(dict.opt("name"))
            val root = ModuleJson.str(dict.opt("root"))
            return when (ModuleJson.str(dict.opt("kind"))) {
                "localTree" -> FileSource(
                    id = id, name = name, type = FileSourceType.LOCAL,
                    localKind = "tree", localRoot = root,
                )
                "localFiles" -> FileSource(
                    id = id, name = name, type = FileSourceType.LOCAL,
                    localKind = "files",
                    localFiles = ModuleJson.str(dict.opt("filesJson")),
                )
                "webdav" -> FileSource(
                    id = id, name = name, type = FileSourceType.WEBDAV,
                    server = root,
                    username = ModuleJson.str(dict.opt("username")),
                    password = ModuleJson.str(dict.opt("password")),
                )
                else -> null
            }
        }
    }
}

/**
 * 文件源凭据的加密存取（同 Batch 1 日记令牌做法）：AndroidKeyStore
 * AES-GCM，密文以 "enc:v1:<iv base64>:<cipher base64>" 存进
 * file-sources JSON 的 password/cookie 字段。无前缀的值视为旧版
 * 明文（迁移读入），下一次保存自动转密文。加密失败时回退明文
 * 保存而不是丢凭据（KeyStore 不可用极罕见，且丢登录态更糟）；
 * 解密失败返回空串（等同未登录，用户重登即可）。
 */
object FileCredentialCipher {
    private const val KEY_ALIAS = "com.lvguo.video.file-sources"
    private const val PREFIX = "enc:v1:"

    private fun secretKey(): SecretKey {
        val keyStore = KeyStore.getInstance("AndroidKeyStore")
            .apply { load(null) }
        (keyStore.getEntry(KEY_ALIAS, null) as? KeyStore.SecretKeyEntry)
            ?.let { return it.secretKey }
        val generator = KeyGenerator.getInstance(
            KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore",
        )
        generator.init(
            KeyGenParameterSpec.Builder(
                KEY_ALIAS,
                KeyProperties.PURPOSE_ENCRYPT or
                    KeyProperties.PURPOSE_DECRYPT,
            )
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .build(),
        )
        return generator.generateKey()
    }

    fun encrypt(plain: String): String {
        if (plain.isEmpty()) return ""
        return runCatching {
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.ENCRYPT_MODE, secretKey())
            val encrypted = cipher.doFinal(plain.toByteArray(Charsets.UTF_8))
            PREFIX +
                Base64.encodeToString(cipher.iv, Base64.NO_WRAP) + ":" +
                Base64.encodeToString(encrypted, Base64.NO_WRAP)
        }.getOrDefault(plain)
    }

    fun decrypt(stored: String): String {
        if (!stored.startsWith(PREFIX)) return stored
        val parts = stored.removePrefix(PREFIX).split(":")
        if (parts.size != 2) return ""
        return runCatching {
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(
                Cipher.DECRYPT_MODE, secretKey(),
                GCMParameterSpec(
                    128, Base64.decode(parts[0], Base64.NO_WRAP),
                ),
            )
            String(
                cipher.doFinal(Base64.decode(parts[1], Base64.NO_WRAP)),
                Charsets.UTF_8,
            )
        }.getOrDefault("")
    }
}

/**
 * 文件播放进度：字段与 iOS FileProgress.toJSON / Dart
 * FileProgress.toJson 一致（含原生侧 favorite 记录级收藏）。
 */
data class FileProgress(
    val position: Double = 0.0,
    val duration: Double = 0.0,
    val updatedAt: Long = System.currentTimeMillis(),
    val title: String = "",
    val sourceName: String = "",
    val sourceId: String = "",
    val url: String = "",
    val ref: String = "",
    val favorite: Boolean = false,
) {
    val finished: Boolean get() = duration > 1 && position >= duration - 1

    fun toJSON(): JSONObject = JSONObject()
        .put("position", position).put("duration", duration)
        .put("updatedAt", isoString(updatedAt))
        .put("title", title).put("sourceName", sourceName)
        .put("sourceId", sourceId).put("url", url).put("ref", ref)
        .put("favorite", favorite)

    companion object {
        fun fromJSON(dict: JSONObject): FileProgress = FileProgress(
            position = dict.optDouble("position", 0.0),
            duration = dict.optDouble("duration", 0.0),
            updatedAt = parseIso(ModuleJson.str(dict.opt("updatedAt"))),
            title = ModuleJson.str(dict.opt("title")),
            sourceName = ModuleJson.str(dict.opt("sourceName")),
            sourceId = ModuleJson.str(dict.opt("sourceId")),
            url = ModuleJson.str(dict.opt("url")),
            ref = ModuleJson.str(dict.opt("ref")),
            favorite = dict.optBoolean("favorite", false),
        )

        private fun isoFormat(): SimpleDateFormat =
            SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss.SSS'Z'", Locale.US)
                .apply { timeZone = TimeZone.getTimeZone("UTC") }

        fun isoString(millis: Long): String = isoFormat().format(Date(millis))

        fun parseIso(text: String): Long {
            if (text.isEmpty()) return 0L
            val patterns = listOf(
                "yyyy-MM-dd'T'HH:mm:ss.SSS'Z'",
                "yyyy-MM-dd'T'HH:mm:ss'Z'",
            )
            for (pattern in patterns) {
                val parsed = runCatching {
                    SimpleDateFormat(pattern, Locale.US)
                        .apply { timeZone = TimeZone.getTimeZone("UTC") }
                        .parse(text)?.time
                }.getOrNull()
                if (parsed != null) return parsed
            }
            return 0L
        }
    }
}

/**
 * 文件源目录里的一项（同 iOS FileEntry）：href 是定位符——WebDAV 是
 * 服务器绝对路径（URL 编码形态），FTP 是绝对路径（原始形态），
 * 原生网盘是文件 ID，本地是 documentId / content URI。
 */
data class FileEntry(
    val name: String,
    val href: String,
    val isDirectory: Boolean,
    val contentType: String = "",
    val size: Long = 0L,
) {
    val id: String get() = href.ifEmpty { name }

    val isVideo: Boolean
        get() {
            if (isDirectory) return false
            val ext = name.substringAfterLast('.', "").lowercase()
            if (ext.isEmpty() || ext == name.lowercase()) {
                return contentType.startsWith("video/")
            }
            return ext in VIDEO_EXTENSIONS
        }

    companion object {
        val VIDEO_EXTENSIONS = setOf(
            "mp4", "mkv", "mov", "avi", "ts", "m3u8", "webm", "flv", "rmvb",
        )
    }
}

/** 一次取址结果：可直接交给播放器的地址 + 请求头（同 iOS）。 */
data class FilePlayTarget(
    val url: String,
    val headers: Map<String, String> = emptyMap(),
)

/** 文件源错误：文案直接展示给用户，尽量带服务器原始返回片段（同 iOS）。 */
class FileSourceFailure(message: String) : Exception(message)

/** 把服务器返回压成一行短摘（同 iOS excerptText）。 */
fun excerptText(text: String): String {
    val flat = text.split(Regex("\\s+")).filter { it.isNotEmpty() }
        .joinToString(" ")
    return if (flat.length <= 180) flat else flat.take(180) + "…"
}

const val BROWSER_USER_AGENT =
    "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 " +
        "(KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36"

fun newFileSourceId(): String =
    (System.currentTimeMillis() * 1000).toString()

/** 刮削分组：同剧多集归一组（文件名解析，元数据刮削见 Batch 5）。 */
data class ScrapeGroup(
    val title: String,
    val episodes: List<FileEntry>,
)

/**
 * 文件源与文件播放进度的存储（对齐 iOS FileSourceStore）：sources
 * 数组 + currentSourceId + progress 键→记录。Android 落
 * SharedPreferences（lvguo_filesources）：sources 键存新 schema 数组
 * （旧 schema 读入时迁移并立即回写新形）、current 键存当前源 id、
 * fileProgress.v1 键存进度对象（与 Flutter 同名同形）。
 */
class FileSourceStore(context: Context) {
    private val appContext = context.applicationContext
    private val prefs = appContext.getSharedPreferences(
        "lvguo_filesources", Context.MODE_PRIVATE,
    )

    @Volatile var sources: List<FileSource> = emptyList()
        private set

    @Volatile var progress: Map<String, FileProgress> = emptyMap()
        private set

    /** 当前文件源（同 iOS currentSourceId）：删除后回落第一个现存源。 */
    @Volatile var currentSourceId: String = ""
        private set

    init {
        val (loaded, migrated) = loadSources()
        sources = loaded
        if (migrated) saveSources()
        currentSourceId = prefs.getString(KEY_CURRENT, "") ?: ""
        if (sources.none { it.id == currentSourceId }) {
            currentSourceId = sources.firstOrNull()?.id ?: ""
        }
        progress = loadProgress()
    }

    fun sourceById(id: String): FileSource? = sources.firstOrNull { it.id == id }

    /** 当前文件源：选中值失效时回落第一个（同 iOS）。 */
    val currentSource: FileSource?
        get() = sources.firstOrNull { it.id == currentSourceId }
            ?: sources.firstOrNull()

    @Synchronized
    fun setCurrentSource(id: String) {
        if (sources.none { it.id == id }) return
        currentSourceId = id
        prefs.edit().putString(KEY_CURRENT, id).apply()
    }

    @Synchronized
    fun add(source: FileSource) {
        sources = sources.filter { it.id != source.id } + source
        if (currentSourceId.isEmpty()) {
            currentSourceId = source.id
            prefs.edit().putString(KEY_CURRENT, source.id).apply()
        }
        saveSources()
    }

    @Synchronized
    fun remove(id: String) {
        sources = sources.filter { it.id != id }
        if (currentSourceId == id) {
            currentSourceId = sources.firstOrNull()?.id ?: ""
            prefs.edit().putString(KEY_CURRENT, currentSourceId).apply()
        }
        saveSources()
    }

    fun progressFor(key: String): FileProgress? = progress[key]

    /** 全部文件播放记录，按最近播放倒序（历史页「文件」分组用，Batch 6）。 */
    val records: List<Pair<String, FileProgress>>
        get() = progress.entries
            .sortedByDescending { it.value.updatedAt }
            .map { it.key to it.value }

    @Synchronized
    fun saveProgress(
        key: String,
        position: Double,
        duration: Double,
        title: String? = null,
        sourceName: String? = null,
        sourceId: String? = null,
        url: String? = null,
        ref: String? = null,
    ) {
        val previous = progress[key]
        val record = FileProgress(
            position = position,
            duration = duration,
            updatedAt = System.currentTimeMillis(),
            title = title ?: previous?.title ?: "",
            sourceName = sourceName ?: previous?.sourceName ?: "",
            sourceId = sourceId ?: previous?.sourceId ?: "",
            url = url ?: previous?.url ?: "",
            ref = ref ?: previous?.ref ?: "",
            // 收藏继承：进度回写不许把收藏抹掉（同 iOS）
            favorite = previous?.favorite ?: false,
        )
        var next = progress + (key to record)
        if (next.size > PROGRESS_LIMIT) {
            // 收藏保护：淘汰时先保收藏记录，再按最近播放排（同 iOS）
            next = next.entries
                .sortedWith(
                    compareByDescending<Map.Entry<String, FileProgress>> {
                        it.value.favorite
                    }.thenByDescending { it.value.updatedAt }
                )
                .take(PROGRESS_LIMIT)
                .associate { it.key to it.value }
        }
        progress = next
        saveProgressMap()
    }

    /** 收藏开关（记录级收藏）：无记录时无操作；改标记后刷 updatedAt。 */
    @Synchronized
    fun setFavorite(key: String, favorite: Boolean) {
        val record = progress[key] ?: return
        progress = progress + (key to record.copy(
            favorite = favorite,
            updatedAt = System.currentTimeMillis(),
        ))
        saveProgressMap()
    }

    @Synchronized
    fun removeProgress(key: String) {
        if (key !in progress) return
        progress = progress - key
        saveProgressMap()
    }

    @Synchronized
    fun clearProgress() {
        if (progress.isEmpty()) return
        progress = emptyMap()
        saveProgressMap()
    }

    /** 按源清空播放记录：只删该源的记录，空 id 不操作（同 iOS）。 */
    @Synchronized
    fun clearProgress(sourceId: String) {
        if (sourceId.isEmpty()) return
        progress = progress.filterValues { it.sourceId != sourceId }
        saveProgressMap()
    }

    private fun loadSources(): Pair<List<FileSource>, Boolean> {
        val text = prefs.getString(KEY_SOURCES, null)
            ?: return emptyList<FileSource>() to false
        val array = runCatching { JSONArray(text) }.getOrNull()
            ?: return emptyList<FileSource>() to false
        val out = ArrayList<FileSource>()
        var migrated = false
        for (i in 0 until array.length()) {
            val dict = array.optJSONObject(i) ?: continue
            if (dict.has("kind") && !dict.has("type")) migrated = true
            // 明文凭据（旧版/加密失败回退）也触发回写转密文
            for (field in listOf("password", "cookie")) {
                val value = ModuleJson.str(dict.opt(field))
                if (value.isNotEmpty() && !value.startsWith("enc:v1:")) {
                    migrated = true
                }
            }
            FileSource.fromJSON(dict)?.let { out.add(it) }
        }
        return out to migrated
    }

    private fun saveSources() {
        val array = JSONArray()
        sources.forEach { array.put(it.toJSON()) }
        prefs.edit().putString(KEY_SOURCES, array.toString()).apply()
    }

    private fun loadProgress(): Map<String, FileProgress> {
        val text = prefs.getString(KEY_PROGRESS, null) ?: return emptyMap()
        val dict = runCatching { JSONObject(text) }.getOrNull()
            ?: return emptyMap()
        val out = LinkedHashMap<String, FileProgress>()
        dict.keys().forEach { key ->
            dict.optJSONObject(key)?.let { out[key] = FileProgress.fromJSON(it) }
        }
        return out
    }

    private fun saveProgressMap() {
        val dict = JSONObject()
        progress.forEach { (key, value) -> dict.put(key, value.toJSON()) }
        prefs.edit().putString(KEY_PROGRESS, dict.toString()).apply()
    }

    companion object {
        private const val KEY_SOURCES = "sources"
        private const val KEY_CURRENT = "current"
        private const val KEY_PROGRESS = "fileProgress.v1"
        const val PROGRESS_LIMIT = 300

        /** 文件名 → (剧名, 集号)。无集号时集号 0。 */
        fun scrapeTitle(name: String): Pair<String, Int> {
            var base = name.substringBeforeLast('.', name)
            var episode = 0
            val patterns = listOf(
                Regex("(?i)S\\d{1,2}E(\\d{1,3})"),
                Regex("第\\s*(\\d{1,3})\\s*[集话回]"),
                Regex("(?i)EP?(\\d{1,3})(?![0-9])"),
                Regex("[\\[\\(](\\d{1,3})[\\]\\)]"),
                Regex("[-_](\\d{1,3})$"),
            )
            for (pattern in patterns) {
                val match = pattern.find(base) ?: continue
                episode = match.groupValues[1].toIntOrNull() ?: 0
                base = base.removeRange(match.range)
                break
            }
            base = base
                .replace(Regex("(?i)\\b(19|20)\\d{2}\\b"), " ")
                .replace(
                    Regex(
                        "(?i)\\b(1080p|720p|480p|2160p|4k|hd|fhd|uhd|" +
                            "web-?dl|bluray|h264|h265|x264|x265|hevc|aac)\\b"
                    ),
                    " ",
                )
                .replace(Regex("[\\[\\]()（）]"), " ")
                .replace(Regex("[._\\-]+"), " ")
                .replace(Regex("\\s+"), " ")
                .trim()
            return (base.ifEmpty {
                name.substringBeforeLast('.', name)
            }) to episode
        }

        /** 刮削分组：同剧归组、组内按集号排序，单文件也成组（电影）。 */
        fun scrape(entries: List<FileEntry>): List<ScrapeGroup> {
            val groups = LinkedHashMap<String, MutableList<Pair<Int, FileEntry>>>()
            for (entry in entries) {
                val (title, episode) = scrapeTitle(entry.name)
                groups.getOrPut(title.lowercase()) { mutableListOf() }
                    .add(episode to entry)
            }
            return groups.values.map { list ->
                val sorted = list.sortedWith(
                    compareBy({ it.first }, { it.second.name.lowercase() })
                )
                ScrapeGroup(
                    title = scrapeTitle(sorted.first().second.name).first,
                    episodes = sorted.map { it.second },
                )
            }.sortedBy { it.title.lowercase() }
        }
    }
}
