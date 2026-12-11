package com.lvguo.video.playback

import android.net.Uri
import androidx.media3.common.C
import androidx.media3.common.util.UnstableApi
import androidx.media3.datasource.BaseDataSource
import androidx.media3.datasource.DataSource
import androidx.media3.datasource.DataSpec
import com.lvguo.video.data.DiaryStore
import java.io.IOException
import java.security.MessageDigest

/**
 * CENC 解密 DataSource 工厂：包装上游工厂（带模块 headers/代理的
 * HTTP 或本地文件），对 progressive MP4 做等长解密变换后喂给
 * Media3 Extractor（原理见 [CencMp4]）。
 *
 * 解析结果按 URL+密钥哈希缓存（密钥本身绝不进日志/落盘，
 * 缓存键只用 SHA-256 哈希）；解密样本 LRU 上限 12MB。
 * 样本取数走 2MiB 对齐窗口：一次 Range 把窗口内全部样本
 * 解密入缓存（整集约 5200 个样本逐个取数 = 5200 次请求，
 * 窗口化后只剩文件大小/2MiB 次）。服务器不支持 Range 时
 * 整文件下载兜底（上限 128MB，超限报错）。
 * 解析失败抛 IOException 进恢复链，绝不把密文喂解码器黑屏。
 */
@OptIn(UnstableApi::class)
class CencDecryptDataSourceFactory(
    private val upstreamFactory: DataSource.Factory,
    private val key: ByteArray,
    /**
     * 缓存区分符（请求头/站源/代理的哈希，调用方算好传入，
     * 绝不传原文）：同 URL 不同 headers 可能回不同文件
     * （Cookie 绑画质/线路），只按 URL+密钥缓存会把别家的
     * moov/样本索引套到这条流上。
     */
    private val cacheDiscriminator: String = "",
) : DataSource.Factory {

    init {
        require(key.size == 16) { "CENC 密钥必须 16 字节" }
    }

    override fun createDataSource(): DataSource =
        CencDecryptDataSource(upstreamFactory, key, cacheDiscriminator)

    companion object {

        /** URL+keyhash -> 解析缓存；access-order LRU，至多 4 条。 */
        private val entries = object : LinkedHashMap<String, Entry>(
            8, 0.75f, true,
        ) {
            override fun removeEldestEntry(
                eldest: MutableMap.MutableEntry<String, Entry>,
            ): Boolean = size > MAX_CACHED_ENTRIES
        }

        internal fun entryFor(
            uri: Uri,
            key: ByteArray,
            discriminator: String,
        ): Entry {
            val keyHash = MessageDigest.getInstance("SHA-256")
                .digest(key)
                .joinToString("") { "%02x".format(it) }
            val cacheKey = "$uri#$keyHash#$discriminator"
            return synchronized(entries) {
                entries.getOrPut(cacheKey) { Entry() }
            }
        }
    }

    internal class Entry {
        val lock = Any()
        /**
         * 窗口取数锁按窗口分片：同窗口并发只拉一遍，不同
         * 窗口（主播放 + 影子预开/拖动 seek 到远处）可并行，
         * 旧全局串行锁会让 seek 排队等影子的整窗下载。
         * 锁表随访问过的窗口数增长（文件长/2MiB 量级），
         * Entry 本身 LRU 至多 4 条，可接受。
         */
        private val windowLocks =
            java.util.concurrent.ConcurrentHashMap<Long, Any>()

        fun windowLock(windowStart: Long): Any =
            windowLocks.putIfAbsent(windowStart, Any())
                ?: windowLocks.getValue(windowStart)

        @Volatile var index: CencMp4Index? = null
        @Volatile var wholeFile: ByteArray? = null
        @Volatile var fileLength: Long = -1L
        @Volatile var diaryLogged: Boolean = false
        @Volatile var windowDiaryLogged: Boolean = false
        @Volatile var lastFailureDiaryAt: Long = 0L
        @Volatile var lastWindowFailureDiaryAt: Long = 0L
        /** 解析失败负缓存：feed 当前页+影子页+详情同 URL 并发
         * open 时，失败结论短时复用，免每个实例都重跑一遍
         * 探针+moov 拉取把恢复链拖慢；TTL 短，节点恢复后
         * 下一轮重试不受影响。 */
        @Volatile var parseFailureAt: Long = 0L
        @Volatile var parseFailureMessage: String? = null

        /**
         * 样本缓存键不能只用 offset：同偏移可有不同样本
         * （双轨共享/重叠样本、不同 IV/scheme），只按 offset
         * 会把别样本的明文喂给解码器。键含偏移+大小+scheme+
         * IV 哈希+子样本表哈希。
         */
        data class SampleKey(
            val offset: Long,
            val size: Long,
            val scheme: String,
            val ivHash: Int,
            val subsampleHash: Int,
        ) {
            companion object {
                fun of(sample: CencSample): SampleKey = SampleKey(
                    offset = sample.offset,
                    size = sample.size,
                    scheme = sample.scheme,
                    ivHash = sample.iv.contentHashCode(),
                    subsampleHash = sample.subsamples.hashCode(),
                )
            }
        }

        private val sampleCache =
            LinkedHashMap<SampleKey, ByteArray>(16, 0.75f, true)
        private var sampleCacheBytes = 0L

        fun cachedSample(sample: CencSample): ByteArray? =
            synchronized(sampleCache) { sampleCache[SampleKey.of(sample)] }

        fun cacheSample(sample: CencSample, bytes: ByteArray) {
            val key = SampleKey.of(sample)
            synchronized(sampleCache) {
                sampleCache.remove(key)?.let { sampleCacheBytes -= it.size }
                sampleCache[key] = bytes
                sampleCacheBytes += bytes.size
                val iterator = sampleCache.entries.iterator()
                while (sampleCacheBytes > SAMPLE_CACHE_BYTES &&
                    sampleCache.size > 1 && iterator.hasNext()
                ) {
                    val eldest = iterator.next()
                    sampleCacheBytes -= eldest.value.size
                    iterator.remove()
                }
            }
        }
    }

    @OptIn(UnstableApi::class)
    private class CencDecryptDataSource(
        private val upstreamFactory: DataSource.Factory,
        private val key: ByteArray,
        private val cacheDiscriminator: String,
    ) : BaseDataSource(false) {

        private var entry: Entry? = null
        private var index: CencMp4Index? = null
        private var uri: Uri? = null
        private var position = 0L
        private var remaining = C.LENGTH_UNSET.toLong()
        private var opened = false

        // 明文直通段的上游流（跨到 moov/样本区时关闭重开）
        private var passthrough: DataSource? = null
        private var passthroughEnd = 0L

        override fun open(dataSpec: DataSpec): Long {
            // 未 close 就重开（契约外但发生过）：先关旧直通流，
            // 免连接泄漏与 transfer 回调错位
            closePassthrough()
            uri = dataSpec.uri
            transferInitializing(dataSpec)
            val resolvedEntry = entryFor(dataSpec.uri, key, cacheDiscriminator)
            entry = resolvedEntry
            val resolvedIndex = ensureParsed(resolvedEntry, dataSpec.uri)
            index = resolvedIndex
            position = dataSpec.position
            val fileLength = resolvedEntry.fileLength
            remaining = when {
                // 已知文件长时钳到 EOF：open 返回值不得多报，
                // Extractor 按返回值预读会把越界当 Source error
                fileLength >= 0 -> {
                    val available = maxOf(0L, fileLength - position)
                    if (dataSpec.length != C.LENGTH_UNSET.toLong()) {
                        minOf(dataSpec.length, available)
                    } else {
                        available
                    }
                }
                else -> dataSpec.length
            }
            opened = true
            transferStarted(dataSpec)
            return remaining
        }

        override fun read(buffer: ByteArray, offset: Int, length: Int): Int {
            if (length == 0) return 0
            if (remaining == 0L) return C.RESULT_END_OF_INPUT
            val idx = index ?: return C.RESULT_END_OF_INPUT
            val want = if (remaining == C.LENGTH_UNSET.toLong()) {
                length
            } else {
                minOf(length.toLong(), remaining).toInt()
            }
            val read = when {
                position >= idx.moovOffset && position < idx.moovEnd -> {
                    closePassthrough()
                    val start = (position - idx.moovOffset).toInt()
                    val count = minOf(want, idx.transformedMoov.size - start)
                    System.arraycopy(idx.transformedMoov, start, buffer, offset, count)
                    count
                }
                else -> {
                    val sample = idx.samplesIntersecting(position, position + 1)
                        .firstOrNull()
                    if (sample != null) {
                        closePassthrough()
                        val plain = decryptedSample(sample)
                        val start = (position - sample.offset).toInt()
                        val count = minOf(want, plain.size - start)
                        System.arraycopy(plain, start, buffer, offset, count)
                        count
                    } else {
                        readPassthrough(idx, buffer, offset, want)
                    }
                }
            }
            if (read > 0) {
                position += read
                if (remaining != C.LENGTH_UNSET.toLong()) remaining -= read
                bytesTransferred(read)
            } else if (read == C.RESULT_END_OF_INPUT) {
                remaining = 0L
            } else {
                // length>0 时返回 0 违反 DataSource 契约，Extractor
                // 会忙等；转成 IOException 进恢复链
                throw IOException("CENC 解密层上游返回 0 字节")
            }
            return read
        }

        private fun readPassthrough(
            idx: CencMp4Index,
            buffer: ByteArray,
            offset: Int,
            want: Int,
        ): Int {
            val whole = entry?.wholeFile
            if (whole != null) {
                if (position >= whole.size) return C.RESULT_END_OF_INPUT
                val count = minOf(
                    want.toLong(),
                    whole.size - position,
                    segmentEnd(idx) - position,
                ).toInt()
                System.arraycopy(whole, position.toInt(), buffer, offset, count)
                return count
            }
            val end = segmentEnd(idx)
            if (end <= position) return C.RESULT_END_OF_INPUT
            var stream = passthrough
            if (stream == null || position >= passthroughEnd) {
                closePassthrough()
                stream = upstreamFactory.createDataSource()
                val segmentLength = if (end == Long.MAX_VALUE) {
                    if (remaining == C.LENGTH_UNSET.toLong()) {
                        C.LENGTH_UNSET.toLong()
                    } else {
                        remaining
                    }
                } else {
                    minOf(end - position, remainingOrMax())
                }
                stream.open(
                    DataSpec.Builder()
                        .setUri(uri ?: throw IOException("CENC 解密层未打开"))
                        .setPosition(position)
                        .setLength(segmentLength)
                        .build(),
                )
                passthrough = stream
                passthroughEnd = if (segmentLength == C.LENGTH_UNSET.toLong()) {
                    Long.MAX_VALUE
                } else {
                    position + segmentLength
                }
            }
            val toRead = minOf(
                want.toLong(),
                passthroughEnd - position,
            ).toInt()
            if (toRead <= 0) return C.RESULT_END_OF_INPUT
            return stream.read(buffer, offset, toRead)
        }

        private fun remainingOrMax(): Long =
            if (remaining == C.LENGTH_UNSET.toLong()) Long.MAX_VALUE else remaining

        /** 当前明文段终点：下一个 moov/样本起点或文件尾。 */
        private fun segmentEnd(idx: CencMp4Index): Long {
            var end = idx.nextSampleStartAfter(position)
            if (idx.moovOffset > position) end = minOf(end, idx.moovOffset)
            val fileLength = entry?.fileLength ?: -1L
            if (fileLength >= 0) end = minOf(end, fileLength)
            return end
        }

        private fun decryptedSample(sample: CencSample): ByteArray {
            val resolvedEntry = entry ?: throw IOException("CENC 解密层未打开")
            resolvedEntry.cachedSample(sample)?.let { return it }
            if (sample.size > MAX_SAMPLE_BYTES) {
                throw IOException("CENC 样本过大（${sample.size} 字节）")
            }
            resolvedEntry.wholeFile?.let { whole ->
                if (sample.end > whole.size) {
                    throw IOException("CENC 样本越界（整文件兜底）")
                }
                val plain = index!!.decryptSample(
                    sample,
                    whole.copyOfRange(sample.offset.toInt(), sample.end.toInt()),
                    key,
                )
                resolvedEntry.cacheSample(sample, plain)
                return plain
            }
            // 同窗口取数串行 + 锁内复查缓存：并发实例等到锁时
            // 样本多半已被先行者整窗解密入缓存，直接复用；
            // 不同窗口并行，seek 不排队等影子整窗下载
            val lockKey = if (sample.size > WINDOW_BYTES) {
                sample.offset
            } else {
                sample.offset - sample.offset % WINDOW_BYTES
            }
            try {
                synchronized(resolvedEntry.windowLock(lockKey)) {
                    resolvedEntry.cachedSample(sample)?.let { return it }
                    return fetchWindowDecrypting(resolvedEntry, sample)
                }
            } catch (e: IOException) {
                // 窗口取数失败落日记（节流）：feed 侧只记
                // errorCodeName，没有这行分不清是网络截断/
                // Content-Range 错位/样本越界哪一层挂的
                val now = System.currentTimeMillis()
                if (now - resolvedEntry.lastWindowFailureDiaryAt > 30_000) {
                    resolvedEntry.lastWindowFailureDiaryAt = now
                    DiaryStore.add(
                        "CENC解密层窗口取数失败：偏移 ${sample.offset} " +
                            "${e.javaClass.simpleName} ${e.message ?: ""} " +
                            "主机 ${uri?.host ?: "?"}",
                    )
                }
                throw e
            }
        }

        /**
         * 2MiB 对齐窗口取数：一次 Range 拉下覆盖 [sample] 的窗口，
         * 把窗口内完整落入的全部样本（音视频交错都在内）逐个
         * 解密入 LRU 缓存，后续样本命中缓存零请求。样本跨窗口
         * 边界时窗口尾延长到样本尾，仍只发一次请求；样本本身
         * 大于窗口时退回整样本精确取数（内存有界，不整窗缓存）。
         * 调用方须持该窗口的 entry.windowLock。
         */
        private fun fetchWindowDecrypting(
            resolvedEntry: Entry,
            sample: CencSample,
        ): ByteArray {
            val idx = index ?: throw IOException("CENC 解密层未打开")
            val target = uri ?: throw IOException("CENC 解密层未打开")
            if (sample.size > WINDOW_BYTES) {
                val plain = idx.decryptSample(
                    sample,
                    fetchRangeExact(target, sample.offset, sample.size.toInt()).bytes,
                    key,
                )
                resolvedEntry.cacheSample(sample, plain)
                return plain
            }
            val windowStart = sample.offset - sample.offset % WINDOW_BYTES
            var windowEnd = maxOf(windowStart + WINDOW_BYTES, sample.end)
            val knownLength = resolvedEntry.fileLength
            if (knownLength > 0) windowEnd = minOf(windowEnd, knownLength)
            if (windowEnd < sample.end) {
                throw IOException("CENC 样本越界（文件长 $knownLength）")
            }
            val want = (windowEnd - windowStart).toInt()
            // 文件长未知时窗口可能越过 EOF：非 exact 取数、EOF 截断，
            // 再校验请求样本被完整覆盖，截断到样本内才报错
            val fetched = fetchRange(target, windowStart, want, exact = false)
            if (fetched.totalLength > 0) {
                resolvedEntry.fileLength = fetched.totalLength
            } else if (fetched.bytes.size < want) {
                // 读不满 = 撞到 EOF，文件长就此定版，后续窗口钳尾
                resolvedEntry.fileLength = windowStart + fetched.bytes.size
            }
            val fetchedEnd = windowStart + fetched.bytes.size
            if (fetchedEnd < sample.end) {
                throw IOException(
                    "CENC 窗口取数截断：样本尾 ${sample.end} 只取到 $fetchedEnd",
                )
            }
            if (!resolvedEntry.windowDiaryLogged) {
                resolvedEntry.windowDiaryLogged = true
                DiaryStore.add(
                    "CENC解密层窗口取数开启：${WINDOW_BYTES / 1024 / 1024}MiB 窗口" +
                        "批量解密入缓存 主机 ${target.host ?: "?"}",
                )
            }
            var requested: ByteArray? = null
            for (candidate in idx.samplesIntersecting(windowStart, fetchedEnd)) {
                if (candidate.offset < windowStart ||
                    candidate.end > fetchedEnd ||
                    candidate.size > MAX_SAMPLE_BYTES
                ) {
                    continue
                }
                if (candidate !== sample &&
                    resolvedEntry.cachedSample(candidate) != null
                ) {
                    continue // 已在缓存，不重复解密
                }
                val from = (candidate.offset - windowStart).toInt()
                val plain = idx.decryptSample(
                    candidate,
                    fetched.bytes.copyOfRange(from, from + candidate.size.toInt()),
                    key,
                )
                // cacheSample 内部按 12MB 上限 LRU 淘汰；请求样本
                // 明文另持引用返回，纵被后续入缓存淘汰也不丢
                resolvedEntry.cacheSample(candidate, plain)
                if (candidate === sample) requested = plain
            }
            return requested
                ?: throw IOException("CENC 窗口未覆盖请求样本（偏移 ${sample.offset}）")
        }

        override fun getUri(): Uri? = uri

        override fun close() {
            closePassthrough()
            if (opened) transferEnded()
            opened = false
            index = null
            entry = null
            uri = null
        }

        private fun closePassthrough() {
            runCatching { passthrough?.close() }
            passthrough = null
            passthroughEnd = 0L
        }

        // ---- 解析：盒步进找 moov（Range 读），不支持 Range 整文件兜底 ----

        private fun ensureParsed(resolvedEntry: Entry, target: Uri): CencMp4Index {
            resolvedEntry.index?.let { return it }
            synchronized(resolvedEntry.lock) {
                resolvedEntry.index?.let { return it }
                val failureAt = resolvedEntry.parseFailureAt
                if (failureAt > 0 &&
                    System.currentTimeMillis() - failureAt <
                    PARSE_FAILURE_CACHE_MS
                ) {
                    throw IOException(
                        resolvedEntry.parseFailureMessage
                            ?: "CENC 解析失败（负缓存）",
                    )
                }
                try {
                    val parsed = parse(resolvedEntry, target)
                    resolvedEntry.parseFailureAt = 0L
                    resolvedEntry.parseFailureMessage = null
                    resolvedEntry.index = parsed
                    if (!resolvedEntry.diaryLogged) {
                        resolvedEntry.diaryLogged = true
                        DiaryStore.add(
                            if (parsed.encryptedTrackCount > 0) {
                                "CENC解密层开启：scheme=" +
                                    parsed.schemes.joinToString("/") +
                                    " KID" + (if (parsed.kidHex.isNotBlank()) "有" else "无") +
                                    (if (parsed.distinctKidCount > 1) {
                                        "（多KID ${parsed.distinctKidCount} 个，单密钥解密）"
                                    } else {
                                        ""
                                    }) +
                                    " 加密轨 ${parsed.encryptedTrackCount} 样本 ${parsed.samples.size}" +
                                    // 成功路径同样落轨诊断：与失败/
                                    // 无加密轨行同口径对照定位结构
                                    "（${parsed.diagnostics}）" +
                                    " 主机 ${target.host ?: "?"}"
                            } else {
                                "CENC解密层：无加密轨，按明文 MP4 直通" +
                                    "（${parsed.diagnostics}）" +
                                    " 主机 ${target.host ?: "?"}"
                            },
                        )
                    }
                    return parsed
                } catch (e: IOException) {
                    resolvedEntry.parseFailureAt =
                        System.currentTimeMillis()
                    resolvedEntry.parseFailureMessage = e.message
                    val now = System.currentTimeMillis()
                    if (now - resolvedEntry.lastFailureDiaryAt > 60_000) {
                        resolvedEntry.lastFailureDiaryAt = now
                        DiaryStore.add(
                            "CENC解密层失败：${e.javaClass.simpleName} " +
                                "${e.message ?: ""} 主机 ${target.host ?: "?"}",
                        )
                    }
                    throw e
                }
            }
        }

        private fun parse(resolvedEntry: Entry, target: Uri): CencMp4Index {
            resolvedEntry.wholeFile?.let { whole ->
                return parseWholeFile(resolvedEntry, whole)
            }
            // 先探 16 字节盒头：同时判 Range 支持与文件长
            val probe = fetchRange(target, 0L, 16)
            if (probe.bytes.size < 8) {
                throw CencParseException("不是 MP4：文件过短")
            }
            if (probe.totalLength > 0) resolvedEntry.fileLength = probe.totalLength
            if (probe.rangeIgnored) {
                return downloadWholeFile(resolvedEntry, target, probe.totalLength)
            }
            var offset = 0L
            var headerBytes = probe.bytes
            repeat(MAX_TOP_BOXES) {
                if (headerBytes.size < 8) {
                    throw CencParseException("MP4 顶层盒截断，未找到 moov")
                }
                val box = CencMp4.parseTopBoxHeader(
                    headerBytes, offset, resolvedEntry.fileLength,
                ) ?: throw CencParseException("MP4 顶层盒截断，未找到 moov")
                if (box.type == "moov") {
                    val moovBytes = when {
                        box.size < 0 -> {
                            // moov size=0 延伸至 EOF 且文件长未知：
                            // 上限+1 读，超限即报错
                            val fetched = fetchRange(
                                target, offset, CencMp4.MAX_MOOV_BYTES + 1,
                                exact = false,
                            )
                            if (fetched.bytes.size > CencMp4.MAX_MOOV_BYTES) {
                                throw CencParseException("moov 超过 16MB 上限")
                            }
                            resolvedEntry.fileLength = offset + fetched.bytes.size
                            fetched.bytes
                        }
                        box.size > CencMp4.MAX_MOOV_BYTES ->
                            throw CencParseException("moov 超过 16MB 上限")
                        else -> fetchRangeExact(target, offset, box.size.toInt()).bytes
                    }
                    return CencMp4.parseMoov(
                        moovBytes, offset, resolvedEntry.fileLength,
                    )
                }
                if (box.size < 0) {
                    throw CencParseException(
                        "moov 前出现延伸至 EOF 的 ${box.type} 盒，无法定位 moov",
                    )
                }
                offset += box.size
                if (resolvedEntry.fileLength > 0 &&
                    offset >= resolvedEntry.fileLength
                ) {
                    throw CencParseException("MP4 无 moov 盒")
                }
                headerBytes = fetchRange(target, offset, 16).bytes
            }
            throw CencParseException("MP4 顶层盒过多，未找到 moov")
        }

        private fun downloadWholeFile(
            resolvedEntry: Entry,
            target: Uri,
            totalLength: Long,
        ): CencMp4Index {
            if (totalLength > MAX_WHOLE_FILE_BYTES) {
                throw IOException(
                    "服务器不支持 Range 且文件过大（${totalLength / 1024 / 1024}MB），" +
                        "无法 CENC 解密",
                )
            }
            val upstream = upstreamFactory.createDataSource()
            try {
                upstream.open(DataSpec.Builder().setUri(target).build())
                val cap = if (totalLength > 0) {
                    totalLength.toInt()
                } else {
                    MAX_WHOLE_FILE_BYTES.toInt()
                }
                val buffer = ByteArray(cap)
                var total = 0
                while (total < cap) {
                    val read = upstream.read(buffer, total, cap - total)
                    if (read == C.RESULT_END_OF_INPUT) break
                    if (read == 0) {
                        // length>0 返回 0 违反契约，不拦会死循环
                        // 挂死加载线程（黑屏无报错）
                        throw IOException("CENC 整文件兜底上游返回 0 字节")
                    }
                    total += read
                }
                if (total == cap && totalLength <= 0) {
                    // 恰好读满上限且不知总长：再探一字节，超限报错
                    val extra = ByteArray(1)
                    if (upstream.read(extra, 0, 1) != C.RESULT_END_OF_INPUT) {
                        throw IOException("服务器不支持 Range 且文件超过 128MB，无法 CENC 解密")
                    }
                }
                val whole = if (total == cap) buffer else buffer.copyOf(total)
                resolvedEntry.wholeFile = whole
                resolvedEntry.fileLength = whole.size.toLong()
                DiaryStore.add(
                    "CENC解密层：服务器不支持 Range，整文件兜底 ${whole.size / 1024}KB" +
                        " 主机 ${target.host ?: "?"}",
                )
                return parseWholeFile(resolvedEntry, whole)
            } finally {
                runCatching { upstream.close() }
            }
        }

        private fun parseWholeFile(resolvedEntry: Entry, whole: ByteArray): CencMp4Index {
            var offset = 0L
            repeat(MAX_TOP_BOXES) {
                if (offset + 8 > whole.size) {
                    throw CencParseException("MP4 无 moov 盒")
                }
                val header = whole.copyOfRange(
                    offset.toInt(),
                    minOf(whole.size.toLong(), offset + 16).toInt(),
                )
                val box = CencMp4.parseTopBoxHeader(
                    header, offset, whole.size.toLong(),
                ) ?: throw CencParseException("MP4 顶层盒截断，未找到 moov")
                if (box.type == "moov") {
                    if (box.size > CencMp4.MAX_MOOV_BYTES) {
                        throw CencParseException("moov 超过 16MB 上限")
                    }
                    val moovBytes = whole.copyOfRange(
                        offset.toInt(), (offset + box.size).toInt(),
                    )
                    return CencMp4.parseMoov(moovBytes, offset, whole.size.toLong())
                }
                if (box.size < 0) throw CencParseException("MP4 无 moov 盒")
                offset += box.size
            }
            throw CencParseException("MP4 顶层盒过多，未找到 moov")
        }

        private class Fetched(
            val bytes: ByteArray,
            val totalLength: Long,
            val rangeIgnored: Boolean,
        )

        private fun fetchRangeExact(target: Uri, position: Long, length: Int): Fetched {
            // rangeIgnored（200 无 Content-Range）不判死：本应用两个
            // HTTP 上游（DefaultHttpDataSource/ProxyHttpDataSource）
            // 都会跳过 position 字节对齐 Range 语义，文件/content
            // 上游直接定位——读满 exact 字节即偏移正确。旧逻辑在此
            // 抛错会把可播的 200 服务器误杀进恢复链。
            return fetchRange(target, position, length, exact = true)
        }

        /**
         * 经上游工厂 Range 读 [length] 字节。[exact] 时读不满报错，
         * 否则 EOF 处截断返回。rangeIgnored 判定：HTTP 响应无
         * Content-Range 且 Content-Length 大于请求长（服务器回了
         * 整文件 200）；本地文件无响应头不误判。
         */
        private fun fetchRange(
            target: Uri,
            position: Long,
            length: Int,
            exact: Boolean = false,
        ): Fetched {
            val upstream = upstreamFactory.createDataSource()
            try {
                upstream.open(
                    DataSpec.Builder()
                        .setUri(target)
                        .setPosition(position)
                        .setLength(length.toLong())
                        .build(),
                )
                val headers = upstream.responseHeaders
                val contentRange = headerValue(headers, "Content-Range")
                // Content-Range 起点必须与请求 position 一致：
                // 服务器/CDN 回错位区间时字节整体错位，解密出
                // 垃圾喂解码器只会报 Invalid NAL——明确报错进
                // 恢复链，好过黑屏。无此头（本地文件/200 整文件
                // 由上游跳字节对齐）不判。
                parseContentRangeStart(contentRange)?.let { rangeStart ->
                    if (rangeStart != position) {
                        throw IOException(
                            "CENC Content-Range 起点不符：" +
                                "请求 $position 服务器回 $rangeStart",
                        )
                    }
                }
                val contentLength = headerValue(headers, "Content-Length")
                    ?.toLongOrNull() ?: -1L
                val totalLength = parseContentRangeTotal(contentRange)
                    ?: if (contentRange == null && contentLength > length) {
                        contentLength
                    } else {
                        -1L
                    }
                val isHttp = target.scheme.equals("http", true) ||
                    target.scheme.equals("https", true)
                val rangeIgnored = isHttp && contentRange == null &&
                    contentLength > length
                val buffer = ByteArray(length)
                var total = 0
                while (total < length) {
                    val read = upstream.read(buffer, total, length - total)
                    if (read == C.RESULT_END_OF_INPUT) break
                    if (read == 0) {
                        throw IOException("CENC Range 取数上游返回 0 字节")
                    }
                    total += read
                }
                if (exact && total < length) {
                    throw IOException(
                        "CENC Range 读截断：要 $length 字节只得 $total",
                    )
                }
                return Fetched(
                    bytes = if (total == length) buffer else buffer.copyOf(total),
                    totalLength = totalLength,
                    rangeIgnored = rangeIgnored,
                )
            } finally {
                runCatching { upstream.close() }
            }
        }

        private fun headerValue(
            headers: Map<String, List<String>>,
            name: String,
        ): String? = headers.entries
            .firstOrNull { it.key.equals(name, ignoreCase = true) }
            ?.value?.firstOrNull()

        private fun parseContentRangeTotal(contentRange: String?): Long? {
            if (contentRange.isNullOrBlank()) return null
            val total = contentRange.substringAfterLast('/', "")
            return total.toLongOrNull()?.takeIf { it > 0 }
        }

        /** "bytes 123-456/789" -> 123；形态不符返回 null 不判。 */
        private fun parseContentRangeStart(contentRange: String?): Long? {
            if (contentRange.isNullOrBlank()) return null
            val range = contentRange.substringAfter(' ', "").trim()
            val start = range.substringBefore('-', "")
            return start.toLongOrNull()?.takeIf { it >= 0 }
        }
    }
}

private const val MAX_CACHED_ENTRIES = 4
private const val SAMPLE_CACHE_BYTES = 12 * 1024 * 1024
/** 样本窗口取数大小：2MiB 对齐，一窗解密入缓存约数百样本。 */
private const val WINDOW_BYTES = 2L * 1024 * 1024
private const val MAX_WHOLE_FILE_BYTES = 128L * 1024 * 1024
private const val MAX_SAMPLE_BYTES = 64L * 1024 * 1024
private const val MAX_TOP_BOXES = 64
private const val PARSE_FAILURE_CACHE_MS = 5_000L
