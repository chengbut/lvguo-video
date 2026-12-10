package com.lvguo.video.data

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.provider.Settings
import androidx.core.content.FileProvider
import java.io.File
import java.net.HttpURLConnection
import java.net.URL
import java.security.MessageDigest

/**
 * 自动更新的下载与安装（用户定：自动下载，下载完一键
 * 安装）。下载走全局代理设置（ProxySettings.openHttp，
 * 同 UpdateChecker 口径），不按 WiFi 拦截。GitHub 资产
 * 地址会 302 跳到 *.githubusercontent.com 的签名地址，
 * HttpURLConnection 默认只跟同协议跳转且代理下行为不
 * 一，这里关掉自动跟随、手动跟随并逐跳校验主机：
 * 起点必须是本仓库 releases/download（UpdateChecker
 * 已校验），跳转只许 https 的 github.com /
 * *.githubusercontent.com。
 *
 * 落盘在应用专属目录 updates/（external-files 或
 * filesDir，file_paths.xml 两档都已覆盖，FileProvider
 * 可分享）。先下 .part，大小与资产 size 相等、且资产
 * 带 sha256 digest 时哈希相等，才改名成正式 .apk；
 * 失败删 .part 不留半成品。同版本已下好且校验通过的
 * 文件直接复用，不重复下载。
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
    }

    private const val MAX_REDIRECTS = 5

    // 进程内单飞锁：启动流程与「我的」/诊断各有一份控制器，
    // 防两边同时下同一 .part 互相写坏
    private val downloadLock = Any()
    private var activeDownloadUrl: String? = null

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

    /**
     * 已下载且校验通过的同版本安装包（调用方放 IO 线程，
     * 带 digest 时要读文件算哈希）；没有或校验不过返回
     * null（坏文件顺手删掉，避免下次误用）。
     */
    fun downloadedFile(
        context: Context,
        update: UpdateChecker.Update,
    ): File? {
        val asset = update.asset ?: return null
        val file = targetFile(context, asset)
        if (!file.isFile) return null
        if (verify(file, asset)) return file
        runCatching { file.delete() }
        return null
    }

    /** 大小（资产有 size 时）+ sha256（资产有 digest 时）双校验。 */
    private fun verify(
        file: File,
        asset: UpdateChecker.Asset,
    ): Boolean {
        if (asset.size > 0 && file.length() != asset.size) {
            return false
        }
        val expected = asset.sha256 ?: return file.length() > 0
        return runCatching { sha256Hex(file) == expected }
            .getOrDefault(false)
    }

    private fun sha256Hex(file: File): String {
        val digest = MessageDigest.getInstance("SHA-256")
        file.inputStream().buffered().use { input ->
            val buffer = ByteArray(64 * 1024)
            while (true) {
                val read = input.read(buffer)
                if (read < 0) break
                digest.update(buffer, 0, read)
            }
        }
        return digest.digest()
            .joinToString("") { "%02x".format(it) }
    }

    /**
     * 同步下载（调用方放 IO 线程）。onProgress(已下字节,
     * 总字节；总字节未知为资产 size 或 -1) 在下载线程回调，
     * 按百分比变化节流。isCancelled 每块检查，取消即删
     * .part 返回 Cancelled。
     */
    fun download(
        context: Context,
        update: UpdateChecker.Update,
        isCancelled: () -> Boolean = { false },
        onProgress: (downloaded: Long, total: Long) -> Unit =
            { _, _ -> },
    ): DownloadResult {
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
        downloadedFile(context, update)?.let { existing ->
            onProgress(existing.length(), existing.length())
            return DownloadResult.Success(existing)
        }
        synchronized(downloadLock) {
            if (activeDownloadUrl != null) {
                return DownloadResult.Failed(
                    "更新正在下载中，请稍候",
                )
            }
            activeDownloadUrl = asset.downloadUrl
        }
        try {
            return downloadLocked(
                context, asset, isCancelled, onProgress,
            )
        } finally {
            synchronized(downloadLock) { activeDownloadUrl = null }
        }
    }

    private fun downloadLocked(
        context: Context,
        asset: UpdateChecker.Asset,
        isCancelled: () -> Boolean,
        onProgress: (Long, Long) -> Unit,
    ): DownloadResult {
        val target = targetFile(context, asset)
        val part = File(target.parentFile, target.name + ".part")
        return try {
            downloadTo(asset, part, isCancelled, onProgress)
                ?: return DownloadResult.Cancelled.also {
                    runCatching { part.delete() }
                }
            if (!verify(part, asset)) {
                runCatching { part.delete() }
                return DownloadResult.Failed(
                    "下载完成但校验不通过（大小或哈希不一致），" +
                        "请重试",
                )
            }
            runCatching { target.delete() }
            if (!part.renameTo(target)) {
                // 跨文件系统等极端情况：复制兜底
                part.copyTo(target, overwrite = true)
                runCatching { part.delete() }
            }
            pruneOldApks(target)
            DownloadResult.Success(target)
        } catch (e: Exception) {
            runCatching { part.delete() }
            DownloadResult.Failed(
                "下载更新失败：${e.message ?: "网络错误"}",
            )
        }
    }

    /** 成功后清掉 updates/ 里其它旧版本 .apk 与 .part，省空间。 */
    private fun pruneOldApks(keep: File) {
        runCatching {
            keep.parentFile?.listFiles()?.forEach { file ->
                if (file.absolutePath != keep.absolutePath &&
                    (file.name.lowercase().endsWith(".apk") ||
                        file.name.lowercase().endsWith(".part"))
                ) {
                    file.delete()
                }
            }
        }
    }

    /**
     * 手动跟随重定向下载到 part 文件。正常下完返回 part，
     * 取消返回 null，HTTP/网络错误抛异常由上层转 Failed。
     */
    private fun downloadTo(
        asset: UpdateChecker.Asset,
        part: File,
        isCancelled: () -> Boolean,
        onProgress: (Long, Long) -> Unit,
    ): File? {
        var url = asset.downloadUrl
        var redirects = 0
        while (true) {
            val conn = ProxySettings.openHttp(url)
            conn.connectTimeout = 15_000
            conn.readTimeout = 30_000
            conn.instanceFollowRedirects = false
            conn.setRequestProperty(
                "User-Agent", "LvguoVideo Android",
            )
            try {
                val code = conn.responseCode
                if (code in intArrayOf(301, 302, 303, 307, 308)) {
                    val location = conn.getHeaderField("Location")
                        ?: throw Exception("下载跳转缺少地址")
                    if (++redirects > MAX_REDIRECTS) {
                        throw Exception("下载跳转次数过多")
                    }
                    url = resolveRedirect(url, location)
                    continue
                }
                if (code == 403 || code == 429) {
                    throw Exception(
                        "GitHub 限流（HTTP $code），稍后再试",
                    )
                }
                if (code != HttpURLConnection.HTTP_OK) {
                    throw Exception("HTTP $code")
                }
                val total = when {
                    asset.size > 0 -> asset.size
                    conn.contentLengthLong > 0 ->
                        conn.contentLengthLong
                    else -> -1L
                }
                var downloaded = 0L
                var lastPercent = -1
                conn.inputStream.use { input ->
                    part.outputStream().buffered().use { output ->
                        val buffer = ByteArray(64 * 1024)
                        while (true) {
                            if (isCancelled()) return null
                            val read = input.read(buffer)
                            if (read < 0) break
                            output.write(buffer, 0, read)
                            downloaded += read
                            if (total > 0) {
                                val percent =
                                    (downloaded * 100 / total)
                                        .toInt()
                                if (percent != lastPercent) {
                                    lastPercent = percent
                                    onProgress(downloaded, total)
                                }
                            } else {
                                onProgress(downloaded, total)
                            }
                        }
                    }
                }
                onProgress(downloaded, total)
                return part
            } finally {
                conn.disconnect()
            }
        }
    }

    /** 跳转目标只许 https 的 github.com / *.githubusercontent.com。 */
    private fun resolveRedirect(
        currentUrl: String,
        location: String,
    ): String {
        val resolved = runCatching {
            URL(URL(currentUrl), location)
        }.getOrNull() ?: throw Exception("下载跳转地址无效")
        val host = resolved.host?.lowercase() ?: ""
        val trusted = resolved.protocol == "https" &&
            (host == "github.com" ||
                host.endsWith(".githubusercontent.com"))
        if (!trusted) {
            throw Exception("下载跳转到非 GitHub 地址，已拒绝")
        }
        return resolved.toString()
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
     * 安装，非系统应用无法静默安装）。返回是否成功拉起。
     */
    fun installApk(context: Context, file: File): Boolean =
        runCatching {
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
            true
        }.getOrDefault(false)
}
