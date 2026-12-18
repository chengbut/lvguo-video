package com.lvguo.video.data

/**
 * 440 爱优腾拆三源数据迁移纯函数（无 IO，可单测口径）：
 * source=triple, sourceId=<platform>:<raw> →
 * source=<platform>, dramaId=<platform>:<platform>:<raw>
 * （sourceId 不变）。updatedAt/进度/集号/favorite/墓碑
 * deletedAt 原样保留；与新键合并 updatedAt 新者胜、
 * 进度只前进。全部幂等：已是新键的条目原样返回，
 * 重复跑结果不变。不整份复制 state 文件。
 */
object TripleSplitMigration {
    val PLATFORMS = setOf("tencent", "iqiyi", "youku")

    /** sourceId 的平台段（<platform>:<raw>），非三家回空。 */
    fun platformOfSourceId(sourceId: String): String {
        val head = sourceId.substringBefore(':', "")
        return if (head in PLATFORMS &&
            sourceId.length > head.length + 1
        ) {
            head
        } else {
            ""
        }
    }

    /** 旧 dramaId（triple:<platform>:<raw>）→ 新键；
     *  非旧键或平台不在 targets（新源未装）原样，
     *  防条目悬空到未装源看起来像数据丢失。 */
    fun migrateDramaId(
        dramaId: String,
        targets: Set<String> = PLATFORMS,
    ): String {
        if (!dramaId.startsWith("triple:")) return dramaId
        val sourceId = dramaId.removePrefix("triple:")
        val platform = platformOfSourceId(sourceId)
        if (platform.isEmpty() || platform !in targets) {
            return dramaId
        }
        return "$platform:$sourceId"
    }

    /** 历史/收藏一条变换；非 triple 或平台段不明原样。 */
    fun migrateHistory(
        entry: HistoryEntry,
        targets: Set<String> = PLATFORMS,
    ): HistoryEntry {
        if (entry.source != "triple") return entry
        val sourceId = entry.resolvedSourceId
        val platform = platformOfSourceId(sourceId)
        if (platform.isEmpty() || platform !in targets) {
            return entry
        }
        return entry.copy(
            dramaId = "$platform:$sourceId",
            source = platform,
            sourceId = sourceId,
        )
    }

    /** 两条同新键合并：updatedAt 新者胜，进度只前进。 */
    fun mergeHistory(
        a: HistoryEntry,
        b: HistoryEntry,
    ): HistoryEntry {
        val winner = if (b.updatedAt > a.updatedAt) b else a
        val loser = if (winner === a) b else a
        val maxEpisode = maxOf(
            a.episodeIndex, b.episodeIndex,
        )
        val progressSource = listOf(a, b)
            .filter { it.episodeIndex == maxEpisode }
            .maxByOrNull { it.position } ?: winner
        return winner.copy(
            episodeIndex = maxEpisode,
            episodeLabel = progressSource.episodeLabel
                .ifEmpty { winner.episodeLabel },
            position = progressSource.position,
            duration = maxOf(a.duration, b.duration),
            totalEpisodes = maxOf(
                winner.totalEpisodes, loser.totalEpisodes,
            ),
            title = winner.title.ifEmpty { loser.title },
            coverURL = winner.coverURL
                .ifEmpty { loser.coverURL },
            // 收藏取 OR：新条目未收藏不许盖掉旧收藏
            favorite = a.favorite || b.favorite,
        )
    }

    /** 整表变换+合并（幂等，顺序按 updatedAt 降序）。 */
    fun migrateHistoryList(
        entries: List<HistoryEntry>,
        targets: Set<String> = PLATFORMS,
    ): List<HistoryEntry> {
        val byKey = LinkedHashMap<String, HistoryEntry>()
        for (entry in entries) {
            val migrated = migrateHistory(entry, targets)
            val cur = byKey[migrated.dramaId]
            byKey[migrated.dramaId] = if (cur == null) {
                migrated
            } else {
                mergeHistory(cur, migrated)
            }
        }
        return byKey.values
            .sortedByDescending { it.updatedAt }
    }

    /** 墓碑表变换（deletedAt 原样，新旧同键取新者）。 */
    fun migrateTombstones(
        tombstones: Map<String, Long>,
        targets: Set<String> = PLATFORMS,
    ): Map<String, Long> {
        val out = LinkedHashMap<String, Long>()
        for ((dramaId, deletedAt) in tombstones) {
            val key = migrateDramaId(dramaId, targets)
            out[key] = maxOf(out[key] ?: 0L, deletedAt)
        }
        return out
    }

    /** 追剧主源/alternates 同变换。 */
    fun migrateFollow(
        entry: FollowEntry,
        targets: Set<String> = PLATFORMS,
    ): FollowEntry {
        val alternates = entry.alternates
            .map { migrateDramaId(it, targets) }.distinct()
        if (entry.source != "triple") {
            return if (alternates == entry.alternates) {
                entry
            } else {
                entry.copy(alternates = alternates)
            }
        }
        val sourceId = entry.sourceId.ifEmpty {
            entry.dramaId.removePrefix("triple:")
        }
        val platform = platformOfSourceId(sourceId)
        if (platform.isEmpty() || platform !in targets) {
            return entry.copy(alternates = alternates)
        }
        val dramaId = "$platform:$sourceId"
        return entry.copy(
            dramaId = dramaId,
            source = platform,
            sourceId = sourceId,
            alternates = alternates
                .filter { it != dramaId },
        )
    }

    fun migrateFollowList(
        entries: List<FollowEntry>,
        targets: Set<String> = PLATFORMS,
    ): List<FollowEntry> {
        val byKey = LinkedHashMap<String, FollowEntry>()
        for (entry in entries) {
            val migrated = migrateFollow(entry, targets)
            val cur = byKey[migrated.dramaId]
            byKey[migrated.dramaId] = when {
                cur == null -> migrated
                else -> {
                    val winner = if (
                        maxOf(
                            migrated.followedAt,
                            migrated.lastCheckedAt,
                        ) > maxOf(
                            cur.followedAt, cur.lastCheckedAt,
                        )
                    ) {
                        migrated
                    } else {
                        cur
                    }
                    winner.copy(
                        knownEpisodes = listOf(
                            cur.knownEpisodes,
                            migrated.knownEpisodes,
                        ).filter { it > 0 }.minOrNull()
                            ?: winner.knownEpisodes,
                        latestEpisodes = maxOf(
                            cur.latestEpisodes,
                            migrated.latestEpisodes,
                        ),
                        alternates = (cur.alternates +
                            migrated.alternates)
                            .filter { it != winner.dramaId }
                            .distinct(),
                    )
                }
            }
        }
        return byKey.values.toList()
    }

    /** 下载记录变换（id 带旧 dramaId 前缀时同变换）。 */
    fun migrateDownload(
        record: DownloadRecord,
    ): DownloadRecord {
        if (record.source != "triple") return record
        val sourceId = record.sourceId.ifEmpty {
            record.dramaId.removePrefix("triple:")
        }
        val platform = platformOfSourceId(sourceId)
        if (platform.isEmpty()) return record
        val dramaId = "$platform:$sourceId"
        return record.copy(
            id = if (record.id.startsWith(record.dramaId)) {
                dramaId + record.id
                    .removePrefix(record.dramaId)
            } else {
                record.id
            },
            dramaId = dramaId,
            source = platform,
            sourceId = sourceId,
        )
    }

    /**
     * 绿果同步记录规范化：source=triple、
     * dramaId=<platform>:<raw> → source=<platform>
     * （dramaId 不变）。回 (source, dramaId)。
     */
    fun migrateSyncKey(
        source: String,
        dramaId: String,
    ): Pair<String, String> {
        if (source != "triple") return source to dramaId
        val platform = platformOfSourceId(dramaId)
        if (platform.isEmpty()) return source to dramaId
        return platform to dramaId
    }
}
