package com.lvguo.video.ui

import android.webkit.CookieManager
import android.webkit.WebResourceError
import android.webkit.WebResourceRequest
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Button
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.platform.LocalContext
import com.lvguo.video.data.CrashReporter
import com.lvguo.video.data.DownloadDirSettings
import com.lvguo.video.data.UpdateChecker
import com.lvguo.video.playback.KernelMemory
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView

/**
 * 模块登录页：WebView 打开模块自有登录页，手机号/验证码全在页内完成；
 * 宿主不读 Cookie、不读令牌，关闭后由数据层调模块查状态/同步历史。
 */
@Composable
fun LoginWebViewScreen(
    moduleName: String,
    url: String,
    onClose: () -> Unit = {},
) {
    var loadError by remember { mutableStateOf("") }
    Column(Modifier.fillMaxSize()) {
        Row(
            Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Box(
                Modifier.glassSurface(RoundedCornerShape(50), elevation = 2.dp)
                    .clickable { onClose() }
                    .padding(horizontal = 14.dp, vertical = 11.dp)
            ) { Text("完成", fontSize = 15.sp, fontWeight = FontWeight.Medium) }
            Spacer(Modifier.width(12.dp))
            Column(Modifier.weight(1f)) {
                Text("$moduleName 登录", fontWeight = FontWeight.SemiBold, fontSize = 17.sp)
                Text(
                    loadError.ifEmpty {
                        "登录在模块自己的页面内完成，绿果不收集账号信息；" +
                            "登录成功后点「完成」"
                    },
                    fontSize = 11.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
        }
        AndroidView(
            factory = { ctx ->
                WebView(ctx).apply {
                    settings.javaScriptEnabled = true
                    settings.domStorageEnabled = true
                    settings.mixedContentMode =
                        WebSettings.MIXED_CONTENT_COMPATIBILITY_MODE
                    // 去掉 WebView 的 "; wv" 标记：部分登录服务
                    // 对内嵌 WebView UA 直接拒绝发码/验码
                    settings.userAgentString = settings.userAgentString
                        .replace("; wv", "")
                    val loginWebView = this
                    CookieManager.getInstance().apply {
                        setAcceptCookie(true)
                        setAcceptThirdPartyCookies(loginWebView, true)
                    }
                    webViewClient = object : WebViewClient() {
                        override fun onReceivedError(
                            view: WebView?,
                            request: WebResourceRequest?,
                            error: WebResourceError?,
                        ) {
                            if (request?.isForMainFrame == true) {
                                loadError = "登录页加载失败：" +
                                    (error?.description?.toString()
                                        ?: "网络错误") +
                                    "，请检查网络后重新打开"
                            }
                        }

                        override fun onPageFinished(
                            view: WebView?,
                            finishedUrl: String?,
                        ) {
                            loadError = ""
                            CookieManager.getInstance().flush()
                        }
                    }
                    tag = url
                    loadUrl(url)
                }
            },
            update = { view ->
                if (view.tag != url) {
                    view.tag = url
                    view.loadUrl(url)
                }
            },
            modifier = Modifier.fillMaxSize(),
        )
    }
}

/**
 * 诊断页（10.5，对齐 iOS DiagnosticsView）：上半是数据层
 * 统计文本（版本/模块状态/下载任务/存储/日记），下半
 * 结构化区：内核记忆查看与清除、下载任务摘要、上次
 * 崩溃取证（10.6）、检查更新（9.10）、备份入口。
 * onBackup 由宿主接 AppState.exportBackup，未接时
 * 不摆按钮（不摆假入口）。
 */
@Composable
fun DiagnosticsScreen(
    text: String,
    onBack: () -> Unit = {},
    onRefresh: () -> Unit = {},
    onClearCache: () -> Unit = {},
    onBackup: (() -> Unit)? = null,
) {
    val context = LocalContext.current
    var kernelTick by remember { mutableStateOf(0) }
    var crashText by remember { mutableStateOf("") }
    // 自动更新共享流程（同启动/「我的」）：手动查、查到即下
    val updateFlow = rememberUpdateFlow()
    LaunchedEffect(Unit) {
        KernelMemory.init(context)
        kernelTick++
        crashText = withContext(Dispatchers.IO) {
            CrashReporter.pendingText(context)
        }
    }
    Column(Modifier.fillMaxSize()) {
        Row(
            Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Box(Modifier.size(44.dp).glassSurface(RoundedCornerShape(50), elevation = 2.dp).clickable { onBack() }, contentAlignment = Alignment.Center) { LvIconView(LvIcon.CHEVRON_LEFT, size = 18.dp, tint = MaterialTheme.colorScheme.onSurface) }
            Spacer(Modifier.width(10.dp))
            Text("诊断", fontSize = 19.sp, fontWeight = FontWeight.Bold)
        }
        Column(
            Modifier.fillMaxSize()
                .verticalScroll(rememberScrollState()),
        ) {
            GlassCard(Modifier.fillMaxWidth().padding(horizontal = 16.dp)) {
                Text(
                    text.ifEmpty { "正在统计…" },
                    fontSize = 13.sp,
                    lineHeight = 20.sp,
                    modifier = Modifier.padding(16.dp),
                )
            }
            Spacer(Modifier.height(16.dp))
            GlassCard(Modifier.fillMaxWidth().padding(horizontal = 16.dp)) {
                Column(Modifier.padding(16.dp)) {
                    Text(
                        "播放内核记忆",
                        fontWeight = FontWeight.Bold, fontSize = 15.sp,
                    )
                    val count = remember(kernelTick) {
                        KernelMemory.entryCount()
                    }
                    Text(
                        if (count > 0) {
                            "已记住 $count 个来源上次播成功的内核，" +
                                "自动档按此选核"
                        } else {
                            "暂无记忆，自动档按默认规则选核"
                        },
                        fontSize = 13.sp,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                    if (count > 0) {
                        TextButton(onClick = {
                            KernelMemory.clear()
                            kernelTick++
                        }) { Text("清除内核记忆") }
                    }
                    Spacer(Modifier.height(8.dp))
                    Text(
                        "下载任务",
                        fontWeight = FontWeight.Bold, fontSize = 15.sp,
                    )
                    Text(
                        DownloadDirSettings.store?.taskSummary()
                            ?: "下载引擎尚未就绪",
                        fontSize = 13.sp,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                    Spacer(Modifier.height(8.dp))
                    Text(
                        "版本与更新",
                        fontWeight = FontWeight.Bold, fontSize = 15.sp,
                    )
                    Text(
                        "当前版本 " +
                            UpdateChecker.currentVersion(context)
                                .ifEmpty { "未知" } +
                            if (updateFlow.statusText.isNotEmpty()) {
                                " · ${updateFlow.statusText}"
                            } else {
                                ""
                            },
                        fontSize = 13.sp,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                    TextButton(
                        onClick = {
                            updateFlow.startCheck(
                                manual = true,
                                autoDownload = true,
                            )
                        },
                    ) { Text("检查更新") }
                    UpdateFlowDialog(updateFlow)
                }
            }
            if (crashText.isNotEmpty()) {
                Spacer(Modifier.height(16.dp))
                GlassCard(
                    Modifier.fillMaxWidth().padding(horizontal = 16.dp),
                ) {
                    Column(Modifier.padding(16.dp)) {
                        Text(
                            "上次崩溃",
                            fontWeight = FontWeight.Bold, fontSize = 15.sp,
                        )
                        Text(
                            crashText,
                            fontSize = 11.sp,
                            lineHeight = 15.sp,
                            color = MaterialTheme.colorScheme
                                .onSurfaceVariant,
                        )
                        TextButton(onClick = {
                            CrashReporter.clear(context)
                            crashText = ""
                        }) { Text("清除崩溃记录") }
                    }
                }
            }
            Spacer(Modifier.height(16.dp))
            Row(
                Modifier.padding(horizontal = 16.dp),
                horizontalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                OutlinedButton(onClick = onRefresh) { Text("重新统计") }
                Button(onClick = onClearCache) { Text("清理缓存") }
                if (onBackup != null) {
                    OutlinedButton(onClick = onBackup) {
                        Text("导出备份")
                    }
                }
            }
            Spacer(Modifier.height(96.dp))
        }
    }
}
