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
import java.util.concurrent.atomic.AtomicInteger
import kotlinx.coroutines.sync.withPermit
import java.io.File
import java.net.HttpURLConnection
import java.net.URL
import java.util.concurrent.ConcurrentHashMap

/**
 * 封面加载器（对齐 iOS CoverLoader.swift 的 CoverImageCache）：
 * 内存 LRU（64MB）+ 自建磁盘层（cacheDir/cover-cache，上限约 200MB，
 * 按最久未用淘汰）+ 按目标像素降采样解码 + 同一 URL 在途请求合并 +
 * 预取（并发封顶 12 路）。磁盘层不看图床缓存头（no-store 的封面重开
 * App 也不重下）。「清理缓存」连本层一并清（AppState.clearCache 调用
 * clear()，且 cacheDir 本就被整目录清）。
 *
 * 键只用 URL（与 iOS 一致）：先按小尺寸入缓存的图，后续大尺寸请求
 * 直接命中同一张（推荐流传 720、网格传 512，取先到者）。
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
    @Volatile private var prefetchLimit = 24
    @Volatile private var prefetchConcurrency = PREFETCH_CONCURRENCY
    // 单图下载/落盘封顶：封面正常几百 KB，超限多半是
    // 图床返回了原图/错误页，无界 readBytes 会 OOM。
    private const val MAX_IMAGE_BYTES = 12 shl 20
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

    @Volatile
    private var diskDir: File? = null

    @Volatile
    private var downloadSemaphore = Semaphore(DOWNLOAD_CONCURRENCY)
    // 解码是 CPU 活：与下载分开封顶 3 路（低端 2），
    // TV 聚焦连切 hero 时不再多路 1080 解码同时抢核卡界面
    @Volatile
    private var decodeSemaphore = Semaphore(3)
    private val storesSinceTrim = AtomicInteger(0)

    /** App 启动时调一次：定磁盘目录 + 后台清扫超限（对齐 iOS init）。 */
    fun init(context: Context) {
        if (diskDir != null) return
        if (LowEndTier.isLowEnd(context)) {
            diskLimitBytes = 60L shl 20
            prefetchLimit = 12
            prefetchConcurrency = 3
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

    /** 内存命中同步取（命中时调用方不淡入，避免滚动复用反复闪烁）。 */
    private fun cacheKey(url: String, maxPixelSize: Int): String =
        if (maxPixelSize > 512) "$url#big" else url

    fun cached(url: String): Bitmap? =
        if (url.isBlank()) null
        else memory.get("$url#big") ?: memory.get(url)

    /**
     * 取图：内存 → 自建磁盘层 → 网络（回填两层）。
     * maxPixelSize 为解码目标长边像素（网格 512 / 推荐流 720，同 iOS）。
     */
    suspend fun load(url: String, maxPixelSize: Int = 512): Bitmap? {
        if (url.isBlank()) return null
        // 261: 命中小图不满足目标长边时继续走磁盘重解码
        // 升级（旧版网格 512 入缓存后 feed 720 恒糊）
        // TV hero 上限 960：1080p 屏海报占半屏足够，
        // 再大只多解码/GPU 上传成本（聚焦连切卡顿源）
        val target = maxPixelSize.coerceAtMost(960)
        val key = cacheKey(url, target)
        memory.get(key)?.let {
            // 大图键只由大图请求写入，命中即已是该档最好结果
            // （源图本身小于目标时不反复重解码）
            if (key != url || maxOf(it.width, it.height) >= target) {
                return it
            }
        }
        val deferred = inFlight.computeIfAbsent(key) {
            scope.async { loadUncached(url, key, target) }
        }
        return try {
            deferred.await()
        } finally {
            inFlight.remove(key, deferred)
        }
    }

    private suspend fun loadUncached(
        url: String,
        key: String,
        maxPixelSize: Int,
    ): Bitmap? {
        // 大图失败回退已缓存小图，详情海报不长期灰占位
        val fallback = memory.get(url) ?: memory.get("$url#big")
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
            val result = bitmap ?: return fallback
            // 降档成功的小图存小图键，不冒充大图键
            val resultKey = if (downgraded) {
                url
            } else {
                key
            }
            memory.put(resultKey, result)
            result
        } catch (e: kotlinx.coroutines.CancellationException) {
            throw e
        } catch (e: Exception) {
            fallback
        }
    }

    /**
     * 预取：可见区外的封面先入缓存，快滑时不再白格等网络。
     * 去重 + 只取未缓存的；并发封顶 12 路（对齐 iOS prefetch）。
     */
    fun prefetch(urls: List<String>) {
        val pending = urls.filter { it.isNotBlank() }
            .distinct()
            .filter { cached(it) == null }
            .take(prefetchLimit)
        if (pending.isEmpty()) return
        scope.launch {
            val semaphore = Semaphore(prefetchConcurrency)
            pending.forEach { url ->
                launch {
                    semaphore.withPermit { load(url, 384) }
                }
            }
        }
    }

    /** 清空缓存（「清理缓存」调用）：内存 + 自建磁盘层一并清。 */
    fun clear() {
        memory.evictAll()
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
        if (!file.isFile || file.length() > MAX_IMAGE_BYTES) {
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
            val tmp = File(dir, file.name + ".tmp")
            tmp.writeBytes(data)
            if (!tmp.renameTo(file)) {
                file.writeBytes(data)
                tmp.delete()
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
        val dir = diskDir ?: return
        val files = dir.listFiles()?.filter { it.isFile } ?: return
        var total = files.sumOf { it.length() }
        if (total <= diskLimitBytes) return
        for (file in files.sortedBy { it.lastModified() }) {
            if (total <= diskLimitBytes) break
            val size = file.length()
            if (file.delete()) total -= size
        }
    }

    // MARK: - 网络与解码

    private fun download(url: String): ByteArray? = runCatching {
        val conn = URL(url).openConnection() as HttpURLConnection
        conn.connectTimeout = 8000
        conn.readTimeout = 8000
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
