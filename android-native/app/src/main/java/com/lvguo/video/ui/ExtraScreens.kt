package com.lvguo.video.ui

import android.webkit.WebView
import android.webkit.WebViewClient
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import com.lvguo.video.data.FileSource
import com.lvguo.video.data.ScrapeGroup
import com.lvguo.video.data.formatBytes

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
    Column(Modifier.fillMaxSize()) {
        Row(
            Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 10.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Box(
                Modifier.glassSurface(RoundedCornerShape(50), elevation = 2.dp)
                    .clickable { onClose() }
                    .padding(horizontal = 14.dp, vertical = 7.dp)
            ) { Text("关闭", fontSize = 13.sp, fontWeight = FontWeight.Medium) }
            Spacer(Modifier.width(12.dp))
            Column(Modifier.weight(1f)) {
                Text("$moduleName 登录", fontWeight = FontWeight.Bold, fontSize = 16.sp)
                Text(
                    "登录在模块自己的页面内完成，绿果不收集账号信息",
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
                    webViewClient = WebViewClient()
                    loadUrl(url)
                }
            },
            modifier = Modifier.fillMaxSize(),
        )
    }
}

/** 诊断页：版本/模块/存储占用，缓存清理真执行。 */
@Composable
fun DiagnosticsScreen(
    text: String,
    onBack: () -> Unit = {},
    onRefresh: () -> Unit = {},
    onClearCache: () -> Unit = {},
) {
    Column(Modifier.fillMaxSize()) {
        Row(
            Modifier.fillMaxWidth().padding(8.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Box(Modifier.size(36.dp).glassSurface(RoundedCornerShape(50), elevation = 2.dp).clickable { onBack() }, contentAlignment = Alignment.Center) { LvIconView(LvIcon.CHEVRON_LEFT, size = 18.dp, tint = MaterialTheme.colorScheme.onSurface) }
            Spacer(Modifier.width(10.dp))
            Text("诊断", fontSize = 19.sp, fontWeight = FontWeight.Bold)
        }
        GlassCard(Modifier.fillMaxWidth().padding(horizontal = 16.dp)) {
            Text(
                text.ifEmpty { "正在统计…" },
                fontSize = 13.sp,
                lineHeight = 20.sp,
                modifier = Modifier.padding(16.dp),
            )
        }
        Spacer(Modifier.height(16.dp))
        Row(
            Modifier.padding(horizontal = 16.dp),
            horizontalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            OutlinedButton(onClick = onRefresh) { Text("重新统计") }
            Button(onClick = onClearCache) { Text("清理缓存") }
        }
    }
}

/**
 * 文件源页：本地目录/本地文件/WebDAV 添加与浏览，
 * 打开后按文件名刮削分组片库（封面占位，点集播放）。
 */
@Composable
fun FileSourcesScreen(
    sources: List<FileSource>,
    groups: List<ScrapeGroup>,
    currentTitle: String,
    loading: Boolean,
    onBack: () -> Unit = {},
    onAddLocalTree: () -> Unit = {},
    onAddLocalFiles: () -> Unit = {},
    onAddWebDav: (String, String, String, String) -> Unit = { _, _, _, _ -> },
    onOpenSource: (FileSource) -> Unit = {},
    onRemoveSource: (FileSource) -> Unit = {},
    onPlayGroup: (ScrapeGroup, Int) -> Unit = { _, _ -> },
) {
    var showWebDav by remember { mutableStateOf(false) }
    var davName by remember { mutableStateOf("") }
    var davUrl by remember { mutableStateOf("") }
    var davUser by remember { mutableStateOf("") }
    var davPass by remember { mutableStateOf("") }
    var expandedGroup by remember { mutableStateOf<String?>(null) }

    Column(Modifier.fillMaxSize()) {
        Row(
            Modifier.fillMaxWidth().padding(8.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Box(Modifier.size(36.dp).glassSurface(RoundedCornerShape(50), elevation = 2.dp).clickable { onBack() }, contentAlignment = Alignment.Center) { LvIconView(LvIcon.CHEVRON_LEFT, size = 18.dp, tint = MaterialTheme.colorScheme.onSurface) }
            Spacer(Modifier.width(10.dp))
            Text("文件源", fontSize = 19.sp, fontWeight = FontWeight.Bold)
        }
        Row(
            Modifier.padding(horizontal = 16.dp),
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            GlassChip("选本地目录") { onAddLocalTree() }
            GlassChip("选本地文件") { onAddLocalFiles() }
            GlassChip("添加 WebDAV", selected = showWebDav) {
                showWebDav = !showWebDav
            }
        }
        if (showWebDav) {
            GlassCard(Modifier.fillMaxWidth().padding(16.dp)) {
                Column(Modifier.padding(14.dp)) {
                    OutlinedTextField(
                        davName, { davName = it }, Modifier.fillMaxWidth(),
                        placeholder = { Text("名称（可空）") }, singleLine = true,
                    )
                    Spacer(Modifier.height(8.dp))
                    OutlinedTextField(
                        davUrl, { davUrl = it }, Modifier.fillMaxWidth(),
                        placeholder = { Text("https://example.com/dav/") },
                        singleLine = true,
                    )
                    Spacer(Modifier.height(8.dp))
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        OutlinedTextField(
                            davUser, { davUser = it }, Modifier.weight(1f),
                            placeholder = { Text("用户名") }, singleLine = true,
                        )
                        OutlinedTextField(
                            davPass, { davPass = it }, Modifier.weight(1f),
                            placeholder = { Text("密码") }, singleLine = true,
                            visualTransformation = PasswordVisualTransformation(),
                        )
                    }
                    Spacer(Modifier.height(10.dp))
                    Button(
                        onClick = {
                            if (davUrl.isNotBlank()) {
                                onAddWebDav(davName, davUrl, davUser, davPass)
                                showWebDav = false
                                davPass = ""
                            }
                        },
                        modifier = Modifier.fillMaxWidth(),
                    ) { Text("添加并打开") }
                }
            }
        }
        if (sources.isEmpty()) {
            EmptyState("还没有文件源，选本地目录/文件或添加 WebDAV")
            return@Column
        }
        LazyColumn(
            Modifier.fillMaxSize(),
            contentPadding = PaddingValues(12.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            items(sources, key = { it.id }) { source ->
                GlassCard(Modifier.fillMaxWidth()) {
                    Row(
                        Modifier.padding(14.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Column(Modifier.weight(1f)) {
                            Text(source.name, fontWeight = FontWeight.Bold)
                            Text(
                                when (source.kind) {
                                    "localTree" -> "本地目录"
                                    "localFiles" -> "本地文件"
                                    else -> "WebDAV · ${source.root}"
                                },
                                fontSize = 12.sp,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                                maxLines = 1, overflow = TextOverflow.Ellipsis,
                            )
                        }
                        OutlinedButton(onClick = { onOpenSource(source) }) {
                            Text("打开")
                        }
                        TextButton(onClick = { onRemoveSource(source) }) {
                            Text("删除")
                        }
                    }
                }
            }
            if (loading) {
                item {
                    Box(
                        Modifier.fillMaxWidth().padding(24.dp),
                        Alignment.Center,
                    ) { CircularProgressIndicator() }
                }
            }
            if (currentTitle.isNotEmpty() && groups.isNotEmpty()) {
                item {
                    Text(
                        "片库 · $currentTitle（${groups.size} 部）",
                        fontWeight = FontWeight.Bold, fontSize = 16.sp,
                        modifier = Modifier.padding(top = 10.dp, start = 4.dp),
                    )
                }
                items(groups, key = { it.title }) { group ->
                    GlassCard(Modifier.fillMaxWidth()) {
                        Column(Modifier.padding(12.dp)) {
                            Row(
                                Modifier.fillMaxWidth().clickable {
                                    if (group.episodes.size == 1) {
                                        onPlayGroup(group, 0)
                                    } else {
                                        expandedGroup =
                                            if (expandedGroup == group.title) {
                                                null
                                            } else {
                                                group.title
                                            }
                                    }
                                },
                                verticalAlignment = Alignment.CenterVertically,
                            ) {
                                CoverImage(
                                    "", group.title,
                                    Modifier.size(width = 48.dp, height = 64.dp)
                                        .clip(RoundedCornerShape(8.dp)),
                                )
                                Spacer(Modifier.width(12.dp))
                                Column(Modifier.weight(1f)) {
                                    Text(
                                        group.title, fontWeight = FontWeight.Medium,
                                        maxLines = 2,
                                        overflow = TextOverflow.Ellipsis,
                                    )
                                    Text(
                                        if (group.episodes.size > 1) {
                                            "共 ${group.episodes.size} 集 · 点开选集"
                                        } else {
                                            group.episodes.firstOrNull()?.let {
                                                if (it.sizeBytes > 0) {
                                                    formatBytes(it.sizeBytes)
                                                } else {
                                                    "点按播放"
                                                }
                                            } ?: ""
                                        },
                                        fontSize = 12.sp,
                                        color = MaterialTheme.colorScheme
                                            .onSurfaceVariant,
                                    )
                                }
                                LvIconView(LvIcon.PLAY, size = 16.dp, tint = MaterialTheme.colorScheme.onSurfaceVariant)
                            }
                            if (expandedGroup == group.title) {
                                Spacer(Modifier.height(10.dp))
                                group.episodes.forEachIndexed { index, entry ->
                                    Row(
                                        Modifier.fillMaxWidth()
                                            .clickable { onPlayGroup(group, index) }
                                            .padding(vertical = 7.dp),
                                        verticalAlignment = Alignment.CenterVertically,
                                    ) {
                                        Text(
                                            "第 ${index + 1} 集",
                                            fontSize = 13.sp,
                                            fontWeight = FontWeight.Medium,
                                        )
                                        Spacer(Modifier.width(10.dp))
                                        Text(
                                            entry.name, fontSize = 12.sp,
                                            color = MaterialTheme.colorScheme
                                                .onSurfaceVariant,
                                            maxLines = 1,
                                            overflow = TextOverflow.Ellipsis,
                                            modifier = Modifier.weight(1f),
                                        )
                                        if (entry.sizeBytes > 0) {
                                            Text(
                                                formatBytes(entry.sizeBytes),
                                                fontSize = 11.sp,
                                                color = MaterialTheme.colorScheme
                                                    .onSurfaceVariant,
                                            )
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
