package com.lvguo.video.data

import android.app.UiModeManager
import android.content.Context
import android.content.res.Configuration
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.net.Uri
import android.os.Build
import com.lvguo.video.BuildConfig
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
    /** 收藏变更时刻，与进度 updatedAt 分开比较。 */
    val favoriteUpdatedAt: Long = 0L,
    val updatedAt: Long = 0L,
    val deleted: Boolean = false,
    /** 506 共用合并键（只增字段，旧端/旧服务端忽略；
     *  原始 source/dramaId 不变，账号总账仍逐源记）。 */
    val sharedKey: String = "",
) {
    /** 合并键：源隔离，同源同剧才互相覆盖。 */
    val key: String
        get() = if (source.isNotEmpty() && sourceId.isNotEmpty()) {
            "$source:$sourceId"
        } else {
            dramaId
        }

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
                favoriteUpdatedAt = entry.favoriteUpdatedAt,
                updatedAt = entry.updatedAt,
                sharedKey = entry.resolvedSharedKey,
            )
    }
}

private data class RemoteFav(
    val favorite: Boolean,
    val at: Long,
    val title: String = "",
    val coverURL: String = "",
    val sharedKey: String = "",
)

/** 同步用追剧一条：对齐 FollowEntry，同样带墓碑。 */
data class SyncFollowRecord(
    val source: String = "",
    val sourceId: String = "",
    val dramaId: String = "",
    val title: String = "",
    val coverUrl: String = "",
    val knownEpisodes: Int = 0,
    val latestEpisodes: Int = 0,
    val alternates: List<String> = emptyList(),
    val followedAt: Long = 0L,
    val updatedAt: Long = 0L,
    val deleted: Boolean = false,
) {
    /**
     * 390 追剧合并键=标题归一（含季数），跨源一条；
     * 历史/收藏仍 source:sourceId 源隔离。标题空才退
     * dramaId。
     */
    val key: String
        get() = FollowStore.titleKey(title)
            .ifEmpty { dramaId }

    companion object {
        fun from(entry: FollowEntry): SyncFollowRecord =
            SyncFollowRecord(
                source = entry.source,
                sourceId = entry.sourceId,
                dramaId = entry.dramaId,
                title = entry.title,
                coverUrl = entry.coverUrl,
                knownEpisodes = entry.knownEpisodes,
                latestEpisodes = entry.latestEpisodes,
                alternates = entry.alternates,
                followedAt = entry.followedAt,
                updatedAt = maxOf(
                    entry.followedAt, entry.lastCheckedAt,
                ),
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
        fun put(record: SyncHistoryRecord) {
            if (record.key.isEmpty()) return
            val current = byKey[record.key]
            if (current == null) {
                byKey[record.key] = record
                return
            }
            // 新者为准（元数据/收藏/墓碑），但进度只前进：
            // 旧记录集号/位置更远也不许被新记录顶回去；
            // 墓碑只在比活记录新时才删，活记录更新则复活
            val winner = if (record.updatedAt >= current.updatedAt) {
                record
            } else {
                current
            }
            val loser = if (winner === record) current else record
            if (winner.deleted) {
                byKey[record.key] = winner
                return
            }
            // 输家是墓碑时不借它的集号/位置：删后
            // 重看第1集不许被已删的第18集顶回去
            val progressLoser = if (loser.deleted) {
                winner
            } else {
                loser
            }
            val episode = maxOf(
                winner.episodeIndex, progressLoser.episodeIndex,
            )
            byKey[record.key] = winner.copy(
                title = winner.title.ifEmpty { loser.title },
                coverURL = winner.coverURL.ifEmpty { loser.coverURL },
                totalEpisodes = maxOf(
                    winner.totalEpisodes, loser.totalEpisodes,
                ),
                episodeIndex = episode,
                episodeLabel = when {
                    episode == winner.episodeIndex &&
                        winner.episodeLabel.isNotEmpty() ->
                        winner.episodeLabel
                    episode == progressLoser.episodeIndex &&
                        progressLoser.episodeLabel.isNotEmpty() ->
                        progressLoser.episodeLabel
                    else -> (episode + 1).toString()
                },
                position = when {
                    winner.episodeIndex ==
                        progressLoser.episodeIndex ->
                        maxOf(
                            winner.position,
                            progressLoser.position,
                        )
                    episode == winner.episodeIndex ->
                        winner.position
                    else -> progressLoser.position
                },
                duration = maxOf(winner.duration, loser.duration),
                // 收藏按收藏变更时刻新者胜（与进度
                // 时间分开）：一端看剧推进 updatedAt
                // 不许把另一端取消收藏顶掉；旧记录无
                // 收藏时刻时退回 winner 口径
                favorite = when {
                    winner.favoriteUpdatedAt == 0L &&
                        loser.favoriteUpdatedAt == 0L ->
                        winner.favorite
                    winner.favoriteUpdatedAt >=
                        loser.favoriteUpdatedAt ->
                        winner.favorite
                    else -> loser.favorite
                },
                favoriteUpdatedAt = maxOf(
                    winner.favoriteUpdatedAt,
                    loser.favoriteUpdatedAt,
                ),
                sharedKey = winner.sharedKey
                    .ifEmpty { loser.sharedKey },
                updatedAt = maxOf(
                    winner.updatedAt, loser.updatedAt,
                ),
            )
        }
        local.forEach(::put)
        remote.forEach(::put)
        return byKey.values.sortedByDescending { it.updatedAt }
    }

    fun mergeFollows(
        local: List<SyncFollowRecord>,
        remote: List<SyncFollowRecord>,
    ): List<SyncFollowRecord> {
        val byKey = LinkedHashMap<String, SyncFollowRecord>()
        fun put(record: SyncFollowRecord) {
            if (record.key.isEmpty()) return
            val current = byKey[record.key]
            if (current == null) {
                byKey[record.key] = record
                return
            }
            // 墓碑按时间：删得新才删，改得新则活
            if (record.deleted || current.deleted) {
                if (record.updatedAt >= current.updatedAt) {
                    byKey[record.key] = record
                }
                return
            }
            // 跨源合并：主源取更新新者，备选源并集，
            // 集数取最多，已知取小保更新标记
            val winner = if (
                record.updatedAt >= current.updatedAt
            ) {
                record
            } else {
                current
            }
            val knowns = listOf(
                record.knownEpisodes, current.knownEpisodes,
            ).filter { it > 0 }
            byKey[record.key] = winner.copy(
                knownEpisodes = knowns.minOrNull()
                    ?: winner.knownEpisodes,
                latestEpisodes = maxOf(
                    record.latestEpisodes,
                    current.latestEpisodes,
                    record.knownEpisodes,
                    current.knownEpisodes,
                ),
                alternates = (record.alternates +
                    current.alternates + listOf(
                        record.dramaId, current.dramaId,
                    )).filter {
                        it.isNotEmpty() && it != winner.dramaId
                    }.distinct(),
                followedAt = listOf(
                    record.followedAt, current.followedAt,
                ).filter { it > 0 }.minOrNull() ?: 0L,
                updatedAt = maxOf(
                    record.updatedAt, current.updatedAt,
                ),
            )
        }
        local.forEach(::put)
        remote.forEach(::put)
        return byKey.values.sortedByDescending { it.updatedAt }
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
    val phone: String get() = prefs.getString("phone", "") ?: ""
    val lastSyncAt: Long get() = prefs.getLong("lastSyncAt", 0L)

    /** 511 会话同步密钥是否已与服务端信封对齐：
     *  账号页密钥对齐入口只在未对齐时显示。 */
    val sessionKeyAligned: Boolean
        get() = username.isNotEmpty() &&
            SessionSyncKeyStore(appContext, username)
                .envelopeReady()

    /** 511 服务端旧 triple 同步记录入账规范化：
     *  source=triple、dramaId=<platform>:<raw> 归到
     *  对应新源，与本地变换后新键汇合，不再生孤儿。 */
    private fun normalizeSyncKey(
        source: String,
        dramaId: String,
    ): Pair<String, String> {
        if (source != "triple") return source to dramaId
        val head = dramaId.substringBefore(':', "")
        return if (head in setOf("tencent", "iqiyi", "youku") &&
            dramaId.length > head.length + 1
        ) {
            head to dramaId
        } else {
            source to dramaId
        }
    }

    private fun normalizeAlternateId(id: String): String {
        if (!id.startsWith("triple:")) return id
        val sourceId = id.removePrefix("triple:")
        val head = sourceId.substringBefore(':', "")
        return if (head in setOf("tencent", "iqiyi", "youku") &&
            sourceId.length > head.length + 1
        ) {
            "$head:$sourceId"
        } else {
            id
        }
    }

    // ---- 绿果账号自定义头像（对齐 iOS 改动8）----
    // 按用户名存本机小图，只显新头像，永不回落源头像；
    // 退出清展示、同账号重登恢复。跨端同步服务端暂无
    // 头像字段（iOS 亦本机存），不在此假装已同步。
    private fun avatarFile(): java.io.File? {
        val user = username
        if (user.isBlank() || !isLoggedIn) return null
        val key = java.security.MessageDigest.getInstance("SHA-256")
            .digest(user.toByteArray(Charsets.UTF_8))
            .joinToString("") { "%02x".format(it) }
        return java.io.File(
            java.io.File(appContext.filesDir, "lvguo-avatar"),
            "$key.jpg",
        )
    }

    fun avatarBitmap(): Bitmap? {
        val file = avatarFile() ?: return null
        if (!file.exists()) return null
        return runCatching {
            BitmapFactory.decodeFile(file.absolutePath)
        }.getOrNull()
    }

    /** 选图后居中裁方、缩到 256、JPEG80 落盘。 */
    fun setAvatarFromUri(uri: Uri): Boolean {
        val target = avatarFile() ?: return false
        return runCatching {
            val raw = appContext.contentResolver
                .openInputStream(uri)?.use {
                    BitmapFactory.decodeStream(it)
                } ?: return false
            val side = minOf(raw.width, raw.height)
            val square = Bitmap.createBitmap(
                raw, (raw.width - side) / 2,
                (raw.height - side) / 2, side, side,
            )
            val small = Bitmap.createScaledBitmap(
                square, 256, 256, true,
            )
            target.parentFile?.mkdirs()
            target.outputStream().use { out ->
                small.compress(Bitmap.CompressFormat.JPEG, 80, out)
            }
            true
        }.getOrDefault(false)
    }

    /** 内测通道清单（beta）：登录后带 token 查服务端
     *  按账号下发的更新清单；未登录/失败回 null，
     *  调用方 fail-open 回正式更新链。同步调用，
     *  调用方放 IO 线程。 */
    fun betaUpdateManifest(platform: String): JSONObject? {
        if (!isLoggedIn) return null
        return runCatching {
            val r = http(
                "GET", "/update/manifest?platform=$platform",
                auth = true,
            )
            if (r.code == 200) r.json else null
        }.getOrNull()
    }

    /** 内测签名直链下载鉴权（只给 UpdateDownloader
     *  拼 Authorization 头，不进日志/界面）。 */
    fun betaDownloadToken(): String = readToken()

    /** 内测直链相对路径解析基准。 */
    fun updateBaseUrl(): String = baseUrl()

    /** 离线队列标记：本地变更/同步失败落盘，进程被杀
     *  或断网后下次启动/联网补推，不丢本地账本变更。 */
    val hasPendingSync: Boolean
        get() = prefs.getBoolean("pendingSync", false)

    fun markPendingSync() {
        if (!hasPendingSync) {
            prefs.edit().putBoolean("pendingSync", true).apply()
        }
    }

    private fun clearPendingSync() {
        prefs.edit().putBoolean("pendingSync", false).apply()
    }

    /** 服务端 v7 登录/注册/配对带 device：与设备登记
     *  同一随机编号（423 deviceRegistryIdV1 优先，
     *  旧 deviceKey 兜底并回写两处统一），换账号同机
     *  同 key、服务端按 key 去重；只带白名单字段，
     *  不取串号/IMEI/位置，不带任何凭据。 */
    private fun devicePayload(): JSONObject {
        val diaryPrefs = appContext.getSharedPreferences(
            "diary-upload", Context.MODE_PRIVATE,
        )
        var key = diaryPrefs.getString(
            "deviceRegistryIdV1", "",
        ) ?: ""
        if (key.isEmpty()) {
            key = prefs.getString("deviceKey", "") ?: ""
        }
        if (key.isEmpty()) {
            key = java.util.UUID.randomUUID().toString()
        }
        diaryPrefs.edit()
            .putString("deviceRegistryIdV1", key).apply()
        prefs.edit().putString("deviceKey", key).apply()
        val uiMode = (appContext.getSystemService(
            Context.UI_MODE_SERVICE,
        ) as? UiModeManager)?.currentModeType
        val form = when {
            uiMode == Configuration.UI_MODE_TYPE_TELEVISION -> "tv"
            appContext.resources.configuration
                .smallestScreenWidthDp >= 600 -> "pad"
            else -> "phone"
        }
        val model = listOf(Build.MANUFACTURER, Build.MODEL)
            .filter { it.isNotBlank() }.joinToString(" ").trim()
            .ifEmpty { "Android 设备" }
        return JSONObject()
            .put("key", key)
            .put("model", model.take(128))
            .put("os", "Android ${Build.VERSION.RELEASE}".take(64))
            .put("form", form)
            .put("versionName", BuildConfig.VERSION_NAME.take(32))
            .put("versionCode", BuildConfig.VERSION_CODE)
    }

    /**
     * 设备实时心跳（454/ TV 1.0.87，与 iOS 同契约
     * v:1）：POST /device-heartbeat。deviceId 复用
     * 设备登记固定编号；已登录带绿果账号令牌
     * （服务端只认鉴权结果绑账号），未登录不带
     * 报未绑定；seq 毫秒时间戳单调递增。上报体
     * 不含密码/cookie/token/订阅链接/位置。
     * 返回是否 2xx，失败由 DeviceHeartbeat 退避。
     */
    fun sendDeviceHeartbeat(
        state: String,
        playback: JSONObject?,
        sourceVersions: JSONObject,
    ): Boolean {
        val device = devicePayload()
        val nowMs = System.currentTimeMillis()
        val body = JSONObject()
            .put("v", 1)
            .put("deviceId", device.optString("key"))
            .put(
                "platform",
                if (device.optString("form") == "tv") {
                    "tv"
                } else {
                    "android"
                },
            )
            .put("appVersion", BuildConfig.VERSION_NAME)
            .put("sourceVersions", sourceVersions)
            .put(
                "page",
                if (playback == null) "home" else "player",
            )
            .put("network", "")
            .put("state", state)
            .put("clientTs", nowMs)
            .put("seq", nowMs)
        if (playback != null) body.put("playback", playback)
        val result = http(
            "POST", "/device-heartbeat", body,
            auth = isLoggedIn,
        )
        return result.code in 200..299
    }


    /** 516 MCP 安全中继：手机主动轮询自有服务器取
     * 命令（不开公网口）。须已登录绿果账号，账号
     * 令牌鉴权；未登录/服务端未部署回 null 静默。 */
    fun mcpRelayPoll(): JSONObject? {
        if (!isLoggedIn) return null
        return runCatching {
            val body = JSONObject()
                .put("v", 1)
                .put("deviceId", devicePayload().optString("key"))
                .put("platform", if (devicePayload()
                        .optString("form") == "tv") "tv" else "android")
                .put("appVersion", BuildConfig.VERSION_NAME)
            val r = http("POST", "/mcp-relay/poll", body, auth = true)
            if (r.code == 200) r.json else null
        }.getOrNull()
    }

    /** 中继命令执行结果回写（同账号令牌鉴权）。 */
    fun mcpRelayResult(commandId: String, result: JSONObject): Boolean {
        if (!isLoggedIn) return false
        return runCatching {
            val body = JSONObject()
                .put("v", 1)
                .put("deviceId", devicePayload().optString("key"))
                .put("commandId", commandId)
                .put("result", result)
            http("POST", "/mcp-relay/result", body, auth = true)
                .code in 200..299
        }.getOrDefault(false)
    }

    /** 换号隔离基线：切到另一绿果账号时记时刻，基线前
     *  的本地旧账本不推入新账号（只推换号后新变更+
     *  新账号拉下来的记录）；首登无基线全量汇入。 */
    private fun pushBaseline(): Long =
        prefs.getLong("pushBaseline:$username", 0L)

    /** 440 拆源迁移后 pushBaseline 重置一次：本地
     *  已变换为新键，全量重推新键（不给旧键墓碑，
     *  服务端旧 triple 记录靠拉取规范化汇合）。
     *  flag 幂等，只重置一次。 */
    fun resetPushBaselineOnce(flag: String) {
        if (username.isEmpty()) return
        val key = "baselineReset:$flag:$username"
        if (prefs.getBoolean(key, false)) return
        prefs.edit()
            .putLong("pushBaseline:$username", 0L)
            .putBoolean(key, true)
            .apply()
        DiaryStore.add(
            "绿果同步：拆源迁移后推送基线重置一次，" +
                "全量重推新键",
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

    /** 换绿果账号/退出时清本机源会话（AppState 接）：
     *  防旧账号 VIP 会话被推到新账号/继续注入播放。
     *  同账号重登不触发，靠服务端信封恢复。 */
    var onAccountSwitch: (() -> Unit)? = null

    private fun saveAuth(json: JSONObject) {
        val newName = json.optString("username")
        // 退出后 username 已清：靠 lastUsername 认
        // 上一账号，否则退出再登另一账号时旧账本
        // 无基线、全量推入新账号串账
        val previousName = username.ifEmpty {
            prefs.getString("lastUsername", "") ?: ""
        }
        // 换账号隔离：没先退出就登新账号，清旧账号
        // 同步密钥/信封标记/核验标记，不串到新账号
        if (previousName.isNotEmpty() &&
            previousName != newName
        ) {
            val previousStore = SessionSyncKeyStore(
                appContext, previousName,
            )
            previousStore.clearAccount()
            previousStore.clearAllVerifiedSlots()
            DiaryStore.add(
                "绿果账号切换：已清旧账号同步密钥与核验标记",
            )
            runCatching { onAccountSwitch?.invoke() }
            if (newName.isNotEmpty()) {
                prefs.edit().putLong(
                    "pushBaseline:$newName",
                    System.currentTimeMillis(),
                ).apply()
            }
        }
        writeToken(json.optString("token"))
        // 配对/登录分发的独立随机同步密钥采纳存入
        // （KeyStore 加密，不进日志/服务端明文）。
        // 先拉服务端信封 keyId 核对：对上才标对齐，
        // 对不上拒绝采纳不覆盖；拉不到 keyId 只存
        // 不标对齐，待密码登录信封同步再放行推送
        json.optString("syncKey").takeIf { it.isNotEmpty() }
            ?.let { distributed ->
                val (code, envelope) = sessionKeyEnvelope()
                val expectedKeyId = if (code == 200) {
                    envelope?.optString("keyId").orEmpty()
                } else {
                    ""
                }
                val adopted = SessionSyncKeyStore(
                    appContext, newName,
                ).adoptBase64(distributed, expectedKeyId)
                if (!adopted) {
                    DiaryStore.add(
                        "会话同步：分发密钥未采纳（keyId " +
                            "不一致/异钥覆盖防护/落盘失败）" +
                            "，需密码登录对齐密钥",
                    )
                }
            }
        prefs.edit()
            .putString("username", newName)
            .putString("lastUsername", newName)
            .putString("phone", json.optString("phone"))
            .putLong("since", 0L)
            .apply()
    }


    suspend fun login(
        username: String,
        password: String,
    ): Result<Unit> = withContext(Dispatchers.IO) {
        runCatching {
            val r = http(
                "POST", "/auth/login",
                JSONObject()
                    .put("username", username.trim())
                    .put("password", password)
                    .put("device", devicePayload()),
            )
            if (r.code != 200) {
                error(errorOf(r, "登录失败"))
            }
            saveAuth(r.json)
            // 密钥信封：密码只在本机派生包裹密钥拉/传
            // 同步密钥，重新登录即三端同密钥（iOS 168）
            syncKeyEnvelope(password)
            Unit
        }
    }

    suspend fun register(
        username: String,
        password: String,
        inviteCode: String,
    ): Result<Unit> = withContext(Dispatchers.IO) {
        runCatching {
            val r = http(
                "POST", "/auth/register",
                JSONObject()
                    .put("username", username.trim())
                    .put("password", password)
                    .put("inviteCode", inviteCode.trim())
                    .put("device", devicePayload()),
            )
            if (r.code != 200) {
                error(errorOf(r, "注册失败"))
            }
            saveAuth(r.json)
            syncKeyEnvelope(password)
            Unit
        }
    }

    /** TV 出配对码，手机绿果登录后输码确认。 */
    suspend fun requestPairingCode(): Result<String> =
        withContext(Dispatchers.IO) {
            runCatching {
                val r = http(
                    "POST", "/pair/start",
                    JSONObject().put("device", devicePayload()),
                )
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
    ): Result<Boolean> = withContext(Dispatchers.IO) {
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
                true
            } else {
                false
            }
        }
    }

    /** 绑定/换绑手机号（登记式，不发短信，同 iOS）；
     *  空串=解绑，调用方须先确认。 */
    suspend fun bindPhone(raw: String): Result<String> =
        withContext(Dispatchers.IO) {
            runCatching {
                val trimmed = raw.trim()
                val value = if (trimmed.isEmpty()) "" else
                    normalizedPhone(trimmed)
                        ?: error("手机号格式不正确")
                val r = http(
                    "POST", "/account/phone",
                    JSONObject().put("phone", value),
                    auth = true,
                )
                if (r.code != 200) {
                    error(errorOf(r, "绑定手机号失败"))
                }
                if (!r.json.has("phone")) {
                    error("同步服务返回异常，请稍后再试")
                }
                val saved = if (r.json.isNull("phone")) ""
                    else r.json.optString("phone")
                prefs.edit().putString("phone", saved).apply()
                saved
            }
        }

    private fun normalizedPhone(raw: String): String? {
        val text = raw.filter {
            !it.isWhitespace() && it != '-' && it != '(' && it != ')'
        }
        fun isMobile(v: String) = v.length == 11 &&
            v.all { it.isDigit() } && v[0] == '1' && v[1] in '3'..'9'
        return when {
            text.startsWith("+86") && isMobile(text.drop(3)) ->
                text.drop(3)
            text.startsWith("86") && isMobile(text.drop(2)) ->
                text.drop(2)
            isMobile(text) -> text
            text.startsWith("+") && text.length in 8..16 &&
                text.drop(1).all { it.isDigit() } -> text
            else -> null
        }
    }

    fun logout() {
        val name = username
        writeToken("")
        runCatching { onAccountSwitch?.invoke() }
        // 退出隔离：清本账号同步密钥/信封标记/重推
        // 标记与全部核验标记，下一个账号不串钥、不
        // 继承已核验假登录；重新登录靠信封/分发恢复
        val keyStore = SessionSyncKeyStore(appContext, name)
        if (name.isNotEmpty()) keyStore.clearAccount()
        keyStore.clearAllVerifiedSlots()
        prefs.edit().remove("username").remove("phone").remove("since")
            .remove("lastSyncAt").apply()
    }

    // ---- 记录映射：kind history 一条含进度，favorite 独立一条 ----
    private fun toServerRecords(
        store: HistoryStore,
        followStore: FollowStore? = null,
    ): List<JSONObject> {
        val out = ArrayList<JSONObject>()
        val baseline = pushBaseline()
        for (e in store.entries) {
            if (e.source.isEmpty()) continue
            if (e.updatedAt <= baseline) continue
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
                    .put("sharedKey", e.resolvedSharedKey)
                    .put("totalEpisodes", e.totalEpisodes)
                    .put("episodeLabel", e.episodeLabel)
                    .put(
                        "favoriteUpdatedAt",
                        e.favoriteUpdatedAt,
                    )
                    .put("updatedAt", e.updatedAt),
            )
        }
        // 收藏记录只在收藏变更时推、时间用收藏变更
        // 时刻：旧版每条历史都附带收藏记录且时间=
        // 进度时间，看剧推进就会把别端取消/收藏顶掉
        for (e in store.entries) {
            if (e.source.isEmpty()) continue
            val favAt = when {
                e.favoriteUpdatedAt > 0 -> e.favoriteUpdatedAt
                e.favorite -> e.updatedAt
                else -> 0L
            }
            if (favAt <= baseline) continue
            out.add(
                JSONObject()
                    .put("kind", "favorite")
                    .put("source", e.source)
                    .put("dramaId", e.resolvedSourceId)
                    .put("chapterId", "")
                    .put("title", e.title)
                    .put("cover", e.coverURL)
                    .put("deleted", !e.favorite)
                    .put("sharedKey", e.resolvedSharedKey)
                    .put("updatedAt", favAt),
            )
        }
        for ((dramaId, deletedAt) in store.tombstones) {
            if (deletedAt <= baseline) continue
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
            // 423 历史墓碑同发收藏墓碑，清服务端残留
            // 收藏旧值，防收藏单独复活
            out.add(
                JSONObject()
                    .put("kind", "favorite")
                    .put("source", dramaId.substring(0, colon))
                    .put("dramaId", dramaId.substring(colon + 1))
                    .put("chapterId", "")
                    .put("deleted", true)
                    .put("updatedAt", deletedAt),
            )
        }
        // 收藏墓碑逐条推（无历史条目的取消收藏也要到
        // 服务端，别端才不会把收藏推回来）
        val entryById = store.entries
            .associateBy { it.dramaId }
        for ((dramaId, deletedAt) in store.favoriteTombstones) {
            if (deletedAt <= baseline) continue
            // 条目还在但收藏时刻旧于墓碑（旧版取消
            // 收藏）也要推墓碑；已由收藏记录带出的
            // 同刻墓碑不重复推
            val existing = entryById[dramaId]
            if (existing != null &&
                deletedAt <= existing.favoriteUpdatedAt
            ) {
                continue
            }
            val colon = dramaId.indexOf(':')
            if (colon <= 0) continue
            out.add(
                JSONObject()
                    .put("kind", "favorite")
                    .put("source", dramaId.substring(0, colon))
                    .put("dramaId", dramaId.substring(colon + 1))
                    .put("chapterId", "")
                    .put("deleted", true)
                    .put("updatedAt", deletedAt),
            )
        }
        // 390 追剧合并记录：kind=follow，主源记 source/
        // dramaId，备选源拼 chapterId（逗号分隔），
        // known/latest 集数借 positionMs/durationMs；
        // 墓碑 deleted=true。服务端须支持 follow kind
        // （未支持时服务端跳过不报错，本地合并口径先行）
        if (followStore != null) {
            for (e in followStore.entries) {
                if (e.source.isEmpty()) continue
                if (maxOf(e.followedAt, e.lastCheckedAt) <=
                    baseline
                ) continue
                out.add(
                    JSONObject()
                        .put("kind", "follow")
                        .put("source", e.source)
                        .put("dramaId", e.sourceId)
                        .put(
                            "chapterId",
                            e.alternates.joinToString(",")
                                .take(256),
                        )
                        .put("title", e.title)
                        .put("cover", e.coverUrl)
                        .put("positionMs", e.knownEpisodes)
                        .put("durationMs", e.latestEpisodes)
                        .put("deleted", false)
                        .put(
                            "updatedAt",
                            maxOf(
                                e.followedAt, e.lastCheckedAt,
                            ),
                        ),
                )
            }
            for ((key, deletedAt) in followStore.tombstones()) {
                if (deletedAt <= baseline) continue
                out.add(
                    JSONObject()
                        .put("kind", "follow")
                        .put("source", "follow")
                        .put("dramaId", key)
                        .put("chapterId", "")
                        .put("title", "")
                        .put("deleted", true)
                        .put("updatedAt", deletedAt),
                )
            }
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
        followStore: FollowStore? = null,
    ): Result<Int> = withContext(Dispatchers.IO) {
        markPendingSync()
        val result = runCatching {
            if (!isLoggedIn) error("未登录绿果账号")
            val since = prefs.getLong("since", 0L)
            // 423 增量重叠窗：服务端按客户端 updatedAt
            // 过滤，离线迟推的旧时间戳记录若只按
            // serverTime 水位拉会永久漏；回拉 7 天重叠
            // 合并幂等，迟到记录补得回来
            val pullSince = maxOf(
                0L, since - 7L * 24 * 3600 * 1000,
            )
            val pull = http(
                "GET", "/sync/pull?since=$pullSince",
                auth = true,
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
            val remoteFav = HashMap<String, RemoteFav>()
            val remoteFollows = ArrayList<SyncFollowRecord>()
            for (i in 0 until remote.length()) {
                val r = remote.optJSONObject(i) ?: continue
                // 511 拉取入账规范化（见 normalizeSyncKey）
                val (source, sourceId) =
                    normalizeSyncKey(
                        r.optString("source"),
                        r.optString("dramaId"),
                    )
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
                            totalEpisodes = r
                                .optInt("totalEpisodes"),
                            episodeIndex = r.optString("chapterId")
                                .toIntOrNull() ?: 0,
                            episodeLabel = r
                                .optString("episodeLabel")
                                .ifEmpty {
                                    (
                                        (r.optString("chapterId")
                                            .toIntOrNull() ?: 0) + 1
                                        ).toString()
                                },
                            favoriteUpdatedAt = r
                                .optLong("favoriteUpdatedAt"),
                            position = r.optLong("positionMs") / 1000.0,
                            duration = r.optLong("durationMs") / 1000.0,
                            updatedAt = r.optLong("updatedAt"),
                            deleted = r.optBoolean("deleted"),
                            sharedKey = r.optString("sharedKey")
                                .ifEmpty {
                                    SharedLibrary.normalizeTitle(
                                        r.optString("title"),
                                    )
                                },
                        )
                        val cur = remoteByKey[key]
                        if (cur == null ||
                            rec.updatedAt >= cur.updatedAt
                        ) {
                            remoteByKey[key] = rec
                        }
                    }
                    "follow" -> {
                        // 追剧合并记录：墓碑 title 空、dramaId
                        // 即标题合并键；活记录标题归一合并
                        val deleted = r.optBoolean("deleted")
                        val title = r.optString("title")
                        remoteFollows.add(
                            SyncFollowRecord(
                                source = if (deleted) {
                                    ""
                                } else {
                                    source
                                },
                                sourceId = if (deleted) {
                                    ""
                                } else {
                                    sourceId
                                },
                                dramaId = if (deleted) {
                                    sourceId
                                } else {
                                    "$source:$sourceId"
                                },
                                title = title,
                                coverUrl = r.optString("cover"),
                                knownEpisodes =
                                    r.optLong("positionMs").toInt(),
                                latestEpisodes =
                                    r.optLong("durationMs").toInt(),
                                alternates = r.optString(
                                    "chapterId",
                                ).split(",")
                                    .filter { it.isNotEmpty() }
                                    .map { normalizeAlternateId(it) }
                                    .distinct(),
                                updatedAt = r.optLong("updatedAt"),
                                deleted = deleted,
                            ),
                        )
                    }
                    "favorite" -> {
                        val at = r.optLong("updatedAt")
                        val cur = remoteFav[key]
                        if (cur == null || at >= cur.at) {
                            remoteFav[key] = RemoteFav(
                                favorite =
                                    !r.optBoolean("deleted"),
                                at = at,
                                title = r.optString("title"),
                                coverURL = r.optString("cover"),
                                sharedKey =
                                    r.optString("sharedKey"),
                            )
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
                if (fav != null &&
                    fav.at >= rec.favoriteUpdatedAt
                ) {
                    rec.copy(
                        favorite = fav.favorite,
                        favoriteUpdatedAt = maxOf(
                            rec.favoriteUpdatedAt, fav.at,
                        ),
                    )
                } else {
                    rec
                }
            }
            // 远端墓碑先并入本地总账本再合并，官方同步
            // 之后也拦得住复活（绿果总账本最高）
            store.applyRemoteTombstones(
                history = remoteByKey.values
                    .filter { it.deleted }
                    .associate { it.key to it.updatedAt },
                favorite = remoteFav.entries
                    .filter { !it.value.favorite }
                    .associate { it.key to it.value.at },
                sharedKeys = remoteByKey.values
                    .associate { it.key to it.sharedKey } +
                    remoteFav.entries.associate {
                        it.key to it.value.sharedKey
                    },
            )
            val merged = LvguoSyncMerge.mergeHistory(
                local, remoteList,
            )
            // 收藏远端单独到达（无 history 同批）也要落
            val mergedKeys = merged.map { it.key }.toSet()
            val favOnly = remoteFav.entries
                .filter {
                    it.key !in mergedKeys && it.value.favorite
                }
                .map { (key, fav) ->
                    val colon = key.indexOf(':')
                    SyncHistoryRecord(
                        source = key.substring(0, colon),
                        sourceId = key.substring(colon + 1),
                        dramaId = key,
                        // 旧版丢标题/封面，收藏单独到达
                        // 落成空标题行；现带回远端字段
                        title = fav.title,
                        coverURL = fav.coverURL,
                        favorite = true,
                        favoriteUpdatedAt = fav.at,
                        updatedAt = fav.at,
                        sharedKey = fav.sharedKey.ifEmpty {
                            SharedLibrary.normalizeTitle(
                                fav.title,
                            )
                        },
                    )
                }
            // 423 收藏单独到达（含取消）也要落到已有
            // 条目：新者为准，只认 true 会丢取消收藏
            val mergedFavApplied = merged.map { rec ->
                val fav = remoteFav[rec.key]
                // 收藏按收藏时刻比较，不拿进度时间
                // 当门槛（看剧推进不吞取消收藏）
                if (fav != null && !rec.deleted &&
                    fav.at >= rec.favoriteUpdatedAt
                ) {
                    rec.copy(
                        favorite = fav.favorite,
                        favoriteUpdatedAt = maxOf(
                            rec.favoriteUpdatedAt, fav.at,
                        ),
                        title = rec.title.ifEmpty { fav.title },
                        coverURL = rec.coverURL
                            .ifEmpty { fav.coverURL },
                    )
                } else {
                    rec
                }
            }
            // 合并窗口内新记的进度不许被整表写回覆盖：
            // 写回前以最新本地账本再合并一轮（进度只进、
            // 新者胜），暂停/退出最后一记不丢
            val freshLocal = store.entries.map {
                SyncHistoryRecord.from(it)
            }
            val alive = LvguoSyncMerge.mergeHistory(
                mergedFavApplied + favOnly, freshLocal,
            ).filter { !it.deleted }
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
                        favoriteUpdatedAt = it.favoriteUpdatedAt,
                        sharedKey = it.sharedKey.ifEmpty {
                            SharedLibrary.normalizeTitle(it.title)
                        },
                    )
                },
            )
            // 追剧合并：本地（含墓碑）与远端按标题键合并，
            // 自有账号记录优先（updatedAt 新者胜+墓碑），
            // 活条目写回，墓碑留在 FollowStore 防复活
            if (followStore != null) {
                val localFollows =
                    followStore.entries.map {
                        SyncFollowRecord.from(it)
                    } + followStore.tombstones().map {
                        (key, at) ->
                        SyncFollowRecord(
                            dramaId = key, updatedAt = at,
                            deleted = true,
                        )
                    }
                followStore.applyRemoteTombstones(
                    remoteFollows.filter { it.deleted }
                        .associate { it.key to it.updatedAt },
                )
                val mergedFollows = LvguoSyncMerge
                    .mergeFollows(localFollows, remoteFollows)
                followStore.replaceAll(
                    mergedFollows.filter { !it.deleted }
                        .filter {
                            it.source.isNotEmpty() &&
                                it.sourceId.isNotEmpty()
                        }
                        .map {
                            FollowEntry(
                                dramaId = it.dramaId.ifEmpty {
                                    "${it.source}:${it.sourceId}"
                                },
                                source = it.source,
                                sourceId = it.sourceId,
                                title = it.title,
                                coverUrl = it.coverUrl,
                                knownEpisodes = it.knownEpisodes,
                                latestEpisodes =
                                    it.latestEpisodes,
                                followedAt = it.followedAt,
                                alternates = it.alternates,
                            )
                        },
                )
            }
            // 推本地全量（含墓碑），500 一批
            val records = toServerRecords(store, followStore)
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
        if (result.isSuccess) clearPendingSync()
        result
    }

    // ---- 会话密文信封通道（源契约 1.1.0）：只传不透明
    // 密文，服务端不解密；墓碑走 PUT 不 DELETE ----
    fun putSessionEnvelope(platform: String, body: JSONObject): Int =
        runCatching {
            http("PUT", "/sessions/$platform", body, auth = true).code
        }.getOrDefault(0)

    fun sessionMetadata(): JSONArray? = runCatching {
        val r = http("GET", "/sessions", auth = true)
        if (r.code == 200) r.json.optJSONArray("sessions") else null
    }.getOrNull()

    fun sessionEnvelope(platform: String): JSONObject? =
        sessionEnvelopeWithStatus(platform).second

    /** 带状态码版：404=服务端真无记录，0/401/5xx=
     *  未核实。拆源迁移靠它区分，不把断网当无会话
     *  误标迁移完成丢旧登录。 */
    fun sessionEnvelopeWithStatus(
        platform: String,
    ): Pair<Int, JSONObject?> = runCatching {
        val r = http("GET", "/sessions/$platform", auth = true)
        r.code to if (r.code == 200) r.json else null
    }.getOrDefault(0 to null)

    // ---- 服务端密钥信封 /session-key（iOS 168 同格式）：
    // 只传密码包裹的密文，服务端不解密、不回显明文 ----
    fun sessionKeyEnvelope(): Pair<Int, JSONObject?> =
        runCatching {
            val r = http("GET", "/session-key", auth = true)
            r.code to if (r.code == 200) r.json else null
        }.getOrDefault(0 to null)

    fun putSessionKeyEnvelope(body: JSONObject): Int =
        runCatching {
            http("PUT", "/session-key", body, auth = true).code
        }.getOrDefault(0)

    /**
     * 密码登录/注册成功后同步密钥信封（重新登录自动
     * 同密钥）：拉信封解包采纳，或首台包裹上传。密码
     * 只在本机派生，绝不落盘/进日记/明文上送。失败
     * 保留本机密钥不影响登录本身，但如实记日记并回
     * false，不吞失败假报已对齐；推送门控见
     * SessionSyncCoordinator。须在 IO 线程调用。
     * @return 信封是否真已对齐。
     */
    private fun syncKeyEnvelope(password: String): Boolean {
        val result = runCatching {
            val name = username
            if (name.isEmpty() || password.isEmpty()) {
                return@runCatching SessionKeyEnvelopeResult.FAILED
            }
            SessionKeyEnvelopeSync(
                keyStore = SessionSyncKeyStore(appContext, name),
                username = name,
                getEnvelope = { sessionKeyEnvelope() },
                putEnvelope = { putSessionKeyEnvelope(it) },
            ).sync(password)
        }.onFailure {
            DiaryStore.add(
                "会话同步：密钥信封同步异常，未对齐" +
                    "（${it.javaClass.simpleName}）",
            )
        }.getOrDefault(SessionKeyEnvelopeResult.FAILED)
        if (result == SessionKeyEnvelopeResult.FAILED) {
            DiaryStore.add(
                "会话同步：密钥信封未对齐，会话推送暂停" +
                    "待重新登录对齐",
            )
        }
        return result != SessionKeyEnvelopeResult.FAILED
    }

    companion object {
        private const val KEY_ALIAS = "com.lvguo.video.sync"
    }
}
