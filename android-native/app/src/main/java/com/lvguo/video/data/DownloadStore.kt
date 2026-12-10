package com.lvguo.video.data

import android.content.Context
import android.net.ConnectivityManager
import android.media.MediaExtractor
import android.media.MediaFormat
import android.media.MediaMuxer
import android.net.NetworkCapabilities
import com.lvguo.video.module.ModuleJson
import com.lvguo.video.ui.DownloadState
import com.lvguo.video.ui.UiDownloadItem
import com.lvguo.video.ui.UiDrama
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.io.FileOutputStream
import java.net.HttpURLConnection
import java.net.URL
import java.nio.ByteBuffer

/** 一条下载记录（落盘 downloads.json；CENC 密钥绝不进这里）。 */
data class DownloadRecord(
    val id: String,
    val dramaId: String,
    val source: String = "",
    val sourceId: String = "",
    val title: String = "",
    val coverUrl: String = "",
    val totalEpisodes: Int = 0,
    val chapterIndex: Int = 0,
    val chapterTitle: String = "",
    var url: String = "",
    var headers: Map<String, String> = emptyMap(),
    var state: DownloadState = DownloadState.QUEUED,
    var downloadedBytes: Long = 0L,
    var totalBytes: Long = 0L,
    var localPath: String = "",
    /** HLS 已下载分片数（续传跳过已下分片）。 */
    var segmentIndex: Int = 0,
    var error: String = "",
    /**
     * 下载种类（对齐 iOS DownloadJob.kind）："station" 站源集 /
     * "file" 文件源文件（WebDAV/云盘直链）/ "ftp" 文件源 FTP。
     * file/ftp 记录只存 fileSourceId + fileRef（定位符），直链与
     * 请求头（含 Cookie）每次开跑现取，绝不落盘。
     */
    /** 合并失败等透出文案（对齐 iOS job.note）。 */
    var note: String = "",
    /** 保存基名（剧名-第X集，对齐 iOS saveBase；空=回落旧命名）。 */
    val saveBase: String = "",
    val kind: String = "station",
    val fileSourceId: String = "",
    val fileRef: String = "",
) {
    val progress: Float
        get() = if (totalBytes > 0) {
            (downloadedBytes.toFloat() / totalBytes).coerceIn(0f, 1f)
        } else {
            0f
        }

    fun toUi(): UiDownloadItem = UiDownloadItem(
        id = id,
        drama = UiDrama(
            id = dramaId, source = source, sourceId = sourceId, title = title,
            coverUrl = coverUrl, totalEpisodes = totalEpisodes,
        ),
        chapterTitle = chapterTitle,
        progress = progress,
        state = state,
        sizeText = when {
            state == DownloadState.DONE && downloadedBytes > 0 ->
                formatBytes(downloadedBytes)
            totalBytes > 0 ->
                "${formatBytes(downloadedBytes)} / ${formatBytes(totalBytes)}"
            downloadedBytes > 0 -> formatBytes(downloadedBytes)
            error.isNotEmpty() && state == DownloadState.FAILED -> error
            else -> ""
        } + if (note.isNotEmpty()) " · $note" else "",
        localPath = localPath,
        chapterIndex = chapterIndex,
    )

    fun toJSON(): JSONObject {
        val headerObj = JSONObject()
        // 文件源记录的直链/请求头含时效签名与 Cookie，绝不落盘
        if (kind == "station") {
            headers.forEach { (k, v) -> headerObj.put(k, v) }
        }
        return JSONObject()
            .put("id", id).put("dramaId", dramaId).put("source", source)
            .put("sourceId", sourceId).put("title", title)
            .put("coverUrl", coverUrl).put("totalEpisodes", totalEpisodes)
            .put("chapterIndex", chapterIndex).put("chapterTitle", chapterTitle)
            .put("url", if (kind == "station") url else "")
            .put("headers", headerObj)
            .put("state", state.name)
            .put("downloadedBytes", downloadedBytes)
            .put("totalBytes", totalBytes)
            .put("localPath", localPath)
            .put("segmentIndex", segmentIndex)
            .put("error", error).put("note", note).put("saveBase", saveBase)
            .put("kind", kind)
            .put("fileSourceId", fileSourceId)
            .put("fileRef", fileRef)
    }

    companion object {
        fun fromJSON(dict: JSONObject): DownloadRecord? {
            val id = ModuleJson.str(dict.opt("id"))
            if (id.isEmpty()) return null
            val headers = LinkedHashMap<String, String>()
            dict.optJSONObject("headers")?.let { obj ->
                obj.keys().forEach { k -> headers[k] = obj.optString(k) }
            }
            val state = runCatching {
                DownloadState.valueOf(ModuleJson.str(dict.opt("state")))
            }.getOrDefault(DownloadState.QUEUED)
            return DownloadRecord(
                id = id,
                dramaId = ModuleJson.str(dict.opt("dramaId")),
                source = ModuleJson.str(dict.opt("source")),
                sourceId = ModuleJson.str(dict.opt("sourceId")),
                title = ModuleJson.str(dict.opt("title")),
                coverUrl = ModuleJson.str(dict.opt("coverUrl")),
                totalEpisodes = ModuleJson.int(dict.opt("totalEpisodes")),
                chapterIndex = ModuleJson.int(dict.opt("chapterIndex")),
                chapterTitle = ModuleJson.str(dict.opt("chapterTitle")),
                url = ModuleJson.str(dict.opt("url")),
                headers = headers,
                // 进程重启后进行中的任务一律回排队，可续传
                state = if (state == DownloadState.DOWNLOADING ||
                    state == DownloadState.CONVERTING
                ) {
                    DownloadState.QUEUED
                } else {
                    state
                },
                downloadedBytes = ModuleJson.long(dict.opt("downloadedBytes")),
                totalBytes = ModuleJson.long(dict.opt("totalBytes")),
                localPath = ModuleJson.str(dict.opt("localPath")),
                segmentIndex = ModuleJson.int(dict.opt("segmentIndex")),
                error = ModuleJson.str(dict.opt("error")),
                note = ModuleJson.str(dict.opt("note")),
                saveBase = ModuleJson.str(dict.opt("saveBase")),
                kind = ModuleJson.str(dict.opt("kind"))
                    .ifEmpty { "station" },
                fileSourceId = ModuleJson.str(dict.opt("fileSourceId")),
                fileRef = ModuleJson.str(dict.opt("fileRef")),
            )
        }
    }
}

fun formatBytes(bytes: Long): String = when {
    bytes >= 1L shl 30 -> "%.2f GB".format(bytes / (1L shl 30).toDouble())
    bytes >= 1L shl 20 -> "%.1f MB".format(bytes / (1L shl 20).toDouble())
    bytes >= 1L shl 10 -> "%.0f KB".format(bytes / (1L shl 10).toDouble())
    else -> "$bytes B"
}

/**
 * 下载引擎：自写协程下载（带模块 headers，DownloadManager 给不了自定义头）。
 * 直链文件支持 Range 续传；HLS（.m3u8）按分片顺序拼成 .ts，续传跳过已下分片。
 * 队列串行执行；状态/进度经 onChange 回调发布，记录落盘可恢复。
 */
class DownloadStore(context: Context) {
    private val appContext = context.applicationContext
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val lock = Any()
    private val activeJobs = HashMap<String, Job>()

    /** 同时下载数量（5.7，对齐 iOS downloadConcurrency 1-6 默认 2）。 */
    @Volatile var maxConcurrent: Int = 2
        set(value) {
            field = if (value in 1..6) value else 2
            pump()
        }

    /** 按站源分类保存子目录（5.9，仅新任务）。 */
    @Volatile var bySource: Boolean = false

    /** 仅 Wi-Fi 下载（设置生效点：入队/续传/开跑前都查）。 */
    @Volatile var wifiOnly: Boolean = true

    var onChange: ((List<UiDownloadItem>) -> Unit)? = null

    /**
     * 文件源取址器（AppState 注入）：kind=file 记录开跑/续传时现取
     * 直链+请求头（云盘直链有时效、请求头含 Cookie，都不落盘）。
     * 返回 null 视为取址失败。
     */
    @Volatile var fileTargetResolver:
        ((DownloadRecord) -> FilePlayTarget?)? = null

    /**
     * FTP 下载通道（AppState 注入）：kind=ftp 记录走 RETR 写文件，
     * progress 回报已写字节，shouldContinue 为 false 时抛
     * FtpCancelledException（暂停/删除）。
     */
    /**
     * 站源重取址器（5.2，AppState 注入）：开跑/重试时按
     * dramaId+chapterIndex 重新 resolveMedia，返回 (url, headers)；
     * 失败返回 null 静默回落记录里的旧地址（同 iOS）。
     */
    @Volatile var stationResolver:
        ((DownloadRecord) -> Pair<String, Map<String, String>>?)? = null

    @Volatile var ftpDownloader:
        ((DownloadRecord, File, (Long) -> Unit, () -> Boolean) -> Unit)? =
        null

    /**
     * 当前下载目录（5.12 三档选择，见 DownloadDirSettings）；
     * 切换时经 migrateDownloadsTo 迁移已有文件后更新。
     * 自定义档授权失效时 resolveDir 已回落外部目录，
     * 这里拿到的恒是可写目录。
     */
    @Volatile var downloadDir: File =
        DownloadDirSettings.resolveDir(appContext)
        private set

    private val indexFile = File(appContext.filesDir, "downloads.json")
    private var records: MutableList<DownloadRecord> = load()

    init {
        // 自注册：设置页切目录、下载前台服务动作、诊断页
        // 任务摘要都经注册表找引擎，不改 AppState 接线
        DownloadDirSettings.store = this
    }

    /** 迁移结果（5.12）：ok=false 时原目录与文件不动。 */
    data class MigrationResult(
        val ok: Boolean,
        val message: String,
        val movedFiles: Int = 0,
    )

    /**
     * 把已有下载文件迁到新目录并更新记录 localPath。
     * 有任务在跑/排队/合并时拒绝（先暂停再切，避免写
     * 一半的文件被搬走）；逐文件复制+大小校验后删源，
     * 任一失败回滚已迁文件、保持原目录。按站源分类的
     * 子目录结构原样保留（相对路径迁移）。
     */
    fun migrateDownloadsTo(targetDir: File): MigrationResult {
        synchronized(lock) {
            if (records.any {
                    it.state == DownloadState.DOWNLOADING ||
                        it.state == DownloadState.QUEUED ||
                        it.state == DownloadState.CONVERTING
                }
            ) {
                return MigrationResult(
                    false,
                    "有下载正在进行或排队，请先全部暂停再切换目录",
                )
            }
            if (!DownloadDirSettings.isWritableDir(targetDir)) {
                return MigrationResult(false, "目标目录不可写，未切换")
            }
            val oldDir = downloadDir
            val moved = ArrayList<Pair<File, File>>()
            val pathUpdates = ArrayList<Pair<DownloadRecord, String>>()
            try {
                for (record in records) {
                    if (record.localPath.isEmpty()) continue
                    val source = File(record.localPath)
                    if (!source.isFile) continue
                    val relative = runCatching {
                        source.canonicalPath.removePrefix(
                            oldDir.canonicalPath + File.separator,
                        )
                    }.getOrNull()
                    val relPath = if (
                        relative != null &&
                        relative != source.canonicalPath
                    ) {
                        relative
                    } else {
                        source.name
                    }
                    var dest = File(targetDir, relPath)
                    if (dest.exists() &&
                        dest.canonicalPath != source.canonicalPath
                    ) {
                        dest = File(
                            dest.parentFile ?: targetDir,
                            "${dest.nameWithoutExtension}" +
                                "-${sanitize(record.id).take(8)}" +
                                ".${dest.extension}",
                        )
                    }
                    dest.parentFile?.mkdirs()
                    source.copyTo(dest, overwrite = true)
                    if (dest.length() != source.length()) {
                        throw Exception("文件复制不完整：${source.name}")
                    }
                    moved.add(source to dest)
                    pathUpdates.add(record to dest.absolutePath)
                }
            } catch (e: Exception) {
                // 回滚：删掉已复制到新目录的文件，源文件未动
                moved.forEach { (_, dest) ->
                    runCatching { dest.delete() }
                }
                return MigrationResult(
                    false,
                    "迁移失败（${e.message ?: "未知错误"}），" +
                        "已保持原目录",
                )
            }
            // 全部复制成功才删源、改记录、切目录
            moved.forEach { (source, _) ->
                runCatching { source.delete() }
            }
            pathUpdates.forEach { (record, path) ->
                record.localPath = path
            }
            downloadDir = targetDir
            saveLocked(); publishLocked()
            return MigrationResult(
                true,
                "下载目录已切换，已迁移 ${moved.size} 个文件到 " +
                    targetDir.absolutePath,
                moved.size,
            )
        }
    }

    /** 诊断页任务摘要（10.5）：各状态计数一行。 */
    fun taskSummary(): String = synchronized(lock) {
        if (records.isEmpty()) return "下载任务：无"
        val counts = records.groupingBy { it.state }.eachCount()
        val labels = listOf(
            DownloadState.DOWNLOADING to "下载中",
            DownloadState.CONVERTING to "合并中",
            DownloadState.QUEUED to "排队",
            DownloadState.PAUSED to "已暂停",
            DownloadState.FAILED to "失败",
            DownloadState.DONE to "已完成",
        )
        "下载任务 ${records.size} 个：" + labels
            .mapNotNull { (state, label) ->
                counts[state]?.let { "$label $it" }
            }.joinToString(" · ")
    }

    fun items(): List<UiDownloadItem> = synchronized(lock) { records.map { it.toUi() } }

    fun hasActive(): Boolean = synchronized(lock) {
        records.any {
            it.state == DownloadState.DOWNLOADING || it.state == DownloadState.QUEUED
        }
    }

    /** 入队（同剧同集已有未完成/已完成记录时不重复建）。返回提示文案。 */
    fun enqueue(record: DownloadRecord): String {
        synchronized(lock) {
            val existing = records.firstOrNull {
                it.dramaId == record.dramaId && it.chapterIndex == record.chapterIndex
            }
            if (existing != null) {
                return when (existing.state) {
                    DownloadState.DONE -> "这一集已下载"
                    DownloadState.PAUSED, DownloadState.FAILED -> {
                        existing.state = DownloadState.QUEUED
                        existing.error = ""
                        saveLocked(); publishLocked(); pumpLocked()
                        "已继续下载"
                    }
                    else -> "这一集已在下载队列"
                }
            }
            record.localPath = if (record.kind == "station") {
                val ext = if (isHls(record.url)) {
                    "ts"
                } else {
                    extensionOf(record.url)
                }
                val base = sanitizeFileName(record.saveBase).ifEmpty {
                    "${sanitize(record.dramaId)}_${record.chapterIndex}"
                }
                val dir = if (bySource) {
                    File(
                        downloadDir,
                        sanitizeFileName(record.source).ifEmpty { "_" },
                    ).apply { mkdirs() }
                } else {
                    downloadDir
                }
                val candidate = File(dir, "$base.$ext")
                if (candidate.exists() &&
                    records.none { it.localPath == candidate.absolutePath }
                ) {
                    File(
                        dir,
                        "$base-${sanitize(record.id).take(8)}.$ext",
                    ).absolutePath
                } else {
                    candidate.absolutePath
                }
            } else {
                // 文件源下载保留原文件名（同 iOS fileName）；同名冲突
                // 加记录 id 后缀区分
                val base = sanitizeFileName(record.title)
                    .ifEmpty { "video.mp4" }
                val candidate = File(downloadDir, base)
                if (candidate.exists()) {
                    File(
                        downloadDir,
                        "${base.substringBeforeLast('.')}" +
                            "-${sanitize(record.id).take(8)}." +
                            base.substringAfterLast('.', "mp4"),
                    ).absolutePath
                } else {
                    candidate.absolutePath
                }
            }
            records.add(0, record)
            saveLocked(); publishLocked(); pumpLocked()
            return if (wifiOnly && !onWifi()) {
                "已加入队列（仅 Wi-Fi 下载，连上 Wi-Fi 后自动开始）"
            } else {
                "已开始下载"
            }
        }
    }

    fun pauseResume(id: String) {
        synchronized(lock) {
            val record = records.firstOrNull { it.id == id } ?: return
            when (record.state) {
                DownloadState.DOWNLOADING, DownloadState.QUEUED -> {
                    record.state = DownloadState.PAUSED
                    activeJobs[id]?.cancel()
                }
                DownloadState.PAUSED, DownloadState.FAILED -> {
                    record.state = DownloadState.QUEUED
                    record.error = ""
                }
                // 合并中不可暂停（同 iOS converting 无暂停按钮）
                DownloadState.CONVERTING, DownloadState.DONE -> return
            }
            saveLocked(); publishLocked(); pumpLocked()
        }
    }

    /** 全部暂停（5.6）：queued/downloading 转 paused，converting 不动。 */
    fun pauseAll() {
        synchronized(lock) {
            records.forEach { record ->
                if (record.state == DownloadState.DOWNLOADING ||
                    record.state == DownloadState.QUEUED
                ) {
                    record.state = DownloadState.PAUSED
                    activeJobs[record.id]?.cancel()
                }
            }
            saveLocked(); publishLocked()
        }
    }

    /** 全部继续（5.6）：paused/failed 回队列，只清 error（同 iOS）。 */
    fun resumeAll() {
        synchronized(lock) {
            records.forEach { record ->
                if (record.state == DownloadState.PAUSED ||
                    record.state == DownloadState.FAILED
                ) {
                    record.state = DownloadState.QUEUED
                    record.error = ""
                }
            }
            saveLocked(); publishLocked(); pumpLocked()
        }
    }

    fun retry(id: String) {
        synchronized(lock) {
            val record = records.firstOrNull { it.id == id } ?: return
            if (record.state != DownloadState.FAILED) return
            // 重试清 error/note/bytes/hlsDone（同 iOS），重跑时重取址
            record.state = DownloadState.QUEUED
            record.error = ""
            record.note = ""
            record.downloadedBytes = 0L
            record.segmentIndex = 0
            saveLocked(); publishLocked(); pumpLocked()
        }
    }

    fun delete(id: String) {
        synchronized(lock) {
            val record = records.firstOrNull { it.id == id } ?: return
            activeJobs[id]?.cancel()
            runCatching { File(record.localPath).delete() }
            records.remove(record)
            saveLocked(); publishLocked(); pumpLocked()
        }
    }

    /** 清已完成：删记录并删对应文件回收空间。 */
    fun clearDone() {
        synchronized(lock) {
            records.filter { it.state == DownloadState.DONE }.forEach {
                runCatching { File(it.localPath).delete() }
            }
            records.removeAll { it.state == DownloadState.DONE }
            saveLocked(); publishLocked()
        }
    }

    /** 网络恢复/设置变化后尝试开跑排队任务。 */
    fun pump() = synchronized(lock) { pumpLocked() }

    private fun pumpLocked() {
        if (wifiOnly && !onWifi()) return
        while (activeJobs.size < maxOf(1, maxConcurrent)) {
            val next = records.firstOrNull {
                it.state == DownloadState.QUEUED
            } ?: return
            next.state = DownloadState.DOWNLOADING
            next.error = ""
            saveLocked(); publishLocked()
            val job = scope.launch {
                try {
                    download(next)
                    synchronized(lock) {
                        if (next.state == DownloadState.DOWNLOADING ||
                            next.state == DownloadState.CONVERTING
                        ) {
                            next.state = DownloadState.DONE
                            next.totalBytes =
                                maxOf(next.totalBytes, next.downloadedBytes)
                        }
                    }
                } catch (e: CancellationException) {
                    // 暂停/删除触发：状态已由调用方置好
                } catch (e: Exception) {
                    synchronized(lock) {
                        if (next.state == DownloadState.DOWNLOADING ||
                            next.state == DownloadState.CONVERTING
                        ) {
                            next.state = DownloadState.FAILED
                            next.error = e.message ?: "下载失败"
                            DiaryStore.add(
                                "下载失败：${next.title} " +
                                    "${next.chapterTitle}：${next.error}",
                            )
                        }
                    }
                } finally {
                    synchronized(lock) {
                        activeJobs.remove(next.id)
                        saveLocked(); publishLocked(); pumpLocked()
                    }
                }
            }
            activeJobs[next.id] = job
        }
    }

    private val currentSourceId = ThreadLocal<String?>()

    private fun download(record: DownloadRecord) {
        currentSourceId.set(
            if (record.kind == "station") record.source else null,
        )
        try {
            downloadInner(record)
        } finally {
            currentSourceId.remove()
        }
    }

    private fun downloadInner(record: DownloadRecord) {
        when (record.kind) {
            "ftp" -> downloadFtp(record)
            "file" -> {
                // 每次开跑现取直链（云盘地址有时效）；取址失败明确报错
                val target = fileTargetResolver?.invoke(record)
                    ?: throw Exception("文件源取址失败，请重新登录这个文件源")
                val resolved = record.copy(
                    url = target.url,
                    headers = target.headers,
                )
                resolved.state = record.state
                resolved.localPath = record.localPath
                resolved.downloadedBytes = record.downloadedBytes
                resolved.totalBytes = record.totalBytes
                resolved.segmentIndex = record.segmentIndex
                if (isHls(resolved.url)) {
                    downloadHls(resolved) { record.state }
                    resolved.state = record.state
                    convertHlsToMp4(resolved)
                    record.localPath = resolved.localPath
                    record.note = resolved.note
                } else {
                    downloadDirect(resolved) { record.state }
                }
                record.downloadedBytes = resolved.downloadedBytes
                record.totalBytes = resolved.totalBytes
                record.segmentIndex = resolved.segmentIndex
            }
            else -> {
                // 重取址（5.2）：开跑/重试先重新 resolve，失败回落旧地址
                stationResolver?.invoke(record)?.let { (url, headers) ->
                    if (url.isNotEmpty()) {
                        // 地址变了且旧文件是另一种形态时清掉重下
                        if (isHls(url) != isHls(record.url)) {
                            runCatching { File(record.localPath).delete() }
                            record.segmentIndex = 0
                            record.downloadedBytes = 0L
                            val ext = if (isHls(url)) {
                                "ts"
                            } else {
                                extensionOf(url)
                            }
                            val parent = File(record.localPath).parentFile
                                ?: downloadDir
                            val base = sanitizeFileName(record.saveBase)
                                .ifEmpty {
                                    "${sanitize(record.dramaId)}_" +
                                        "${record.chapterIndex}"
                                }
                            record.localPath =
                                File(parent, "$base.$ext").absolutePath
                        }
                        record.url = url
                        record.headers = headers
                        synchronized(lock) { saveLocked() }
                    }
                }
                if (isHls(record.url)) {
                    downloadHls(record) { record.state }
                    convertHlsToMp4(record)
                } else {
                    downloadDirect(record) { record.state }
                }
            }
        }
    }

    /** FTP RETR 下载（无断点续传：暂停后继续从头下，同 iOS 语义）。 */
    private fun downloadFtp(record: DownloadRecord) {
        val downloader = ftpDownloader
            ?: throw Exception("FTP 下载通道未就绪")
        val file = File(record.localPath)
        record.downloadedBytes = 0L
        try {
            downloader(
                record, file,
                { written ->
                    record.downloadedBytes = written
                    synchronized(lock) { publishLocked() }
                },
                { record.state == DownloadState.DOWNLOADING },
            )
        } catch (e: FtpCancelledException) {
            throw CancellationException("paused")
        }
        record.downloadedBytes = if (file.isFile) file.length() else 0L
        if (record.totalBytes <= 0) {
            record.totalBytes = record.downloadedBytes
        }
    }

    private fun open(url: String, headers: Map<String, String>): HttpURLConnection {
        val conn = ProxySettings.openHttp(url, currentSourceId.get())
        conn.connectTimeout = 15_000
        conn.readTimeout = 30_000
        conn.instanceFollowRedirects = true
        headers.forEach { (k, v) -> if (k.isNotBlank()) conn.setRequestProperty(k, v) }
        if (headers.keys.none { it.equals("User-Agent", true) }) {
            conn.setRequestProperty("User-Agent", "LvguoVideo Android")
        }
        return conn
    }

    private fun downloadDirect(
        record: DownloadRecord,
        stateOf: () -> DownloadState,
    ) {
        val file = File(record.localPath)
        var existing = if (file.isFile) file.length() else 0L
        // 记录进度与实际文件不一致时以文件为准
        record.downloadedBytes = existing
        val conn = open(record.url, record.headers)
        if (existing > 0) conn.setRequestProperty("Range", "bytes=$existing-")
        try {
            val code = conn.responseCode
            val append = code == HttpURLConnection.HTTP_PARTIAL && existing > 0
            if (code !in 200..299) throw Exception("HTTP $code")
            if (!append) existing = 0L
            val length = conn.contentLengthLong
            if (length > 0) record.totalBytes = existing + length
            conn.inputStream.use { input ->
                FileOutputStream(file, append).use { output ->
                    val buffer = ByteArray(64 * 1024)
                    var lastPublish = 0L
                    while (true) {
                        if (stateOf() != DownloadState.DOWNLOADING) {
                            throw CancellationException("paused")
                        }
                        val read = input.read(buffer)
                        if (read < 0) break
                        output.write(buffer, 0, read)
                        record.downloadedBytes += read
                        val now = System.currentTimeMillis()
                        if (now - lastPublish > 500) {
                            lastPublish = now
                            synchronized(lock) { publishLocked() }
                        }
                    }
                }
            }
        } finally {
            conn.disconnect()
        }
    }

    private fun downloadHls(
        record: DownloadRecord,
        stateOf: () -> DownloadState,
    ) {
        val playlist = fetchText(record.url, record.headers)
        var mediaUrl = record.url
        var text = playlist
        // 主播放列表：挑码率最高的子列表
        if (text.contains("#EXT-X-STREAM-INF")) {
            val variant = pickHlsVariant(text, record.url)
                ?: throw Exception("播放列表无可用码率")
            mediaUrl = variant
            text = fetchText(mediaUrl, record.headers)
        }
        if (text.contains("#EXT-X-KEY") &&
            !text.contains("METHOD=NONE")) {
            throw Exception("该流已加密，无法离线下载")
        }
        val segments = text.lines()
            .map { it.trim() }
            .filter { it.isNotEmpty() && !it.startsWith("#") }
            .map { resolveUrl(mediaUrl, it) }
        if (segments.isEmpty()) throw Exception("播放列表无分片")
        val file = File(record.localPath)
        if (record.segmentIndex == 0 || !file.isFile) {
            record.segmentIndex = 0
            record.downloadedBytes = 0L
            runCatching { file.delete() }
        } else {
            record.downloadedBytes = file.length()
        }
        // 总大小未知：以分片数折算进度（totalBytes 存分片总数*平均估算不准，
        // 改用 downloadedBytes 与分片比例推算 totalBytes 仅供进度条）
        FileOutputStream(file, record.segmentIndex > 0).use { output ->
            for (index in record.segmentIndex until segments.size) {
                if (stateOf() != DownloadState.DOWNLOADING) {
                    throw CancellationException("paused")
                }
                val conn = open(segments[index], record.headers)
                try {
                    if (conn.responseCode !in 200..299) {
                        throw Exception("分片 HTTP ${conn.responseCode}")
                    }
                    conn.inputStream.use { input ->
                        val buffer = ByteArray(64 * 1024)
                        while (true) {
                            val read = input.read(buffer)
                            if (read < 0) break
                            output.write(buffer, 0, read)
                            record.downloadedBytes += read
                        }
                    }
                } finally {
                    conn.disconnect()
                }
                record.segmentIndex = index + 1
                record.totalBytes = if (record.segmentIndex > 0) {
                    record.downloadedBytes * segments.size / record.segmentIndex
                } else {
                    0L
                }
                synchronized(lock) { saveLocked(); publishLocked() }
            }
        }
    }


    /**
     * HLS 合并为单文件 mp4（5.4，对齐 iOS converting 态）：
     * MediaExtractor 读拼接的 TS、MediaMuxer 直通转封装为 MP4
     * （不重编码，同 iOS passthrough）。成功删 .ts、localPath
     * 指向 mp4；失败保留分片形态，note 透出原因，任务仍完成。
     */
    private fun convertHlsToMp4(record: DownloadRecord) {
        val tsFile = File(record.localPath)
        if (!tsFile.isFile || tsFile.length() == 0L) {
            record.note = "合并为单文件失败（分片文件为空），已按分片形式保存"
            return
        }
        synchronized(lock) {
            record.state = DownloadState.CONVERTING
            saveLocked(); publishLocked()
        }
        val base = sanitizeFileName(record.saveBase).ifEmpty {
            tsFile.nameWithoutExtension
        }
        val mp4File = File(tsFile.parentFile ?: downloadDir, "$base.mp4")
        val tmpFile = File(
            tsFile.parentFile ?: downloadDir, "$base.converting.mp4",
        )
        runCatching { tmpFile.delete() }
        try {
            remuxToMp4(tsFile, tmpFile)
            if (!tmpFile.isFile || tmpFile.length() == 0L) {
                throw Exception("合并产物为空")
            }
            runCatching { mp4File.delete() }
            if (!tmpFile.renameTo(mp4File)) {
                tmpFile.copyTo(mp4File, overwrite = true)
                tmpFile.delete()
            }
            runCatching { tsFile.delete() }
            record.localPath = mp4File.absolutePath
            record.downloadedBytes = mp4File.length()
            record.totalBytes = mp4File.length()
            record.note = ""
        } catch (e: CancellationException) {
            runCatching { tmpFile.delete() }
            throw e
        } catch (e: Exception) {
            runCatching { tmpFile.delete() }
            record.note = "合并为单文件失败" +
                "（${e.message ?: e.javaClass.simpleName}），已按分片形式保存"
            DiaryStore.add(
                "下载合并失败：${record.title} ${record.chapterTitle}：" +
                    (e.message ?: "未知错误"),
            )
        }
    }

    /** TS/fMP4 直通转封装 MP4：逐轨复制样本，时间戳归一到 0 起。 */
    private fun remuxToMp4(input: File, output: File) {
        val extractor = MediaExtractor()
        var muxer: MediaMuxer? = null
        try {
            extractor.setDataSource(input.absolutePath)
            val trackCount = extractor.trackCount
            if (trackCount == 0) throw Exception("分片里没有音视频轨")
            muxer = MediaMuxer(
                output.absolutePath,
                MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4,
            )
            val trackMap = HashMap<Int, Int>()
            var maxInputSize = 1024 * 1024
            for (i in 0 until trackCount) {
                val format = extractor.getTrackFormat(i)
                val mime = format.getString(MediaFormat.KEY_MIME) ?: ""
                if (!mime.startsWith("video/") && !mime.startsWith("audio/")) {
                    continue
                }
                // Muxer 不接受带 csd 之外的私有键，保留原 format 直通
                trackMap[i] = muxer.addTrack(format)
                extractor.selectTrack(i)
                if (format.containsKey(MediaFormat.KEY_MAX_INPUT_SIZE)) {
                    maxInputSize = maxOf(
                        maxInputSize,
                        format.getInteger(MediaFormat.KEY_MAX_INPUT_SIZE),
                    )
                }
            }
            if (trackMap.isEmpty()) throw Exception("分片里没有可合并的音视频轨")
            muxer.start()
            val buffer = ByteBuffer.allocate(maxInputSize)
            val info = android.media.MediaCodec.BufferInfo()
            var firstPts = -1L
            var samples = 0
            while (true) {
                val trackIndex = extractor.sampleTrackIndex
                if (trackIndex < 0) break
                val size = extractor.readSampleData(buffer, 0)
                if (size < 0) break
                val pts = extractor.sampleTime
                if (firstPts < 0) firstPts = pts
                info.offset = 0
                info.size = size
                info.presentationTimeUs = maxOf(pts - firstPts, 0L)
                info.flags = if (
                    extractor.sampleFlags and
                    MediaExtractor.SAMPLE_FLAG_SYNC != 0
                ) {
                    android.media.MediaCodec.BUFFER_FLAG_KEY_FRAME
                } else {
                    0
                }
                trackMap[trackIndex]?.let { outTrack ->
                    muxer.writeSampleData(outTrack, buffer, info)
                    samples++
                }
                extractor.advance()
            }
            if (samples == 0) throw Exception("分片里没有样本")
        } finally {
            runCatching { muxer?.stop() }
            runCatching { muxer?.release() }
            extractor.release()
        }
    }

    private fun fetchText(url: String, headers: Map<String, String>): String {
        val conn = open(url, headers)
        try {
            if (conn.responseCode !in 200..299) {
                throw Exception("HTTP ${conn.responseCode}")
            }
            return conn.inputStream.use {
                it.readBytes().toString(Charsets.UTF_8)
            }
        } finally {
            conn.disconnect()
        }
    }

    private fun pickHlsVariant(playlist: String, base: String): String? {
        var bestBandwidth = -1L
        var best: String? = null
        var pendingBandwidth = 0L
        for (raw in playlist.lines()) {
            val line = raw.trim()
            if (line.startsWith("#EXT-X-STREAM-INF")) {
                pendingBandwidth = Regex("BANDWIDTH=(\\d+)")
                    .find(line)?.groupValues?.get(1)?.toLongOrNull() ?: 0L
            } else if (line.isNotEmpty() && !line.startsWith("#")) {
                if (pendingBandwidth >= bestBandwidth) {
                    bestBandwidth = pendingBandwidth
                    best = resolveUrl(base, line)
                }
                pendingBandwidth = 0L
            }
        }
        return best
    }

    private fun resolveUrl(base: String, ref: String): String =
        runCatching { URL(URL(base), ref).toString() }.getOrDefault(ref)

    private fun onWifi(): Boolean {
        val manager = appContext.getSystemService(Context.CONNECTIVITY_SERVICE)
            as? ConnectivityManager ?: return false
        val network = manager.activeNetwork ?: return false
        val caps = manager.getNetworkCapabilities(network) ?: return false
        return caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) ||
            caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET)
    }

    private fun publishLocked() {
        val snapshot = records.map { it.toUi() }
        onChange?.invoke(snapshot)
        // 后台下载前台服务随状态启停/刷通知（5.13）
        DownloadService.sync(appContext, snapshot)
    }

    private fun saveLocked() {
        runCatching {
            val array = JSONArray()
            records.forEach { array.put(it.toJSON()) }
            AppData.atomicWrite(
                indexFile, array.toString().toByteArray(Charsets.UTF_8),
            )
        }
    }

    private fun load(): MutableList<DownloadRecord> {
        val text = AppData.readTextWithBak(indexFile)
            ?: return mutableListOf()
        val array = runCatching { JSONArray(text) }.getOrNull()
            ?: return mutableListOf()
        val out = mutableListOf<DownloadRecord>()
        for (i in 0 until array.length()) {
            array.optJSONObject(i)?.let { DownloadRecord.fromJSON(it) }
                ?.let { out.add(it) }
        }
        return out
    }

    companion object {
        fun isHls(url: String): Boolean =
            url.substringBefore('?').endsWith(".m3u8", ignoreCase = true)

        fun extensionOf(url: String): String {
            val ext = url.substringBefore('?').substringAfterLast('.', "")
                .lowercase()
            return if (ext in listOf("mp4", "mkv", "mov", "webm", "ts", "avi")) {
                ext
            } else {
                "mp4"
            }
        }

        fun sanitize(text: String): String =
            text.replace(Regex("[^A-Za-z0-9_-]"), "_").take(80)

        /**
         * 文件名清洗（同 iOS sanitizedFileBase）：路径分隔与非法字符
         * 换下划线、控制字符去掉、首尾空白与点去掉、过长截断。
         */
        fun sanitizeFileName(raw: String): String {
            val builder = StringBuilder()
            for (ch in raw) {
                when {
                    ch in "/\\:*?\"<>|" -> builder.append('_')
                    ch.code >= 0x20 -> builder.append(ch)
                }
            }
            var cleaned = builder.toString().trim(' ', '.')
            while (cleaned.contains("__")) {
                cleaned = cleaned.replace("__", "_")
            }
            if (cleaned.length > 120) cleaned = cleaned.take(120)
            return cleaned
        }
    }
}
