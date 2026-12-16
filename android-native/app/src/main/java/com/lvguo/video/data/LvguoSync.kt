package com.lvguo.video.data

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * 绿果自有同步（用户拍板：三端同账号同步所有源的
 * 历史/收藏/进度/追剧，不依赖各源官方登录）。
 *
 * 契约（账号体系/服务端/字段定版）由安卓线牵头，TV
 * 先落宿主骨架：配对入口、按源隔离的记录模型、合并
 * 规则。契约未定版前客户端一律报「准备中」，不假
 * 同步、不假配对成功、不把本地数据冒充已上传。
 *
 * 隔离口径（与现有历史页一致）：每条记录带 source
 * （模块 id），合并键 = source + sourceId；不同源同名
 * 剧互不覆盖，展示时按当前源过滤、卡片标来源。
 */

enum class LvguoSyncState {
    /** 未配对：本机数据只在本机。 */
    UNPAIRED,

    /** 已出配对码/二维码，等另一端确认。 */
    PAIRING,

    /** 已配对到绿果账号，可同步。 */
    PAIRED,

    /** 同步服务/契约未就绪（当前阶段）。 */
    UNAVAILABLE,
}

data class LvguoSyncStatus(
    val state: LvguoSyncState = LvguoSyncState.UNAVAILABLE,
    /** 账号展示名（手机号打码/昵称），未配对为空。 */
    val accountLabel: String = "",
    val lastSyncAt: Long = 0L,
    val message: String = "",
)

/**
 * 同步用历史/收藏/进度一条：字段对齐 HistoryEntry，
 * 另加 deleted 墓碑（删除也要同步，否则另一端会把
 * 删掉的记录推回来）。不含播放地址/源登录凭据。
 */
data class SyncHistoryRecord(
    val source: String = "",
    val sourceId: String = "",
    val dramaId: String = "",
    val title: String = "",
    val coverURL: String = "",
    val totalEpisodes: Int = 0,
    val episodeIndex: Int = 0,
    val episodeLabel: String = "",
    val position: Double = 0.0,
    val duration: Double = 0.0,
    val favorite: Boolean = false,
    val updatedAt: Long = 0L,
    val deleted: Boolean = false,
) {
    /** 合并键：源隔离，同源同剧才互相覆盖。 */
    val key: String
        get() = if (source.isNotEmpty() && sourceId.isNotEmpty()) {
            "$source:$sourceId"
        } else {
            dramaId
        }

    fun toJSON(): JSONObject = JSONObject()
        .put("source", source)
        .put("sourceId", sourceId)
        .put("dramaId", dramaId)
        .put("title", title)
        .put("coverURL", coverURL)
        .put("totalEpisodes", totalEpisodes)
        .put("episodeIndex", episodeIndex)
        .put("episodeLabel", episodeLabel)
        .put("position", finiteSeconds(position))
        .put("duration", finiteSeconds(duration))
        .put("favorite", favorite)
        .put("updatedAt", updatedAt)
        .put("deleted", deleted)

    companion object {
        fun from(entry: HistoryEntry): SyncHistoryRecord =
            SyncHistoryRecord(
                source = entry.source,
                sourceId = entry.resolvedSourceId,
                dramaId = entry.dramaId,
                title = entry.title,
                coverURL = entry.coverURL,
                totalEpisodes = entry.totalEpisodes,
                episodeIndex = entry.episodeIndex,
                episodeLabel = entry.episodeLabel,
                position = entry.position,
                duration = entry.duration,
                favorite = entry.favorite,
                updatedAt = entry.updatedAt,
            )

        fun fromJSON(dict: JSONObject): SyncHistoryRecord? {
            val dramaId = dict.optString("dramaId")
            val source = dict.optString("source")
            val sourceId = dict.optString("sourceId")
            if (dramaId.isEmpty() &&
                (source.isEmpty() || sourceId.isEmpty())
            ) {
                return null
            }
            return SyncHistoryRecord(
                source = source,
                sourceId = sourceId,
                dramaId = dramaId,
                title = dict.optString("title"),
                coverURL = dict.optString("coverURL"),
                totalEpisodes = dict.optInt("totalEpisodes"),
                episodeIndex = dict.optInt("episodeIndex"),
                episodeLabel = dict.optString("episodeLabel"),
                position = finiteSeconds(dict.optDouble("position")),
                duration = finiteSeconds(dict.optDouble("duration")),
                favorite = dict.optBoolean("favorite"),
                updatedAt = dict.optLong("updatedAt"),
                deleted = dict.optBoolean("deleted"),
            )
        }
    }
}

/** 同步用追剧一条：对齐 FollowEntry，同样带墓碑。 */
data class SyncFollowRecord(
    val source: String = "",
    val sourceId: String = "",
    val dramaId: String = "",
    val title: String = "",
    val coverUrl: String = "",
    val knownEpisodes: Int = 0,
    val followedAt: Long = 0L,
    val updatedAt: Long = 0L,
    val deleted: Boolean = false,
) {
    val key: String
        get() = if (source.isNotEmpty() && sourceId.isNotEmpty()) {
            "$source:$sourceId"
        } else {
            dramaId
        }

    companion object {
        fun from(entry: FollowEntry): SyncFollowRecord =
            SyncFollowRecord(
                source = entry.source,
                sourceId = entry.sourceId,
                dramaId = entry.dramaId,
                title = entry.title,
                coverUrl = entry.coverUrl,
                knownEpisodes = entry.knownEpisodes,
                followedAt = entry.followedAt,
                updatedAt = entry.followedAt,
            )
    }
}

/**
 * 合并规则（纯函数，契约对齐后三端共用同一口径）：
 * 同键取 updatedAt 新者（last-write-wins），墓碑同理
 * 参与比较——删得比改新才真删，改得比删新则复活。
 * 结果含墓碑，展示层过滤 deleted；按 updatedAt 倒序。
 */
object LvguoSyncMerge {
    fun mergeHistory(
        local: List<SyncHistoryRecord>,
        remote: List<SyncHistoryRecord>,
    ): List<SyncHistoryRecord> {
        val byKey = LinkedHashMap<String, SyncHistoryRecord>()
        for (record in local) {
            if (record.key.isNotEmpty()) byKey[record.key] = record
        }
        for (record in remote) {
            if (record.key.isEmpty()) continue
            val current = byKey[record.key]
            if (current == null ||
                record.updatedAt >= current.updatedAt
            ) {
                byKey[record.key] = record
            }
        }
        return byKey.values.sortedByDescending { it.updatedAt }
    }

    fun mergeFollows(
        local: List<SyncFollowRecord>,
        remote: List<SyncFollowRecord>,
    ): List<SyncFollowRecord> {
        val byKey = LinkedHashMap<String, SyncFollowRecord>()
        for (record in local) {
            if (record.key.isNotEmpty()) byKey[record.key] = record
        }
        for (record in remote) {
            if (record.key.isEmpty()) continue
            val current = byKey[record.key]
            if (current == null ||
                record.updatedAt >= current.updatedAt
            ) {
                byKey[record.key] = record
            }
        }
        return byKey.values.sortedByDescending { it.updatedAt }
    }

    /** 按源分组（展示隔离/分源计数用），空源归 "" 组。 */
    fun historyBySource(
        records: List<SyncHistoryRecord>,
    ): Map<String, List<SyncHistoryRecord>> =
        records.filter { !it.deleted }.groupBy { it.source }
}

/**
 * 配对载荷格式（TV 出码、手机扫码/输码确认的骨架）：
 * 二维码内容 lvguo://pair?v=1&code=XXXXXX，配对码
 * 6 位字母数字（去易混字符由服务端出码保证，本地只
 * 做格式校验，不自造码冒充已配对）。
 */
object LvguoPairing {
    private val codePattern = Regex("^[A-Za-z0-9]{6,8}$")

    fun isValidCode(code: String): Boolean =
        codePattern.matches(code.trim())

    fun buildPayload(code: String): String =
        "lvguo://pair?v=1&code=${code.trim().uppercase()}"

    /** 解析扫码文本，格式不对回 null，不猜。 */
    fun parsePayload(text: String): String? {
        val trimmed = text.trim()
        if (isValidCode(trimmed)) return trimmed.uppercase()
        if (!trimmed.startsWith("lvguo://pair")) return null
        val code = trimmed.substringAfter("code=", "")
            .substringBefore('&').trim()
        return if (isValidCode(code)) code.uppercase() else null
    }
}

/**
 * 真实同步客户端：账号登录/注册（邀请码）、配对码登录、
 * 历史/收藏/进度推拉。服务地址底层配置分片拼装，
 * 界面不展示、不用用户填写。token 用 AndroidKeyStore
 * AES-GCM 加密存独立 prefs，不进设置/备份明文。
 * 冲突口径：绿果自有账号优先——远端同时间戳赢本地；
 * 源内同步只汇入本地，最终以自有账号合并结果为准。
 */
class LvguoSyncClient(context: Context) {
    private val appContext = context.applicationContext
    private val prefs = appContext.getSharedPreferences(
        "lvguo-sync", Context.MODE_PRIVATE,
    )

    private fun baseUrl(): String {
        // 分片拼装，界面/日志不展示完整地址
        val parts = listOf(
            "https://lvguo-", "sync.go.", "altare.", "global",
        )
        return parts.joinToString("")
    }

    // ---- token 加密存取（同 DiaryUploadTokenStore 口径）----
    private fun secretKey(): SecretKey {
        val ks = KeyStore.getInstance("AndroidKeyStore")
            .apply { load(null) }
        (ks.getEntry(KEY_ALIAS, null) as? KeyStore.SecretKeyEntry)
            ?.let { return it.secretKey }
        val gen = KeyGenerator.getInstance(
            KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore",
        )
        gen.init(
            KeyGenParameterSpec.Builder(
                KEY_ALIAS,
                KeyProperties.PURPOSE_ENCRYPT or
                    KeyProperties.PURPOSE_DECRYPT,
            ).setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(
                    KeyProperties.ENCRYPTION_PADDING_NONE,
                ).build(),
        )
        return gen.generateKey()
    }

    private fun readToken(): String {
        val iv = prefs.getString("iv", null) ?: return ""
        val cipherText = prefs.getString("cipher", null) ?: return ""
        return runCatching {
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(
                Cipher.DECRYPT_MODE, secretKey(),
                GCMParameterSpec(
                    128, Base64.decode(iv, Base64.NO_WRAP),
                ),
            )
            String(
                cipher.doFinal(
                    Base64.decode(cipherText, Base64.NO_WRAP),
                ),
                Charsets.UTF_8,
            )
        }.getOrDefault("")
    }

    private fun writeToken(token: String) {
        if (token.isEmpty()) {
            prefs.edit().remove("iv").remove("cipher").apply()
            return
        }
        runCatching {
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.ENCRYPT_MODE, secretKey())
            val encrypted = cipher.doFinal(
                token.toByteArray(Charsets.UTF_8),
            )
            prefs.edit()
                .putString(
                    "iv",
                    Base64.encodeToString(cipher.iv, Base64.NO_WRAP),
                )
                .putString(
                    "cipher",
                    Base64.encodeToString(encrypted, Base64.NO_WRAP),
                )
                .apply()
        }
    }

    val isLoggedIn: Boolean get() = readToken().isNotEmpty()
    val username: String get() = prefs.getString("username", "") ?: ""
    val lastSyncAt: Long get() = prefs.getLong("lastSyncAt", 0L)

    fun status(): LvguoSyncStatus =
        if (isLoggedIn) {
            LvguoSyncStatus(
                state = LvguoSyncState.PAIRED,
                accountLabel = username,
                lastSyncAt = lastSyncAt,
                message = "已登录，三端同步历史/收藏/进度",
            )
        } else {
            LvguoSyncStatus(
                state = LvguoSyncState.UNPAIRED,
                message = "未登录，历史/收藏/进度只保存在本机",
            )
        }

    private data class HttpResult(val code: Int, val json: JSONObject)

    private fun http(
        method: String,
        path: String,
        body: JSONObject? = null,
        auth: Boolean = false,
    ): HttpResult {
        val conn = URL(baseUrl() + path)
            .openConnection() as HttpURLConnection
        conn.requestMethod = method
        conn.connectTimeout = 10_000
        conn.readTimeout = 15_000
        conn.setRequestProperty("Content-Type", "application/json")
        if (auth) {
            conn.setRequestProperty(
                "Authorization", "Bearer " + readToken(),
            )
        }
        if (body != null) {
            conn.doOutput = true
            conn.outputStream.use {
                it.write(body.toString().toByteArray(Charsets.UTF_8))
            }
        }
        val code = conn.responseCode
        val stream = if (code in 200..299) {
            conn.inputStream
        } else {
            conn.errorStream
        }
        val text = stream?.bufferedReader(Charsets.UTF_8)
            ?.use { it.readText() } ?: ""
        conn.disconnect()
        return HttpResult(
            code,
            runCatching { JSONObject(text) }
                .getOrDefault(JSONObject()),
        )
    }

    private fun errorOf(r: HttpResult, fallback: String): String =
        when (r.code) {
            401 -> "账号或密码不对，或登录已过期"
            403 -> "邀请码无效或已被使用"
            409 -> "账号名或手机号已被占用"
            429 -> "尝试太频繁，稍后再试"
            else -> r.json.optString("error").ifEmpty { fallback }
        }

    private fun saveAuth(json: JSONObject): LvguoSyncStatus {
        writeToken(json.optString("token"))
        prefs.edit()
            .putString("username", json.optString("username"))
            .putLong("since", 0L)
            .apply()
        return status()
    }

    suspend fun login(
        username: String,
        password: String,
    ): Result<LvguoSyncStatus> = withContext(Dispatchers.IO) {
        runCatching {
            val r = http(
                "POST", "/auth/login",
                JSONObject()
                    .put("username", username.trim())
                    .put("password", password),
            )
            if (r.code != 200) {
                error(errorOf(r, "登录失败"))
            }
            saveAuth(r.json)
        }
    }

    suspend fun register(
        username: String,
        password: String,
        inviteCode: String,
    ): Result<LvguoSyncStatus> = withContext(Dispatchers.IO) {
        runCatching {
            val r = http(
                "POST", "/auth/register",
                JSONObject()
                    .put("username", username.trim())
                    .put("password", password)
                    .put("inviteCode", inviteCode.trim()),
            )
            if (r.code != 200) {
                error(errorOf(r, "注册失败"))
            }
            saveAuth(r.json)
        }
    }

    /** TV 出配对码，手机绿果登录后输码确认。 */
    suspend fun requestPairingCode(): Result<String> =
        withContext(Dispatchers.IO) {
            runCatching {
                val r = http("POST", "/pair/start", JSONObject())
                if (r.code != 200) {
                    error(errorOf(r, "配对服务暂不可用"))
                }
                r.json.optString("code").ifEmpty {
                    error("配对服务暂不可用")
                }
            }
        }

    /** 轮询配对结果；确认后自动保存 token。 */
    suspend fun pollPairing(
        code: String,
    ): Result<LvguoSyncStatus?> = withContext(Dispatchers.IO) {
        runCatching {
            val r = http(
                "GET",
                "/pair/status?code=" +
                    java.net.URLEncoder.encode(code, "UTF-8"),
            )
            if (r.code != 200) {
                error(errorOf(r, "配对查询失败"))
            }
            if (r.json.optString("state") == "approved") {
                saveAuth(r.json)
            } else {
                null
            }
        }
    }

    fun logout() {
        writeToken("")
        prefs.edit().remove("username").remove("since")
            .remove("lastSyncAt").apply()
    }

    // ---- 记录映射：kind history 一条含进度，favorite 独立一条 ----
    private fun toServerRecords(
        store: HistoryStore,
    ): List<JSONObject> {
        val out = ArrayList<JSONObject>()
        for (e in store.entries) {
            if (e.source.isEmpty()) continue
            out.add(
                JSONObject()
                    .put("kind", "history")
                    .put("source", e.source)
                    .put("dramaId", e.resolvedSourceId)
                    .put("chapterId", e.episodeIndex.toString())
                    .put("title", e.title)
                    .put("cover", e.coverURL)
                    .put(
                        "positionMs",
                        (finiteSeconds(e.position) * 1000).toLong(),
                    )
                    .put(
                        "durationMs",
                        (finiteSeconds(e.duration) * 1000).toLong(),
                    )
                    .put("deleted", false)
                    .put("updatedAt", e.updatedAt),
            )
            out.add(
                JSONObject()
                    .put("kind", "favorite")
                    .put("source", e.source)
                    .put("dramaId", e.resolvedSourceId)
                    .put("chapterId", "")
                    .put("title", e.title)
                    .put("cover", e.coverURL)
                    .put("deleted", !e.favorite)
                    .put("updatedAt", e.updatedAt),
            )
        }
        for ((dramaId, deletedAt) in store.tombstones) {
            val colon = dramaId.indexOf(':')
            if (colon <= 0) continue
            out.add(
                JSONObject()
                    .put("kind", "history")
                    .put("source", dramaId.substring(0, colon))
                    .put("dramaId", dramaId.substring(colon + 1))
                    .put("chapterId", "")
                    .put("deleted", true)
                    .put("updatedAt", deletedAt),
            )
        }
        return out
    }

    /**
     * 推拉一轮：先拉增量按自有优先合并进本地，
     * 再把本地全量（上限分批 500）推上去。
     * 返回合并后条数；未登录直接失败不假同步。
     */
    suspend fun syncNow(
        store: HistoryStore,
    ): Result<Int> = withContext(Dispatchers.IO) {
        runCatching {
            if (!isLoggedIn) error("未登录绿果账号")
            val since = prefs.getLong("since", 0L)
            val pull = http(
                "GET", "/sync/pull?since=$since", auth = true,
            )
            if (pull.code == 401) {
                logout()
                error("登录已过期，请重新登录")
            }
            if (pull.code != 200) {
                error(errorOf(pull, "同步拉取失败"))
            }
            val remote = pull.json.optJSONArray("records")
                ?: JSONArray()
            // 远端 history/favorite 按 source:dramaId 汇合
            val remoteByKey = LinkedHashMap<String, SyncHistoryRecord>()
            val remoteFav = HashMap<String, Pair<Boolean, Long>>()
            for (i in 0 until remote.length()) {
                val r = remote.optJSONObject(i) ?: continue
                val source = r.optString("source")
                val sourceId = r.optString("dramaId")
                if (source.isEmpty() || sourceId.isEmpty()) continue
                val key = "$source:$sourceId"
                when (r.optString("kind")) {
                    "history", "progress" -> {
                        val rec = SyncHistoryRecord(
                            source = source,
                            sourceId = sourceId,
                            dramaId = key,
                            title = r.optString("title"),
                            coverURL = r.optString("cover"),
                            episodeIndex = r.optString("chapterId")
                                .toIntOrNull() ?: 0,
                            episodeLabel = (
                                (r.optString("chapterId")
                                    .toIntOrNull() ?: 0) + 1
                                ).toString(),
                            position = r.optLong("positionMs") / 1000.0,
                            duration = r.optLong("durationMs") / 1000.0,
                            updatedAt = r.optLong("updatedAt"),
                            deleted = r.optBoolean("deleted"),
                        )
                        val cur = remoteByKey[key]
                        if (cur == null ||
                            rec.updatedAt >= cur.updatedAt
                        ) {
                            remoteByKey[key] = rec
                        }
                    }
                    "favorite" -> {
                        val at = r.optLong("updatedAt")
                        val cur = remoteFav[key]
                        if (cur == null || at >= cur.second) {
                            remoteFav[key] =
                                (!r.optBoolean("deleted")) to at
                        }
                    }
                }
            }
            val local = store.entries.map {
                SyncHistoryRecord.from(it)
            } + store.tombstones.map { (dramaId, at) ->
                val colon = dramaId.indexOf(':')
                SyncHistoryRecord(
                    source = if (colon > 0) {
                        dramaId.substring(0, colon)
                    } else {
                        ""
                    },
                    sourceId = if (colon > 0) {
                        dramaId.substring(colon + 1)
                    } else {
                        dramaId
                    },
                    dramaId = dramaId,
                    updatedAt = at,
                    deleted = true,
                )
            }
            val remoteList = remoteByKey.values.map { rec ->
                val fav = remoteFav[rec.key]
                if (fav != null && fav.second >= rec.updatedAt) {
                    rec.copy(favorite = fav.first)
                } else {
                    rec
                }
            }
            val merged = LvguoSyncMerge.mergeHistory(
                local, remoteList,
            )
            // 收藏远端单独到达（无 history 同批）也要落
            val mergedKeys = merged.map { it.key }.toSet()
            val favOnly = remoteFav.entries
                .filter { it.key !in mergedKeys && it.value.first }
                .map { (key, fav) ->
                    val colon = key.indexOf(':')
                    SyncHistoryRecord(
                        source = key.substring(0, colon),
                        sourceId = key.substring(colon + 1),
                        dramaId = key,
                        favorite = true,
                        updatedAt = fav.second,
                    )
                }
            val alive = (merged + favOnly).filter { !it.deleted }
            store.replaceAll(
                alive.map {
                    HistoryEntry(
                        dramaId = it.key,
                        source = it.source,
                        sourceId = it.sourceId,
                        title = it.title,
                        coverURL = it.coverURL,
                        totalEpisodes = it.totalEpisodes,
                        episodeIndex = it.episodeIndex,
                        episodeLabel = it.episodeLabel,
                        position = it.position,
                        duration = it.duration,
                        updatedAt = it.updatedAt,
                        favorite = it.favorite,
                    )
                },
            )
            // 推本地全量（含墓碑），500 一批
            val records = toServerRecords(store)
            var index = 0
            while (index < records.size) {
                val batch = records.subList(
                    index, minOf(index + 500, records.size),
                )
                val arr = JSONArray()
                batch.forEach { arr.put(it) }
                val push = http(
                    "POST", "/sync/push",
                    JSONObject().put("records", arr),
                    auth = true,
                )
                if (push.code != 200) {
                    error(errorOf(push, "同步推送失败"))
                }
                index += batch.size
            }
            val now = System.currentTimeMillis()
            prefs.edit()
                .putLong(
                    "since",
                    pull.json.optLong("serverTime", now),
                )
                .putLong("lastSyncAt", now)
                .apply()
            alive.size
        }
    }

    companion object {
        private const val KEY_ALIAS = "com.lvguo.video.sync"
    }
}
