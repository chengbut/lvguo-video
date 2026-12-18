package com.lvguo.video.data

import android.content.Context
import org.json.JSONObject
import java.io.File
import java.net.HttpURLConnection
import java.net.InetSocketAddress
import java.net.Proxy
import java.net.URI
import java.net.URL
import java.security.MessageDigest
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.TimeZone
import java.util.zip.ZipEntry
import java.util.zip.ZipInputStream
import java.util.zip.ZipOutputStream

/**
 * 数据目录落盘规范（12.4，对齐 iOS AppData）：原子写（临时文件 +
 * rename）、覆盖前保留上一代 .bak、主文件损坏时读 .bak 回落。
 */
object AppData {
    @Synchronized
    fun atomicWrite(file: File, bytes: ByteArray) {
        file.parentFile?.mkdirs()
        val existing = if (file.isFile) runCatching { file.readBytes() }.getOrNull() else null
        if (existing != null && existing.contentEquals(bytes)) return
        if (existing != null) {
            runCatching {
                val bak = File(file.parentFile, file.name + ".bak")
                val tmp = File(file.parentFile, file.name + ".bak.tmp")
                tmp.writeBytes(existing)
                if (!tmp.renameTo(bak)) {
                    bak.writeBytes(existing)
                    tmp.delete()
                }
            }
        }
        val tmp = File(file.parentFile, file.name + ".tmp")
        tmp.writeBytes(bytes)
        if (!tmp.renameTo(file)) {
            file.writeBytes(bytes)
            tmp.delete()
        }
    }

    fun readTextWithBak(file: File): String? {
        val main = runCatching { file.readText() }.getOrNull()
        if (!main.isNullOrEmpty()) return main
        return runCatching {
            File(file.parentFile, file.name + ".bak").readText()
        }.getOrNull()
    }

    fun dirSize(dir: File?): Long {
        if (dir == null || !dir.exists()) return 0L
        return dir.walkTopDown().filter { it.isFile }.sumOf { it.length() }
    }

    fun sha256Hex(file: File): String {
        val digest = MessageDigest.getInstance("SHA-256")
        file.inputStream().buffered(256 * 1024).use { input ->
            val buffer = ByteArray(256 * 1024)
            while (true) {
                val read = input.read(buffer)
                if (read < 0) break
                digest.update(buffer, 0, read)
            }
        }
        return digest.digest()
            .joinToString("") { "%02x".format(it) }
    }
}

/**
 * 代理设置真生效（9.8，对齐 iOS ProxySettings）：全局
 * auto/direct/manual + 每站源 follow/auto/direct/manual。
 * auto=跟随系统（不传 Proxy）、direct=明确直连（NO_PROXY）、
 * manual=解析地址（无效按直连，与 iOS 一致）；地址里的
 * 用户名/密码忽略。快照由 AppState 在设置变更时同步。
 */
object ProxySettings {
    data class Entry(val mode: String, val url: String = "")

    @Volatile var global: Entry = Entry("auto")
        private set
    @Volatile var perSource: Map<String, Entry> = emptyMap()
        private set

    @Synchronized
    fun configure(globalEntry: Entry, sources: Map<String, Entry>) {
        global = normalize(globalEntry, allowFollow = false)
        perSource = sources.mapValues { normalize(it.value, allowFollow = true) }
            .filterValues { it.mode != "follow" }
    }

    private fun normalize(entry: Entry, allowFollow: Boolean): Entry {
        val mode = when (entry.mode) {
            "auto", "direct", "manual" -> entry.mode
            "follow" -> if (allowFollow) "follow" else "auto"
            else -> if (allowFollow) "follow" else "auto"
        }
        return Entry(mode, if (mode == "manual") entry.url.trim() else "")
    }

    fun effective(sourceId: String?): Entry =
        if (sourceId.isNullOrEmpty()) global
        else perSource[sourceId] ?: global

    /** null=跟随系统默认；NO_PROXY=直连；其余=手动代理。 */
    fun proxyFor(sourceId: String?): Proxy? {
        val entry = effective(sourceId)
        return when (entry.mode) {
            "direct" -> Proxy.NO_PROXY
            "manual" -> parseProxy(entry.url) ?: Proxy.NO_PROXY
            else -> null
        }
    }


    /** 解析同 iOS：scheme 缺省 http；端口缺省 https=443、其余 1080。 */
    fun parseProxy(raw: String): Proxy? {
        val text = raw.trim()
        if (text.isEmpty()) return null
        val uri = runCatching {
            URI(if (text.contains("://")) text else "http://$text")
        }.getOrNull() ?: return null
        val host = uri.host?.takeIf { it.isNotBlank() } ?: return null
        val scheme = (uri.scheme ?: "http").lowercase()
        val port = when {
            uri.port > 0 -> uri.port
            scheme == "https" -> 443
            else -> 1080
        }
        val type = if (scheme == "socks5" || scheme == "socks") {
            Proxy.Type.SOCKS
        } else {
            Proxy.Type.HTTP
        }
        return Proxy(type, InetSocketAddress(host, port))
    }

    /** 统一开连接入口：按站源代理（sourceId 空=全局）。 */
    fun openHttp(url: String, sourceId: String? = null): HttpURLConnection {
        val proxy = proxyFor(sourceId)
        val conn = if (proxy == null) {
            URL(url).openConnection()
        } else {
            URL(url).openConnection(proxy)
        }
        return conn as HttpURLConnection
    }

    /** 系统代理文案（auto 副标题，同 iOS 口径的 Android 版）。 */
    fun systemProxyText(): String {
        val host = System.getProperty("http.proxyHost")
            ?: System.getProperty("https.proxyHost")
        val port = System.getProperty("http.proxyPort")
            ?: System.getProperty("https.proxyPort")
        return if (!host.isNullOrBlank()) {
            "系统代理：$host${if (!port.isNullOrBlank()) ":$port" else ""}"
        } else {
            "跟随系统网络设置，未配置系统代理时直连"
        }
    }
}

/**
 * 备份 zip 同构（9.9，对齐 iOS Backup.swift）：清单
 * lvguo-backup.json 第一条 + 递归枚举数据目录（filesDir），
 * 唯一排除 downloads/ 媒体与隐藏文件。Android 的设置/历史在
 * SharedPreferences 里，导出时合成 settings.json / history.json
 * 条目（与 iOS 文件名一致），恢复时再导入回对应 Store，
 * 因此与 iOS 备份可互恢复（同名文件合并式覆盖、不删本机多余）。
 */
object BackupKit {
    data class RestoreResult(
        val fileCount: Int,
        val settingsJson: String?,
        val historyJson: String?,
    )

    fun exportZip(
        context: Context,
        settingsJson: String,
        historyJson: String,
    ): File {
        val appContext = context.applicationContext
        val dataDir = appContext.filesDir
        val outDir = File(
            appContext.getExternalFilesDir(null) ?: dataDir, "backup",
        ).apply { mkdirs() }
        val stamp = SimpleDateFormat("yyyyMMdd-HHmmss", Locale.US)
            .format(Date())
        val target = File(outDir, "lvguo-backup-$stamp.zip")
        val iso = SimpleDateFormat(
            "yyyy-MM-dd'T'HH:mm:ss.SSS'Z'", Locale.US,
        ).apply { timeZone = TimeZone.getTimeZone("UTC") }
        val manifest = JSONObject()
            .put("app", "lvguo-native")
            .put("version", 1)
            .put("createdAt", iso.format(Date()))
            .toString()
        val written = HashSet<String>()
        ZipOutputStream(target.outputStream().buffered()).use { zip ->
            fun add(name: String, bytes: ByteArray) {
                if (!written.add(name)) return
                zip.putNextEntry(ZipEntry(name))
                zip.write(bytes)
                zip.closeEntry()
            }
            add("lvguo-backup.json", manifest.toByteArray(Charsets.UTF_8))
            // 合成 iOS 同名条目（SharedPreferences 里的设置/历史）
            add("settings.json", settingsJson.toByteArray(Charsets.UTF_8))
            add("history.json", historyJson.toByteArray(Charsets.UTF_8))
            dataDir.walkTopDown().forEach { file ->
                if (!file.isFile) return@forEach
                val rel = file.relativeTo(dataDir).path
                    .replace(File.separatorChar, '/')
                if (rel.startsWith("downloads/")) return@forEach
                if (rel.split('/').any { it.startsWith(".") }) return@forEach
                val bytes = runCatching { file.readBytes() }.getOrNull()
                    ?: return@forEach
                add(rel, bytes)
            }
        }
        return target
    }

    fun restoreZip(context: Context, bytes: ByteArray): RestoreResult {
        val appContext = context.applicationContext
        val dataDir = appContext.filesDir
        // 先全部校验+暂存，任一损坏在动文件前抛错（同 iOS 两阶段）
        val staged = LinkedHashMap<String, ByteArray>()
        ZipInputStream(bytes.inputStream()).use { zip ->
            var entry = zip.nextEntry
            var count = 0
            while (entry != null) {
                if (++count > 1024) throw Exception("备份条目过多")
                val name = entry.name.replace('\\', '/')
                    .removePrefix("./")
                if (!entry.isDirectory) {
                    val data = zip.readBytes()
                    if (data.size > 256 * 1024 * 1024) {
                        throw Exception("备份条目过大：$name")
                    }
                    staged[name] = data
                }
                zip.closeEntry()
                entry = zip.nextEntry
            }
        }
        val manifestText = staged["lvguo-backup.json"]
            ?.toString(Charsets.UTF_8)
            ?: throw Exception("这不是绿果视频（原生版）的备份文件")
        val manifest = runCatching { JSONObject(manifestText) }.getOrNull()
        if (manifest?.optString("app") != "lvguo-native") {
            throw Exception("这不是绿果视频（原生版）的备份文件")
        }
        val base = dataDir.canonicalPath + File.separator
        var restored = 0
        for ((name, data) in staged) {
            if (name == "lvguo-backup.json") continue
            if (name.startsWith("downloads/")) continue
            val target = File(dataDir, name)
            // 防穿越：标准化后必须在数据目录内，否则静默跳过
            if (!target.canonicalPath.startsWith(base)) continue
            AppData.atomicWrite(target, data)
            restored++
        }
        if (restored == 0) throw Exception("备份里没有可恢复的数据")
        return RestoreResult(
            fileCount = restored,
            settingsJson = staged["settings.json"]
                ?.toString(Charsets.UTF_8),
            historyJson = staged["history.json"]
                ?.toString(Charsets.UTF_8),
        )
    }
}

/** 存储页分类占用（9.7，对齐 iOS 四分类口径）。 */
data class StorageBreakdown(
    val downloadsBytes: Long = 0,
    val modulesBytes: Long = 0,
    val cacheBytes: Long = 0,
    val otherBytes: Long = 0,
    val freeBytes: Long = -1,
    val downloadFileCount: Int = 0,
    val downloadDirPath: String = "",
    /** 下载目录档位文案（5.12：内部/应用可见/自定义）。 */
    val downloadDirMode: String = "",
) {
    val usedBytes: Long
        get() = downloadsBytes + modulesBytes + cacheBytes + otherBytes
}

object StorageKit {
    fun breakdown(context: Context, downloadDir: File): StorageBreakdown {
        val appContext = context.applicationContext
        val dataDir = appContext.filesDir
        val downloads = AppData.dirSize(downloadDir)
        val modules = AppData.dirSize(File(dataDir, "modules")) +
            AppData.dirSize(File(dataDir, "module-state"))
        val cache = AppData.dirSize(appContext.cacheDir) +
            AppData.dirSize(appContext.externalCacheDir)
        val dataTotal = AppData.dirSize(dataDir)
        val downloadsInside = if (
            downloadDir.canonicalPath.startsWith(
                dataDir.canonicalPath + File.separator,
            )
        ) {
            downloads
        } else {
            0L
        }
        val other = maxOf(dataTotal - modules - downloadsInside, 0L)
        val free = runCatching {
            android.os.StatFs(dataDir.absolutePath).availableBytes
        }.getOrDefault(-1L)
        val count = if (downloadDir.exists()) {
            downloadDir.walkTopDown().count { it.isFile }
        } else {
            0
        }
        return StorageBreakdown(
            downloadsBytes = downloads,
            modulesBytes = modules,
            cacheBytes = cache,
            otherBytes = other,
            freeBytes = free,
            downloadFileCount = count,
            downloadDirPath = downloadDir.absolutePath,
            downloadDirMode =
                DownloadDirSettings.mode(appContext).label,
        )
    }

    /** iOS storageSizeText 口径。 */
    fun sizeText(bytes: Long): String = when {
        bytes < 0 -> "暂不可用"
        bytes < (1L shl 20) -> "%.1f KB".format(bytes / 1024.0)
        bytes < (1L shl 30) -> "%.1f MB".format(bytes / (1L shl 20).toDouble())
        else -> "%.2f GB".format(bytes / (1L shl 30).toDouble())
    }
}
