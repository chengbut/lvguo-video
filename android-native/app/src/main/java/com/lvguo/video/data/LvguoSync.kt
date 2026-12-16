package com.lvguo.video.data

import org.json.JSONObject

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
                record.updatedAt > current.updatedAt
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
                record.updatedAt > current.updatedAt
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
 * 同步客户端契约面：安卓牵头定版后在此接真实实现
 * （账号/服务端/增量游标），TV 宿主只依赖此接口。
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

/** 契约未定版占位：如实报准备中，绝不假成功。 */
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
