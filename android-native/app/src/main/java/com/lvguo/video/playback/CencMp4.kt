package com.lvguo.video.playback

import java.io.IOException
import javax.crypto.Cipher
import javax.crypto.spec.SecretKeySpec

/**
 * Progressive MP4 CENC 解析与样本解密（纯逻辑，无 Android 依赖）。
 *
 * 背景：Media3 Mp4Extractor 对 progressive MP4 不触发 ClearKey DRM，
 * 加密样本被直接喂解码器导致黑屏。解法是在 DataSource 层做等长变换：
 * moov 内 encv/enca 还原为 frma 原格式、sinf/senc/saiz/saio/pssh
 * 改名 free（长度不变、偏移不变），mdat 内加密子样本就地解密，
 * Extractor 看到的就是普通明文 MP4。
 *
 * 支持 scheme：cenc（AES-CTR）、cens（CTR pattern）、
 * cbc1（AES-CBC，尾部非整块明文）、cbcs（CBC pattern + constant IV，
 * 每子样本重置 IV、链跨 skip 段、尾部非整块明文）。
 * 密钥只在内存流转，绝不进日志/落盘。
 */
class CencParseException(message: String) : IOException(message)

data class CencSubsample(val clearBytes: Int, val encryptedBytes: Long)

class CencSample(
    val offset: Long,
    val size: Long,
    val scheme: String,
    val cryptBlocks: Int,
    val skipBlocks: Int,
    /** 已归一为 16 字节的 IV（8 字节 IV 右侧补零作 CTR counter）。 */
    val iv: ByteArray,
    val subsamples: List<CencSubsample>,
) {
    val end: Long get() = offset + size
}

class CencMp4Index(
    val moovOffset: Long,
    val transformedMoov: ByteArray,
    /** 按文件偏移排序的加密样本。 */
    val samples: List<CencSample>,
    val schemes: Set<String>,
    /** tenc default_KID hex（只在内存流转，调用方绝不许记日志值）。 */
    val kidHex: String,
    val distinctKidCount: Int,
    val encryptedTrackCount: Int,
    /** 每轨条目类型/sinf/senc/isProtected 摘要（无密钥/KID 值，进日记定位结构）。 */
    val diagnostics: String = "",
) {
    val moovEnd: Long get() = moovOffset + transformedMoov.size
    val maxSampleSize: Long = samples.maxOfOrNull { it.size } ?: 0L

    // prefixMaxEnd[i] = samples[0..i] 的最大 end（单调不减）。
    // 旧实现按 maxSampleSize 回扫：一个大关键帧样本会让每次
    // read 都回扫其前数千个小音频样本，Extractor 高频小读
    // 直接吃满 CPU。前缀最大值可二分定位首个可能相交者。
    private val prefixMaxEnd: LongArray = LongArray(samples.size).also { arr ->
        var max = Long.MIN_VALUE
        for (i in samples.indices) {
            if (samples[i].end > max) max = samples[i].end
            arr[i] = max
        }
    }

    /** 与 [start, end) 相交的样本（按偏移升序）。 */
    fun samplesIntersecting(start: Long, end: Long): List<CencSample> {
        if (samples.isEmpty() || end <= start) return emptyList()
        // 二分找第一个 offset >= end，其前样本才可能相交
        var lo = 0
        var hi = samples.size
        while (lo < hi) {
            val mid = (lo + hi) ushr 1
            if (samples[mid].offset < end) lo = mid + 1 else hi = mid
        }
        val upper = lo
        // 二分找第一个 prefixMaxEnd > start：更早样本 end 全 <= start
        lo = 0
        hi = upper
        while (lo < hi) {
            val mid = (lo + hi) ushr 1
            if (prefixMaxEnd[mid] <= start) lo = mid + 1 else hi = mid
        }
        val result = ArrayList<CencSample>()
        for (i in lo until upper) {
            val sample = samples[i]
            if (sample.end > start) result.add(sample)
        }
        return result
    }

    /** 第一个 offset > [position] 的样本起点（无则 Long.MAX_VALUE）。 */
    fun nextSampleStartAfter(position: Long): Long {
        var lo = 0
        var hi = samples.size
        while (lo < hi) {
            val mid = (lo + hi) ushr 1
            if (samples[mid].offset <= position) lo = mid + 1 else hi = mid
        }
        return if (lo < samples.size) samples[lo].offset else Long.MAX_VALUE
    }

    /** 解密整样本，返回新数组（入参密文不改动）。 */
    fun decryptSample(sample: CencSample, cipherBytes: ByteArray, key: ByteArray): ByteArray {
        require(cipherBytes.size.toLong() == sample.size) {
            "样本字节数与 stsz 不一致"
        }
        val out = cipherBytes.copyOf()
        val ranges = protectedRanges(sample)
        when (sample.scheme) {
            "cenc", "cens" -> decryptCtr(sample, out, key, ranges)
            "cbc1" -> decryptCbc(sample, out, key, ranges, pattern = false, resetPerRange = false)
            "cbcs" -> decryptCbc(sample, out, key, ranges, pattern = true, resetPerRange = true)
            else -> throw CencParseException("不支持的 CENC scheme: ${sample.scheme}")
        }
        return out
    }

    /** 子样本表 -> 样本内受保护区间 [start, length]；无子样本表 = 整样本。 */
    private fun protectedRanges(sample: CencSample): List<Pair<Int, Int>> {
        if (sample.subsamples.isEmpty()) {
            return listOf(0 to sample.size.toInt())
        }
        val ranges = ArrayList<Pair<Int, Int>>(sample.subsamples.size)
        var pos = 0L
        for (sub in sample.subsamples) {
            pos += sub.clearBytes
            if (sub.encryptedBytes > 0) {
                ranges.add(pos.toInt() to sub.encryptedBytes.toInt())
            }
            pos += sub.encryptedBytes
        }
        return ranges
    }

    /**
     * AES-CTR：counter 为完整 128 位大端递增。密钥流只随加密字节
     * 推进——clear 间隔不推进、子样本间连续（含尾部非整块的
     * 密钥流偏移延续到下一子样本，ISO 23001-7 cenc 口径）。
     * cens 额外按 crypt/skip 块 pattern 跳过明文块，pattern 在
     * 每个受保护区间起点重置；skip 块不推进密钥流。
     */
    private fun decryptCtr(
        sample: CencSample,
        out: ByteArray,
        key: ByteArray,
        ranges: List<Pair<Int, Int>>,
    ) {
        val stream = CtrStream(key, sample.iv)
        val pattern = sample.scheme == "cens" &&
            (sample.cryptBlocks > 0 || sample.skipBlocks > 0)
        for ((start, length) in ranges) {
            if (!pattern) {
                stream.crypt(out, start, length)
                continue
            }
            var pos = start
            var remaining = length
            while (remaining > 0) {
                val cryptLen = minOf(sample.cryptBlocks * 16, remaining)
                if (cryptLen > 0) stream.crypt(out, pos, cryptLen)
                pos += cryptLen
                remaining -= cryptLen
                if (remaining <= 0) break
                val skipLen = minOf(sample.skipBlocks * 16, remaining)
                pos += skipLen
                remaining -= skipLen
                // crypt=0 已在解析期拒绝；skip=0 时纯连续加密
                if (cryptLen == 0 && skipLen == 0) break
            }
        }
    }

    /**
     * AES-CBC 整块解密，尾部非整块保持明文。
     * cbc1：链跨子样本连续（上一受保护区间末块密文作下一区间 IV）。
     * cbcs：每子样本以 constant IV 重置链，链跨 pattern 的 skip 段
     * 连续（skip 块不更新链）；pattern 在每区间起点重置，
     * crypt/skip 皆 0 = 全块加密（cbcs 音频口径）。
     */
    private fun decryptCbc(
        sample: CencSample,
        out: ByteArray,
        key: ByteArray,
        ranges: List<Pair<Int, Int>>,
        pattern: Boolean,
        resetPerRange: Boolean,
    ) {
        val cipher = Cipher.getInstance("AES/ECB/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, SecretKeySpec(key, "AES"))
        // ECB 解密与 CBC 链无关：先把全部受保护块拼成一批
        // 一次 doFinal（旧实现逐 16 字节 doFinal，窗口批量
        // 解密时每窗数万次 Cipher 调用），再顺序异或链值。
        // positions 与 blocks 一一对应，chain 语义不变：
        // skip 块不入批、不更新链；resetPerRange 在区间首块重置。
        val positions = ArrayList<Int>()
        val rangeStarts = HashSet<Int>()
        for ((start, length) in ranges) {
            var firstInRange = true
            val blockCount = length / 16
            for (b in 0 until blockCount) {
                val encrypted = if (!pattern ||
                    (sample.cryptBlocks == 0 && sample.skipBlocks == 0)
                ) {
                    true
                } else {
                    (b % (sample.cryptBlocks + sample.skipBlocks)) < sample.cryptBlocks
                }
                if (!encrypted) continue
                val pos = start + b * 16
                if (firstInRange) {
                    rangeStarts.add(positions.size)
                    firstInRange = false
                }
                positions.add(pos)
            }
        }
        if (positions.isEmpty()) return
        val blocks = ByteArray(positions.size * 16)
        for ((index, pos) in positions.withIndex()) {
            System.arraycopy(out, pos, blocks, index * 16, 16)
        }
        val decrypted = cipher.doFinal(blocks)
        var chain = sample.iv.copyOf()
        for ((index, pos) in positions.withIndex()) {
            if (resetPerRange && index in rangeStarts) {
                chain = sample.iv.copyOf()
            }
            for (i in 0 until 16) {
                out[pos + i] = (decrypted[index * 16 + i].toInt() xor
                    chain[i].toInt()).toByte()
            }
            // 链 = 本块密文（blocks 里保存的原文）
            chain = blocks.copyOfRange(index * 16, index * 16 + 16)
        }
    }

    private class CtrStream(key: ByteArray, iv: ByteArray) {
        private val cipher = Cipher.getInstance("AES/ECB/NoPadding").apply {
            init(Cipher.ENCRYPT_MODE, SecretKeySpec(key, "AES"))
        }
        private val counter = iv.copyOf(16)
        private var keystream = ByteArray(0)
        private var keystreamPos = 0

        fun crypt(data: ByteArray, start: Int, length: Int) {
            var pos = start
            var remaining = length
            while (remaining > 0) {
                if (keystreamPos >= keystream.size) {
                    refill(remaining)
                }
                val take = minOf(remaining, keystream.size - keystreamPos)
                for (i in 0 until take) {
                    data[pos + i] = (data[pos + i].toInt() xor
                        keystream[keystreamPos + i].toInt()).toByte()
                }
                pos += take
                keystreamPos += take
                remaining -= take
            }
        }

        /** 一次 ECB 加密整批 counter 生成密钥流（上限 64KiB），
         * 替代逐块 doFinal；counter 递增语义与逐块完全一致，
         * 未用完的尾部密钥流保留给下一子样本延续。 */
        private fun refill(remaining: Int) {
            val blocks = minOf(
                (remaining + 15) / 16,
                MAX_KEYSTREAM_BYTES / 16,
            ).coerceAtLeast(1)
            val counters = ByteArray(blocks * 16)
            for (b in 0 until blocks) {
                System.arraycopy(counter, 0, counters, b * 16, 16)
                incrementCounter()
            }
            keystream = cipher.doFinal(counters)
            keystreamPos = 0
        }

        private fun incrementCounter() {
            for (i in 15 downTo 0) {
                val value = (counter[i].toInt() and 0xFF) + 1
                counter[i] = value.toByte()
                if (value <= 0xFF) break
            }
        }

        private companion object {
            const val MAX_KEYSTREAM_BYTES = 64 * 1024
        }
    }
}

object CencMp4 {
    const val MAX_MOOV_BYTES = 16 * 1024 * 1024
    private const val MAX_SAMPLES_PER_TRACK = 2_000_000
    private const val MAX_TOTAL_SAMPLES = 4_000_000
    private val SCHEMES = setOf("cenc", "cens", "cbc1", "cbcs")

    /** 顶层盒头：size=-1 表示 size=0 且文件长未知（延伸至 EOF）。 */
    data class TopBox(val type: String, val size: Long, val headerSize: Int)

    /**
     * 解析顶层盒头。[bytes] 为盒起点起的至多 16 字节；
     * 不足 8 字节返回 null（EOF）。largesize 需 16 字节，
     * 不足时抛错由调用方补读。
     */
    fun parseTopBoxHeader(bytes: ByteArray, offset: Long, fileLength: Long): TopBox? {
        if (bytes.size < 8) return null
        val type = asciiType(bytes, 4)
            ?: throw CencParseException("不是 MP4：顶层盒类型非法")
        val size32 = u32(bytes, 0)
        return when {
            size32 == 1L -> {
                if (bytes.size < 16) {
                    throw CencParseException("MP4 盒头截断（largesize）")
                }
                val large = u64(bytes, 8)
                if (large < 16) throw CencParseException("MP4 largesize 非法")
                TopBox(type, large, 16)
            }
            size32 == 0L -> TopBox(
                type,
                if (fileLength > offset) fileLength - offset else -1L,
                8,
            )
            size32 < 8 -> throw CencParseException("MP4 盒大小非法")
            else -> TopBox(type, size32, 8)
        }
    }

    fun hexToBytes(hex: String): ByteArray? {
        val text = hex.trim()
        if (text.isEmpty() || text.length % 2 != 0) return null
        val bytes = ByteArray(text.length / 2)
        for (i in bytes.indices) {
            val value = text.substring(i * 2, i * 2 + 2).toIntOrNull(16)
                ?: return null
            bytes[i] = value.toByte()
        }
        return bytes
    }

    /**
     * 解析 moov 并生成等长变换后的 moov + 加密样本索引。
     * [fileLength] 已知时校验样本偏移不越界，未知传 -1。
     * 任何结构问题抛 [CencParseException]，绝不静默放行密文。
     */
    fun parseMoov(moov: ByteArray, moovOffset: Long, fileLength: Long): CencMp4Index {
        if (moov.size > MAX_MOOV_BYTES) {
            throw CencParseException("moov 超过 ${MAX_MOOV_BYTES / 1024 / 1024}MB 上限")
        }
        if (moov.size < 8 || asciiType(moov, 4) != "moov") {
            throw CencParseException("不是 MP4：moov 盒头非法")
        }
        val transformed = moov.copyOf()
        val moovBox = readBox(moov, 0, moov.size)
            ?: throw CencParseException("moov 盒截断")
        if (moovBox.end > moov.size) throw CencParseException("moov 盒截断")

        val samples = ArrayList<CencSample>()
        val schemes = LinkedHashSet<String>()
        val kids = LinkedHashSet<String>()
        val diagnostics = ArrayList<String>()
        var encryptedTracks = 0
        var hasPssh = false
        var hasMvex = false

        for (child in children(moov, moovBox)) {
            when (child.type) {
                "pssh" -> {
                    hasPssh = true
                    renameBox(transformed, child, "free")
                }
                "mvex" -> hasMvex = true
                "trak" -> {
                    val trackSamples = parseTrack(
                        moov, transformed, child, fileLength, schemes, kids,
                        diagnostics,
                    )
                    if (trackSamples != null) {
                        encryptedTracks++
                        samples.addAll(trackSamples)
                        if (samples.size > MAX_TOTAL_SAMPLES) {
                            throw CencParseException("加密样本数超限")
                        }
                    }
                }
            }
        }
        // fragmented MP4（mvex 在场）样本在 moof/traf/senc 里，
        // 本层只解密 progressive 样本表。带 pssh/加密轨的
        // fragmented 文件若放行，moof 内密文直通解码器黑屏，
        // 必须明确报错进恢复链（同无样本表口径）
        if (hasMvex && (hasPssh || encryptedTracks > 0)) {
            throw CencParseException(
                "fragmented MP4 加密流不支持（mvex/pssh 在场，样本在 moof）",
            )
        }
        samples.sortBy { it.offset }
        // 样本落在 moov 区间内 = 偏移表损坏：DataSource 读
        // moov 区优先回变换后 moov，样本永远解不到，静默垃圾
        val moovEnd = moovOffset + moov.size
        if (samples.any { it.offset < moovEnd && it.end > moovOffset }) {
            throw CencParseException("加密样本偏移落在 moov 区间内，偏移表损坏")
        }
        return CencMp4Index(
            moovOffset = moovOffset,
            transformedMoov = transformed,
            samples = samples,
            schemes = schemes,
            kidHex = kids.firstOrNull() ?: "",
            distinctKidCount = kids.size,
            encryptedTrackCount = encryptedTracks,
            diagnostics = diagnostics.joinToString("；"),
        )
    }

    /**
     * 返回该轨加密样本；明文轨返回 null。
     *
     * 加密判定不只认 encv/enca 条目名：部分打包器保留 avc1/mp4a
     * 条目名、只在条目内挂 sinf + stbl 内挂 senc（iOS 探针同口径：
     * 条目名或 sinf/senc 任一命中即加密）。只认 encv/enca 会把这类
     * 密文整轨当明文直通，Extractor 报 Invalid NAL length。
     * 同理 tenc isProtected=0 但 senc 在场时以 senc 为准解密；
     * senc 在场却无 sinf 可解时明确报错，绝不直通密文。
     */
    private fun parseTrack(
        moov: ByteArray,
        transformed: ByteArray,
        trak: Box,
        fileLength: Long,
        schemes: MutableSet<String>,
        kids: MutableSet<String>,
        diagnostics: MutableList<String>,
    ): List<CencSample>? {
        val mdia = findChild(moov, trak, "mdia") ?: run {
            diagnostics.add("轨:缺mdia")
            return null
        }
        val minf = findChild(moov, mdia, "minf") ?: run {
            diagnostics.add("轨:缺minf")
            return null
        }
        val stbl = findChild(moov, minf, "stbl") ?: run {
            diagnostics.add("轨:缺stbl")
            return null
        }

        // stbl 内加密元数据盒一律改名 free（等长，Extractor 忽略）
        var senc: Box? = null
        var hasAuxiliary = false
        for (child in children(moov, stbl)) {
            when (child.type) {
                "senc" -> {
                    senc = child
                    renameBox(transformed, child, "free")
                }
                "saiz", "saio" -> {
                    hasAuxiliary = true
                    renameBox(transformed, child, "free")
                }
            }
        }

        val stsd = findChild(moov, stbl, "stsd")
            ?: throw CencParseException("轨道缺 stsd")
        val entries = sampleEntries(moov, stsd)
        var protection: Protection? = null
        for (entry in entries) {
            // encv/enca 必须有 sinf（缺失 parseProtection 报错）；
            // 其余条目带 sinf 同样是加密轨，无 sinf 才是明文轨
            val isProtectedEntry = entry.type == "encv" || entry.type == "enca"
            if (!isProtectedEntry && findSinf(moov, entry) == null) continue
            val parsed = parseProtection(moov, transformed, entry)
            renameBox(transformed, entry, parsed.originalFormat)
            val first = protection
            if (first == null) {
                protection = parsed
            } else if (!first.sameProtectionAs(parsed)) {
                // 多条目保护参数不一致（scheme/pattern/IV/KID
                // 不同）时只认第一条会把后条目样本解成垃圾；
                // 本层按轨单保护解密，明确报错不静默黑屏
                throw CencParseException(
                    "轨道多样本条目保护参数不一致，不支持" +
                        "（${first.scheme} vs ${parsed.scheme}）",
                )
            }
        }
        val entryTypes = entries.joinToString(",") { it.type }
        val prot = protection
        if (prot == null) {
            diagnostics.add(
                "轨:条目=$entryTypes sinf无 senc${if (senc != null) "有" else "无"}" +
                    " saiz/saio${if (hasAuxiliary) "有" else "无"}",
            )
            if (senc != null) {
                throw CencParseException(
                    "轨道有 senc 无 sinf，无法解密（条目=$entryTypes）",
                )
            }
            return null
        }
        diagnostics.add(
            "轨:条目=$entryTypes sinf有 scheme=${prot.scheme}" +
                " isProtected=${if (prot.isProtected) 1 else 0}" +
                " senc${if (senc != null) "有" else "无"}" +
                " saiz/saio${if (hasAuxiliary) "有" else "无"}",
        )
        if (!prot.isProtected && senc == null) {
            // sinf 声明未加密且无样本加密表：按明文直通（已改名
            // frma/free，Extractor 正常解析）；但辅助信息在场说明
            // IV 藏在 saiz/saio，本层不支持，明确报错不直通密文
            if (hasAuxiliary &&
                (prot.entryType == "encv" || prot.entryType == "enca")
            ) {
                throw CencParseException(
                    "加密轨道 IV 在 saiz/saio 辅助信息中，不支持（条目=$entryTypes）",
                )
            }
            return null
        }
        if (prot.scheme !in SCHEMES) {
            throw CencParseException("不支持的 CENC scheme: ${prot.scheme}")
        }
        if (prot.perSampleIvSize != 0 && prot.perSampleIvSize != 8 &&
            prot.perSampleIvSize != 16
        ) {
            throw CencParseException(
                "tenc per-sample IV 长度非法: ${prot.perSampleIvSize}",
            )
        }
        schemes.add(prot.scheme)
        if (prot.kidHex.isNotBlank()) kids.add(prot.kidHex)

        val sizes = sampleSizes(moov, stbl)
        if (sizes.isEmpty()) {
            // 加密轨却无样本表：多半是 fragmented MP4（样本在 moof），
            // 本层只处理 progressive，明确报错而非黑屏
            throw CencParseException("加密轨道无样本表（疑似 fragmented MP4，不支持）")
        }
        val offsets = sampleOffsets(moov, stbl, sizes)
        val sencData = senc?.let { parseSenc(moov, it, prot) }
            ?: throw CencParseException("加密轨道缺 senc（saiz/saio 辅助信息不支持）")
        if (sencData.size != sizes.size) {
            // senc 须覆盖每一样本；少了尾部样本会以密文直通解码器
            throw CencParseException("senc 样本数与 stsz 不一致")
        }

        val result = ArrayList<CencSample>(sencData.size)
        for (i in sencData.indices) {
            val size = sizes[i]
            val offset = offsets[i]
            if (offset < 0 || size < 0 ||
                (fileLength > 0 && offset + size > fileLength)
            ) {
                throw CencParseException("样本偏移越界")
            }
            val (iv, subsamples) = sencData[i]
            var accounted = 0L
            for (sub in subsamples) {
                accounted += sub.clearBytes + sub.encryptedBytes
            }
            if (accounted > size) {
                throw CencParseException("子样本总长超过样本大小")
            }
            result.add(
                CencSample(
                    offset = offset,
                    size = size,
                    scheme = prot.scheme,
                    cryptBlocks = prot.cryptBlocks,
                    skipBlocks = prot.skipBlocks,
                    iv = iv,
                    subsamples = subsamples,
                ),
            )
        }
        return result
    }

    private class Protection(
        val entryType: String,
        val originalFormat: String,
        val scheme: String,
        val isProtected: Boolean,
        val cryptBlocks: Int,
        val skipBlocks: Int,
        val perSampleIvSize: Int,
        val kidHex: String,
        val constantIv: ByteArray?,
    ) {
        fun sameProtectionAs(other: Protection): Boolean =
            scheme == other.scheme &&
                cryptBlocks == other.cryptBlocks &&
                skipBlocks == other.skipBlocks &&
                perSampleIvSize == other.perSampleIvSize &&
                kidHex == other.kidHex &&
                ((constantIv == null && other.constantIv == null) ||
                    (constantIv != null && other.constantIv != null &&
                        constantIv.contentEquals(other.constantIv)))
    }

    /** 解析 encv/enca 的 sinf（frma/schm/schi>tenc），并把 sinf 改名 free。 */
    private fun parseProtection(
        moov: ByteArray,
        transformed: ByteArray,
        entry: Box,
    ): Protection {
        val sinf = findSinf(moov, entry)
            ?: throw CencParseException("${entry.type} 缺 sinf")
        renameBox(transformed, sinf, "free")
        var frmaFormat = ""
        var scheme = "cenc"
        var tenc: Box? = null
        for (child in children(moov, sinf)) {
            when (child.type) {
                "frma" -> {
                    if (child.end - child.start >= 12) {
                        frmaFormat = asciiType(moov, child.start + 8) ?: ""
                    }
                }
                "schm" -> {
                    // fullbox(4) + scheme_type(4) + scheme_version(4)
                    if (child.end - child.start >= 16) {
                        scheme = asciiType(moov, child.start + 12) ?: scheme
                    }
                }
                "schi" -> tenc = findChild(moov, child, "tenc") ?: tenc
            }
        }
        val originalFormat = when {
            frmaFormat.isNotBlank() -> frmaFormat
            entry.type == "enca" -> "mp4a"
            // 条目名本身就是原始格式（avc1/mp4a 挂 sinf 的打包方式）
            entry.type != "encv" -> entry.type
            else -> inferVisualFormat(moov, entry)
                ?: throw CencParseException("encv 缺 frma 且无法推断原始格式")
        }
        val tencBox = tenc ?: throw CencParseException("${entry.type} 缺 tenc")
        return parseTenc(moov, tencBox, entry.type, originalFormat, scheme)
    }

    private fun parseTenc(
        moov: ByteArray,
        tenc: Box,
        entryType: String,
        originalFormat: String,
        scheme: String,
    ): Protection {
        // tenc 有两种字段布局，真实流两种都出现过：
        //  ISO 23001-7: vf(4)+reserved(1)+[v1 pattern(1)]
        //               +isProtected(1)+IVSize(1)+KID(16)
        //  FFmpeg legacy: vf(4)+[v1 pattern(1)]
        //               +isProtected(1)+IVSize(1)+KID(16)（无 reserved）
        // 红果 CDN 流是 legacy 布局：旧代码只按 ISO 读，错位 1 字节
        // 把 KID 首字节读成 IVSize，日记实锤
        // "tenc per-sample IV 长度非法: 1" 全量失败（252/253）。
        // FFmpeg 上游同样双布局解析。消歧：两种候选都试，
        // isProtected 须 0/1、IVSize 须 0/8/16、且字段恰好
        // 消费到盒尾（constant IV 除外），取唯一合理者；
        // 都合理时优先恰好贴合盒长的。
        need(moov, tenc, tenc.start + 8, 4)
        val version = u8(moov, tenc.start + 8)
        if (version > 1) {
            throw CencParseException("tenc 版本不支持: $version")
        }
        val payload = tenc.start + 12 // size+type+version/flags
        data class Candidate(
            val cryptBlocks: Int,
            val skipBlocks: Int,
            val isProtected: Boolean,
            val ivSize: Int,
            val kid: ByteArray,
            val constantIv: ByteArray?,
            val exactFit: Boolean,
        )
        fun candidate(reservedBytes: Int): Candidate? {
            var pos = payload + reservedBytes
            var cryptBlocks = 0
            var skipBlocks = 0
            if (version == 1) {
                if (pos >= tenc.end) return null
                val pattern = u8(moov, pos)
                cryptBlocks = pattern ushr 4
                skipBlocks = pattern and 0x0F
                pos += 1
            }
            if (pos + 2 + 16 > tenc.end) return null
            val isProtectedByte = u8(moov, pos)
            if (isProtectedByte > 1) return null
            val ivSize = u8(moov, pos + 1)
            if (ivSize != 0 && ivSize != 8 && ivSize != 16) return null
            pos += 2
            val kid = moov.copyOfRange(pos, pos + 16)
            pos += 16
            var constantIv: ByteArray? = null
            if (ivSize == 0 && pos < tenc.end) {
                val constantSize = u8(moov, pos)
                if (constantSize != 8 && constantSize != 16) {
                    if (isProtectedByte == 1) return null
                } else if (pos + 1 + constantSize <= tenc.end) {
                    constantIv = normalizeIv(
                        moov.copyOfRange(pos + 1, pos + 1 + constantSize),
                    )
                    pos += 1 + constantSize
                } else if (isProtectedByte == 1) {
                    return null
                }
            } else if (isProtectedByte == 1 && ivSize == 0) {
                return null
            }
            if ((scheme == "cens" || scheme == "cbcs") &&
                cryptBlocks == 0 && skipBlocks > 0
            ) {
                return null
            }
            return Candidate(
                cryptBlocks, skipBlocks, isProtectedByte == 1,
                ivSize, kid, constantIv, pos == tenc.end,
            )
        }
        val candidates = listOfNotNull(candidate(1), candidate(0))
        val chosen = candidates.firstOrNull { it.exactFit }
            ?: candidates.firstOrNull()
            ?: throw CencParseException(
                "tenc 布局无法识别（version=$version 盒长=" +
                    "${tenc.end - tenc.start}）",
            )
        return Protection(
            entryType = entryType,
            originalFormat = originalFormat,
            scheme = scheme,
            isProtected = chosen.isProtected,
            cryptBlocks = chosen.cryptBlocks,
            skipBlocks = chosen.skipBlocks,
            perSampleIvSize = chosen.ivSize,
            kidHex = if (chosen.kid.any { it != 0.toByte() }) {
                chosen.kid.joinToString("") { "%02x".format(it) }
            } else {
                ""
            },
            constantIv = chosen.constantIv,
        )
    }

    /** senc -> 每样本 (归一 IV, 子样本表)。 */
    private fun parseSenc(
        moov: ByteArray,
        senc: Box,
        prot: Protection,
    ): List<Pair<ByteArray, List<CencSubsample>>> {
        var pos = senc.start + 8
        need(moov, senc, pos, 8)
        val flags = (u32(moov, pos) and 0x00FF_FFFFL).toInt()
        pos += 4
        val sampleCount = u32(moov, pos)
        pos += 4
        if (sampleCount > MAX_SAMPLES_PER_TRACK) {
            throw CencParseException("senc 样本数超限")
        }
        val hasSubsamples = flags and 0x000002 != 0
        val result = ArrayList<Pair<ByteArray, List<CencSubsample>>>(
            sampleCount.toInt(),
        )
        for (i in 0 until sampleCount.toInt()) {
            val iv = when {
                prot.perSampleIvSize > 0 -> {
                    need(moov, senc, pos, prot.perSampleIvSize)
                    val raw = moov.copyOfRange(pos, pos + prot.perSampleIvSize)
                    pos += prot.perSampleIvSize
                    normalizeIv(raw)
                }
                prot.constantIv != null -> prot.constantIv
                else -> throw CencParseException("加密样本无 IV（tenc IVSize=0 且无 constant IV）")
            }
            val subsamples = if (hasSubsamples) {
                need(moov, senc, pos, 2)
                val count = u16(moov, pos)
                pos += 2
                val list = ArrayList<CencSubsample>(count)
                for (j in 0 until count) {
                    need(moov, senc, pos, 6)
                    val clear = u16(moov, pos)
                    val encrypted = u32(moov, pos + 2)
                    pos += 6
                    list.add(CencSubsample(clear, encrypted))
                }
                list
            } else {
                emptyList()
            }
            result.add(iv to subsamples)
        }
        return result
    }

    private fun sampleSizes(moov: ByteArray, stbl: Box): LongArray {
        findChild(moov, stbl, "stsz")?.let { stsz ->
            var pos = stsz.start + 8 + 4 // fullbox
            need(moov, stsz, pos, 8)
            val uniformSize = u32(moov, pos)
            val count = u32(moov, pos + 4)
            pos += 8
            if (count > MAX_SAMPLES_PER_TRACK) {
                throw CencParseException("stsz 样本数超限")
            }
            if (uniformSize > 0) return LongArray(count.toInt()) { uniformSize }
            need(moov, stsz, pos, count.toInt() * 4)
            return LongArray(count.toInt()) { u32(moov, pos + it * 4) }
        }
        findChild(moov, stbl, "stz2")?.let { stz2 ->
            var pos = stz2.start + 8 + 4 // fullbox
            need(moov, stz2, pos, 8)
            val fieldSize = u8(moov, pos + 3)
            val count = u32(moov, pos + 4)
            pos += 8
            if (count > MAX_SAMPLES_PER_TRACK) {
                throw CencParseException("stz2 样本数超限")
            }
            return when (fieldSize) {
                4 -> {
                    need(moov, stz2, pos, (count.toInt() + 1) / 2)
                    LongArray(count.toInt()) { i ->
                        val byte = u8(moov, pos + i / 2)
                        (if (i % 2 == 0) byte ushr 4 else byte and 0x0F).toLong()
                    }
                }
                8 -> {
                    need(moov, stz2, pos, count.toInt())
                    LongArray(count.toInt()) { u8(moov, pos + it).toLong() }
                }
                16 -> {
                    need(moov, stz2, pos, count.toInt() * 2)
                    LongArray(count.toInt()) { u16(moov, pos + it * 2).toLong() }
                }
                else -> throw CencParseException("stz2 field_size 非法: $fieldSize")
            }
        }
        throw CencParseException("轨道缺 stsz/stz2")
    }

    /** stsc + stco/co64 + 样本大小 -> 每样本文件偏移。 */
    private fun sampleOffsets(
        moov: ByteArray,
        stbl: Box,
        sizes: LongArray,
    ): LongArray {
        val stsc = findChild(moov, stbl, "stsc")
            ?: throw CencParseException("轨道缺 stsc")
        var pos = stsc.start + 8 + 4
        need(moov, stsc, pos, 4)
        val stscCount = u32(moov, pos).toInt()
        pos += 4
        if (stscCount <= 0 || stscCount > MAX_SAMPLES_PER_TRACK) {
            throw CencParseException("stsc 条目数非法: $stscCount")
        }
        need(moov, stsc, pos, stscCount * 12)
        // (firstChunk, samplesPerChunk, sampleDescriptionIndex)
        val runs = ArrayList<Triple<Long, Long, Long>>(stscCount)
        for (i in 0 until stscCount) {
            runs.add(
                Triple(
                    u32(moov, pos + i * 12),
                    u32(moov, pos + i * 12 + 4),
                    u32(moov, pos + i * 12 + 8),
                ),
            )
        }
        if (runs.first().first != 1L) {
            throw CencParseException("stsc first_chunk 不从 1 开始")
        }

        val chunkOffsets: LongArray = when {
            findChild(moov, stbl, "stco") != null -> {
                val stco = findChild(moov, stbl, "stco")!!
                var p = stco.start + 8 + 4
                need(moov, stco, p, 4)
                val count = u32(moov, p).toInt()
                p += 4
                if (count < 0 || count > MAX_SAMPLES_PER_TRACK) {
                    throw CencParseException("stco 条目数非法: $count")
                }
                need(moov, stco, p, count * 4)
                LongArray(count) { u32(moov, p + it * 4) }
            }
            findChild(moov, stbl, "co64") != null -> {
                val co64 = findChild(moov, stbl, "co64")!!
                var p = co64.start + 8 + 4
                need(moov, co64, p, 4)
                val count = u32(moov, p).toInt()
                p += 4
                if (count < 0 || count > MAX_SAMPLES_PER_TRACK) {
                    throw CencParseException("co64 条目数非法: $count")
                }
                need(moov, co64, p, count * 8)
                LongArray(count) { u64(moov, p + it * 8) }
            }
            else -> throw CencParseException("轨道缺 stco/co64")
        }
        if (chunkOffsets.isEmpty()) throw CencParseException("chunk 偏移表为空")

        val offsets = LongArray(sizes.size)
        var sampleIndex = 0
        var runIndex = 0
        for (chunk in 1..chunkOffsets.size) {
            while (runIndex + 1 < runs.size && runs[runIndex + 1].first <= chunk) {
                runIndex++
            }
            val perChunk = runs[runIndex].second
            if (perChunk > 0 && runs[runIndex].third != 1L) {
                // 样本中途切换样本条目：本层按第一条目保护参数
                // 解密整轨，切换后的样本格式/保护可能不同，
                // 明确报错而非解出垃圾黑屏
                throw CencParseException(
                    "stsc 样本条目切换不支持" +
                        "（description_index=${runs[runIndex].third}）",
                )
            }
            var offset = chunkOffsets[chunk - 1]
            var inChunk = 0L
            while (inChunk < perChunk && sampleIndex < sizes.size) {
                offsets[sampleIndex] = offset
                offset += sizes[sampleIndex]
                sampleIndex++
                inChunk++
            }
            if (sampleIndex >= sizes.size) break
        }
        if (sampleIndex < sizes.size) {
            throw CencParseException("stsc/stco 样本总数少于 stsz")
        }
        return offsets
    }

    // ---- 盒结构工具 ----

    private class Box(val start: Int, val size: Int, val headerSize: Int, val type: String) {
        val end: Int get() = start + size
        val contentStart: Int get() = start + headerSize
    }

    private fun readBox(bytes: ByteArray, start: Int, limit: Int): Box? {
        if (start + 8 > limit) return null
        val type = asciiType(bytes, start + 4) ?: return null
        val size32 = u32(bytes, start)
        return when {
            size32 == 1L -> {
                if (start + 16 > limit) return null
                val large = u64(bytes, start + 8)
                if (large < 16 || large > Int.MAX_VALUE.toLong()) return null
                Box(start, large.toInt(), 16, type)
            }
            size32 == 0L -> Box(start, limit - start, 8, type)
            size32 < 8 || size32 > Int.MAX_VALUE -> null
            else -> Box(start, size32.toInt(), 8, type)
        }
    }

    private fun children(bytes: ByteArray, parent: Box, contentOffset: Int = 0): List<Box> {
        val result = ArrayList<Box>()
        var pos = parent.contentStart + contentOffset
        while (pos + 8 <= parent.end) {
            val box = readBox(bytes, pos, parent.end)
                ?: throw CencParseException("${parent.type} 子盒结构非法")
            if (box.end > parent.end) {
                throw CencParseException("${parent.type} 子盒 ${box.type} 越界")
            }
            result.add(box)
            pos = box.end
        }
        return result
    }

    private fun findChild(bytes: ByteArray, parent: Box, type: String): Box? =
        children(bytes, parent).firstOrNull { it.type == type }

    /** stsd：fullbox(4) + entry_count(4) 后为样本条目盒。 */
    private fun sampleEntries(moov: ByteArray, stsd: Box): List<Box> {
        need(moov, stsd, stsd.contentStart, 8)
        val count = u32(moov, stsd.contentStart + 4)
        val entries = children(moov, stsd, contentOffset = 8)
        if (entries.size.toLong() < count) {
            throw CencParseException("stsd 条目截断")
        }
        // 只认 entry_count 个条目，其后多余盒不是样本条目
        return entries.take(count.toInt())
    }

    /**
     * 在 encv/enca 条目内找 sinf 子盒。视觉条目子盒始于 +86；
     * 音频条目随 version 为 +36/+52/+72。先按已知偏移解析盒链，
     * 失败再扫描 sinf 签名并校验盒链（兼容非标准条目布局）。
     */
    private fun findSinf(moov: ByteArray, entry: Box): Box? {
        val candidates = when (entry.type) {
            // 视觉条目（encv 及保留原始名挂 sinf 的 avc1/hvc1 等）
            "encv", "avc1", "avc3", "hvc1", "hev1", "av01", "vp08",
            "vp09", "mp4v" -> listOf(86)
            "enca", "mp4a", "ac-3", "ec-3", "opus", "fLaC" -> {
                val version = if (entry.start + 18 <= entry.end) {
                    u16(moov, entry.start + 16)
                } else {
                    0
                }
                listOf(
                    when (version) {
                        1 -> 52
                        2 -> 72
                        else -> 36
                    },
                    36, 52, 64, 72,
                ).distinct()
            }
            // 未知条目类型：视觉/音频定长头都试，盒链走完才认，
            // 再不行还有下方签名扫描兜底
            else -> listOf(86, 36, 52, 64, 72)
        }
        for (offset in candidates) {
            val sinf = runCatching {
                var pos = entry.start + offset
                var found: Box? = null
                while (pos + 8 <= entry.end) {
                    val box = readBox(moov, pos, entry.end) ?: break
                    if (box.end > entry.end) break
                    if (box.type == "sinf") found = box
                    pos = box.end
                }
                // 盒链须恰好走完条目，才认这个偏移
                if (pos == entry.end) found else null
            }.getOrNull()
            if (sinf != null) return sinf
        }
        // 扫描兜底：找 "sinf" 且其盒大小落在条目内、子盒含 frma/schm/schi
        var i = entry.start + 8
        while (i + 8 <= entry.end) {
            if (asciiType(moov, i + 4) == "sinf") {
                val box = readBox(moov, i, entry.end)
                if (box != null && box.end <= entry.end) {
                    val inner = runCatching { children(moov, box) }
                        .getOrDefault(emptyList())
                    if (inner.any { it.type in setOf("frma", "schm", "schi") }) {
                        return box
                    }
                }
            }
            i++
        }
        return null
    }

    private fun inferVisualFormat(moov: ByteArray, entry: Box): String? {
        var pos = entry.start + 86
        while (pos + 8 <= entry.end) {
            val box = readBox(moov, pos, entry.end) ?: return null
            if (box.end > entry.end) return null
            when (box.type) {
                "avcC" -> return "avc1"
                "hvcC" -> return "hvc1"
                "av1C" -> return "av01"
                "vpcC" -> return "vp09"
            }
            pos = box.end
        }
        return null
    }

    private fun renameBox(transformed: ByteArray, box: Box, newType: String) {
        require(newType.length == 4)
        for (i in 0 until 4) {
            transformed[box.start + 4 + i] = newType[i].code.toByte()
        }
    }

    private fun normalizeIv(raw: ByteArray): ByteArray = when (raw.size) {
        16 -> raw.copyOf()
        8 -> ByteArray(16).also { raw.copyInto(it) }
        else -> throw CencParseException("IV 长度非法: ${raw.size}")
    }

    private fun need(bytes: ByteArray, box: Box, pos: Int, length: Int) {
        if (pos < box.start || length < 0 || pos + length > box.end ||
            pos + length > bytes.size
        ) {
            throw CencParseException("${box.type} 盒截断")
        }
    }

    private fun asciiType(bytes: ByteArray, pos: Int): String? {
        if (pos < 0 || pos + 4 > bytes.size) return null
        val chars = CharArray(4)
        for (i in 0 until 4) {
            val value = bytes[pos + i].toInt() and 0xFF
            if (value < 0x20 || value > 0x7E) return null
            chars[i] = value.toChar()
        }
        return String(chars)
    }

    private fun u8(bytes: ByteArray, pos: Int): Int =
        bytes[pos].toInt() and 0xFF

    private fun u16(bytes: ByteArray, pos: Int): Int =
        (u8(bytes, pos) shl 8) or u8(bytes, pos + 1)

    private fun u32(bytes: ByteArray, pos: Int): Long =
        (u8(bytes, pos).toLong() shl 24) or
            (u8(bytes, pos + 1).toLong() shl 16) or
            (u8(bytes, pos + 2).toLong() shl 8) or
            u8(bytes, pos + 3).toLong()

    private fun u64(bytes: ByteArray, pos: Int): Long =
        (u32(bytes, pos) shl 32) or u32(bytes, pos + 4)
}
