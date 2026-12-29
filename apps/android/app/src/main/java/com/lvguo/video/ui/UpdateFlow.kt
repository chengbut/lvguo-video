package com.lvguo.video.ui

import android.content.Context
import android.content.Intent
import android.net.Uri
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.lvguo.video.data.UpdateChecker
import com.lvguo.video.data.UpdateDownloader
import java.io.File
import java.util.Locale
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/**
 * 自动更新共享流程（启动 /「我的」/ 诊断三处共用一份）：
 * 检查 → 有新版自动下载（用户定：自动下载，不按 WiFi
 * 拦截）→ 下载完弹「立即安装」→ 系统安装器一键确认
 * （非系统应用无法静默安装，文案如实说）。控制器记在
 * 宿主组合里，弹窗「后台下载」关掉后下载在宿主协程
 * 作用域里继续，下完自动再弹安装提示；宿主是
 * MainActivity 根时切页不中断。
 */
sealed class UpdateFlowState {
    object Idle : UpdateFlowState()
    object Checking : UpdateFlowState()
    data class Available(
        val update: UpdateChecker.Update,
    ) : UpdateFlowState()

    data class Downloading(
        val update: UpdateChecker.Update,
        val downloaded: Long,
        val total: Long,
    ) : UpdateFlowState()

    data class Ready(
        val update: UpdateChecker.Update,
        val file: File,
    ) : UpdateFlowState()

    /** 已下好但没「安装未知应用」许可，等用户去系统设置开启。 */
    data class NeedPermission(
        val update: UpdateChecker.Update,
        val file: File,
    ) : UpdateFlowState()

    data class UpToDate(val notes: String = "") : UpdateFlowState()

    data class Failed(
        val message: String,
        /** 非空时重试直接重下这个版本，否则重试检查。 */
        val update: UpdateChecker.Update? = null,
    ) : UpdateFlowState()
}

class UpdateFlowController(
    private val appContext: Context,
    private val scope: CoroutineScope,
) {
    var state by mutableStateOf<UpdateFlowState>(
        UpdateFlowState.Idle,
    )
        private set

    /** 弹窗是否可见；后台下载时为 false，任务照跑。 */
    var dialogVisible by mutableStateOf(false)
        private set

    /** 给宿主行内副标题用的一句话状态。 */
    var statusText by mutableStateOf("")
        private set

    val busy: Boolean
        get() = state is UpdateFlowState.Checking ||
            state is UpdateFlowState.Downloading

    private var job: Job? = null

    // 代次守卫：取消后旧任务的阻塞 IO（检查/下载）不会
    // 立刻停，结果回来时若代次已变直接丢弃，防关掉弹窗
    // 后旧结果又把弹窗顶回来、或新旧下载互相写状态。
    private var generation = 0

    @Volatile
    private var downloadCancelled = false

    // 重试检查时复用的上次参数
    private var lastManual = true
    private var lastAutoDownload = true
    private var lastSilent = false

    /**
     * 开始检查。manual=false（启动）尊重自动更新开关与
     * 忽略版本（UpdateChecker 内处理）；silent=true 时
     * 检查中/已最新/检查失败都不弹窗，只在有新版进入
     * 下载时才弹。autoDownload=true 时发现新版立即下载
     * （启动与手动点「检查更新」都如此）。
     */
    // 上次自动检查时刻（455 回前台复查节流）：启动检查
    // 也记账，频繁切后台不反复打更新源
    @Volatile
    private var lastAutoCheckAt = 0L

    /**
     * 回前台自动复查（455，手机/TV 共用本控制器）：
     * 旧版只有冷启动查一次，App 常驻后台/电视常开时
     * 新版永远等不到。距上次自动检查满 1 小时才查；
     * 正在检查/下载/已下好待安装/等许可时不查（不顶
     * 弹窗、不打断下载）；检查失败/已最新静默，只在
     * 有新版进入自动下载时才弹（镜像直链+分片多线程
     * 在 UpdateDownloader 里已有）。返回是否真发起了。
     */
    fun autoCheckIfDue(): Boolean {
        if (busy) return false
        if (state is UpdateFlowState.Ready ||
            state is UpdateFlowState.NeedPermission ||
            state is UpdateFlowState.Available
        ) {
            return false
        }
        val now = System.currentTimeMillis()
        if (lastAutoCheckAt != 0L &&
            now - lastAutoCheckAt < 3_600_000L
        ) {
            return false
        }
        startCheck(manual = false, autoDownload = true, silent = true)
        return true
    }

    fun startCheck(
        manual: Boolean,
        autoDownload: Boolean = true,
        silent: Boolean = false,
    ) {
        if (busy) {
            dialogVisible = true
            return
        }
        if (!manual) lastAutoCheckAt = System.currentTimeMillis()
        lastManual = manual
        lastAutoDownload = autoDownload
        lastSilent = silent
        state = UpdateFlowState.Checking
        statusText = "正在检查更新…"
        dialogVisible = !silent
        val gen = ++generation
        job = scope.launch {
            val result = withContext(Dispatchers.IO) {
                UpdateChecker.check(appContext, manual = manual)
            }
            if (gen != generation) return@launch
            when (result) {
                is UpdateChecker.Result.Available -> {
                    statusText = "发现${updateKindLabel(result.update)} ${result.update.version}"
                    if (autoDownload &&
                        result.update.asset != null
                    ) {
                        startDownload(result.update)
                    } else {
                        state = UpdateFlowState.Available(
                            result.update,
                        )
                        dialogVisible = true
                    }
                }
                is UpdateChecker.Result.UpToDate -> {
                    state = UpdateFlowState.UpToDate(result.notes)
                    statusText = "已是最新版本"
                    dialogVisible = !silent
                }
                is UpdateChecker.Result.Failed -> {
                    state = UpdateFlowState.Failed(result.message)
                    statusText = result.message
                    dialogVisible = !silent
                }
            }
        }
    }

    /** 开始（或重试）下载指定版本；已下好校验通过的直接进 Ready。 */
    fun startDownload(update: UpdateChecker.Update) {
        if (state is UpdateFlowState.Downloading) return
        val gen = ++generation
        downloadCancelled = false
        // 有可续传的 .part 时初始进度直接显示已下部分
        state = UpdateFlowState.Downloading(
            update,
            UpdateDownloader.partialBytes(appContext, update),
            update.asset?.size ?: -1L,
        )
        statusText = "正在下载新版本 ${update.version}…"
        dialogVisible = true
        job = scope.launch {
            val result = withContext(Dispatchers.IO) {
                UpdateDownloader.download(
                    appContext,
                    update,
                    isCancelled = { downloadCancelled },
                    onProgress = { downloaded, total ->
                        // 下载线程回调；快照状态可跨线程写
                        if (!downloadCancelled && gen == generation) {
                            state = UpdateFlowState.Downloading(
                                update, downloaded, total,
                            )
                        }
                    },
                )
            }
            if (gen != generation) return@launch
            when (result) {
                is UpdateDownloader.DownloadResult.Success -> {
                    state = UpdateFlowState.Ready(
                        update, result.file,
                    )
                    statusText = "新版本 ${update.version} 已下载，" +
                        "可立即安装"
                    // 后台下载下完也要弹安装提示
                    dialogVisible = true
                }
                is UpdateDownloader.DownloadResult.Failed -> {
                    state = UpdateFlowState.Failed(
                        result.message, update,
                    )
                    statusText = result.message
                    dialogVisible = true
                }
                UpdateDownloader.DownloadResult.Busy -> {
                    // 另一控制器(启动自动更新)正在下：跟随其进度，
                    // 绝不显示「更新失败」。等它下完进 Ready，
                    // 失败则本控制器接手重试一次下载。
                    statusText = "正在下载新版本 ${update.version}…"
                    dialogVisible = true
                    while (UpdateDownloader.isDownloading &&
                        gen == generation && !downloadCancelled
                    ) {
                        state = UpdateFlowState.Downloading(
                            update,
                            UpdateDownloader.activeDownloaded,
                            UpdateDownloader.activeTotal,
                        )
                        delay(400)
                    }
                    if (gen != generation || downloadCancelled) {
                        return@launch
                    }
                    val existing = withContext(Dispatchers.IO) {
                        UpdateDownloader.downloadedFile(
                            appContext, update,
                        )
                    }
                    if (existing != null) {
                        state = UpdateFlowState.Ready(update, existing)
                        statusText = "新版本 ${update.version} 已下载，可立即安装"
                        dialogVisible = true
                    } else {
                        // 对方失败/取消：自己接手（.part 续传）
                        state = UpdateFlowState.Idle
                        startDownload(update)
                    }
                }
                UpdateDownloader.DownloadResult.Cancelled -> {
                    state = UpdateFlowState.Idle
                    statusText = ""
                    dialogVisible = false
                }
            }
        }
    }

    private var installing = false

    /**
     * 「立即安装」：没许可先去系统设置开启；有许可在 IO
     * 线程复验安装包（大小/哈希/包名/版本，防下载后被
     * 换或损坏）再拉系统安装器。
     */
    fun install() {
        if (installing) return
        val (update, file) = when (val current = state) {
            is UpdateFlowState.Ready -> current.update to current.file
            is UpdateFlowState.NeedPermission ->
                current.update to current.file
            else -> return
        }
        if (!UpdateDownloader.canInstall(appContext)) {
            state = UpdateFlowState.NeedPermission(update, file)
            dialogVisible = true
            return
        }
        installing = true
        statusText = "正在校验安装包…"
        scope.launch {
            val opened = withContext(Dispatchers.IO) {
                UpdateDownloader.installApk(appContext, update, file)
            }
            installing = false
            if (opened) {
                statusText = "已打开系统安装器，点「安装」完成更新"
                dialogVisible = false
                state = UpdateFlowState.Idle
            } else {
                state = UpdateFlowState.Failed(
                    "安装包校验不通过或无法打开系统安装器，" +
                        "请重试下载",
                    update,
                )
                statusText = "安装失败，请重试下载"
                dialogVisible = true
            }
        }
    }

    fun openInstallPermissionSettings() {
        if (!UpdateDownloader
                .openInstallPermissionSettings(appContext)
        ) {
            statusText = "无法打开系统设置，请到系统设置里" +
                "允许绿果视频安装未知应用"
        }
    }

    /** 忽略此版本：停下载、记 ignoredUpdate、关弹窗。 */
    fun ignore(update: UpdateChecker.Update) {
        cancelDownload()
        UpdateChecker.ignoreUpdate(appContext, update)
        state = UpdateFlowState.Idle
        statusText = "已忽略版本 ${update.version}"
        dialogVisible = false
    }

    /** 关闭自动更新：停下载、关 checkUpdates、关弹窗。 */
    fun disableAutoUpdate() {
        cancelDownload()
        UpdateChecker.setCheckEnabled(appContext, false)
        state = UpdateFlowState.Idle
        statusText = "已关闭自动更新"
        dialogVisible = false
    }

    /** 失败重试：有版本信息重下，否则重新检查。 */
    fun retry() {
        val failed = state as? UpdateFlowState.Failed ?: return
        val update = failed.update
        if (update?.asset != null) {
            startDownload(update)
        } else {
            state = UpdateFlowState.Idle
            startCheck(lastManual, lastAutoDownload, lastSilent)
        }
    }

    /** 关弹窗（下载中即转后台下载，任务继续；检查中则取消检查）。 */
    fun dismissDialog() {
        dialogVisible = false
        if (state is UpdateFlowState.Checking) {
            cancelDownload()
            state = UpdateFlowState.Idle
            statusText = ""
            return
        }
        if (state is UpdateFlowState.UpToDate ||
            state is UpdateFlowState.Failed ||
            state is UpdateFlowState.Available
        ) {
            state = UpdateFlowState.Idle
        }
    }


    private fun cancelDownload() {
        generation++
        downloadCancelled = true
        job?.cancel()
        job = null
    }

    /**
     * 浏览器兜底：优先打开镜像的安装包直链（直连
     * GitHub 在部分网络打不开），其次直连资产、发布页；
     * 无匹配资产时只有发布页。
     */
    fun openBrowserDownload(update: UpdateChecker.Update) {
        val urls = UpdateDownloader.browserFallbackUrls(
            appContext, update,
        )
        val openedUrl = urls.firstOrNull { url ->
            runCatching {
                appContext.startActivity(
                    Intent(Intent.ACTION_VIEW, Uri.parse(url))
                        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
                )
                true
            }.getOrDefault(false)
        }
        if (openedUrl != null) {
            statusText = if (update.asset != null) {
                "已在浏览器打开安装包下载链接"
            } else {
                "已在浏览器打开发布页"
            }
            dismissDialog()
        } else {
            statusText = "无法打开浏览器，发布页：${update.url}"
            dialogVisible = false
        }
    }
}

@Composable
fun rememberUpdateFlow(): UpdateFlowController {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    return remember(context, scope) {
        UpdateFlowController(context.applicationContext, scope)
    }
}

private fun formatMb(bytes: Long): String =
    String.format(Locale.US, "%.1f MB", bytes / 1048576.0)

@Composable
private fun UpdateNotes(update: UpdateChecker.Update) {
    if (update.notes.isBlank()) return
    Spacer(Modifier.height(8.dp))
    Text(
        update.notes,
        fontSize = 13.sp,
        lineHeight = 18.sp,
        color = MaterialTheme.colorScheme.onSurfaceVariant,
        modifier = Modifier
            .fillMaxWidth()
            .heightIn(max = 180.dp)
            .verticalScroll(rememberScrollState()),
    )
}

/** 更新流程弹窗：按控制器状态渲染，宿主只需摆这一行。 */
@Composable
fun UpdateFlowDialog(flow: UpdateFlowController) {
    if (!flow.dialogVisible) return
    // TV 状态切换重新落安全钮：初始焦点带状态 key（只认
    // 状态种类+版本，不带下载进度，进度刷新不抢焦）。
    // 安全钮 = 取消/以后再说/后台下载/知道了/关闭，
    // 不落忽略/关闭自动更新/立即安装等不可逆项。
    // GlassAlertDialog 的 dismiss 组初始请求先跑、本钮
    // 初始请求后跑，最终落安全钮；手机 tvInitialFocus
    // 不请求、焦点环零宽，触摸路径不变。
    val focusKey = when (val s = flow.state) {
        UpdateFlowState.Idle -> "idle"
        UpdateFlowState.Checking -> "checking"
        is UpdateFlowState.Available ->
            "available:${s.update.version}"
        is UpdateFlowState.Downloading ->
            "downloading:${s.update.version}"
        is UpdateFlowState.Ready -> "ready:${s.update.version}"
        is UpdateFlowState.NeedPermission ->
            "permission:${s.update.version}"
        is UpdateFlowState.UpToDate -> "uptodate"
        is UpdateFlowState.Failed ->
            "failed:${s.update?.version}:${s.message}"
    }
    val safeFocus = Modifier.tvInitialFocus(focusKey)
        .tvFocusHighlight(RoundedCornerShape(50))
    val plainFocus = Modifier.tvFocusHighlight(RoundedCornerShape(50))
    when (val state = flow.state) {
        UpdateFlowState.Idle -> Unit
        UpdateFlowState.Checking -> GlassAlertDialog(
            onDismissRequest = { flow.dismissDialog() },
            title = { Text("检查更新") },
            text = { Text("正在检查新版本…") },
            confirmButton = {},
            dismissButton = {
                TextButton(
                    onClick = { flow.dismissDialog() },
                    modifier = safeFocus,
                ) {
                    Text("取消")
                }
            },
        )
        is UpdateFlowState.Available -> GlassAlertDialog(
            onDismissRequest = { flow.dismissDialog() },
            title = { Text("发现${updateKindLabel(state.update)} ${state.update.version}") },
            text = {
                Column {
                    Text(
                        if (state.update.asset != null) {
                            "下载安装包后点「立即安装」，在系统" +
                                "安装器里确认一次即可覆盖更新。"
                        } else {
                            "发布里没有适合本设备的安装包，" +
                                "可到发布页手动下载。"
                        },
                    )
                    UpdateNotes(state.update)
                }
            },
            confirmButton = {
                if (state.update.asset != null) {
                    TextButton(
                        onClick = {
                            flow.startDownload(state.update)
                        },
                        modifier = plainFocus,
                    ) { Text("下载更新") }
                } else {
                    TextButton(
                        onClick = {
                            flow.openBrowserDownload(state.update)
                        },
                        modifier = plainFocus,
                    ) { Text("去发布页") }
                }
            },
            dismissButton = {
                Row {
                    TextButton(
                        onClick = { flow.ignore(state.update) },
                        modifier = plainFocus,
                    ) { Text("忽略此版本") }
                    TextButton(
                        onClick = { flow.dismissDialog() },
                        modifier = safeFocus,
                    ) {
                        Text("以后再说")
                    }
                }
            },
        )
        is UpdateFlowState.Downloading -> {
            val percent = if (state.total > 0) {
                (state.downloaded * 100 / state.total)
                    .toInt().coerceIn(0, 100)
            } else {
                -1
            }
            GlassAlertDialog(
                onDismissRequest = { flow.dismissDialog() },
                title = {
                    Text("正在下载新版本 ${state.update.version}")
                },
                text = {
                    Column {
                        if (percent >= 0) {
                            LinearProgressIndicator(
                                progress = { percent / 100f },
                                modifier = Modifier.fillMaxWidth(),
                            )
                            Spacer(Modifier.height(8.dp))
                            Text(
                                "$percent% · " +
                                    "${formatMb(state.downloaded)} / " +
                                    formatMb(state.total),
                                fontSize = 13.sp,
                                color = MaterialTheme.colorScheme
                                    .onSurfaceVariant,
                            )
                        } else {
                            LinearProgressIndicator(
                                modifier = Modifier.fillMaxWidth(),
                            )
                            Spacer(Modifier.height(8.dp))
                            Text(
                                "已下载 ${formatMb(state.downloaded)}",
                                fontSize = 13.sp,
                                color = MaterialTheme.colorScheme
                                    .onSurfaceVariant,
                            )
                        }
                        UpdateNotes(state.update)
                    }
                },
                confirmButton = {
                    TextButton(
                        onClick = { flow.dismissDialog() },
                        modifier = safeFocus,
                    ) {
                        Text("后台下载")
                    }
                },
                dismissButton = {
                    Row {
                        TextButton(
                            onClick = { flow.ignore(state.update) },
                            modifier = plainFocus,
                        ) { Text("忽略此版本") }
                        TextButton(
                            onClick = { flow.disableAutoUpdate() },
                            modifier = plainFocus,
                        ) { Text("关闭自动更新") }
                    }
                },
            )
        }
        is UpdateFlowState.Ready -> GlassAlertDialog(
            onDismissRequest = { flow.dismissDialog() },
            title = { Text("新版本 ${state.update.version} 已下载") },
            text = {
                Column {
                    Text(
                        "点「立即安装」后在系统安装器里确认一次，" +
                            "即可覆盖更新，数据保留。",
                    )
                    UpdateNotes(state.update)
                }
            },
            confirmButton = {
                TextButton(
                    onClick = { flow.install() },
                    modifier = plainFocus,
                ) {
                    Text("立即安装")
                }
            },
            dismissButton = {
                Row {
                    TextButton(
                        onClick = { flow.ignore(state.update) },
                        modifier = plainFocus,
                    ) { Text("忽略此版本") }
                    TextButton(
                        onClick = { flow.dismissDialog() },
                        modifier = safeFocus,
                    ) {
                        Text("以后再说")
                    }
                }
            },
        )
        is UpdateFlowState.NeedPermission -> GlassAlertDialog(
            onDismissRequest = { flow.dismissDialog() },
            title = { Text("需要安装许可") },
            text = {
                Text(
                    "新版本 ${state.update.version} 已下载。安装前" +
                        "需在系统设置里允许绿果视频「安装未知" +
                        "应用」，开启后回来点「立即安装」。",
                )
            },
            confirmButton = {
                TextButton(
                    onClick = {
                        flow.openInstallPermissionSettings()
                    },
                    modifier = plainFocus,
                ) { Text("去开启许可") }
            },
            dismissButton = {
                Row {
                    TextButton(
                        onClick = { flow.install() },
                        modifier = plainFocus,
                    ) {
                        Text("已开启，立即安装")
                    }
                    TextButton(
                        onClick = { flow.dismissDialog() },
                        modifier = safeFocus,
                    ) {
                        Text("以后再说")
                    }
                }
            },
        )
        is UpdateFlowState.UpToDate -> GlassAlertDialog(
            onDismissRequest = { flow.dismissDialog() },
            title = { Text("已是最新版本") },
            text = {
                Column {
                    Text(
                        "当前已是最新版本：" +
                            UpdateChecker.currentVersion(
                                LocalContext.current,
                            ) + "(" +
                            UpdateChecker.currentVersionCode(
                                LocalContext.current,
                            ) + ")。",
                    )
                    // 更新日志：已最新也显示当前版发布说明
                    if (state.notes.isNotBlank()) {
                        Spacer(Modifier.height(8.dp))
                        Text(
                            state.notes,
                            fontSize = 13.sp,
                            lineHeight = 18.sp,
                            color = MaterialTheme.colorScheme
                                .onSurfaceVariant,
                            modifier = Modifier
                                .fillMaxWidth()
                                .heightIn(max = 240.dp)
                                .verticalScroll(
                                    rememberScrollState(),
                                ),
                        )
                    }
                }
            },
            confirmButton = {
                TextButton(
                    onClick = { flow.dismissDialog() },
                    modifier = safeFocus,
                ) {
                    Text("知道了")
                }
            },
        )
        is UpdateFlowState.Failed -> GlassAlertDialog(
            onDismissRequest = { flow.dismissDialog() },
            title = { Text("更新失败") },
            text = {
                Text(
                    state.message,
                    modifier = Modifier
                        .heightIn(max = 240.dp)
                        .verticalScroll(rememberScrollState()),
                )
            },
            confirmButton = {
                Row {
                    if (state.update != null) {
                        TextButton(
                            onClick = {
                                flow.openBrowserDownload(state.update)
                            },
                            modifier = plainFocus,
                        ) { Text("浏览器下载") }
                    }
                    TextButton(
                        onClick = { flow.retry() },
                        modifier = plainFocus,
                    ) {
                        Text("重试")
                    }
                }
            },
            dismissButton = {
                TextButton(
                    onClick = { flow.dismissDialog() },
                    modifier = safeFocus,
                ) {
                    Text("关闭")
                }
            },
        )
    }
}


/** 更新种类文案：内测/回滚与正式区分，不混称新版本。 */
private fun updateKindLabel(
    update: UpdateChecker.Update,
): String = when {
    update.isBeta -> "内测版"
    update.isRollback -> "可回滚正式版"
    else -> "新版本"
}
