package com.lvguo.video.data

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import java.io.IOException
import java.net.HttpURLConnection
import java.net.URI
import java.net.URL
import java.security.KeyStore
import java.util.UUID
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * 绿果自有同步（用户拍板：三端同账号同步所有源的
 * 历史/收藏/进度/追剧，不依赖各源官方登录；绿果
 * 账号优先级最高，源官方同步的结果最终汇入本账
 * 号，冲突以本账号为准）。
 *
 * 服务端契约（原型 ~/workspace/lvguo-sync/server.py，
 * Altare 未部署、等用户手机验证；未配置服务地址时
 * 一律如实报 UNAVAILABLE，绝不假同步）：
 * - POST /auth/register {username,password,inviteCode,
 *   phone?} → {token,username,phone}；邀请码专属唯
 *   一、一次性，无码/错码/已用 403，重名/手机号已
 *   绑定 409，格式错 400。
 * - POST /auth/login {username,password}（username
 *   可填手机号）→ {token,username,phone}，错 401，
 *   失败限速 429。token 180 天过期。
 * - GET /account、POST /account/phone {phone}（空串
 *   解绑，登记式不发短信），Bearer token。
 * - POST /sync/push {records:[...]}（≤500 条）→
 *   {applied,skipped,serverTime}；GET /sync/pull?
 *   since=<ms> → {records,serverTime}。
 * - 线上记录字段只有 kind(history/favorite/
 *   progress)、source、dramaId、chapterId、title、
 *   cover、positionMs、durationMs、deleted、
 *   updatedAt（毫秒），服务端丢弃其他字段。合并键
 *   = kind|source|dramaId|chapterId，按源隔离；
 *   updatedAt 新者胜，删除走墓碑（deleted=true）。
 *
 * 本机字段到线上记录的映射（LvguoSyncWireCodec，
 * 三端须同口径）：
 * - 线上 dramaId = 源内 id（sourceId），source =
 *   模块 id；本机复合 dramaId = "$source:$sourceId"
 *   拉取时重组（兼容对端误发复合 id，剥前缀）。
 * - history：chapterId = "ep:<episodeIndex>:<集号
 *   文本>"，带最新集与 position/duration；整剧删除
 *   墓碑 chapterId = ""、deleted = true。totalEpisodes
 *   线上无字段，拉取后为 0，详情页打开时回填。
 * - favorite：chapterId = ""，记录存在且未删 = 已
 *   收藏，取消收藏推同键墓碑。收藏是独立维度按自
 *   身 updatedAt LWW，不随历史进度回写误杀。
 * - 追剧（follow）：服务端无 follow kind，借
 *   kind=favorite、chapterId="follow"，与收藏键不
 *   同、互不覆盖；knownEpisodes 线上无字段，拉取
 *   后为 0，追剧检查时回填。
 * - progress：chapterId = "ep:<episodeIndex>"，单
 *   集续播点；比历史记录新时覆盖集号与进度。
 *
 * 安全口径：服务地址只认 https（本机回环 http 例
 * 外，供本地冒烟）；token 经 AndroidKeyStore
 * AES-GCM 加密落独立 prefs（同 DiaryUploadTokenStore
 * 口径）；密码/邀请码/token 绝不进日志与日记，日
 * 记只记条数。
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

    fun toJSON(): JSONObject = JSONObject()
        .put("source", source)
        .put("sourceId", sourceId)
        .put("dramaId", dramaId)
        .put("title", title)
        .put("coverUrl", coverUrl)
        .put("knownEpisodes", knownEpisodes)
        .put("followedAt", followedAt)
        .put("updatedAt", updatedAt)
        .put("deleted", deleted)

    companion object {
        fun from(entry: FollowEntry): SyncFollowRecord =
            SyncFollowRecord(
                source = entry.source,
                sourceId = entry.sourceId.ifEmpty {
                    val colon = entry.dramaId.indexOf(':')
                    if (colon < 0) {
                        entry.dramaId
                    } else {
                        entry.dramaId.substring(colon + 1)
                    }
                },
                dramaId = entry.dramaId,
                title = entry.title,
                coverUrl = entry.coverUrl,
                knownEpisodes = entry.knownEpisodes,
                followedAt = entry.followedAt,
                updatedAt = entry.followedAt,
            )

        fun fromJSON(dict: JSONObject): SyncFollowRecord? {
            val dramaId = dict.optString("dramaId")
            val source = dict.optString("source")
            val sourceId = dict.optString("sourceId")
            if (dramaId.isEmpty() &&
                (source.isEmpty() || sourceId.isEmpty())
            ) {
                return null
            }
            return SyncFollowRecord(
                source = source,
                sourceId = sourceId,
                dramaId = dramaId,
                title = dict.optString("title"),
                coverUrl = dict.optString("coverUrl"),
                knownEpisodes = dict.optInt("knownEpisodes"),
                followedAt = dict.optLong("followedAt"),
                updatedAt = dict.optLong("updatedAt"),
                deleted = dict.optBoolean("deleted"),
            )
        }
    }
}

/**
 * 合并规则（纯函数，三端共用同一口径）：同键取
 * updatedAt 新者（last-write-wins），墓碑同理参与
 * 比较——删得比改新才真删，改得比删新则复活。
 * updatedAt 相等时 remote（绿果账号侧）胜：账号优
 * 先级最高，本机与源官方同步的同刻记录让位账号。
 * 结果含墓碑，展示层过滤 deleted；按 updatedAt
 * 倒序。
 */
object LvguoSyncMerge {
    fun mergeHistory(
        local: List<SyncHistoryRecord>,
        remote: List<SyncHistoryRecord>,
    ): List<SyncHistoryRecord> {
        val byKey = LinkedHashMap<String, SyncHistoryRecord>()
        for (record in local) {
            if (record.key.isEmpty()) continue
            val current = byKey[record.key]
            if (current == null ||
                record.updatedAt > current.updatedAt
            ) {
                byKey[record.key] = record
            }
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
            if (record.key.isEmpty()) continue
            val current = byKey[record.key]
            if (current == null ||
                record.updatedAt > current.updatedAt
            ) {
                byKey[record.key] = record
            }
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
 * 做格式校验，不自造码冒充已配对）。服务端暂无配
 * 对端点，真实客户端的配对方法如实报错（见
 * HttpLvguoSyncClient），TV 先用账号密码登录。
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
 * 同步客户端契约面：TV 宿主与手机共用此接口；真实
 * 实现 HttpLvguoSyncClient 另有注册/登录/配置/离线
 * 队列等扩展 API（见其类注释），UI/AppState 直接用
 * 具体类。
 */
interface LvguoSyncClient {
    suspend fun status(): LvguoSyncStatus

    /** TV 出配对码（另一端扫码/输码确认）。 */
    suspend fun requestPairingCode(): Result<String>

    /** 输码配对（手机已出码时 TV 输入）。 */
    suspend fun confirmPairing(code: String): Result<LvguoSyncStatus>

    suspend fun unpair(): Result<LvguoSyncStatus>

    /** 全量/增量拉取后本地按 LvguoSyncMerge 合并。 */
    suspend fun pullHistory(): Result<List<SyncHistoryRecord>>

    suspend fun pushHistory(
        records: List<SyncHistoryRecord>,
    ): Result<Unit>
}

/** 未接真实客户端时的占位：如实报准备中，绝不假成功。 */
object PendingLvguoSyncClient : LvguoSyncClient {
    const val PENDING_MESSAGE =
        "同步服务准备中：三端契约对齐后开启扫码配对，" +
            "现在历史/收藏只保存在本机"

    private fun pending(): Result<Nothing> =
        Result.failure(IllegalStateException(PENDING_MESSAGE))

    override suspend fun status(): LvguoSyncStatus = LvguoSyncStatus(
        state = LvguoSyncState.UNAVAILABLE,
        message = PENDING_MESSAGE,
    )

    override suspend fun requestPairingCode(): Result<String> =
        pending()

    override suspend fun confirmPairing(
        code: String,
    ): Result<LvguoSyncStatus> = pending()

    override suspend fun unpair(): Result<LvguoSyncStatus> =
        pending()

    override suspend fun pullHistory():
        Result<List<SyncHistoryRecord>> = pending()

    override suspend fun pushHistory(
        records: List<SyncHistoryRecord>,
    ): Result<Unit> = pending()
}

/** 同步失败分类：UI 按 code 分流提示，不靠解析文案。 */
enum class LvguoSyncErrorCode {
    /** 未配置服务地址（服务未部署/未填），如实不可用。 */
    UNAVAILABLE,

    /** 已配置地址但未登录。 */
    NOT_LOGGED_IN,

    /** 本机校验不过（用户名/密码/邀请码/地址格式）。 */
    INVALID_INPUT,

    /** 邀请码无效/已用（服务端 403）。 */
    INVITE_REJECTED,

    /** 用户名已存在/手机号已被绑定（服务端 409）。 */
    CONFLICT,

    /** 账号或密码错误（登录 401）。 */
    BAD_CREDENTIALS,

    /** token 过期/失效（已登录请求 401），需重新登录。 */
    SESSION_EXPIRED,

    /** 登录失败限速（服务端 429）。 */
    RATE_LIMITED,

    /** 服务端暂无配对码端点。 */
    PAIRING_UNSUPPORTED,

    /** 网络不通/超时。 */
    NETWORK,

    /** 服务端其他错误（含 5xx/重定向）。 */
    SERVER,

    /** 响应不是预期 JSON 结构。 */
    BAD_RESPONSE,
}

/**
 * 同步异常：userMessage 可直接展示；绝不携带密码、
 * 邀请码、token 或服务端原始响应体。
 */
class LvguoSyncException(
    val code: LvguoSyncErrorCode,
    val userMessage: String,
    val httpStatus: Int = 0,
    cause: Throwable? = null,
) : Exception(userMessage, cause)

/** 绿果账号信息（/account 与注册/登录回包）。 */
data class LvguoAccount(
    val username: String = "",
    val phone: String = "",
) {
    /** 展示名：优先用户名；只有手机号时打码。 */
    val label: String
        get() = username.ifEmpty { maskPhone(phone) }

    companion object {
        fun maskPhone(phone: String): String {
            val digits = phone.trim()
            return if (digits.length >= 7) {
                digits.take(3) + "****" + digits.takeLast(4)
            } else {
                digits
            }
        }
    }
}

/**
 * 线上记录（服务端原样存储的字段集）：键 =
 * kind|source|dramaId|chapterId，按源隔离——同剧
 * 不同源是不同键，永不合并。dramaId 为源内 id。
 */
data class LvguoWireRecord(
    val kind: String,
    val source: String,
    val dramaId: String,
    val chapterId: String = "",
    val title: String = "",
    val cover: String = "",
    val positionMs: Long = 0L,
    val durationMs: Long = 0L,
    val deleted: Boolean = false,
    val updatedAt: Long = 0L,
) {
    val key: String get() = "$kind|$source|$dramaId|$chapterId"

    /** 本机复合键（与 HistoryEntry.dramaId 同形）。 */
    val localDramaId: String
        get() = if (dramaId.startsWith("$source:")) {
            dramaId
        } else {
            "$source:$dramaId"
        }

    val localSourceId: String
        get() = dramaId.removePrefix("$source:")

    fun toJSON(): JSONObject = JSONObject()
        .put("kind", kind)
        .put("source", source)
        .put("dramaId", dramaId)
        .put("chapterId", chapterId)
        .put("title", title)
        .put("cover", cover)
        .put("positionMs", positionMs)
        .put("durationMs", durationMs)
        .put("deleted", deleted)
        .put("updatedAt", updatedAt)

    companion object {
        const val KIND_HISTORY = "history"
        const val KIND_FAVORITE = "favorite"
        const val KIND_PROGRESS = "progress"

        /** 追剧借 favorite kind 的 chapterId 标记。 */
        const val CHAPTER_FOLLOW = "follow"

        fun fromJSON(dict: JSONObject): LvguoWireRecord? {
            val kind = jsonStr(dict, "kind")
            val source = jsonStr(dict, "source")
            val dramaId = jsonStr(dict, "dramaId")
            if (kind !in setOf(
                    KIND_HISTORY, KIND_FAVORITE, KIND_PROGRESS,
                ) || source.isEmpty() || dramaId.isEmpty()
            ) {
                return null
            }
            return LvguoWireRecord(
                kind = kind,
                source = source,
                dramaId = dramaId,
                chapterId = jsonStr(dict, "chapterId"),
                title = jsonStr(dict, "title"),
                cover = jsonStr(dict, "cover"),
                positionMs = dict.optLong("positionMs")
                    .coerceAtLeast(0L),
                durationMs = dict.optLong("durationMs")
                    .coerceAtLeast(0L),
                deleted = dict.optBoolean("deleted"),
                updatedAt = dict.optLong("updatedAt"),
            )
        }
    }
}

/** org.json 的 optString 对 JSON null 回 "null"，须先判 isNull。 */
internal fun jsonStr(dict: JSONObject, key: String): String =
    if (dict.isNull(key)) "" else dict.optString(key)

/**
 * 本机记录 ↔ 线上记录编解码（映射口径见文件头）。
 * 纯函数：不联网、不落盘，三端对齐与仿真核验共用。
 */
object LvguoSyncWireCodec {
    // 服务端字段长度上限（server.py），本机先截断，
    // 免得服务端静默截断后两端对不上。
    private const val MAX_SOURCE = 64
    private const val MAX_ID = 256
    private const val MAX_TITLE = 512
    private const val MAX_COVER = 2048

    /** 标题兜底临时键（title:<标题>）改名即换键，不上云（同 iOS 口径）。 */
    fun isSyncable(source: String, sourceId: String): Boolean =
        source.isNotEmpty() && sourceId.isNotEmpty() &&
            !sourceId.startsWith("title:")

    private fun wireDramaId(
        source: String,
        sourceId: String,
        dramaId: String,
    ): String = sourceId.ifEmpty {
        dramaId.removePrefix("$source:")
    }.take(MAX_ID)

    private fun episodeChapter(
        episodeIndex: Int,
        episodeLabel: String,
    ): String =
        "ep:${episodeIndex.coerceAtLeast(0)}:" +
            episodeLabel.take(64)

    private fun parseEpisodeChapter(
        chapterId: String,
    ): Pair<Int, String> {
        if (!chapterId.startsWith("ep:")) return 0 to ""
        val parts = chapterId.split(":", limit = 3)
        val index = parts.getOrNull(1)?.toIntOrNull() ?: 0
        return index.coerceAtLeast(0) to (parts.getOrNull(2) ?: "")
    }

    /**
     * 历史一条 → 线上记录组：history 必出；favorite
     * 仅在已收藏时出（未收藏不出墓碑——本机旧条目
     * 的 favorite=false 分不清「从未收藏」与「已取
     * 消」，误出墓碑会以新 updatedAt 误杀别台刚收
     * 藏的记录；取消收藏走 favoriteRecord 显式推）。
     * deleted 时只出整剧墓碑，不带收藏记录（收藏维
     * 度独立，删历史不清收藏，与本机 HistoryStore
     * 语义一致由调用方决定是否另推收藏墓碑）。
     * 不可同步（空源/标题临时键）回空表。
     */
    fun historyToWire(
        record: SyncHistoryRecord,
    ): List<LvguoWireRecord> {
        val dramaId = wireDramaId(
            record.source, record.sourceId, record.dramaId,
        )
        if (!isSyncable(record.source, dramaId)) {
            return emptyList()
        }
        val source = record.source.take(MAX_SOURCE)
        val history = LvguoWireRecord(
            kind = LvguoWireRecord.KIND_HISTORY,
            source = source,
            dramaId = dramaId,
            chapterId = if (record.deleted) {
                ""
            } else {
                episodeChapter(
                    record.episodeIndex, record.episodeLabel,
                )
            },
            title = record.title.take(MAX_TITLE),
            cover = record.coverURL.take(MAX_COVER),
            positionMs = (finiteSeconds(record.position) * 1000)
                .toLong(),
            durationMs = (finiteSeconds(record.duration) * 1000)
                .toLong(),
            deleted = record.deleted,
            updatedAt = record.updatedAt,
        )
        if (record.deleted || !record.favorite) {
            return listOf(history)
        }
        return listOf(
            history,
            favoriteRecord(
                source = record.source,
                sourceId = dramaId,
                title = record.title,
                cover = record.coverURL,
                favorite = true,
                updatedAt = record.updatedAt,
            ),
        )
    }

    /** 收藏/取消收藏显式记录（取消 = 同键墓碑）。 */
    fun favoriteRecord(
        source: String,
        sourceId: String,
        title: String,
        cover: String,
        favorite: Boolean,
        updatedAt: Long,
    ): LvguoWireRecord = LvguoWireRecord(
        kind = LvguoWireRecord.KIND_FAVORITE,
        source = source.take(MAX_SOURCE),
        dramaId = sourceId.take(MAX_ID),
        chapterId = "",
        title = title.take(MAX_TITLE),
        cover = cover.take(MAX_COVER),
        deleted = !favorite,
        updatedAt = updatedAt,
    )

    /** 单集续播点记录（比历史新时覆盖集号/进度）。 */
    fun progressRecord(
        record: SyncHistoryRecord,
    ): LvguoWireRecord? {
        val dramaId = wireDramaId(
            record.source, record.sourceId, record.dramaId,
        )
        if (!isSyncable(record.source, dramaId) ||
            record.deleted
        ) {
            return null
        }
        return LvguoWireRecord(
            kind = LvguoWireRecord.KIND_PROGRESS,
            source = record.source.take(MAX_SOURCE),
            dramaId = dramaId,
            chapterId = "ep:" +
                record.episodeIndex.coerceAtLeast(0),
            title = record.title.take(MAX_TITLE),
            cover = record.coverURL.take(MAX_COVER),
            positionMs = (finiteSeconds(record.position) * 1000)
                .toLong(),
            durationMs = (finiteSeconds(record.duration) * 1000)
                .toLong(),
            updatedAt = record.updatedAt,
        )
    }

    /** 追剧一条 → 线上记录（借 favorite/follow 键）。 */
    fun followToWire(
        record: SyncFollowRecord,
    ): LvguoWireRecord? {
        val dramaId = wireDramaId(
            record.source, record.sourceId, record.dramaId,
        )
        if (!isSyncable(record.source, dramaId)) return null
        return LvguoWireRecord(
            kind = LvguoWireRecord.KIND_FAVORITE,
            source = record.source.take(MAX_SOURCE),
            dramaId = dramaId,
            chapterId = LvguoWireRecord.CHAPTER_FOLLOW,
            title = record.title.take(MAX_TITLE),
            cover = record.coverUrl.take(MAX_COVER),
            deleted = record.deleted,
            updatedAt = record.updatedAt
                .takeIf { it > 0 } ?: record.followedAt,
        )
    }

    /** 线上记录还原结果：历史（含墓碑）+ 追剧 + 收藏维度时间。 */
    data class Reconstructed(
        val history: List<SyncHistoryRecord>,
        val follows: List<SyncFollowRecord>,
        /**
         * 本机复合键 → 收藏维度记录 updatedAt。收藏独
         * 立 LWW：调用方合并时仅当该时间不旧于本机条
         * 目 updatedAt 才让账号侧收藏标记覆盖本机。
         */
        val favoriteUpdatedAt: Map<String, Long>,
    )

    /**
     * 线上记录组 → 本机记录：按源+剧分组，history 取
     * 最新一条（多集记录并存时新者胜），整剧墓碑不
     * 旧于最新记录则整剧删；progress 比历史新则覆
     * 盖集号/进度（也参与墓碑比较，看过即复活）；
     * 收藏维度独立判定，无历史记录时以收藏记录建
     * 占位条目（标题/封面随收藏记录走）。
     */
    fun reconstruct(
        records: List<LvguoWireRecord>,
    ): Reconstructed {
        val byDrama = records.groupBy {
            it.source to it.localSourceId
        }
        val history = ArrayList<SyncHistoryRecord>()
        val follows = ArrayList<SyncFollowRecord>()
        val favoriteAt = LinkedHashMap<String, Long>()
        for ((sourceAndId, group) in byDrama) {
            val (source, sourceId) = sourceAndId
            if (!isSyncable(source, sourceId)) continue
            val dramaId = "$source:$sourceId"

            val follow = group
                .filter {
                    it.kind == LvguoWireRecord.KIND_FAVORITE &&
                        it.chapterId ==
                        LvguoWireRecord.CHAPTER_FOLLOW
                }
                .maxByOrNull { it.updatedAt }
            if (follow != null) {
                follows.add(
                    SyncFollowRecord(
                        source = source,
                        sourceId = sourceId,
                        dramaId = dramaId,
                        title = follow.title,
                        coverUrl = follow.cover,
                        knownEpisodes = 0,
                        followedAt = follow.updatedAt,
                        updatedAt = follow.updatedAt,
                        deleted = follow.deleted,
                    ),
                )
            }

            val favorite = group
                .filter {
                    it.kind == LvguoWireRecord.KIND_FAVORITE &&
                        it.chapterId.isEmpty()
                }
                .maxByOrNull { it.updatedAt }
            if (favorite != null) {
                favoriteAt[dramaId] = favorite.updatedAt
            }
            val isFavorite = favorite != null && !favorite.deleted

            val historyRecs = group.filter {
                it.kind == LvguoWireRecord.KIND_HISTORY
            }
            val tombstoneAt = historyRecs
                .filter { it.deleted }
                .maxOfOrNull { it.updatedAt }
            val latest = historyRecs
                .filter { !it.deleted }
                .maxByOrNull { it.updatedAt }
            val progress = group
                .filter {
                    it.kind == LvguoWireRecord.KIND_PROGRESS &&
                        !it.deleted
                }
                .maxByOrNull { it.updatedAt }

            val aliveAt = maxOf(
                latest?.updatedAt ?: Long.MIN_VALUE,
                progress?.updatedAt ?: Long.MIN_VALUE,
            )
            if (tombstoneAt != null && tombstoneAt >= aliveAt) {
                history.add(
                    SyncHistoryRecord(
                        source = source,
                        sourceId = sourceId,
                        dramaId = dramaId,
                        title = latest?.title ?: "",
                        coverURL = latest?.cover ?: "",
                        favorite = isFavorite,
                        updatedAt = tombstoneAt,
                        deleted = true,
                    ),
                )
                continue
            }
            if (latest == null && progress == null) {
                // 只有收藏维度：已收藏建占位，墓碑不建。
                if (isFavorite && favorite != null) {
                    history.add(
                        SyncHistoryRecord(
                            source = source,
                            sourceId = sourceId,
                            dramaId = dramaId,
                            title = favorite.title,
                            coverURL = favorite.cover,
                            favorite = true,
                            updatedAt = favorite.updatedAt,
                        ),
                    )
                }
                continue
            }
            val base = latest ?: progress!!
            val (episodeIndex, episodeLabel) =
                parseEpisodeChapter(base.chapterId)
            var entry = SyncHistoryRecord(
                source = source,
                sourceId = sourceId,
                dramaId = dramaId,
                title = base.title.ifEmpty {
                    favorite?.title ?: ""
                },
                coverURL = base.cover.ifEmpty {
                    favorite?.cover ?: ""
                },
                totalEpisodes = 0,
                episodeIndex = episodeIndex,
                episodeLabel = episodeLabel,
                position = finiteSeconds(
                    base.positionMs / 1000.0,
                ),
                duration = finiteSeconds(
                    base.durationMs / 1000.0,
                ),
                favorite = isFavorite,
                updatedAt = base.updatedAt,
            )
            if (progress != null && latest != null &&
                progress.updatedAt > latest.updatedAt
            ) {
                val (pIndex, _) =
                    parseEpisodeChapter(progress.chapterId)
                entry = entry.copy(
                    episodeIndex = pIndex,
                    episodeLabel = if (
                        pIndex == entry.episodeIndex
                    ) {
                        entry.episodeLabel
                    } else {
                        ""
                    },
                    position = finiteSeconds(
                        progress.positionMs / 1000.0,
                    ),
                    duration = finiteSeconds(
                        progress.durationMs / 1000.0,
                    ),
                    updatedAt = progress.updatedAt,
                )
            }
            history.add(entry)
        }
        return Reconstructed(
            history = history
                .sortedByDescending { it.updatedAt },
            follows = follows
                .sortedByDescending { it.updatedAt },
            favoriteUpdatedAt = favoriteAt,
        )
    }
}

/**
 * 绿果账号 token 加密存取（对齐 iOS Keychain 口径，
 * 同 DiaryUploadTokenStore 实现）：AndroidKeyStore
 * AES-GCM 加密后存独立 SharedPreferences，绝不进
 * 设置 JSON/备份明文，绝不打日志。写入后回读校验。
 */
private object LvguoSyncTokenStore {
    private const val PREFS = "lvguo-sync-secure"
    private const val KEY_ALIAS = "com.lvguo.video.lvguo-sync"
    private const val KEY_IV = "tokenIv"
    private const val KEY_CIPHER = "tokenCipher"

    @Volatile private var cached: String? = null

    private fun secretKey(): SecretKey {
        val keyStore = KeyStore.getInstance("AndroidKeyStore")
            .apply { load(null) }
        (keyStore.getEntry(KEY_ALIAS, null)
            as? KeyStore.SecretKeyEntry)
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
                .setEncryptionPaddings(
                    KeyProperties.ENCRYPTION_PADDING_NONE,
                )
                .build(),
        )
        return generator.generateKey()
    }

    fun readToken(context: Context): String {
        cached?.let { return it }
        val prefs = context.applicationContext
            .getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val ivText = prefs.getString(KEY_IV, null) ?: return ""
        val cipherText = prefs.getString(KEY_CIPHER, null)
            ?: return ""
        val text = runCatching {
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(
                Cipher.DECRYPT_MODE, secretKey(),
                GCMParameterSpec(
                    128, Base64.decode(ivText, Base64.NO_WRAP),
                ),
            )
            String(
                cipher.doFinal(
                    Base64.decode(cipherText, Base64.NO_WRAP),
                ),
                Charsets.UTF_8,
            )
        }.getOrDefault("")
        if (text.isNotEmpty()) cached = text
        return text
    }

    /** 返回是否写入并回读一致；空串 = 清空（算成功）。 */
    fun writeToken(context: Context, token: String): Boolean {
        val trimmed = token.trim()
        val prefs = context.applicationContext
            .getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        cached = null
        if (trimmed.isEmpty()) {
            prefs.edit().remove(KEY_IV).remove(KEY_CIPHER)
                .apply()
            return true
        }
        val ok = runCatching {
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.ENCRYPT_MODE, secretKey())
            val encrypted = cipher.doFinal(
                trimmed.toByteArray(Charsets.UTF_8),
            )
            prefs.edit()
                .putString(
                    KEY_IV,
                    Base64.encodeToString(
                        cipher.iv, Base64.NO_WRAP,
                    ),
                )
                .putString(
                    KEY_CIPHER,
                    Base64.encodeToString(
                        encrypted, Base64.NO_WRAP,
                    ),
                )
                .apply()
            true
        }.getOrDefault(false)
        if (!ok) return false
        cached = null
        return readToken(context) == trimmed
    }
}

/** 一次 syncNow 的结果：合并后全表（含墓碑）供 AppState 落盘。 */
data class LvguoSyncOutcome(
    /** 合并后历史全表（含 deleted 墓碑），updatedAt 倒序。 */
    val history: List<SyncHistoryRecord>,
    /** 合并后追剧全表（含 deleted 墓碑），updatedAt 倒序。 */
    val follows: List<SyncFollowRecord>,
    /** 本次实际推送的线上记录条数（离线队列清空量）。 */
    val pushedCount: Int,
    /** 本次拉取的线上记录条数（增量窗口内）。 */
    val pulledCount: Int,
    /** 拉取后真正改变本机的历史条数（新增/更新/删除）。 */
    val appliedCount: Int,
    val status: LvguoSyncStatus,
) {
    /** 未删除的历史（落 HistoryStore 用）。 */
    val activeHistory: List<SyncHistoryRecord>
        get() = history.filter { !it.deleted }

    /** 未删除的追剧（落 FollowStore 用）。 */
    val activeFollows: List<SyncFollowRecord>
        get() = follows.filter { !it.deleted }
}

/**
 * 绿果账号同步真实 HTTP 客户端（契约见文件头）。
 *
 * 扩展 API（UI/AppState 调用面）：
 * - 配置：[configure] / [baseUrl]（https，持久化；
 *   未配置时 status=UNAVAILABLE、一切联网方法如实
 *   失败，绝不假同步）
 * - 账号：[register]（邀请码专属唯一一次性）/
 *   [login]（用户名或手机号+密码）/ [logout] /
 *   [account]（GET /account 刷新）/ [bindPhone]
 * - 离线队列：[enqueueHistory] / [enqueueHistoryDeleted]
 *   / [enqueueFavorite] / [enqueueFollow] /
 *   [enqueueFollowDeleted] / [pendingCount] /
 *   [flushQueue]（变更先入队落盘，联网批量推，
 *   失败留队下次再推；同键只留最新一条）
 * - 同步：[syncNow]（推队列+本机增量 → 增量拉取 →
 *   按源隔离 LWW 合并，账号同刻优先）/ [pullRecords]
 *   / [healthCheck]
 *
 * LvguoSyncClient 接口方法同义映射：unpair=logout，
 * pullHistory=增量拉取还原（调用方须合并不可整表
 * 替换），pushHistory=入队后立即 flush。配对码端
 * 点服务端暂无，requestPairingCode/confirmPairing
 * 如实失败（PAIRING_UNSUPPORTED），TV 先账号登录。
 *
 * 线程：联网方法任意线程可调（内部 IO + 单飞互
 * 斥）；enqueue/pendingCount/status 同步轻量，任意
 * 线程可调。
 */
class HttpLvguoSyncClient(context: Context) : LvguoSyncClient {
    private val appContext = context.applicationContext
    private val prefs = appContext.getSharedPreferences(
        PREFS_NAME, Context.MODE_PRIVATE,
    )
    private val mutex = Mutex()
    private val stateLock = Any()

    // 离线队列与已推水位（内存缓存 + prefs 落盘，
    // stateLock 守护；队列元素为线上记录）。
    private var queueCache: LinkedHashMap<String, LvguoWireRecord>? =
        null
    private var watermarkCache: HashMap<String, Long>? = null

    // ---- 配置 ----

    /** 当前服务地址（未配置为空串）。 */
    fun baseUrl(): String =
        prefs.getString(KEY_BASE_URL, "") ?: ""

    /**
     * 配置服务地址并持久化。只认 https（回环 http
     * 例外供本地冒烟）；可带路径前缀（反代子路径）。
     * 地址变更 = 换服务端：清 token/账号/游标/队列/
     * 水位，防旧账号数据串到新服务。空串 = 清除配置。
     */
    fun configure(rawBaseUrl: String): Result<LvguoSyncStatus> {
        val normalized = normalizeBaseUrl(rawBaseUrl)
            ?: return Result.failure(
                LvguoSyncException(
                    LvguoSyncErrorCode.INVALID_INPUT,
                    "服务地址无效：需要 https:// 开头的完整地址",
                ),
            )
        synchronized(stateLock) {
            if (normalized == baseUrl()) {
                return Result.success(statusLocked())
            }
            prefs.edit().putString(KEY_BASE_URL, normalized)
                .apply()
            clearAccountLocked(keepBaseUrl = true)
        }
        return Result.success(status())
    }

    /** 地址规范化：去尾斜杠；非法回 null；空串回 ""（清除）。 */
    private fun normalizeBaseUrl(raw: String): String? {
        val trimmed = raw.trim()
        if (trimmed.isEmpty()) return ""
        val uri = runCatching { URI(trimmed) }.getOrNull()
            ?: return null
        val scheme = uri.scheme?.lowercase() ?: return null
        val host = uri.host?.lowercase() ?: return null
        if (uri.userInfo != null || uri.query != null ||
            uri.fragment != null
        ) {
            return null
        }
        val loopback = host == "localhost" ||
            host == "127.0.0.1" || host == "::1"
        if (scheme != "https" && !(scheme == "http" && loopback)) {
            return null
        }
        val path = (uri.rawPath ?: "").trimEnd('/')
        val port = if (uri.port > 0) ":${uri.port}" else ""
        val hostPart = if (host.contains(':')) "[$host]" else host
        return "$scheme://$hostPart$port$path"
    }

    private fun requireBaseUrl(): String {
        val url = baseUrl()
        if (url.isEmpty()) {
            throw LvguoSyncException(
                LvguoSyncErrorCode.UNAVAILABLE,
                "同步服务未配置：服务部署后填入地址再登录，" +
                    "现在历史/收藏只保存在本机",
            )
        }
        return url
    }

    private fun requireToken(): String {
        val token = LvguoSyncTokenStore.readToken(appContext)
        if (token.isEmpty()) {
            throw LvguoSyncException(
                LvguoSyncErrorCode.NOT_LOGGED_IN,
                "未登录绿果账号",
            )
        }
        return token
    }

    // ---- 状态 ----

    override suspend fun status(): LvguoSyncStatus =
        synchronized(stateLock) { statusLocked() }

    private fun statusLocked(): LvguoSyncStatus {
        val lastSyncAt = prefs.getLong(KEY_LAST_SYNC_AT, 0L)
        if (baseUrl().isEmpty()) {
            return LvguoSyncStatus(
                state = LvguoSyncState.UNAVAILABLE,
                lastSyncAt = lastSyncAt,
                message = "同步服务未配置，历史/收藏只保存在本机",
            )
        }
        val account = storedAccountLocked()
        val loggedIn = LvguoSyncTokenStore
            .readToken(appContext).isNotEmpty()
        return if (loggedIn) {
            LvguoSyncStatus(
                state = LvguoSyncState.PAIRED,
                accountLabel = account.label,
                lastSyncAt = lastSyncAt,
                message = "已登录绿果账号，三端同步历史/收藏/进度",
            )
        } else {
            LvguoSyncStatus(
                state = LvguoSyncState.UNPAIRED,
                lastSyncAt = lastSyncAt,
                message = "未登录绿果账号，历史/收藏只保存在本机",
            )
        }
    }

    private fun storedAccountLocked(): LvguoAccount = LvguoAccount(
        username = prefs.getString(KEY_USERNAME, "") ?: "",
        phone = prefs.getString(KEY_PHONE, "") ?: "",
    )

    /** 本机保存的账号信息（不联网；未登录回空账号）。 */
    fun storedAccount(): LvguoAccount =
        synchronized(stateLock) { storedAccountLocked() }

    /** 设备 id（首次生成后固定，不轮换；预留配对/设备列表用）。 */
    fun deviceId(): String = synchronized(stateLock) {
        val existing = prefs.getString(KEY_DEVICE_ID, "") ?: ""
        if (existing.isNotEmpty()) {
            existing
        } else {
            val created = UUID.randomUUID().toString()
            prefs.edit().putString(KEY_DEVICE_ID, created).apply()
            created
        }
    }

    // ---- 账号 ----

    /**
     * 邀请码注册：邀请码专属唯一、一次性（服务端原
     * 子消耗，重名/手机号占用不烧码）。成功即登录
     * （token 落加密存储）。phone 可空，填了即绑定，
     * 之后可用手机号+密码登录。
     */
    suspend fun register(
        username: String,
        password: String,
        inviteCode: String,
        phone: String = "",
    ): Result<LvguoAccount> = mutex.withLock {
        runCatching {
            val base = requireBaseUrl()
            val name = username.trim()
            val invite = inviteCode.trim()
            if (name.length !in 3..64) {
                throw LvguoSyncException(
                    LvguoSyncErrorCode.INVALID_INPUT,
                    "用户名需要 3-64 个字符",
                )
            }
            if (password.length !in 6..256) {
                throw LvguoSyncException(
                    LvguoSyncErrorCode.INVALID_INPUT,
                    "密码需要 6-256 个字符",
                )
            }
            if (invite.isEmpty()) {
                throw LvguoSyncException(
                    LvguoSyncErrorCode.INVALID_INPUT,
                    "注册需要邀请码",
                )
            }
            val body = JSONObject()
                .put("username", name)
                .put("password", password)
                .put("inviteCode", invite)
            if (phone.trim().isNotEmpty()) {
                body.put("phone", phone.trim())
            }
            val json = httpJson(
                method = "POST",
                url = "$base/auth/register",
                body = body,
                token = "",
                unauthorizedCode =
                    LvguoSyncErrorCode.BAD_CREDENTIALS,
            )
            adoptSession(json)
        }
    }

    /** 登录：account 填用户名或已绑定手机号。 */
    suspend fun login(
        account: String,
        password: String,
    ): Result<LvguoAccount> = mutex.withLock {
        runCatching {
            val base = requireBaseUrl()
            val name = account.trim()
            if (name.isEmpty()) {
                throw LvguoSyncException(
                    LvguoSyncErrorCode.INVALID_INPUT,
                    "请输入用户名或手机号",
                )
            }
            if (password.length !in 6..256) {
                throw LvguoSyncException(
                    LvguoSyncErrorCode.INVALID_INPUT,
                    "密码需要 6-256 个字符",
                )
            }
            // 服务端：先按用户名找，找不到把 username
            // 当手机号找，故手机号直接填 username 即可。
            val json = httpJson(
                method = "POST",
                url = "$base/auth/login",
                body = JSONObject()
                    .put("username", name)
                    .put("password", password),
                token = "",
                unauthorizedCode =
                    LvguoSyncErrorCode.BAD_CREDENTIALS,
            )
            adoptSession(json)
        }
    }

    /**
     * 注册/登录成功后落会话：token 加密存储；换账号
     * 时清游标/队列/水位，防上一账号离线队列串推到
     * 新账号。同账号重登保留队列（离线变更不丢）。
     */
    private fun adoptSession(json: JSONObject): LvguoAccount {
        val token = jsonStr(json, "token")
        val account = LvguoAccount(
            username = jsonStr(json, "username"),
            phone = jsonStr(json, "phone"),
        )
        if (token.isEmpty() || account.username.isEmpty()) {
            throw LvguoSyncException(
                LvguoSyncErrorCode.BAD_RESPONSE,
                "同步服务返回异常，请稍后再试",
            )
        }
        synchronized(stateLock) {
            val previous = prefs.getString(KEY_USERNAME, "") ?: ""
            if (previous.isNotEmpty() &&
                previous != account.username
            ) {
                clearSyncStateLocked()
            }
            prefs.edit()
                .putString(KEY_USERNAME, account.username)
                .putString(KEY_PHONE, account.phone)
                .apply()
        }
        if (!LvguoSyncTokenStore.writeToken(appContext, token)) {
            throw LvguoSyncException(
                LvguoSyncErrorCode.SERVER,
                "登录状态保存失败，请重试",
            )
        }
        DiaryStore.add("绿果同步：账号登录成功")
        return account
    }

    /** 退出登录：清 token/账号/游标/队列/水位，保留服务地址。 */
    suspend fun logout(): Result<LvguoSyncStatus> =
        mutex.withLock {
            synchronized(stateLock) {
                clearAccountLocked(keepBaseUrl = true)
            }
            Result.success(status())
        }

    override suspend fun unpair(): Result<LvguoSyncStatus> =
        logout()

    /** GET /account 刷新账号信息（校验 token 是否仍有效）。 */
    suspend fun account(): Result<LvguoAccount> = mutex.withLock {
        runCatching {
            val base = requireBaseUrl()
            val json = httpJson(
                method = "GET",
                url = "$base/account",
                body = null,
                token = requireToken(),
                unauthorizedCode =
                    LvguoSyncErrorCode.SESSION_EXPIRED,
            )
            val account = LvguoAccount(
                username = jsonStr(json, "username"),
                phone = jsonStr(json, "phone"),
            )
            if (account.username.isEmpty()) {
                throw LvguoSyncException(
                    LvguoSyncErrorCode.BAD_RESPONSE,
                    "同步服务返回异常，请稍后再试",
                )
            }
            synchronized(stateLock) {
                prefs.edit()
                    .putString(KEY_USERNAME, account.username)
                    .putString(KEY_PHONE, account.phone)
                    .apply()
            }
            account
        }
    }

    /** 绑定/换绑手机号（登记式不发短信）；空串解绑。 */
    suspend fun bindPhone(phone: String): Result<LvguoAccount> =
        mutex.withLock {
            runCatching {
                val base = requireBaseUrl()
                val json = httpJson(
                    method = "POST",
                    url = "$base/account/phone",
                    body = JSONObject()
                        .put("phone", phone.trim()),
                    token = requireToken(),
                    unauthorizedCode =
                        LvguoSyncErrorCode.SESSION_EXPIRED,
                )
                val account = LvguoAccount(
                    username = jsonStr(json, "username"),
                    phone = jsonStr(json, "phone"),
                )
                synchronized(stateLock) {
                    prefs.edit()
                        .putString(KEY_USERNAME, account.username)
                        .putString(KEY_PHONE, account.phone)
                        .apply()
                }
                account
            }
        }

    /** GET /health：部署后验活/地址填对没。 */
    suspend fun healthCheck(): Result<Boolean> = mutex.withLock {
        runCatching {
            val base = requireBaseUrl()
            val json = httpJson(
                method = "GET",
                url = "$base/health",
                body = null,
                token = "",
                unauthorizedCode =
                    LvguoSyncErrorCode.SERVER,
            )
            json.optBoolean("ok")
        }
    }

    override suspend fun requestPairingCode(): Result<String> =
        Result.failure(pairingUnsupported())

    override suspend fun confirmPairing(
        code: String,
    ): Result<LvguoSyncStatus> =
        Result.failure(pairingUnsupported())

    private fun pairingUnsupported(): LvguoSyncException =
        if (baseUrl().isEmpty()) {
            LvguoSyncException(
                LvguoSyncErrorCode.UNAVAILABLE,
                "同步服务未配置，历史/收藏只保存在本机",
            )
        } else {
            LvguoSyncException(
                LvguoSyncErrorCode.PAIRING_UNSUPPORTED,
                "当前同步服务不支持配对码登录，" +
                    "请直接用绿果账号密码登录",
            )
        }

    /** 清账号会话（keepBaseUrl=false 时连地址一起清）。 */
    private fun clearAccountLocked(keepBaseUrl: Boolean) {
        LvguoSyncTokenStore.writeToken(appContext, "")
        val editor = prefs.edit()
            .remove(KEY_USERNAME)
            .remove(KEY_PHONE)
            .remove(KEY_LAST_SYNC_AT)
        if (!keepBaseUrl) editor.remove(KEY_BASE_URL)
        editor.apply()
        clearSyncStateLocked()
    }

    /** 清游标/离线队列/已推水位（换账号/换服务/退出时）。 */
    private fun clearSyncStateLocked() {
        queueCache = LinkedHashMap()
        watermarkCache = HashMap()
        prefs.edit()
            .remove(KEY_PULL_CURSOR)
            .remove(KEY_QUEUE)
            .remove(KEY_WATERMARK)
            .apply()
    }

    // ---- 离线队列 ----

    private fun queueLocked():
        LinkedHashMap<String, LvguoWireRecord> {
        queueCache?.let { return it }
        val map = LinkedHashMap<String, LvguoWireRecord>()
        val text = prefs.getString(KEY_QUEUE, "") ?: ""
        if (text.isNotEmpty()) {
            runCatching {
                val array = JSONArray(text)
                for (i in 0 until array.length()) {
                    val dict = array.optJSONObject(i) ?: continue
                    val record = LvguoWireRecord.fromJSON(dict)
                        ?: continue
                    val current = map[record.key]
                    if (current == null ||
                        record.updatedAt >= current.updatedAt
                    ) {
                        map[record.key] = record
                    }
                }
            }
        }
        queueCache = map
        return map
    }

    private fun saveQueueLocked() {
        val array = JSONArray()
        queueLocked().values.forEach { array.put(it.toJSON()) }
        prefs.edit().putString(KEY_QUEUE, array.toString())
            .apply()
    }

    private fun watermarkLocked(): HashMap<String, Long> {
        watermarkCache?.let { return it }
        val map = HashMap<String, Long>()
        val text = prefs.getString(KEY_WATERMARK, "") ?: ""
        if (text.isNotEmpty()) {
            runCatching {
                val dict = JSONObject(text)
                val keys = dict.keys()
                while (keys.hasNext()) {
                    val key = keys.next()
                    val value = dict.optLong(key, 0L)
                    if (value > 0) map[key] = value
                }
            }
        }
        watermarkCache = map
        return map
    }

    private fun saveWatermarkLocked() {
        val map = watermarkLocked()
        // 水位只防重复推送，丢了至多重推一遍，封顶防膨胀。
        val kept = if (map.size <= MAX_WATERMARK) {
            map.entries
        } else {
            map.entries.sortedByDescending { it.value }
                .take(MAX_WATERMARK)
        }
        val dict = JSONObject()
        kept.forEach { dict.put(it.key, it.value) }
        prefs.edit().putString(KEY_WATERMARK, dict.toString())
            .apply()
    }

    /**
     * 入队线上记录（同键只留 updatedAt 新者；已推水
     * 位不旧于它的直接跳过）。返回当前待推条数。
     * 未配置/未登录也入队：登录后 flush 一并推，不
     * 丢离线变更（换账号时队列会清，见 adoptSession）。
     */
    fun enqueueWire(records: List<LvguoWireRecord>): Int =
        synchronized(stateLock) {
            val queue = queueLocked()
            val watermark = watermarkLocked()
            var changed = false
            for (record in records) {
                if (!LvguoSyncWireCodec.isSyncable(
                        record.source, record.localSourceId,
                    ) || record.updatedAt <= 0
                ) {
                    continue
                }
                if ((watermark[record.key] ?: 0L) >=
                    record.updatedAt
                ) {
                    continue
                }
                val current = queue[record.key]
                if (current == null ||
                    record.updatedAt >= current.updatedAt
                ) {
                    queue[record.key] = record
                    changed = true
                }
            }
            if (queue.size > MAX_QUEUE) {
                // 超限先丢最旧的非墓碑（墓碑丢了会复活，
                // 最后才丢），保最近变更。
                val sorted = queue.values.sortedWith(
                    compareBy<LvguoWireRecord> { it.deleted }
                        .thenBy { it.updatedAt },
                )
                sorted.take(queue.size - MAX_QUEUE)
                    .forEach { queue.remove(it.key) }
                changed = true
            }
            if (changed) saveQueueLocked()
            queue.size
        }

    /** 历史变更入队（收藏=true 时连带收藏记录）。 */
    fun enqueueHistory(record: SyncHistoryRecord): Int =
        enqueueWire(LvguoSyncWireCodec.historyToWire(record))

    /** 历史删除入队（整剧墓碑）。 */
    fun enqueueHistoryDeleted(
        source: String,
        sourceId: String,
        deletedAt: Long = System.currentTimeMillis(),
    ): Int = enqueueHistory(
        SyncHistoryRecord(
            source = source,
            sourceId = sourceId,
            dramaId = "$source:$sourceId",
            updatedAt = deletedAt,
            deleted = true,
        ),
    )

    /** 收藏/取消收藏入队（取消推墓碑，显式维度）。 */
    fun enqueueFavorite(
        source: String,
        sourceId: String,
        title: String,
        cover: String,
        favorite: Boolean,
        updatedAt: Long = System.currentTimeMillis(),
    ): Int = enqueueWire(
        listOf(
            LvguoSyncWireCodec.favoriteRecord(
                source, sourceId, title, cover,
                favorite, updatedAt,
            ),
        ),
    )

    /** 追剧/取消追剧入队（record.deleted=true 为取消）。 */
    fun enqueueFollow(record: SyncFollowRecord): Int =
        LvguoSyncWireCodec.followToWire(record)
            ?.let { enqueueWire(listOf(it)) }
            ?: pendingCount()

    fun enqueueFollowDeleted(
        source: String,
        sourceId: String,
        deletedAt: Long = System.currentTimeMillis(),
    ): Int = enqueueFollow(
        SyncFollowRecord(
            source = source,
            sourceId = sourceId,
            dramaId = "$source:$sourceId",
            updatedAt = deletedAt,
            deleted = true,
        ),
    )

    /** 单集续播点入队（播放进度节流后调用）。 */
    fun enqueueProgress(record: SyncHistoryRecord): Int =
        LvguoSyncWireCodec.progressRecord(record)
            ?.let { enqueueWire(listOf(it)) }
            ?: pendingCount()

    /** 离线队列待推条数。 */
    fun pendingCount(): Int = synchronized(stateLock) {
        queueLocked().size
    }

    // ---- 推送 / 拉取 ----

    /**
     * 推空离线队列（分批 ≤200 条，服务端上限 500）。
     * 成功批次即出队并记水位；中途失败已推部分不回
     * 滚、剩余留队。返回实际推送条数。队列为空时不
     * 联网直接回 0（未登录也不报错，变更继续攒队）。
     */
    suspend fun flushQueue(): Result<Int> = mutex.withLock {
        runCatching { flushQueueLocked() }
    }

    private suspend fun flushQueueLocked(): Int {
        val pending = synchronized(stateLock) {
            queueLocked().values
                .sortedBy { it.updatedAt }
        }
        if (pending.isEmpty()) return 0
        val base = requireBaseUrl()
        val token = requireToken()
        var pushed = 0
        for (batch in pending.chunked(PUSH_BATCH)) {
            val array = JSONArray()
            batch.forEach { array.put(it.toJSON()) }
            httpJson(
                method = "POST",
                url = "$base/sync/push",
                body = JSONObject().put("records", array),
                token = token,
                unauthorizedCode =
                    LvguoSyncErrorCode.SESSION_EXPIRED,
            )
            // applied 与 skipped（服务端已有更新）都算
            // 已送达：出队 + 记水位，防重复推。
            synchronized(stateLock) {
                val queue = queueLocked()
                val watermark = watermarkLocked()
                for (record in batch) {
                    val queued = queue[record.key]
                    if (queued != null &&
                        queued.updatedAt == record.updatedAt
                    ) {
                        queue.remove(record.key)
                    }
                    val seen = watermark[record.key] ?: 0L
                    if (record.updatedAt > seen) {
                        watermark[record.key] = record.updatedAt
                    }
                }
                saveQueueLocked()
                saveWatermarkLocked()
            }
            pushed += batch.size
        }
        return pushed
    }

    /**
     * 增量拉取线上记录。游标 = 上次服务端 serverTime，
     * 实际 since 回退 [PULL_OVERLAP_MS] 重叠窗口：离
     * 线设备迟推的旧 updatedAt 记录、时钟偏差记录不
     * 会被游标漏掉，重复拉到的靠合并幂等消化。
     * full=true 时 since=0 全量（首次登录/手动修复）。
     */
    suspend fun pullRecords(
        full: Boolean = false,
    ): Result<List<LvguoWireRecord>> = mutex.withLock {
        runCatching { pullRecordsLocked(full) }
    }

    private suspend fun pullRecordsLocked(
        full: Boolean,
    ): List<LvguoWireRecord> {
        val base = requireBaseUrl()
        val token = requireToken()
        val cursor = synchronized(stateLock) {
            prefs.getLong(KEY_PULL_CURSOR, 0L)
        }
        val since = if (full) {
            0L
        } else {
            maxOf(0L, cursor - PULL_OVERLAP_MS)
        }
        val json = httpJson(
            method = "GET",
            url = "$base/sync/pull?since=$since",
            body = null,
            token = token,
            unauthorizedCode =
                LvguoSyncErrorCode.SESSION_EXPIRED,
        )
        val array = json.optJSONArray("records")
            ?: throw LvguoSyncException(
                LvguoSyncErrorCode.BAD_RESPONSE,
                "同步服务返回异常，请稍后再试",
            )
        val records = ArrayList<LvguoWireRecord>(array.length())
        for (i in 0 until array.length()) {
            val dict = array.optJSONObject(i) ?: continue
            LvguoWireRecord.fromJSON(dict)?.let { records.add(it) }
        }
        val serverTime = json.optLong("serverTime", 0L)
        synchronized(stateLock) {
            val current = prefs.getLong(KEY_PULL_CURSOR, 0L)
            if (serverTime > current) {
                prefs.edit()
                    .putLong(KEY_PULL_CURSOR, serverTime)
                    .apply()
            }
            // 拉到的记录服务端已有：记水位防下次 syncNow
            // 把账号侧条目回声推回去（本机更新的版本
            // updatedAt 更大，不受影响）。
            val watermark = watermarkLocked()
            var changed = false
            for (record in records) {
                val seen = watermark[record.key] ?: 0L
                if (record.updatedAt > seen) {
                    watermark[record.key] = record.updatedAt
                    changed = true
                }
            }
            if (changed) saveWatermarkLocked()
        }
        return records
    }

    override suspend fun pullHistory():
        Result<List<SyncHistoryRecord>> = mutex.withLock {
        runCatching {
            LvguoSyncWireCodec
                .reconstruct(pullRecordsLocked(full = false))
                .history
        }
    }

    override suspend fun pushHistory(
        records: List<SyncHistoryRecord>,
    ): Result<Unit> = mutex.withLock {
        runCatching {
            records.forEach { enqueueHistory(it) }
            flushQueueLocked()
            Unit
        }
    }

    // ---- 全量同步编排 ----

    /**
     * 一次完整同步：本机全表与已推水位比对、增量入
     * 队 → 推空队列 → 增量拉取 → 按源隔离 LWW 合并
     * （同刻账号侧胜，收藏维度独立 LWW）→ 回合并后
     * 全表。调用方（AppState）负责落盘：activeHistory
     * 写 HistoryStore、墓碑条目 remove 并记本机墓碑、
     * activeFollows 写 FollowStore；且须在源官方同步
     * 合并之后应用本结果（绿果账号优先级最高）。
     *
     * localHistory 应含本机墓碑（deleted=true，来自
     * HistoryStore.tombstones 还原），否则本机删除推
     * 不上云、会被别台复活。localFollows 同理含取消
     * 追剧墓碑（无墓碑来源时传现表，取消靠
     * enqueueFollowDeleted 入队推送）。
     */
    suspend fun syncNow(
        localHistory: List<SyncHistoryRecord>,
        localFollows: List<SyncFollowRecord> = emptyList(),
        fullPull: Boolean = false,
    ): Result<LvguoSyncOutcome> = mutex.withLock {
        runCatching {
            requireBaseUrl()
            requireToken()
            // 本机增量入队：水位过滤在 enqueueWire 内。
            localHistory.forEach { enqueueHistory(it) }
            localFollows.forEach { enqueueFollow(it) }
            val pushed = flushQueueLocked()
            val remoteWire = pullRecordsLocked(fullPull)
            val remote = LvguoSyncWireCodec
                .reconstruct(remoteWire)

            val localByKey = localHistory
                .associateBy { it.key }
            var merged = LvguoSyncMerge.mergeHistory(
                localHistory, remote.history,
            )
            // 收藏维度独立 LWW：账号侧收藏记录不旧于
            // 本机条目时才覆盖收藏标记；本机刚取消/收
            // 藏（updatedAt 更新）不被旧账号记录盖回。
            // 本机无此条目时账号标记直接生效（已在
            // reconstruct 烘焙进 remote 条目）。
            merged = merged.map { entry ->
                val favoriteAt =
                    remote.favoriteUpdatedAt[entry.dramaId]
                val local = localByKey[entry.key]
                if (favoriteAt == null || local == null ||
                    entry.deleted
                ) {
                    entry
                } else if (favoriteAt >= local.updatedAt) {
                    val remoteEntry = remote.history
                        .firstOrNull { it.key == entry.key }
                    if (remoteEntry != null) {
                        entry.copy(
                            favorite = remoteEntry.favorite,
                        )
                    } else {
                        entry
                    }
                } else {
                    entry.copy(favorite = local.favorite)
                }
            }
            val mergedFollows = LvguoSyncMerge.mergeFollows(
                localFollows, remote.follows,
            )
            val applied = merged.count { entry ->
                val local = localByKey[entry.key]
                local == null || local != entry
            }
            synchronized(stateLock) {
                prefs.edit()
                    .putLong(
                        KEY_LAST_SYNC_AT,
                        System.currentTimeMillis(),
                    )
                    .apply()
            }
            DiaryStore.add(
                "绿果同步：推送 $pushed 条、拉取 " +
                    "${remoteWire.size} 条、并入 $applied 条",
            )
            LvguoSyncOutcome(
                history = merged,
                follows = mergedFollows,
                pushedCount = pushed,
                pulledCount = remoteWire.size,
                appliedCount = applied,
                status = status(),
            )
        }.onFailure { error ->
            val message = (error as? LvguoSyncException)
                ?.userMessage ?: "同步失败，请稍后再试"
            DiaryStore.add("绿果同步失败：$message")
        }
    }

    // ---- HTTP ----

    /**
     * JSON 请求：2xx 回解析后的 JSONObject；其余按
     * 状态码映射 LvguoSyncException（不回显响应体，
     * 防服务端文案带敏感信息进 UI/日记）。不跟随重
     * 定向（防 token 被带到别的域名）；401 且为已登
     * 录请求时清本地 token（过期如实变未登录）。
     */
    private suspend fun httpJson(
        method: String,
        url: String,
        body: JSONObject?,
        token: String,
        unauthorizedCode: LvguoSyncErrorCode,
    ): JSONObject = withContext(Dispatchers.IO) {
        val connection = try {
            (URL(url).openConnection() as HttpURLConnection)
                .apply {
                    requestMethod = method
                    connectTimeout = CONNECT_TIMEOUT_MS
                    readTimeout = READ_TIMEOUT_MS
                    instanceFollowRedirects = false
                    setRequestProperty(
                        "Accept", "application/json",
                    )
                    if (token.isNotEmpty()) {
                        setRequestProperty(
                            "Authorization", "Bearer $token",
                        )
                    }
                    if (body != null) {
                        doOutput = true
                        setRequestProperty(
                            "Content-Type",
                            "application/json; charset=utf-8",
                        )
                    }
                }
        } catch (e: IOException) {
            throw networkError(e)
        }
        try {
            if (body != null) {
                connection.outputStream.use { out ->
                    out.write(
                        body.toString()
                            .toByteArray(Charsets.UTF_8),
                    )
                }
            }
            val statusCode = connection.responseCode
            val stream = if (statusCode in 200..299) {
                connection.inputStream
            } else {
                connection.errorStream
            }
            val text = stream?.use { input ->
                val buffer = ByteArray(8192)
                val bytes = java.io.ByteArrayOutputStream()
                while (true) {
                    val read = input.read(buffer)
                    if (read < 0) break
                    bytes.write(buffer, 0, read)
                    if (bytes.size() > MAX_RESPONSE_BYTES) {
                        throw LvguoSyncException(
                            LvguoSyncErrorCode.BAD_RESPONSE,
                            "同步服务返回数据过大",
                            httpStatus = statusCode,
                        )
                    }
                }
                bytes.toString(Charsets.UTF_8.name())
            } ?: ""
            if (statusCode !in 200..299) {
                throw httpError(
                    statusCode, text, unauthorizedCode,
                )
            }
            try {
                JSONObject(text)
            } catch (e: Exception) {
                throw LvguoSyncException(
                    LvguoSyncErrorCode.BAD_RESPONSE,
                    "同步服务返回异常，请稍后再试",
                    httpStatus = statusCode,
                    cause = e,
                )
            }
        } catch (e: LvguoSyncException) {
            throw e
        } catch (e: IOException) {
            throw networkError(e)
        } finally {
            connection.disconnect()
        }
    }

    private fun networkError(cause: IOException):
        LvguoSyncException = LvguoSyncException(
        LvguoSyncErrorCode.NETWORK,
        "连不上同步服务，检查网络后重试" +
            "（离线变更已保存在本机队列）",
        cause = cause,
    )

    private fun httpError(
        statusCode: Int,
        bodyText: String,
        unauthorizedCode: LvguoSyncErrorCode,
    ): LvguoSyncException {
        // 只读服务端 error 码做分流，不把原文带出。
        val serverError = runCatching {
            jsonStr(JSONObject(bodyText), "error")
        }.getOrDefault("")
        return when {
            statusCode == 401 -> {
                if (unauthorizedCode ==
                    LvguoSyncErrorCode.SESSION_EXPIRED
                ) {
                    // token 已失效：清本地会话，状态如实
                    // 变未登录，队列保留待重登后推送。
                    LvguoSyncTokenStore
                        .writeToken(appContext, "")
                    LvguoSyncException(
                        LvguoSyncErrorCode.SESSION_EXPIRED,
                        "登录已过期，请重新登录绿果账号",
                        httpStatus = statusCode,
                    )
                } else {
                    LvguoSyncException(
                        LvguoSyncErrorCode.BAD_CREDENTIALS,
                        "账号或密码错误",
                        httpStatus = statusCode,
                    )
                }
            }
            statusCode == 403 -> LvguoSyncException(
                LvguoSyncErrorCode.INVITE_REJECTED,
                "邀请码无效或已被使用",
                httpStatus = statusCode,
            )
            statusCode == 409 -> LvguoSyncException(
                LvguoSyncErrorCode.CONFLICT,
                when (serverError) {
                    "username exists" -> "用户名已被注册"
                    "phone already bound" ->
                        "手机号已被其他账号绑定"
                    else -> "账号信息冲突，请换一个再试"
                },
                httpStatus = statusCode,
            )
            statusCode == 429 -> LvguoSyncException(
                LvguoSyncErrorCode.RATE_LIMITED,
                "登录失败次数太多，请稍后再试",
                httpStatus = statusCode,
            )
            statusCode == 400 -> LvguoSyncException(
                LvguoSyncErrorCode.INVALID_INPUT,
                when (serverError) {
                    "invalid phone" -> "手机号格式不正确"
                    "username 3-64" -> "用户名需要 3-64 个字符"
                    "password 6-256" -> "密码需要 6-256 个字符"
                    else -> "填写内容有误，请检查后重试"
                },
                httpStatus = statusCode,
            )
            statusCode in 300..399 -> LvguoSyncException(
                LvguoSyncErrorCode.SERVER,
                "同步服务地址有跳转，请填最终 https 地址",
                httpStatus = statusCode,
            )
            else -> LvguoSyncException(
                LvguoSyncErrorCode.SERVER,
                "同步服务暂时不可用（$statusCode），稍后再试",
                httpStatus = statusCode,
            )
        }
    }

    companion object {
        private const val PREFS_NAME = "lvguo_sync"
        private const val KEY_BASE_URL = "baseUrl"
        private const val KEY_USERNAME = "username"
        private const val KEY_PHONE = "phone"
        private const val KEY_DEVICE_ID = "deviceId"
        private const val KEY_LAST_SYNC_AT = "lastSyncAt"
        private const val KEY_PULL_CURSOR = "pullCursor"
        private const val KEY_QUEUE = "offlineQueue"
        private const val KEY_WATERMARK = "pushedWatermark"

        /** 单批推送条数（服务端上限 500，留余量防请求体超限）。 */
        private const val PUSH_BATCH = 200

        /** 离线队列上限（超限丢最旧非墓碑）。 */
        private const val MAX_QUEUE = 5_000

        /** 已推水位上限（超限丢最旧，至多重推）。 */
        private const val MAX_WATERMARK = 10_000

        /** 增量拉取重叠窗口：防迟推旧记录被游标漏掉。 */
        private const val PULL_OVERLAP_MS =
            7L * 24 * 3600 * 1000

        private const val CONNECT_TIMEOUT_MS = 10_000
        private const val READ_TIMEOUT_MS = 20_000
        private const val MAX_RESPONSE_BYTES = 4 * 1024 * 1024
    }
}
