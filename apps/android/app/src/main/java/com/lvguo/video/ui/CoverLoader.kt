package com.lvguo.video.ui

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.util.LruCache
import com.lvguo.video.data.LowEndTier
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Semaphore
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import kotlinx.coroutines.sync.withPermit
import java.io.File
import java.net.HttpURLConnection
import java.net.URL
import java.util.concurrent.ConcurrentHashMap
import java.util.UUID

/**
 * 封面加载器（对齐 iOS CoverLoader.swift 的 CoverImageCache）：
 * 内存 LRU（64MB）+ 自建磁盘层（cacheDir/cover-cache，上限约 200MB，
 * 按最久未用淘汰）+ 按目标像素降采样解码 + 同一 URL 在途请求合并 +
 * 预取（并发封顶 12 路）。磁盘层不看图床缓存头（no-store 的封面重开
 * App 也不重下）。「清理缓存」连本层一并清（AppState.clearCache 调用
 * clear()，且 cacheDir 本就被整目录清）。
 *
 * 内存键 = URL + 尺寸档（见 SIZE_TIERS）：小图不顶替大图、
 * 大图不塞进网格；磁盘层仍只按 URL 存原图一份，各档从
 * 同一份原图降采样。
 * 任意屏可直接用：CoverLoader.load(url) / prefetch(urls) / cached(url)。
 */
object CoverLoader {

    // 内存上限按堆缩放：大内存手机 64MB，低内存 TV 堆小，
    // 固定 64MB 会挤爆。取 maxMemory 的 1/8，夹在 16~64MB。
    private val MEMORY_LIMIT_BYTES: Int =
        (Runtime.getRuntime().maxMemory() / 8)
            .coerceIn(12L shl 20, 48L shl 20).toInt() // 290内存精简
    private const val DISK_LIMIT_BYTES = 120L shl 20
    private const val PREFETCH_CONCURRENCY = 6
    // 低端档（按内存分档，init 时按 LowEndTier 定，正常档
    // 不变）：磁盘 120->60MB（盒子存储小）、预取 24->12 张、
    // 预取并发 6->3、下载并发 8->4、内存下限 12->8MB。
    @Volatile private var diskLimitBytes = DISK_LIMIT_BYTES
    // 498 预取上限 36（同 iOS 下一屏 36，旧 24 把 36 截断）
    @Volatile private var prefetchLimit = 36
    @Volatile private var prefetchConcurrency = PREFETCH_CONCURRENCY
    // 单图下载/落盘封顶 6MB：封面正常几百 KB，TV 解码目标
    // 最高 960px，6MB 已远超所需；超限多半是图床返回了
    // 原图/错误页，无界 readBytes 会 OOM。
    private const val MAX_IMAGE_BYTES = 6 shl 20
    // 坏图负缓存 60s：同一 URL 加载失败后窗口内直接回退
    // 已缓存图/返回空，不再打磁盘与网络，防滚动复用、界面
    // 重组把一次坏图放大成反复重试。条目封顶防无界增长。
    private const val NEGATIVE_CACHE_NANOS = 60_000_000_000L
    private const val NEGATIVE_CACHE_LIMIT = 512
    // 全局下载并发封顶（可见加载+预取共用），防快滑时
    // 几十路连接同时打图床与解码线程池。
    private const val DOWNLOAD_CONCURRENCY = 8

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    private val memory = object : LruCache<String, Bitmap>(MEMORY_LIMIT_BYTES) {
        override fun sizeOf(key: String, value: Bitmap): Int =
            value.byteCount.coerceAtLeast(1)
    }

    /**
     * 在途合并表：同一 URL 并发只发一次请求。值带创建者身份——只有
     * 创建者能清自己的登记（remove(key, value) 原子比对），后醒的
     * 等待者不会误删后来新登记的请求（对齐 iOS 的 token 口径）。
     */
    private val inFlight = ConcurrentHashMap<String, Deferred<Bitmap?>>()

    /** 负缓存表：URL -> 失败冷却截止时刻（nanoTime 单调钟）。 */
    private val negativeCache = ConcurrentHashMap<String, Long>()

    /**
     * 预取全局队列：已排队/执行中的 URL 集合，跨调用去重；
     * 总量封顶 prefetchLimit*2，满了丢弃新预取（可见加载
     * 不受影响），防快滑时预取协程无界堆积。准入检查与
     * 入队在 prefetchLock 内原子完成，防并发调用超封顶。
     */
    private val prefetchQueued = ConcurrentHashMap.newKeySet<String>()
    private val prefetchLock = Any()

    @Volatile
    private var diskDir: File? = null

    @Volatile
    private var downloadSemaphore = Semaphore(DOWNLOAD_CONCURRENCY)
    // 解码是 CPU 活：与下载分开封顶 3 路（低端 2），
    // TV 聚焦连切 hero 时不再多路 1080 解码同时抢核卡界面
    @Volatile
    private var decodeSemaphore = Semaphore(3)
    // 预取并发全局封顶（此前每调用新建信号量，多次调用
    // 叠加后实际并发无上限）
    @Volatile
    private var prefetchSemaphore = Semaphore(PREFETCH_CONCURRENCY)
    private val storesSinceTrim = AtomicInteger(0)
    // 清扫防重入：init 与每落 64 张都可能触发，两路并发清扫
    // 会互删文件、排序键中途变化（日记#378 闪退根源之一）
    private val trimming = AtomicBoolean(false)

    /** App 启动时调一次：定磁盘目录 + 后台清扫超限（对齐 iOS init）。 */
    fun init(context: Context) {
        if (diskDir != null) return
        if (LowEndTier.isConstrained(context)) {
            diskLimitBytes = 60L shl 20
            prefetchLimit = 12
            prefetchConcurrency = 3
            prefetchSemaphore = Semaphore(prefetchConcurrency)
            downloadSemaphore = Semaphore(4)
            decodeSemaphore = Semaphore(2)
            val lowMemoryLimit = (Runtime.getRuntime()
                .maxMemory() / 8)
                .coerceIn(8L shl 20, 48L shl 20).toInt()
            if (lowMemoryLimit < MEMORY_LIMIT_BYTES) {
                memory.resize(lowMemoryLimit)
            }
        }
        diskDir = File(context.applicationContext.cacheDir, "cover-cache")
        scope.launch { trimDiskCache() }
    }

    /**
     * 尺寸分档（CatTV 对齐）：160 小图/256 模糊衬底/384 详情
     * 小封面/512 网格/720 横版卡与轮播/960 TV 大卡/1280 详情
     * 背景/1600 上限。旧三档（<=512 同键、513-1080 同键）
     * 让 128 小图与 512 网格、720 横卡与 1080 大图互相顶替：
     * 先到小图后续大图糊、先到大图网格每格采样大纹理。
     * 现每档独立键，取图选「够大里最小的一档」，没有够大
     * 的才用最大小档兜底并由 load 补解目标档。
     */
    private val SIZE_TIERS = listOf(160, 256, 384, 512, 720, 960, 1280, 1600)

    private fun tierOf(maxPixelSize: Int): Int =
        SIZE_TIERS.firstOrNull { it >= maxPixelSize } ?: SIZE_TIERS.last()

    private fun cacheKey(url: String, maxPixelSize: Int): String =
        "$url#${tierOf(maxPixelSize)}"

    /**
     * 498 磁盘缓存同步秒显（同 iOS build251）：内存未命中时同步读
     * 磁盘层解码小图档并回填内存，刷新/重开网格封面不先灰后显。
     * 只给手机网格小图档调用（<=512），大图/TV 仍走异步 load。
     */
    fun cachedSync(url: String, maxPixelSize: Int = 384): Bitmap? {
        if (url.isBlank() || maxPixelSize > 512) return cached(url, maxPixelSize)
        cached(url, maxPixelSize)?.let {
            if (maxOf(it.width, it.height) >= maxPixelSize) return it
        }
        if (isNegativelyCached(url)) return cached(url, maxPixelSize)
        val data = diskData(url) ?: return cached(url, maxPixelSize)
        val bmp = downsampled(data, tierOf(maxPixelSize))
            ?: return cached(url, maxPixelSize)
        memory.put(cacheKey(url, maxPixelSize), bmp)
        return bmp
    }

    /** 分档取缓存：够大里最小一档优先，无够大档用最大小档兜底。 */
    fun cached(url: String, maxPixelSize: Int = 512): Bitmap? {
        if (url.isBlank()) return null
        val tier = tierOf(maxPixelSize)
        for (size in SIZE_TIERS) {
            if (size >= tier) {
                memory.get("$url#$size")?.let { return it }
            }
        }
        for (size in SIZE_TIERS.asReversed()) {
            if (size < tier) {
                memory.get("$url#$size")?.let { return it }
            }
        }
        return null
    }

    /**
     * 取图：内存（分档）→ 自建磁盘层 → 网络（回填两层）。
     * maxPixelSize 为解码目标长边像素，按 SIZE_TIERS 向上取档解码。
     */
    suspend fun load(url: String, maxPixelSize: Int = 512): Bitmap? {
        if (url.isBlank()) return null
        val target = tierOf(maxPixelSize.coerceAtMost(1600))
        // 已有够大档直接用；目标档已解过（源图本身小于档位
        // 时位图长边<档位）也直接用，不反复重解码
        memory.get(cacheKey(url, target))?.let { return it }
        cached(url, target)?.let {
            if (maxOf(it.width, it.height) >= target) return it
        }
        if (isNegativelyCached(url)) {
            // 冷却期内不重试：有已缓存图（哪怕小档）先用它
            return cached(url, target)
        }
        val key = cacheKey(url, target)
        val deferred = inFlight.computeIfAbsent(key) {
            scope.async { loadUncached(url, key, target) }
        }
        return try {
            deferred.await()
        } finally {
            inFlight.remove(key, deferred)
        }
    }

    private fun isNegativelyCached(url: String): Boolean {
        val deadline = negativeCache[url] ?: return false
        if (System.nanoTime() < deadline) return true
        negativeCache.remove(url, deadline)
        return false
    }

    private fun markLoadFailed(url: String) {
        if (negativeCache.size >= NEGATIVE_CACHE_LIMIT) {
            val now = System.nanoTime()
            negativeCache.entries.removeIf { it.value <= now }
            if (negativeCache.size >= NEGATIVE_CACHE_LIMIT) {
                // 全是未过期条目时淘汰最早到期的一条
                negativeCache.entries.minByOrNull { it.value }
                    ?.let { negativeCache.remove(it.key, it.value) }
            }
        }
        negativeCache[url] = System.nanoTime() + NEGATIVE_CACHE_NANOS
    }

    private suspend fun loadUncached(
        url: String,
        key: String,
        maxPixelSize: Int,
    ): Bitmap? {
        // 大图失败回退已缓存小图，详情海报不长期灰占位
        val fallback = cached(url, maxPixelSize)
        return try {
            // 磁盘坏数据（错误页/截断图）解码失败必须删掉重下，
            // 旧逻辑先落盘后解码，坏文件永久命中、封面永远灰
            var bytes = diskData(url)
            var fromDisk = bytes != null
            var bitmap: Bitmap? = null
            var downgraded = false
            for (attempt in 0..1) {
                if (bytes == null) {
                    if (attempt > 0) delay(600)
                    bytes = downloadSemaphore.withPermit { download(url) }
                    fromDisk = false
                }
                val data = bytes ?: continue
                bitmap = decodeSemaphore.withPermit {
                    downsampled(data, maxPixelSize)
                }
                if (bitmap == null && maxPixelSize > 512) {
                    // 大图档解码失败降到小图档再试
                    bitmap = decodeSemaphore.withPermit {
                        downsampled(data, 512)
                    }
                    downgraded = bitmap != null
                }
                if (bitmap != null) {
                    // 解码验过才落盘，坏数据不进磁盘缓存
                    if (!fromDisk) storeDiskData(url, data)
                    break
                }
                if (fromDisk) {
                    diskFile(url)?.let { runCatching { it.delete() } }
                }
                bytes = null
            }
            val result = bitmap
            if (result == null) {
                markLoadFailed(url)
                return fallback
            }
            negativeCache.remove(url)
            // 降档成功的小图存 512 档键，不冒充大图键
            val resultKey = if (downgraded) {
                cacheKey(url, 512)
            } else {
                key
            }
            memory.put(resultKey, result)
            result
        } catch (e: kotlinx.coroutines.CancellationException) {
            throw e
        } catch (e: Exception) {
            markLoadFailed(url)
            fallback
        }
    }

    /**
     * 预取：可见区外的封面先入缓存，快滑时不再白格等网络。
     * 全局去重 + 队列封顶（prefetchLimit*2，含执行中）；
     * 已缓存、在途（含大图档）、负缓存冷却中的一律跳过；
     * 并发全局封顶 6 路（低端 3）。
     */
    fun prefetch(urls: List<String>, maxPixelSize: Int = 384) {
        val admitted = synchronized(prefetchLock) {
            val room = (prefetchLimit * 2 - prefetchQueued.size)
                .coerceAtLeast(0)
            if (room == 0) {
                emptyList()
            } else {
                urls.asSequence()
                    .filter { it.isNotBlank() }
                    .distinct()
                    .filter {
                        // 已有小档也要预取补目标档，不只看有没有图
                        val hit = cached(it, maxPixelSize)
                        hit == null || maxOf(hit.width, hit.height) <
                            tierOf(maxPixelSize)
                    }
                    .filter {
                        !inFlight.containsKey(cacheKey(it, maxPixelSize))
                    }
                    .filter { !isNegativelyCached(it) }
                    .filter { it !in prefetchQueued }
                    .take(minOf(prefetchLimit, room))
                    .toList()
                    .also { prefetchQueued.addAll(it) }
            }
        }
        admitted.forEach { url ->
            scope.launch {
                try {
                    prefetchSemaphore.withPermit {
                        // 排队期间可能已被可见加载缓存/在途/判坏，
                        // 执行前复查，不重复占下载与解码名额
                        val hit = cached(url, maxPixelSize)
                        if ((hit == null ||
                            maxOf(hit.width, hit.height) <
                            tierOf(maxPixelSize)) &&
                            !inFlight.containsKey(
                                cacheKey(url, maxPixelSize),
                            ) &&
                            !isNegativelyCached(url)
                        ) {
                            load(url, maxPixelSize)
                        }
                    }
                } finally {
                    prefetchQueued.remove(url)
                }
            }
        }
    }

    /** 清空缓存（「清理缓存」调用）：内存 + 自建磁盘层一并清。 */
    fun clear() {
        memory.evictAll()
        negativeCache.clear()
        val dir = diskDir ?: return
        scope.launch { runCatching { dir.deleteRecursively() } }
    }

    // MARK: - 磁盘层

    /** 键 = URL 的 FNV-1a 64 位哈希 + 长度，同 URL 恒同文件（同 iOS）。 */
    private fun diskFile(url: String): File? {
        val dir = diskDir ?: return null
        var hash = 0xcbf29ce484222325uL
        for (byte in url.toByteArray(Charsets.UTF_8)) {
            hash = hash xor (byte.toInt() and 0xFF).toULong()
            hash *= 0x100000001b3uL
        }
        val hex = hash.toString(16).padStart(16, '0')
        return File(dir, "$hex-${url.length}")
    }

    private fun diskData(url: String): ByteArray? {
        val file = diskFile(url) ?: return null
        if (!file.isFile) return null
        if (file.length() > MAX_IMAGE_BYTES) {
            // 旧上限时代落盘的超限图：删掉释放空间，否则
            // 每次负缓存过期都白走一遍磁盘+网络
            runCatching { file.delete() }
            return null
        }
        // 命中刷新修改时间供淘汰排序，但只在距上次刷新超过一天时写
        // 元数据（整页封面滚动命中即整页写纯浪费 IO，同 iOS）
        if (System.currentTimeMillis() - file.lastModified() > 86_400_000L) {
            runCatching { file.setLastModified(System.currentTimeMillis()) }
        }
        return runCatching { file.readBytes() }.getOrNull()
    }

    private fun storeDiskData(url: String, data: ByteArray) {
        val file = diskFile(url) ?: return
        runCatching {
            val dir = file.parentFile ?: return
            if (!dir.exists()) dir.mkdirs()
            // tmp 名带 UUID 唯一：大小档同 URL 并发落盘时共用
            // 同一 tmp 会互相截断/抢改名，坏图进磁盘缓存
            val tmp = File(dir, "${file.name}.${UUID.randomUUID()}.tmp")
            try {
                tmp.writeBytes(data)
                if (!tmp.renameTo(file)) {
                    // 目标已存在等原因改名失败：删目标再改名；
                    // 仍失败放弃本次落盘（下次重下），绝不直接
                    // writeBytes 截断并发读者正在读的文件
                    file.delete()
                    if (!tmp.renameTo(file)) tmp.delete()
                }
            } finally {
                if (tmp.exists()) tmp.delete()
            }
        }
        // 此前只在 init 清扫，长时间刷封面磁盘层可远超
        // 200MB 上限；每落 64 张后台清扫一次。
        if (storesSinceTrim.incrementAndGet() >= 64) {
            storesSinceTrim.set(0)
            scope.launch { trimDiskCache() }
        }
    }

    /** 磁盘层上限约 200MB：超出时按修改时间删最旧（启动后台跑）。 */
    private fun trimDiskCache() {
        if (!trimming.compareAndSet(false, true)) return
        try {
            // 清扫是后台维护活，任何异常都不许冒泡闪退
            runCatching {
                val dir = diskDir ?: return@runCatching
                val all = dir.listFiles()?.filter { it.isFile }
                    ?: return@runCatching
                // 正在写的唯一 tmp 不计入上限也不删；超过 1 小时的
                // 孤儿 tmp（进程被杀残留）顺手清掉
                val now = System.currentTimeMillis()
                // 先把修改时间/大小快照进值再排序：比较器现读
                // lastModified 时，并发命中刷新 mtime、落盘改文件
                // 会让排序键中途变化，TimSort 抛「Comparison method
                // violates its general contract」未捕获直接闪退
                // （日记#378 TV 实证；对齐 iOS 先快照口径）
                val entries = all.mapNotNull { file ->
                    val modified = file.lastModified()
                    if (file.name.endsWith(".tmp")) {
                        if (now - modified > 3_600_000L) {
                            runCatching { file.delete() }
                        }
                        null
                    } else {
                        Triple(file, modified, file.length())
                    }
                }
                var total = entries.sumOf { it.third }
                if (total <= diskLimitBytes) return@runCatching
                for ((file, _, size) in entries.sortedBy { it.second }) {
                    if (total <= diskLimitBytes) break
                    if (file.delete()) total -= size
                }
            }
        } finally {
            trimming.set(false)
        }
    }

    // MARK: - 网络与解码

    private fun download(url: String): ByteArray? {
        if (url.startsWith("http://")) {
            downloadOnce("https://" + url.removePrefix("http://"))
                ?.let { return it }
        }
        return downloadOnce(url)
    }

    private fun downloadOnce(url: String): ByteArray? = runCatching {
        val conn = URL(url).openConnection() as HttpURLConnection
        conn.connectTimeout = 5000
        conn.readTimeout = 8000
        conn.setRequestProperty(
            "Accept", "image/webp,image/avif,image/*,*/*;q=0.8",
        )
        // 图床防盗链：带同站 Referer 提高命中率
        runCatching {
            val u = URL(url)
            conn.setRequestProperty(
                "Referer", u.protocol + "://" + u.host + "/",
            )
        }
        conn.instanceFollowRedirects = true
        // 部分图床拒绝 Java 默认 UA；用浏览器 UA 与 iOS URLSession 行为接近
        conn.setRequestProperty(
            "User-Agent",
            "Mozilla/5.0 (Linux; Android) AppleWebKit/537.36 " +
                "(KHTML, like Gecko) Chrome/120.0 Mobile Safari/537.36",
        )
        try {
            if (conn.responseCode !in 200..299) return@runCatching null
            if (conn.contentLengthLong > MAX_IMAGE_BYTES) {
                return@runCatching null
            }
            conn.inputStream.use { input ->
                val out = java.io.ByteArrayOutputStream()
                val buffer = ByteArray(64 * 1024)
                var total = 0
                while (true) {
                    val read = input.read(buffer)
                    if (read < 0) break
                    total += read
                    if (total > MAX_IMAGE_BYTES) {
                        return@runCatching null
                    }
                    out.write(buffer, 0, read)
                }
                out.toByteArray()
            }
        } finally {
            conn.disconnect()
        }
    }.getOrNull()

    /** 降采样解码：先 inSampleSize 粗降，再精确缩到目标长边，不把原图全尺寸搬进内存。 */
    private fun downsampled(data: ByteArray, maxPixelSize: Int): Bitmap? {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(data, 0, data.size, bounds)
        if (bounds.outWidth <= 0 || bounds.outHeight <= 0) {
            // 尺寸都读不出的数据不全尺寸硬解（可能 OOM），放弃
            return null
        }
        var sample = 1
        var width = bounds.outWidth
        var height = bounds.outHeight
        while (maxOf(width, height) / 2 >= maxPixelSize) {
            width /= 2
            height /= 2
            sample *= 2
        }
        val options = BitmapFactory.Options().apply {
            inSampleSize = sample
            if (maxPixelSize <= 512) {
                inPreferredConfig = Bitmap.Config.RGB_565
            }
        }
        val bitmap = BitmapFactory.decodeByteArray(data, 0, data.size, options)
            ?: return null
        val longest = maxOf(bitmap.width, bitmap.height)
        if (longest <= maxPixelSize * 13 / 10) return bitmap
        val scale = maxPixelSize.toFloat() / longest
        val scaled = Bitmap.createScaledBitmap(
            bitmap,
            (bitmap.width * scale).toInt().coerceAtLeast(1),
            (bitmap.height * scale).toInt().coerceAtLeast(1),
            true,
        )
        if (scaled !== bitmap) bitmap.recycle()
        return scaled
    }
}
