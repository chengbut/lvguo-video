package com.lvguo.video.data

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.provider.Settings
import androidx.core.content.FileProvider
import org.json.JSONObject
import java.io.BufferedOutputStream
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.net.ConnectException
import java.net.HttpURLConnection
import java.net.SocketTimeoutException
import java.net.URL
import java.net.UnknownHostException
import java.security.MessageDigest
import java.util.concurrent.Callable
import java.util.concurrent.Executors
import java.util.Collections
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong
import java.util.zip.ZipFile
import kotlin.random.Random

/**
 * 自动更新的下载与安装（用户定：自动下载，下载完一键
 * 安装）。下载走全局代理设置（ProxySettings.openHttp，
 * 同 UpdateChecker 口径），不按 WiFi 拦截。GitHub 资产
 * 地址会 302 跳到 *.githubusercontent.com 的签名地址，
 * HttpURLConnection 默认只跟同协议跳转且代理下行为不
 * 一，这里关掉自动跟随、手动跟随并逐跳校验主机：
 * 起点必须是本仓库 releases/download（UpdateChecker
 * 已校验），跳转只许 https 的 github.com /
 * *.githubusercontent.com / 当前镜像主机。
 *
 * 线路：直连 + 公共镜像（清单与 UpdateChecker 共用
 * [UpdateChecker.MIRROR_PREFIXES]，防两处漂移）。下载前
 * 并行轻探每条线路（Range: bytes=0-0，只取响应头），
 * 有效线路按延迟排序、上次成功的线路优先；探活失败的
 * 线路排在后面串行兜底（探活被拦不等于整包下不了）。
 * 每条线路瞬时失败重试 2 次（退避 + 抖动，尊重
 * Retry-After 且封顶）；卡顿（窗口吞吐过低）立即换
 * 线路、.part 带走续传。
 *
 * 完整性 fail-closed：资产必须同时带 size 与 sha256
 * digest，缺一拒绝下载（回退浏览器）；落盘后大小、
 * 哈希、APK 包名与 versionName（对 tag）全过才改名
 * 成正式 .apk，安装前再验一遍。断点续传的 .part 由
 * 旁路元数据（.part.meta）绑定资产 url/size/sha256
 * 与 ETag/Last-Modified，续传带 If-Range；206 严格
 * 校验 Content-Range，416 先验完整 .part，流式写入
 * 封顶资产大小，短读判失败续传重试。取消/失败保留
 * .part，下次断点续传。
 *
 * 落盘在应用专属目录 updates/（external-files 或
 * filesDir，file_paths.xml 两档都已覆盖，FileProvider
 * 可分享）。同版本已下好且校验通过的文件直接复用。
 *
 * 安装只能走系统安装器一键确认（非系统应用无法静默
 * 安装），需 REQUEST_INSTALL_PACKAGES + 用户在系统
 * 设置里允许本应用「安装未知应用」。
 */
object UpdateDownloader {

    sealed class DownloadResult {
        data class Success(val file: File) : DownloadResult()
        data class Failed(val message: String) : DownloadResult()
        object Cancelled : DownloadResult()
        /** 另一控制器正在下同一更新：不是失败，调用方应跟随进度。 */
        object Busy : DownloadResult()
    }

    private const val MAX_REDIRECTS = 5
    private const val BUFFER_BYTES = 256 * 1024
    private const val MAX_RETRIES_PER_ROUTE = 2
    private const val RETRY_AFTER_CAP_MS = 30_000L
    private const val PROBE_TIMEOUT_MS = 4_000L
    // 427 用户网速不慢、慢在链路：探活只读 128KiB
    // 估吞吐（旧 512KiB×6 线白下 3MiB 还抢带宽），
    // 12 连接破镜像单连接限速。
    private const val PROBE_BYTES = 512L * 1024
    private const val PARALLEL_WORKERS = 8
    private const val PARALLEL_MIN_BYTES = 8L * 1024 * 1024
    // 281 尾部优化：小块队列谁空闲谁领下一块，尾部
    // 最慢只拖一块。427 块放大到 2MiB：旧 1MiB×40 块
    // 每块重走镜像跳转+TLS 建连且 disconnect 不复用，
    // 建连开销吃掉大半时间；2MiB 减半建连、尾部仍小，
    // 慢连接窗口吞吐过低立即断开换线路续传（抢占）。
    private const val PARALLEL_CHUNK_BYTES = 1L * 1024 * 1024
    private const val SEG_STALL_WINDOW_MS = 4_000L
    private const val SEG_STALL_MIN_BYTES = 128L * 1024
    // 卡顿窗口：10 秒内新到字节不足此数即换线路
    private const val STALL_WINDOW_MS = 10_000L
    private const val STALL_MIN_BYTES = 192L * 1024
    private const val PROGRESS_THROTTLE_MS = 250L
    private const val PREFS = "app_update"
    private const val KEY_LAST_ROUTE = "lastUpdateRoute"

    /**
     * 一条下载线路：prefix 为空是直连，否则是 gh-proxy
     * 前缀（拼在 GitHub 资产地址前）；directUrl 非空时
     * 直接下这个地址（Enzonic 镜像稳定直链，不拼前缀）。
     */
    private data class Route(
        val prefix: String,
        val label: String,
        val directUrl: String? = null,
        /** 内测直链鉴权（只发给账号端点主机）。 */
        val authToken: String? = null,
    )

    /** 探活排序结果：routes 已按估时升序，scores 为估时毫秒。 */
    private data class RankedRoutes(
        val routes: List<Route>,
        val scores: Map<Route, Long>,
    )

    // 可用镜像优先、直连垫底兜底：用户网络直连 GitHub
    // 常超时，探活全失败走串行兜底时不该先在直连上
    // 耗满超时再轮到镜像（探活有效线路仍按实测排序）。
    private fun allRoutes(): List<Route> =
        UpdateChecker.MIRROR_PREFIXES.map { prefix ->
            Route(
                prefix,
                "镜像 " + prefix.removePrefix("https://")
                    .removeSuffix("/"),
            )
        } + Route("", "直连 GitHub")

    /** 失败分类：给用户看的人话摘要按类归纳，不堆原始异常。 */
    private enum class ErrorKind(val human: String) {
        RATE_LIMITED("被限流"),
        TIMEOUT("连接超时"),
        CONNECT("连不上下载服务器"),
        NETWORK("网络中断"),
        STALL("下载速度过慢"),
        SERVER("服务器出错"),
        NOT_FOUND("安装包不存在"),
        REJECTED("下载地址被拒绝"),
        WRONG_FILE("服务器返回的文件不对"),
        INCOMPLETE("下载不完整"),
        VERIFY("安装包校验不通过"),
        UNKNOWN("网络错误"),
    }

    private class DownloadException(
        val kind: ErrorKind,
        message: String,
        /** 同线路可重试（退避后）。 */
        val retryable: Boolean = false,
        /** 优先换线路；已是最后一条且 retryable 时才同线路重试。 */
        val preferSwitch: Boolean = false,
        val retryAfterMs: Long? = null,
    ) : Exception(message)

    private data class RouteError(
        val label: String,
        val kind: ErrorKind,
        val detail: String,
    )

    /** .part 旁路元数据：把半成品绑定到具体资产与实体版本。 */
    private data class PartMeta(
        val url: String,
        val size: Long,
        val sha256: String,
        val etag: String? = null,
        val lastModified: String? = null,
    )

    // 进程内单飞锁：启动流程与「我的」/诊断各有一份控制器，
    // 防两边同时下同一 .part 互相写坏
    private val downloadLock = Any()
    private var activeDownloadUrl: String? = null
    @Volatile var activeDownloaded: Long = 0L; private set
    @Volatile var activeTotal: Long = -1L; private set
    val isDownloading: Boolean get() = synchronized(downloadLock) { activeDownloadUrl != null }

    /** 更新包目录：应用专属外部目录优先，无则内部 filesDir。 */
    private fun updatesDir(context: Context): File {
        val appContext = context.applicationContext
        val base = appContext.getExternalFilesDir(null)
            ?: appContext.filesDir
        return File(base, "updates").apply { mkdirs() }
    }

    /** 资产名清洗成安全文件名（去路径分隔符，强制 .apk 结尾）。 */
    private fun targetFile(
        context: Context,
        asset: UpdateChecker.Asset,
    ): File {
        val safeName = asset.name
            .substringAfterLast('/')
            .substringAfterLast('\\')
            .replace(Regex("[^A-Za-z0-9._-]"), "_")
            .ifBlank { "lvguo-update.apk" }
        val name = if (safeName.lowercase().endsWith(".apk")) {
            safeName
        } else {
            "$safeName.apk"
        }
        return File(updatesDir(context), name)
    }

    private fun partFile(target: File): File =
        File(target.parentFile, target.name + ".part")

    private fun metaFile(part: File): File =
        File(part.parentFile, part.name + ".meta")

    private fun deletePart(part: File) {
        runCatching { part.delete() }
        runCatching { metaFile(part).delete() }
        deleteSegments(part)
    }

    private fun segmentFile(part: File, index: Int): File =
        File(part.parentFile, part.name + ".seg" + index)

    private fun segmentMetaFile(part: File): File =
        File(part.parentFile, part.name + ".segmeta")

    private fun deleteSegments(part: File) {
        // 281 小块数不定（约 39 块），按前缀扫删全部
        // .segN 与 .segmeta，不再只删前 8 个。
        runCatching {
            part.parentFile?.listFiles()?.forEach { file ->
                if (file.name.startsWith(part.name + ".seg")) {
                    runCatching { file.delete() }
                }
            }
        }
        for (i in 0 until PARALLEL_WORKERS) {
            runCatching { segmentFile(part, i).delete() }
        }
        runCatching { segmentMetaFile(part).delete() }
    }

    private fun readMeta(part: File): PartMeta? {
        val file = metaFile(part)
        if (!file.isFile) return null
        return runCatching {
            val json = JSONObject(file.readText())
            PartMeta(
                url = json.optString("url"),
                size = json.optLong("size", -1L),
                sha256 = json.optString("sha256"),
                etag = json.optString("etag").ifBlank { null },
                lastModified = json.optString("lastModified")
                    .ifBlank { null },
            )
        }.getOrNull()
    }

    private fun writeMeta(part: File, meta: PartMeta) {
        runCatching {
            val json = JSONObject()
                .put("url", meta.url)
                .put("size", meta.size)
                .put("sha256", meta.sha256)
                .put("etag", meta.etag ?: "")
                .put("lastModified", meta.lastModified ?: "")
            val tmp = File(part.parentFile, part.name + ".meta.tmp")
            tmp.writeText(json.toString())
            if (!tmp.renameTo(metaFile(part))) {
                tmp.copyTo(metaFile(part), overwrite = true)
                tmp.delete()
            }
        }
    }

    /** 元数据与当前资产是否同源（url/size/sha 三绑定）。 */
    private fun metaMatches(
        meta: PartMeta?,
        asset: UpdateChecker.Asset,
    ): Boolean = meta != null &&
        meta.url == asset.downloadUrl &&
        meta.size == asset.size &&
        meta.sha256 == asset.sha256

    /**
     * 已下载且校验通过的同版本安装包（调用方放 IO 线程，
     * 要读文件算哈希）；没有或校验不过返回 null（坏文件
     * 顺手删掉，避免下次误用）。
     */
    fun downloadedFile(
        context: Context,
        update: UpdateChecker.Update,
    ): File? {
        val asset = update.asset ?: return null
        val file = targetFile(context, asset)
        if (!file.isFile) return null
        if (verify(context, update, file)) return file
        runCatching { file.delete() }
        return null
    }

    /** 可续传的已下字节（界面初始进度用）；绑定不符为 0。 */
    fun partialBytes(
        context: Context,
        update: UpdateChecker.Update,
    ): Long {
        val asset = update.asset ?: return 0L
        val part = partFile(targetFile(context, asset))
        if (!part.isFile || !metaMatches(readMeta(part), asset)) {
            return 0L
        }
        var total = part.length()
        val segMeta = runCatching {
            JSONObject(segmentMetaFile(part).readText())
        }.getOrNull()
        if (segMeta != null &&
            segMeta.optString("sha256") == asset.sha256 &&
            segMeta.optLong("start", -1L) == total
        ) {
            val count = segMeta.optInt("count", PARALLEL_WORKERS)
                .coerceIn(0, 4096)
            for (i in 0 until count) {
                val seg = segmentFile(part, i)
                if (seg.isFile) total += seg.length()
            }
        }
        return total.coerceIn(0L, asset.size)
    }

    /**
     * fail-closed 全校验：资产 size 与 sha256 必须齐备且
     * 文件大小/哈希相等，APK 包名须为本应用、versionName
     * 须与 tag 版本一致（+build 后缀两边都有时也要相等）。
     */
    private fun verify(
        context: Context,
        update: UpdateChecker.Update,
        file: File,
    ): Boolean {
        val asset = update.asset ?: return false
        if (asset.size <= 0 || asset.sha256 == null) return false
        if (!file.isFile || file.length() != asset.size) {
            return false
        }
        val hashOk = runCatching {
            AppData.sha256Hex(file) == asset.sha256
        }.getOrDefault(false)
        if (!hashOk) return false
        return apkMatchesTag(context, update, file)
    }

    private fun apkMatchesTag(
        context: Context,
        update: UpdateChecker.Update,
        file: File,
    ): Boolean {
        val version = update.version
        val appContext = context.applicationContext
        val info = runCatching {
            @Suppress("DEPRECATION")
            appContext.packageManager
                .getPackageArchiveInfo(file.absolutePath, 0)
        }.getOrNull() ?: return false
        if (info.packageName != appContext.packageName) {
            return false
        }
        // versionCode 不许倒退：同 versionName 换包靠它递增
        // （252→253），资产若是旧包/降级包直接拒绝，
        // 不等系统安装器报错才发现。
        val archiveCode = if (android.os.Build.VERSION.SDK_INT >= 28) {
            info.longVersionCode
        } else {
            @Suppress("DEPRECATION") info.versionCode.toLong()
        }
        val installedCode = runCatching {
            val installed = appContext.packageManager
                .getPackageInfo(appContext.packageName, 0)
            if (android.os.Build.VERSION.SDK_INT >= 28) {
                installed.longVersionCode
            } else {
                @Suppress("DEPRECATION")
                installed.versionCode.toLong()
            }
        }.getOrDefault(0L)
        // 内测包 build 必须与清单一致；回滚正式版
        // 显式放行降级（系统安装器仍可能拦截，界面
        // 已明示卸载重装），其余降级一律拒绝
        if (update.isBeta && update.build > 0 &&
            archiveCode != update.build
        ) {
            return false
        }
        if (archiveCode < installedCode && !update.isRollback) {
            return false
        }
        val apkVersion = info.versionName ?: return false
        val expected = UpdateChecker.parseVersion(version)
            ?: return false
        val actual = UpdateChecker.parseVersion(apkVersion)
            ?: return false
        if (expected.take(3) != actual.take(3)) return false
        // +build 后缀：两边都带时必须相等，只一边带可接受
        if (expected[3] > 0 && actual[3] > 0 &&
            expected[3] != actual[3]
        ) {
            return false
        }
        // TV 形态额外验归档确有 LEANBACK_LAUNCHER 入口：
        // 发布资产拷反/传错成手机包时，包名版本都对得上，
        // 装上却丢 TV 桌面入口且不自知，必须在拉安装器前拦。
        if (UpdateChecker.isTvFormFactor(context) &&
            !apkHasLeanbackLauncher(file)
        ) {
            return false
        }
        return true
    }

    /**
     * 归档 AndroidManifest.xml 是否含 LEANBACK_LAUNCHER
     * category。PackageManager 归档 API 不暴露 intent-filter，
     * 直接读 APK 内二进制清单的字符串池：category 名以
     * UTF-16LE 或 UTF-8 存于 string pool，任一命中即有。
     * 读不到/解析失败一律 false（fail-closed）。
     */
    private fun apkHasLeanbackLauncher(file: File): Boolean =
        runCatching {
            ZipFile(file).use { zip ->
                val entry = zip.getEntry("AndroidManifest.xml")
                    ?: return@runCatching false
                val bytes = zip.getInputStream(entry).use {
                    it.readBytes()
                }
                val needle = "android.intent.category." +
                    "LEANBACK_LAUNCHER"
                containsBytes(
                    bytes,
                    needle.toByteArray(Charsets.UTF_16LE),
                ) || containsBytes(
                    bytes,
                    needle.toByteArray(Charsets.UTF_8),
                )
            }
        }.getOrDefault(false)

    private fun containsBytes(
        haystack: ByteArray,
        needle: ByteArray,
    ): Boolean {
        if (needle.isEmpty() || needle.size > haystack.size) {
            return false
        }
        outer@ for (i in 0..haystack.size - needle.size) {
            for (j in needle.indices) {
                if (haystack[i + j] != needle[j]) continue@outer
            }
            return true
        }
        return false
    }


    /**
     * 同步下载（调用方放 IO 线程）。onProgress(已下字节,
     * 总字节) 在下载线程回调：续传起点先回调一次，之后
     * 按 250ms/百分比变化节流。isCancelled 每块检查，
     * 取消保留 .part 供下次续传。
     */
    fun download(
        context: Context,
        update: UpdateChecker.Update,
        isCancelled: () -> Boolean = { false },
        onProgress: (downloaded: Long, total: Long) -> Unit =
            { _, _ -> },
    ): DownloadResult {
        var update = update
        if (update.isBeta) {
            // 签名直链短时有效：下载前刷新，同 build
            // 才下，失效就让用户重新检查，不下旧链
            update = UpdateChecker.refreshBetaUpdate(
                context, update.build,
            ) ?: return DownloadResult.Failed(
                "内测包链接已失效，请重新检查更新",
            )
        }
        val asset = update.asset
            ?: return DownloadResult.Failed(
                "发布里没有适合本设备的安装包",
            )
        if (!UpdateChecker.isTrustedDownloadUrl(
                asset.downloadUrl,
            )
        ) {
            return DownloadResult.Failed(
                "安装包地址不属于本项目，已拒绝下载",
            )
        }
        if (asset.size <= 0 || asset.sha256 == null) {
            // fail-closed：没有完整校验数据不自动下载
            return DownloadResult.Failed(
                "发布信息缺少安装包大小或校验值，" +
                    "已拒绝自动下载。可点「浏览器下载」手动下载安装。",
            )
        }
        DiaryStore.add(
            "更新下载开始：${update.version} ${asset.name}" +
                " size=${asset.size}" +
                " digest=${asset.sha256?.take(12)}",
        )
        runCatching { downloadedFile(context, update) }.getOrNull()?.let { existing ->
            runCatching { onProgress(existing.length(), existing.length()) }
            DiaryStore.add("更新下载：复用已下好校验通过的包")
            return DownloadResult.Success(existing)
        }
        synchronized(downloadLock) {
            if (activeDownloadUrl != null) {
                return DownloadResult.Busy
            }
            activeDownloaded = runCatching { partialBytes(context, update) }.getOrDefault(0L)
            activeTotal = asset.size
            activeDownloadUrl = asset.downloadUrl
        }
        try {
            val locked = downloadLocked(
                context, update, asset, isCancelled,
                onProgress = { d, t ->
                    activeDownloaded = d; activeTotal = t
                    runCatching { onProgress(d, t) }
                },
            )
            when (locked) {
                is DownloadResult.Success ->
                    DiaryStore.add("更新下载完成：校验通过可安装")
                is DownloadResult.Failed ->
                    DiaryStore.add("更新下载失败：${locked.message}")
                DownloadResult.Cancelled ->
                    DiaryStore.add("更新下载取消：保留进度")
                DownloadResult.Busy -> Unit
            }
            return locked
        } catch (e: InterruptedException) {
            Thread.currentThread().interrupt()
            return if (isCancelled()) DownloadResult.Cancelled
            else DownloadResult.Failed("下载被中断，已保留进度，点重试可继续")
        } catch (e: Exception) {
            return if (isCancelled()) DownloadResult.Cancelled
            else DownloadResult.Failed("下载更新失败：${e.message ?: "未知错误"}，已保留进度可断点续传")
        } finally {
            synchronized(downloadLock) { activeDownloadUrl = null; activeDownloaded = 0L; activeTotal = -1L }
        }
    }

    private fun downloadLocked(
        context: Context,
        update: UpdateChecker.Update,
        asset: UpdateChecker.Asset,
        isCancelled: () -> Boolean,
        onProgress: (Long, Long) -> Unit,
    ): DownloadResult {
        val target = targetFile(context, asset)
        val part = partFile(target)
        // .part 绑定校验：元数据与资产不符（换版本/换资产/
        // 旧版残留）一律删掉重下，不拿来路不明的半成品续
        if (part.isFile &&
            (!metaMatches(readMeta(part), asset) ||
                part.length() > asset.size)
        ) {
            deletePart(part)
        }
        if (!part.isFile) {
            runCatching { metaFile(part).delete() }
        }
        // 上次已下满但没来得及改名：先验，过了直接用
        if (part.isFile && part.length() == asset.size) {
            if (verify(context, update, part)) {
                onProgress(asset.size, asset.size)
                return finishPart(target, part)
            }
            deletePart(part)
        }
        onProgress(
            if (part.isFile) part.length() else 0L, asset.size,
        )

        // 内测包单线签名直链：带账号鉴权，绝不走
        // gh-proxy/GitHub/镜像等公开线路，失败不回落
        // 公开线（会泄漏/下错包），让用户重新检查
        if (update.isBeta) {
            val token = LvguoSyncClient(context)
                .betaDownloadToken()
            if (token.isEmpty()) {
                return DownloadResult.Failed(
                    "登录已过期，请重新登录后再下载内测包",
                )
            }
            val route = Route(
                "", "内测直链",
                directUrl = asset.downloadUrl,
                authToken = token,
            )
            return try {
                val done = downloadTo(
                    context, update, asset, route, part,
                    isCancelled, onProgress,
                )
                if (!done) {
                    DownloadResult.Cancelled
                } else {
                    onProgress(asset.size, asset.size)
                    finishPart(target, part)
                }
            } catch (e: DownloadException) {
                DownloadResult.Failed(
                    "内测包下载失败（${e.message ?: e.kind.human}），" +
                        "请重新检查更新",
                )
            } catch (e: Exception) {
                DownloadResult.Failed(
                    "内测包下载失败（${e.message ?: "网络错误"}），" +
                        "请重新检查更新",
                )
            }
        }
        // 主线：Enzonic 镜像单线（2026-12-20）。总带宽
        // 约 17Mbps、多线程无增益，所以不进下面的分片
        // 竞速；downloadTo 自带断点续传、卡顿检测与
        // size+sha256+包信息校验，失败/超时/校验不过
        // 就带着 .part 落回原 gh-proxy/GitHub 全套线路
        // （校验不过时 downloadTo 已删坏 .part）。
        val mirrorUrl = asset.mirrorUrl
            ?.takeIf { UpdateChecker.isTrustedMirrorUrl(it) }
        if (mirrorUrl != null) {
            UpdateChecker.wakeEnzonic()
            val mirrorRoute = Route(
                "", "Enzonic 镜像", directUrl = mirrorUrl,
            )
            var mirrorAttempt = 0
            while (true) {
                if (isCancelled()) return DownloadResult.Cancelled
                try {
                    val done = downloadTo(
                        context, update, asset, mirrorRoute, part,
                        isCancelled, onProgress,
                    )
                    if (!done) return DownloadResult.Cancelled
                    DiaryStore.add("更新下载：Enzonic 镜像单线完成")
                    onProgress(asset.size, asset.size)
                    return finishPart(target, part)
                } catch (e: DownloadException) {
                    // 瞬时中断同线续传一次；卡顿/限流/校验
                    // 不过这类 preferSwitch 直接换原线路
                    if (e.retryable && !e.preferSwitch &&
                        mirrorAttempt == 0
                    ) {
                        mirrorAttempt++
                        if (!sleepCancellable(
                                backoffMs(1, e.retryAfterMs),
                                isCancelled,
                            )
                        ) {
                            return DownloadResult.Cancelled
                        }
                        continue
                    }
                    DiaryStore.add(
                        "更新下载：Enzonic 镜像失败（" +
                            (e.message ?: e.kind.human) +
                            "），切原线路续传",
                    )
                    break
                } catch (e: Exception) {
                    DiaryStore.add(
                        "更新下载：Enzonic 镜像失败（" +
                            (e.message ?: "网络错误") +
                            "），切原线路续传",
                    )
                    break
                }
            }
            if (isCancelled()) return DownloadResult.Cancelled
        }
        val ranked = orderRoutes(context, asset, isCancelled)
        val routes = ranked.routes
        if (isCancelled()) return DownloadResult.Cancelled
        // 427 分片并行：12 连接按探活估时加权分到最快
        // 线路、动态领块，破单连接限速且慢线少领块；
        // 失败保留分段续传并回落单线串行。
        if (asset.size - (if (part.isFile) part.length() else 0L) >=
            PARALLEL_MIN_BYTES
        ) {
            val parallel = runCatching {
                downloadParallel(
                    context, update, asset, ranked, part,
                    isCancelled, onProgress,
                )
            }.getOrNull()
            if (parallel == true) {
                rememberRoute(context, routes.first())
                onProgress(asset.size, asset.size)
                return finishPart(target, part)
            }
            if (isCancelled()) return DownloadResult.Cancelled
            // 并行组装后校验不过已删 part；其余失败 part 前缀
            // 未动，串行续传照常可用。
        }
        val errors = mutableListOf<RouteError>()
        for ((routeIndex, route) in routes.withIndex()) {
            val hasMoreRoutes = routeIndex < routes.lastIndex
            var attempt = 0
            while (true) {
                if (isCancelled()) {
                    return DownloadResult.Cancelled
                }
                try {
                    val done = downloadTo(
                        context, update, asset, route, part,
                        isCancelled, onProgress,
                    )
                    if (!done) return DownloadResult.Cancelled
                    rememberRoute(context, route)
                    onProgress(asset.size, asset.size)
                    return finishPart(target, part)
                } catch (e: DownloadException) {
                    if (e.preferSwitch && hasMoreRoutes) {
                        errors += RouteError(
                            route.label, e.kind,
                            e.message ?: e.kind.human,
                        )
                        break
                    }
                    if (!e.retryable ||
                        attempt >= MAX_RETRIES_PER_ROUTE
                    ) {
                        errors += RouteError(
                            route.label, e.kind,
                            e.message ?: e.kind.human,
                        )
                        break
                    }
                    attempt++
                    val waited = sleepCancellable(
                        backoffMs(attempt, e.retryAfterMs),
                        isCancelled,
                    )
                    if (!waited) {
                        return DownloadResult.Cancelled
                    }
                } catch (e: Exception) {
                    errors += RouteError(
                        route.label, ErrorKind.UNKNOWN,
                        e.message ?: "网络错误",
                    )
                    break
                }
            }
        }
        if (isCancelled()) return DownloadResult.Cancelled
        // 所有线路都下满却校验不过（坏包/降级包）：记下
        // digest，自动检查不再反复自动下载同一坏包。
        if (errors.isNotEmpty() &&
            errors.all { it.kind == ErrorKind.VERIFY }
        ) {
            UpdateChecker.recordRejectedAsset(context, update)
        }
        return DownloadResult.Failed(
            failureMessage(errors, part, asset),
        )
    }

    /** .part 改名成正式 .apk 并清旧包；改名失败走拷贝。 */
    private fun finishPart(target: File, part: File): DownloadResult {
        runCatching { target.delete() }
        if (!part.renameTo(target)) {
            val copied = runCatching {
                part.copyTo(target, overwrite = true)
            }.isSuccess
            if (!copied) {
                // 拷贝失败（空间不足等）保留 .part 下次续用，
                // 不抛异常崩调用方
                runCatching { target.delete() }
                return DownloadResult.Failed(
                    "安装包保存失败（存储空间不足？），" +
                        "已保留下载进度，点「重试」可继续",
                )
            }
            runCatching { part.delete() }
        }
        runCatching { metaFile(part).delete() }
        pruneOldApks(target)
        return DownloadResult.Success(target)
    }

    /** 成功后清掉 updates/ 里其它旧版本 .apk/.part/.meta，省空间。 */
    private fun pruneOldApks(keep: File) {
        runCatching {
            keep.parentFile?.listFiles()?.forEach { file ->
                val name = file.name.lowercase()
                if (file.absolutePath != keep.absolutePath &&
                    (name.endsWith(".apk") ||
                        name.endsWith(".part") ||
                        name.endsWith(".meta") ||
                        name.endsWith(".meta.tmp") ||
                        name.contains(".seg"))
                ) {
                    file.delete()
                }
            }
        }
    }

    // ---- 线路选择：探活排序 + 上次成功优先 ----

    private fun lastRoutePrefix(context: Context): String? =
        runCatching {
            context.applicationContext
                .getSharedPreferences(PREFS, Context.MODE_PRIVATE)
                .getString(KEY_LAST_ROUTE, null)
        }.getOrNull()

    private fun rememberRoute(context: Context, route: Route) {
        runCatching {
            context.applicationContext
                .getSharedPreferences(PREFS, Context.MODE_PRIVATE)
                .edit().putString(KEY_LAST_ROUTE, route.prefix)
                .apply()
        }
    }

    /**
     * 并行 Range 0-0 轻探所有线路：206 且 Content-Range
     * 总长等于资产大小（或 200 且 Content-Length 相等）
     * 算有效，按延迟排序；上次成功的有效线路排第一；
     * 探活失败的按原序（上次成功优先）排后面串行兜底。
     */
    private fun orderRoutes(
        context: Context,
        asset: UpdateChecker.Asset,
        isCancelled: () -> Boolean,
    ): RankedRoutes {
        val routes = allRoutes()
        val lastPrefix = lastRoutePrefix(context)
        val fallbackOrder = routes.sortedByDescending {
            it.prefix == lastPrefix
        }
        if (isCancelled()) return RankedRoutes(fallbackOrder, emptyMap())
        val executor = Executors.newFixedThreadPool(routes.size)
        // 427 未探完的连接必须真断开：旧版只 cancel
        // Future，socket 读不响应中断，慢探活继续下
        // 512KiB 与正式下载抢带宽。
        val probeConns = Collections.newSetFromMap(
            java.util.concurrent.ConcurrentHashMap<HttpURLConnection, Boolean>(),
        )
        try {
            val futures = routes.map { route ->
                route to executor.submit(
                    Callable { probeRoute(asset, route, probeConns) },
                )
            }
            // 等全部探完或超时；已有有效线路后只再等
            // 400ms 宽限，不被一条挂死的线路拖住下载
            var deadline = System.currentTimeMillis() +
                PROBE_TIMEOUT_MS
            val latencies = mutableMapOf<Route, Long>()
            val pending = futures.toMutableList()
            while (pending.isNotEmpty() &&
                System.currentTimeMillis() < deadline &&
                !isCancelled()
            ) {
                val iterator = pending.iterator()
                while (iterator.hasNext()) {
                    val (route, future) = iterator.next()
                    if (!future.isDone) continue
                    iterator.remove()
                    val latency = runCatching { future.get() }
                        .getOrNull()
                    if (latency != null) {
                        if (latencies.isEmpty()) {
                            deadline = minOf(
                                deadline,
                                System.currentTimeMillis() + 400,
                            )
                        }
                        latencies[route] = latency
                    }
                }
                if (pending.isNotEmpty()) {
                    Thread.sleep(50)
                }
            }
            futures.forEach { it.second.cancel(true) }
            probeConns.forEach { runCatching { it.disconnect() } }
            if (latencies.isEmpty()) {
                return RankedRoutes(fallbackOrder, emptyMap())
            }
            val valid = latencies.entries
                .sortedBy { it.value }
                .map { it.key }
                .toMutableList()
            // 263：按实测吞吐估总耗时排序，上次成功只给
            // 10% 加成，不再无条件排第一拖慢下载。
            valid.sortBy { route ->
                val score = latencies[route] ?: Long.MAX_VALUE
                if (route.prefix == lastPrefix) score * 9 / 10 else score
            }
            val invalid = fallbackOrder.filter { it !in latencies }
            return RankedRoutes(valid + invalid, latencies.toMap())
        } finally {
            executor.shutdownNow()
        }
    }

    /** 探活一条线路，返回延迟毫秒；无效/失败返回 null。 */
    private fun probeRoute(
        asset: UpdateChecker.Asset,
        route: Route,
        probeConns: MutableSet<HttpURLConnection>,
    ): Long? {
        val started = System.currentTimeMillis()
        var conn: HttpURLConnection? = null
        var consumed = false
        return try {
            val (opened, code) = openFollowingRedirects(
                route.directUrl ?: (route.prefix + asset.downloadUrl),
                route,
                rangeFrom = 0L,
                rangeEnd = PROBE_BYTES - 1,
                ifRange = null,
                connectTimeoutMs = 3_000,
                readTimeoutMs = 3_000,
            )
            conn = opened
            probeConns.add(opened)
            val valid = when (code) {
                HttpURLConnection.HTTP_PARTIAL -> {
                    val range = parseContentRange(
                        opened.getHeaderField("Content-Range"),
                    )
                    range != null && range.first == 0L &&
                        range.second == minOf(PROBE_BYTES - 1, asset.size - 1) &&
                        range.third == asset.size
                }
                HttpURLConnection.HTTP_OK ->
                    opened.contentLengthLong == asset.size
                else -> false
            }
            if (!valid) {
                null
            } else {
                // 实读探活区间测吞吐，估整包耗时排序；
                // 不支持 Range 的线路续传要重下，排序吃点亏。
                // 读满区间不 disconnect，连接回池给正式
                // 下载复用，省一次跳转+TLS 建连。
                var got = 0L
                runCatching {
                    opened.inputStream.use { input ->
                        val buf = ByteArray(32 * 1024)
                        while (got < PROBE_BYTES) {
                            val n = input.read(buf)
                            if (n < 0) break
                            got += n
                        }
                    }
                    consumed = code ==
                        HttpURLConnection.HTTP_PARTIAL &&
                        got >= minOf(PROBE_BYTES, asset.size)
                }
                val elapsed = maxOf(
                    System.currentTimeMillis() - started, 1L,
                )
                val penalty = if (code ==
                    HttpURLConnection.HTTP_PARTIAL
                ) 0L else 2_000L
                if (got <= 0L) {
                    elapsed + penalty + 5_000L
                } else {
                    elapsed + asset.size * elapsed / got + penalty
                }
            }
        } catch (e: Exception) {
            null
        } finally {
            conn?.let { probeConns.remove(it) }
            if (!consumed) runCatching { conn?.disconnect() }
        }
    }


    // ---- 分片并行下载（263） ----

    private fun downloadParallel(
        context: Context,
        update: UpdateChecker.Update,
        asset: UpdateChecker.Asset,
        ranked: RankedRoutes,
        part: File,
        isCancelled: () -> Boolean,
        onProgress: (Long, Long) -> Unit,
    ): Boolean {
        val start = if (part.isFile) part.length() else 0L
        if (start > 0 && !metaMatches(readMeta(part), asset)) {
            deletePart(part)
            return false
        }
        val remaining = asset.size - start
        val chunk = minOf(PARALLEL_CHUNK_BYTES, remaining)
        val chunkCount =
            ((remaining + chunk - 1) / chunk).toInt()
        val bounds = (0 until chunkCount).map { i ->
            val from = start + i * chunk
            val to = minOf(from + chunk, asset.size) - 1
            from to to
        }.filter { it.first <= it.second }
        // 分段元数据绑定资产与起点，起点变了旧分段作废。
        val segMeta = runCatching {
            JSONObject(segmentMetaFile(part).readText())
        }.getOrNull()
        val segValid = segMeta != null &&
            segMeta.optString("sha256") == asset.sha256 &&
            segMeta.optLong("start", -1L) == start &&
            segMeta.optLong("chunk", -1L) == chunk &&
            segMeta.optInt("count", -1) == chunkCount
        if (!segValid) deleteSegments(part)
        writeMeta(
            part,
            PartMeta(
                url = asset.downloadUrl, size = asset.size,
                sha256 = asset.sha256 ?: "",
                etag = readMeta(part)?.etag,
                lastModified = readMeta(part)?.lastModified,
            ),
        )
        runCatching {
            segmentMetaFile(part).writeText(
                JSONObject()
                    .put("sha256", asset.sha256 ?: "")
                    .put("start", start)
                    .put("chunk", chunk)
                    .put("count", chunkCount)
                    .toString(),
            )
        }
        val counters = bounds.mapIndexed { i, _ ->
            AtomicLong(
                segmentFile(part, i).takeIf { it.isFile }
                    ?.length() ?: 0L,
            )
        }
        val lastReportAt = AtomicLong(0L)
        fun report() {
            val now = System.currentTimeMillis()
            val last = lastReportAt.get()
            if (now - last < PROGRESS_THROTTLE_MS) return
            if (!lastReportAt.compareAndSet(last, now)) return
            val done = start + counters.sumOf { it.get() }
            onProgress(done.coerceAtMost(asset.size), asset.size)
        }
        report()
        // 427 连接按探活估时加权分配、worker 动态领块：
        // 旧版块预先均摊最快 3 线，慢线固定拖走 1/3 块，
        // 快线闲置；现在慢线 worker 忙得久自然少领块，
        // 估时差 4 倍以上的线不进并行池只作重试兜底。
        val routes = ranked.routes
        val slotRoutes = allocateSlots(ranked)
        val workerCount = minOf(
            PARALLEL_WORKERS, bounds.size,
        ).coerceAtLeast(1)
        DiaryStore.add(
            "更新下载并行：${workerCount}连接 块" +
                "${PARALLEL_CHUNK_BYTES / 1048576}MiB 线路=" +
                slotRoutes.groupingBy { it.label }
                    .eachCount().entries.joinToString(",") {
                        "${it.key}×${it.value}"
                    } + " 估时=" + routes.take(3).joinToString(",") {
                        "${it.label}:${ranked.scores[it] ?: -1}ms"
                    },
        )
        val startedAt = System.currentTimeMillis()
        val nextChunk = AtomicInteger(0)
        val anyFailed = AtomicBoolean(false)
        val executor = Executors.newFixedThreadPool(workerCount)
        try {
            val futures = (0 until workerCount).map { slot ->
                executor.submit(Callable {
                    val preferred = slotRoutes[
                        slot % slotRoutes.size
                    ]
                    while (!isCancelled()) {
                        val i = nextChunk.getAndIncrement()
                        if (i >= bounds.size) break
                        val (from, to) = bounds[i]
                        val done = downloadSegment(
                            asset, routes, preferred, part,
                            i, from, to, counters[i],
                            isCancelled, ::report,
                        )
                        if (!done) anyFailed.set(true)
                    }
                    !anyFailed.get()
                })
            }
            val ok = futures.map {
                runCatching { it.get() }.getOrDefault(false)
            }.all { it } && !anyFailed.get()
            val elapsedMs = maxOf(
                System.currentTimeMillis() - startedAt, 1L,
            )
            DiaryStore.add(
                "更新下载并行结束：ok=$ok 耗时${elapsedMs}ms " +
                    "均速${remaining * 1000 / elapsedMs / 1048576}MiB/s",
            )
            if (!ok || isCancelled()) return false
        } finally {
            executor.shutdownNow()
            runCatching { executor.awaitTermination(6, java.util.concurrent.TimeUnit.SECONDS) }
        }
        // 281 尾沿补发：节流可能吞掉最后一次上报，
        // 组装/校验前先报 99%，不冻在 80% 多跳变。
        onProgress(asset.size * 99 / 100, asset.size)
        // 组装：part 前缀 + 各分段顺序追加，顺带算
        // SHA-256 单遍完成，省 verify 整包重读一遍。
        val digest = MessageDigest.getInstance("SHA-256")
        if (start > 0) {
            part.inputStream().buffered(BUFFER_BYTES).use { input ->
                val buf = ByteArray(BUFFER_BYTES)
                while (true) {
                    val n = input.read(buf)
                    if (n < 0) break
                    digest.update(buf, 0, n)
                }
            }
        }
        BufferedOutputStream(
            FileOutputStream(part, start > 0), BUFFER_BYTES,
        ).use { output ->
            bounds.indices.forEach { i ->
                segmentFile(part, i).inputStream()
                    .buffered(BUFFER_BYTES).use { input ->
                        val buf = ByteArray(BUFFER_BYTES)
                        while (true) {
                            val n = input.read(buf)
                            if (n < 0) break
                            digest.update(buf, 0, n)
                            output.write(buf, 0, n)
                        }
                    }
            }
            output.flush()
        }
        val hashOk = digest.digest()
            .joinToString("") { "%02x".format(it) } ==
            asset.sha256
        if (part.length() != asset.size || !hashOk ||
            !apkMatchesTag(context, update.version, part)
        ) {
            deletePart(part)
            return false
        }
        deleteSegments(part)
        return true
    }

    /**
     * 12 个连接槽按探活估时倒数加权分给最快线路：
     * 估时差 4 倍以上的线排除（只作重试兜底），单线
     * 最多 8 槽防镜像限流；无探活数据时最快 3 线均分。
     */
    private fun allocateSlots(ranked: RankedRoutes): List<Route> {
        val scored = ranked.routes.filter {
            (ranked.scores[it] ?: Long.MAX_VALUE) > 0 &&
                ranked.scores[it] != Long.MAX_VALUE
        }
        if (scored.isEmpty()) {
            return ranked.routes.take(3).ifEmpty {
                listOf(Route("", "直连 GitHub"))
            }
        }
        val best = scored.minOf { ranked.scores[it] ?: Long.MAX_VALUE }
        // 429 191秒根因：12连压一条镜像+门槛翻倍
        // 全体自断。池放宽8倍、单线封顶4、至少摊
        // 3线，判错只伤1/3（恢复旧链路鲁棒性）。
        var pool = scored.filter {
            (ranked.scores[it] ?: Long.MAX_VALUE) <= best * 8
        }.take(3)
        if (pool.size < 3) {
            pool = (pool + ranked.routes).distinct().take(3)
        }
        if (pool.size == 1) return List(PARALLEL_WORKERS) { pool[0] }
        val weights = pool.map {
            1.0 / (ranked.scores[it] ?: best).toDouble()
        }
        val totalWeight = weights.sum()
        val exacts = pool.indices.map { i ->
            PARALLEL_WORKERS * weights[i] / totalWeight
        }
        val slots = IntArray(pool.size) { i ->
            exacts[i].toInt().coerceIn(1, 4)
        }
        var left = PARALLEL_WORKERS - slots.sum()
        val remainders = pool.indices.map { i ->
            i to (exacts[i] - exacts[i].toInt())
        }.sortedByDescending { it.second }
        while (left < 0) {
            val i = pool.indices
                .filter { slots[it] > 1 }
                .minByOrNull { weights[it] } ?: break
            slots[i]--
            left++
        }
        var cursor = 0
        while (left > 0) {
            val i = remainders[cursor % remainders.size].first
            if (slots[i] < 4) {
                slots[i]++
                left--
            }
            cursor++
            if (cursor > PARALLEL_WORKERS * 4) break
        }
        return pool.flatMapIndexed { i, route ->
            List(slots[i]) { route }
        }.ifEmpty { listOf(pool.first()) }
    }

    private fun downloadSegment(
        asset: UpdateChecker.Asset,
        routes: List<Route>,
        preferred: Route,
        part: File,
        index: Int,
        from: Long,
        to: Long,
        counter: AtomicLong,
        isCancelled: () -> Boolean,
        report: () -> Unit,
    ): Boolean {
        val seg = segmentFile(part, index)
        val segLen = to - from + 1
        if (seg.isFile && seg.length() > segLen) seg.delete()
        var attempt = 0
        while (attempt < routes.size + 6) {
            if (isCancelled()) return false
            val have = if (seg.isFile) seg.length() else 0L
            counter.set(have)
            if (have == segLen) return true
            // 首试用本 worker 的加权线路，失败再轮换其余
            // 线路（含直连兜底），不预先把块钉死在慢线。
            // 429 重试只在探活前3线轮换，不推坏线/直连
            val retryPool = (listOf(preferred) +
                routes.take(3)).distinct()
            val route = if (attempt == 0) {
                preferred
            } else {
                retryPool[(index + attempt) % retryPool.size]
            }
            var conn: HttpURLConnection? = null
            var consumed = false
            try {
                val (opened, code) = openFollowingRedirects(
                    route.directUrl ?: (route.prefix + asset.downloadUrl), route,
                    rangeFrom = from + have, rangeEnd = to,
                    ifRange = null,
                    connectTimeoutMs = 4_000, readTimeoutMs = 6_000,
                )
                conn = opened
                if (code != HttpURLConnection.HTTP_PARTIAL) {
                    attempt++
                    if (code == 403 || code == 429) {
                        runCatching {
                            Thread.sleep(1_000L * attempt)
                        }
                    }
                    continue
                }
                val range = parseContentRange(
                    opened.getHeaderField("Content-Range"),
                )
                if (range == null || range.first != from + have ||
                    range.second != to || range.third != asset.size
                ) {
                    attempt++
                    continue
                }
                var stalled = false
                BufferedOutputStream(
                    FileOutputStream(seg, have > 0), BUFFER_BYTES,
                ).use { output ->
                    opened.inputStream.use { input ->
                        val buf = ByteArray(BUFFER_BYTES)
                        var windowAt = System.currentTimeMillis()
                        var windowBytes = counter.get()
                        while (true) {
                            if (isCancelled()) return false
                            val n = input.read(buf)
                            if (n < 0) break
                            if (counter.get() + n > segLen) {
                                return false
                            }
                            output.write(buf, 0, n)
                            counter.addAndGet(n.toLong())
                            report()
                            // 281 慢连接抢占：4 秒窗口吞吐
                            // 不足 128KiB 立即断开，换线路
                            // 从已下位置续，不拖尾部。
                            val now = System.currentTimeMillis()
                            if (now - windowAt >=
                                SEG_STALL_WINDOW_MS
                            ) {
                                if (counter.get() - windowBytes <
                                    SEG_STALL_MIN_BYTES &&
                                    counter.get() < segLen
                                ) {
                                    stalled = true
                                    break
                                }
                                windowAt = now
                                windowBytes = counter.get()
                            }
                        }
                    }
                    output.flush()
                }
                // 读满整块（流已到尾）不 disconnect，连接
                // 回池给下一块复用，省跳转+TLS 建连。
                consumed = !stalled && seg.length() == segLen
                if (seg.length() == segLen) return true
                attempt++
                if (stalled) {
                    runCatching { Thread.sleep(400L) }
                    continue
                }
            } catch (e: Exception) {
                if (isCancelled()) return false
                attempt++
                runCatching { Thread.sleep(300L * attempt) }
            } finally {
                if (!consumed) {
                    runCatching { conn?.disconnect() }
                }
            }
        }
        return seg.isFile && seg.length() == segLen
    }

    // ---- 单线路下载 ----

    /**
     * 一条线路下到 part 并全校验。下满且校验过返回 true，
     * 取消返回 false，失败抛 [DownloadException]（含分类、
     * 是否同线路重试/优先换线、Retry-After）。
     */
    private fun downloadTo(
        context: Context,
        update: UpdateChecker.Update,
        asset: UpdateChecker.Asset,
        route: Route,
        part: File,
        isCancelled: () -> Boolean,
        onProgress: (Long, Long) -> Unit,
    ): Boolean {
        var resumeFrom = if (part.isFile) part.length() else 0L
        if (resumeFrom > asset.size ||
            (resumeFrom > 0 &&
                !metaMatches(readMeta(part), asset))
        ) {
            deletePart(part)
            resumeFrom = 0L
        }
        // 续传起点先回调，界面立刻显示已有进度
        onProgress(resumeFrom, asset.size)
        val meta = readMeta(part)
        val ifRange = meta?.etag
            ?.takeIf { it.startsWith("\"") }
            ?: meta?.lastModified
        var conn: HttpURLConnection? = null
        try {
            val (opened, code) = openFollowingRedirects(
                route.directUrl ?: (route.prefix + asset.downloadUrl),
                route,
                rangeFrom = resumeFrom.takeIf { it > 0 },
                rangeEnd = null,
                ifRange = ifRange.takeIf { resumeFrom > 0 },
                // 坏镜像快速失败切换：旧镜像连接/读各 15s，
                // 一条死线串行兜底要耗半分钟才换下一条。
                connectTimeoutMs = 6_000,
                readTimeoutMs = 8_000,
            )
            conn = opened
            when {
                code == 416 -> {
                    // 范围不可满足：先验完整 .part，过了直接用
                    if (resumeFrom == asset.size &&
                        verify(context, update, part)
                    ) {
                        return true
                    }
                    // 同上不删 .part：416 可能只是这条线路
                    // 不认 Range，换线路续传；数据真坏时
                    // 下满后的哈希校验会删掉重下。
                    throw DownloadException(
                        ErrorKind.INCOMPLETE,
                        "服务器拒绝续传（HTTP 416），换线路重试",
                        retryable = true,
                        preferSwitch = true,
                    )
                }
                code == 403 || code == 429 -> {
                    val retryAfter = retryAfterMs(opened)
                    throw DownloadException(
                        ErrorKind.RATE_LIMITED,
                        "限流（HTTP $code）",
                        // 等待超过封顶就不耗在这条线路上
                        retryable = retryAfter == null ||
                            retryAfter <= RETRY_AFTER_CAP_MS,
                        preferSwitch = true,
                        retryAfterMs = retryAfter,
                    )
                }
                code == 404 || code == 410 -> throw DownloadException(
                    ErrorKind.NOT_FOUND,
                    "HTTP $code",
                    preferSwitch = true,
                )
                code in 500..599 -> throw DownloadException(
                    ErrorKind.SERVER,
                    "HTTP $code",
                    retryable = true,
                    retryAfterMs = retryAfterMs(opened),
                )
                code != HttpURLConnection.HTTP_OK &&
                    code != HttpURLConnection.HTTP_PARTIAL ->
                    throw DownloadException(
                        ErrorKind.SERVER,
                        "HTTP $code",
                        retryable = code == 408,
                        preferSwitch = code != 408,
                    )
            }
            val append: Boolean
            if (code == HttpURLConnection.HTTP_PARTIAL) {
                // 206 严格校验：起点须等于续传点、总长须等于
                // 资产大小、Content-Length 须等于区间长度
                val range = parseContentRange(
                    opened.getHeaderField("Content-Range"),
                )
                val length = opened.contentLengthLong
                if (range == null ||
                    range.first != resumeFrom ||
                    range.second < range.first ||
                    range.second >= asset.size ||
                    range.third != asset.size ||
                    (length > 0 &&
                        length != range.second - range.first + 1)
                ) {
                    // 不删 .part：坏响应多半是这条镜像的问题，
                    // 已续传数据本身没被证明有错，删了要从头
                    // 下。换线路带着 .part 继续试；全线路都
                    // 不认区间时最终哈希校验仍会兜底。
                    throw DownloadException(
                        ErrorKind.WRONG_FILE,
                        "续传区间与资产不符，换线路重试",
                        retryable = true,
                        preferSwitch = true,
                    )
                }
                append = resumeFrom > 0
            } else {
                // 200：服务器忽略 Range 或 If-Range 实体已变，
                // 从头覆盖；长度对不上多半是镜像错误页
                val length = opened.contentLengthLong
                val type = opened.contentType?.lowercase() ?: ""
                if ((length > 0 && length != asset.size) ||
                    type.startsWith("text/html")
                ) {
                    throw DownloadException(
                        ErrorKind.WRONG_FILE,
                        "返回内容不是安装包",
                        preferSwitch = true,
                    )
                }
                append = false
            }
            // 落盘前写旁路元数据，进程被杀也能绑定续传
            writeMeta(
                part,
                PartMeta(
                    url = asset.downloadUrl,
                    size = asset.size,
                    sha256 = asset.sha256 ?: "",
                    etag = opened.getHeaderField("ETag")
                        ?: meta?.etag?.takeIf { append },
                    lastModified =
                        opened.getHeaderField("Last-Modified")
                            ?: meta?.lastModified?.takeIf { append },
                ),
            )
            val downloaded = streamToPart(
                opened, part, append,
                startBytes = if (append) resumeFrom else 0L,
                asset = asset,
                isCancelled = isCancelled,
                onProgress = onProgress,
            ) ?: return false
            if (downloaded < asset.size) {
                throw DownloadException(
                    ErrorKind.INCOMPLETE,
                    "只下到 $downloaded/${asset.size} 字节",
                    retryable = true,
                )
            }
            if (!verify(context, update, part)) {
                // 数据坏了：删掉换线路重下（最后一条线路
                // 则同线路重试一次全新下载）
                deletePart(part)
                throw DownloadException(
                    ErrorKind.VERIFY,
                    "大小/哈希/包信息校验不通过",
                    retryable = true,
                    preferSwitch = true,
                )
            }
            return true
        } catch (e: DownloadException) {
            throw e
        } catch (e: SocketTimeoutException) {
            throw DownloadException(
                ErrorKind.TIMEOUT,
                e.message ?: "连接超时",
                retryable = true,
                preferSwitch = true,
            )
        } catch (e: UnknownHostException) {
            throw DownloadException(
                ErrorKind.CONNECT,
                "域名解析失败",
                retryable = true,
                preferSwitch = true,
            )
        } catch (e: ConnectException) {
            throw DownloadException(
                ErrorKind.CONNECT,
                e.message ?: "连接失败",
                retryable = true,
                preferSwitch = true,
            )
        } catch (e: IOException) {
            throw DownloadException(
                ErrorKind.NETWORK,
                e.message ?: "网络中断",
                retryable = true,
            )
        } finally {
            runCatching { conn?.disconnect() }
        }
    }

    /**
     * 流式写 .part：256KiB 缓冲、封顶资产大小、卡顿窗口
     * 检测、进度节流。正常读完返回总字节，取消返回 null。
     */
    private fun streamToPart(
        conn: HttpURLConnection,
        part: File,
        append: Boolean,
        startBytes: Long,
        asset: UpdateChecker.Asset,
        isCancelled: () -> Boolean,
        onProgress: (Long, Long) -> Unit,
    ): Long? {
        var downloaded = startBytes
        var lastPercent = if (asset.size > 0) {
            (downloaded * 100 / asset.size).toInt()
        } else {
            -1
        }
        var lastProgressAt = System.currentTimeMillis()
        var windowStartAt = lastProgressAt
        var windowStartBytes = downloaded
        val fos = FileOutputStream(part, append)
        try {
            BufferedOutputStream(fos, BUFFER_BYTES).use { output ->
                conn.inputStream.use { input ->
                    val buffer = ByteArray(BUFFER_BYTES)
                    while (true) {
                        if (isCancelled()) return null
                        val read = try {
                            input.read(buffer)
                        } catch (e: SocketTimeoutException) {
                            // 读超时按卡顿处理：换线路续传
                            throw DownloadException(
                                ErrorKind.STALL,
                                "长时间没有数据",
                                retryable = true,
                                preferSwitch = true,
                            )
                        }
                        if (read < 0) break
                        if (downloaded + read > asset.size) {
                            throw DownloadException(
                                ErrorKind.WRONG_FILE,
                                "下载内容超过资产大小",
                                preferSwitch = true,
                            )
                        }
                        output.write(buffer, 0, read)
                        downloaded += read
                        val now = System.currentTimeMillis()
                        if (now - windowStartAt >= STALL_WINDOW_MS) {
                            if (downloaded - windowStartBytes <
                                STALL_MIN_BYTES &&
                                downloaded < asset.size
                            ) {
                                throw DownloadException(
                                    ErrorKind.STALL,
                                    "速度过慢，换线路续传",
                                    retryable = true,
                                    preferSwitch = true,
                                )
                            }
                            windowStartAt = now
                            windowStartBytes = downloaded
                        }
                        val percent =
                            (downloaded * 100 / asset.size).toInt()
                        if (percent != lastPercent ||
                            now - lastProgressAt >=
                            PROGRESS_THROTTLE_MS
                        ) {
                            lastPercent = percent
                            lastProgressAt = now
                            onProgress(downloaded, asset.size)
                        }
                    }
                }
                output.flush()
                runCatching { fos.fd.sync() }
            }
        } catch (e: DownloadException) {
            if (e.kind == ErrorKind.WRONG_FILE) {
                // 超封顶的数据不可信，整份删掉
                deletePart(part)
            }
            throw e
        }
        onProgress(downloaded, asset.size)
        return downloaded
    }

    /**
     * 手动跟随重定向打开连接（逐跳校验主机、重带 Range/
     * If-Range）。返回连接与状态码，调用方负责 disconnect。
     */
    private fun openFollowingRedirects(
        initialUrl: String,
        route: Route,
        rangeFrom: Long?,
        rangeEnd: Long?,
        ifRange: String?,
        connectTimeoutMs: Int,
        readTimeoutMs: Int,
    ): Pair<HttpURLConnection, Int> {
        var url = initialUrl
        var redirects = 0
        while (true) {
            val conn = ProxySettings.openHttp(url)
            conn.connectTimeout = connectTimeoutMs
            conn.readTimeout = readTimeoutMs
            conn.instanceFollowRedirects = false
            conn.setRequestProperty("User-Agent", "LvguoVideo Android")
            // 内测鉴权只发给账号端点主机，跳转到别处
            // 绝不带 token
            if (!route.authToken.isNullOrEmpty() &&
                runCatching { URL(url).host }.getOrNull() ==
                "lvguo-sync.go.altare.global"
            ) {
                conn.setRequestProperty(
                    "Authorization", "Bearer " + route.authToken,
                )
            }
            // 关透明 gzip：压缩会破坏 Range 与大小口径
            conn.setRequestProperty("Accept-Encoding", "identity")
            if (rangeFrom != null) {
                conn.setRequestProperty(
                    "Range",
                    if (rangeEnd != null) {
                        "bytes=$rangeFrom-$rangeEnd"
                    } else {
                        "bytes=$rangeFrom-"
                    },
                )
                if (!ifRange.isNullOrBlank()) {
                    conn.setRequestProperty("If-Range", ifRange)
                }
            }
            val code = try {
                conn.responseCode
            } catch (e: Exception) {
                runCatching { conn.disconnect() }
                throw e
            }
            if (code !in setOf(301, 302, 303, 307, 308)) {
                return conn to code
            }
            val location = conn.getHeaderField("Location")
            // 跳转体读尽后关流不 disconnect，镜像连接回池
            // 给下一块复用；读不尽/出错才断开。
            val drained = runCatching {
                conn.inputStream.use { input ->
                    val buf = ByteArray(8192)
                    var total = 0
                    while (total <= 65_536) {
                        val n = input.read(buf)
                        if (n < 0) break
                        total += n
                    }
                    total <= 65_536
                }
            }.getOrDefault(false)
            if (!drained) runCatching { conn.disconnect() }
            if (location.isNullOrBlank()) {
                throw DownloadException(
                    ErrorKind.REJECTED,
                    "下载跳转缺少地址",
                    preferSwitch = true,
                )
            }
            if (++redirects > MAX_REDIRECTS) {
                throw DownloadException(
                    ErrorKind.REJECTED,
                    "下载跳转次数过多",
                    preferSwitch = true,
                )
            }
            url = resolveRedirect(url, location, route)
        }
    }

    /** 跳转目标只许 https 的 github.com / *.githubusercontent.com / 当前镜像。 */
    private fun resolveRedirect(
        currentUrl: String,
        location: String,
        route: Route,
    ): String {
        val resolved = runCatching {
            URL(URL(currentUrl), location)
        }.getOrNull() ?: throw DownloadException(
            ErrorKind.REJECTED,
            "下载跳转地址无效",
            preferSwitch = true,
        )
        val host = resolved.host?.lowercase() ?: ""
        val mirrorHost = (route.directUrl
            ?: route.prefix.takeIf { it.isNotEmpty() })
            ?.let { runCatching { URL(it).host }.getOrNull() }
        val trusted = resolved.protocol == "https" &&
            (host == "github.com" ||
                host.endsWith(".githubusercontent.com") ||
                host == mirrorHost)
        if (!trusted) {
            throw DownloadException(
                ErrorKind.REJECTED,
                "下载跳转到非 GitHub 地址，已拒绝",
                preferSwitch = true,
            )
        }
        return resolved.toString()
    }

    /** Content-Range: bytes start-end/total；解析失败返回 null。 */
    private fun parseContentRange(
        header: String?,
    ): Triple<Long, Long, Long>? {
        val match = Regex("""bytes (\d+)-(\d+)/(\d+)""")
            .matchEntire(header?.trim() ?: "") ?: return null
        return Triple(
            match.groupValues[1].toLongOrNull() ?: return null,
            match.groupValues[2].toLongOrNull() ?: return null,
            match.groupValues[3].toLongOrNull() ?: return null,
        )
    }

    /** Retry-After（秒数或 HTTP 日期）转毫秒；无则 null。 */
    private fun retryAfterMs(conn: HttpURLConnection): Long? {
        val raw = conn.getHeaderField("Retry-After")?.trim()
            ?: return null
        raw.toLongOrNull()?.let { return it.coerceAtLeast(0) * 1000 }
        val date = runCatching {
            conn.getHeaderFieldDate("Retry-After", -1L)
        }.getOrDefault(-1L)
        if (date > 0) {
            return (date - System.currentTimeMillis())
                .coerceAtLeast(0)
        }
        return null
    }

    /** 退避：1s/2s 指数 + 抖动，Retry-After 更大时按它（封顶）。 */
    private fun backoffMs(attempt: Int, retryAfterMs: Long?): Long {
        val base = 1_000L shl (attempt - 1).coerceIn(0, 4)
        val jitter = Random.nextLong(0, 500)
        val wanted = maxOf(
            base + jitter,
            retryAfterMs?.coerceAtMost(RETRY_AFTER_CAP_MS) ?: 0L,
        )
        return wanted.coerceAtMost(RETRY_AFTER_CAP_MS)
    }

    /** 可取消睡眠；被取消返回 false。 */
    private fun sleepCancellable(
        ms: Long,
        isCancelled: () -> Boolean,
    ): Boolean {
        var remaining = ms
        while (remaining > 0) {
            if (isCancelled()) return false
            val step = minOf(remaining, 100L)
            try {
                Thread.sleep(step)
            } catch (e: InterruptedException) {
                Thread.currentThread().interrupt()
                return false
            }
            remaining -= step
        }
        return !isCancelled()
    }

    /** 分类人话摘要：先说主因，再列各线路结果与续传提示。 */
    private fun failureMessage(
        errors: List<RouteError>,
        part: File,
        asset: UpdateChecker.Asset,
    ): String {
        val kinds = errors.map { it.kind }.distinct()
        val headline = when {
            errors.isEmpty() -> "所有线路均失败"
            kinds.size == 1 -> "所有线路都${kinds[0].human}"
            else -> "多条线路均失败（" +
                kinds.joinToString("、") { it.human } + "）"
        }
        val detail = errors.joinToString("；") {
            "${it.label}：${it.detail}"
        }
        val kept = if (part.isFile) part.length() else 0L
        val resumeHint = if (kept > 0) {
            "已保留已下载的 ${kept / 1048576} MB，" +
                "点「重试」可断点续传；"
        } else {
            ""
        }
        return "下载更新失败：$headline。" +
            (if (detail.isNotEmpty()) "（$detail）" else "") +
            resumeHint +
            "也可点「浏览器下载」手动下载安装。"
    }

    /**
     * 浏览器兜底链接（按优先序）：镜像资产直链第一
     * （上次成功的镜像优先），然后直连资产、发布页。
     * 无匹配资产时只有发布页。
     */
    fun browserFallbackUrls(
        context: Context,
        update: UpdateChecker.Update,
    ): List<String> {
        // 内测签名直链不进浏览器（无鉴权下不了，
        // 还会把短时链接留在浏览器历史）
        if (update.isBeta) return emptyList()
        val asset = update.asset ?: return listOf(update.url)
        val lastPrefix = lastRoutePrefix(context)
        val mirrors = UpdateChecker.MIRROR_PREFIXES
            .sortedByDescending { it == lastPrefix }
        val enzonic = asset.mirrorUrl
            ?.takeIf { UpdateChecker.isTrustedMirrorUrl(it) }
            ?.let { listOf(it) } ?: emptyList()
        return enzonic +
            mirrors.map { it + asset.downloadUrl } +
            asset.downloadUrl +
            update.url
    }

    /** 是否已获「安装未知应用」许可（minSdk 26，API 26+ 恒有此 API）。 */
    fun canInstall(context: Context): Boolean =
        runCatching {
            context.applicationContext.packageManager
                .canRequestPackageInstalls()
        }.getOrDefault(false)

    /** 跳系统设置里本应用的「安装未知应用」开关页。 */
    fun openInstallPermissionSettings(context: Context): Boolean =
        runCatching {
            val intent = Intent(
                Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                Uri.parse(
                    "package:" +
                        context.applicationContext.packageName,
                ),
            ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            context.applicationContext.startActivity(intent)
            true
        }.getOrDefault(false)

    /**
     * 拉起系统安装器（用户在安装器里点一次确认完成覆盖
     * 安装，非系统应用无法静默安装）。拉起前全校验一遍
     * （防下载后文件被换/损坏），校验不过删文件返回
     * false。调用方放 IO 线程（要算哈希）。
     */
    fun installApk(
        context: Context,
        update: UpdateChecker.Update,
        file: File,
    ): Boolean {
        if (!verify(context, update, file)) {
            DiaryStore.add("更新安装：安装包复验不通过，已删包")
            runCatching { file.delete() }
            return false
        }
        return runCatching {
            val appContext = context.applicationContext
            val uri = FileProvider.getUriForFile(
                appContext,
                appContext.packageName + ".fileprovider",
                file,
            )
            val intent = Intent(Intent.ACTION_VIEW).apply {
                setDataAndType(
                    uri,
                    "application/vnd.android.package-archive",
                )
                addFlags(
                    Intent.FLAG_GRANT_READ_URI_PERMISSION or
                        Intent.FLAG_ACTIVITY_NEW_TASK,
                )
            }
            appContext.startActivity(intent)
            DiaryStore.add(
                "更新安装：已拉起系统安装器 ${update.version}",
            )
            // 记录已装资产指纹：同 versionName 检查靠它
            // 判断「已是这一包」，防装完还反复提醒。
            UpdateChecker.recordInstalledAsset(context, update)
            true
        }.getOrDefault(false)
    }
}
