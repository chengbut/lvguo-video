package com.lvguo.video.ui

import android.webkit.CookieManager
import android.webkit.WebView
import android.webkit.WebViewClient
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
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
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import com.lvguo.video.data.FileEntry
import com.lvguo.video.data.FileProgress
import com.lvguo.video.data.FileSource
import com.lvguo.video.data.FileSourceMode
import com.lvguo.video.data.FileSourceType
import com.lvguo.video.data.ScrapeGroup
import com.lvguo.video.data.formatBytes
import com.lvguo.video.data.newFileSourceId
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull
import org.json.JSONArray
import kotlin.coroutines.resume
import kotlin.coroutines.suspendCoroutine

/** 文件源页内部导航（对齐 iOS NavigationStack 推入形态）。 */
private sealed interface FsScreen {
    data object SourceList : FsScreen
    data object TypePicker : FsScreen
    data class Form(val type: FileSourceType) : FsScreen
    data class Browser(val source: FileSource) : FsScreen
    data class HttpOpen(val source: FileSource) : FsScreen
}

/**
 * 文件源页（Batch 4 对齐 iOS）：源列表（当前徽标/设当前/删除/
 * 刮削分组）→ 类型选择 → 分类型表单（含云盘网页登录）→
 * 文件浏览器逐层导航 / HTTP 直链打开页。刮削分组片库保留在
 * 列表下方（文件名分组，元数据刮削 Batch 5）。
 */
@Composable
fun FileSourcesScreen(
    sources: List<FileSource>,
    currentSourceId: String,
    groups: List<ScrapeGroup>,
    groupsTitle: String,
    groupsLoading: Boolean,
    progress: Map<String, FileProgress>,
    onBack: () -> Unit = {},
    onAddLocalTree: () -> Unit = {},
    onAddLocalFiles: () -> Unit = {},
    onAddSource: (FileSource) -> Unit = {},
    onRemoveSource: (FileSource) -> Unit = {},
    onSetCurrent: (FileSource) -> Unit = {},
    onOpenGroups: (FileSource) -> Unit = {},
    onPlayGroup: (ScrapeGroup, Int) -> Unit = { _, _ -> },
    listDirectory: suspend (FileSource, String?) -> List<FileEntry> =
        { _, _ -> emptyList() },
    progressKeyOf: (FileSource, FileEntry) -> String = { _, e -> e.href },
    isFavorite: (FileSource, FileEntry) -> Boolean = { _, _ -> false },
    onToggleFavorite: (FileSource, FileEntry) -> Unit = { _, _ -> },
    onDownload: (FileSource, FileEntry) -> Unit = { _, _ -> },
    onPlay: (FileSource, List<FileEntry>, Int) -> Unit = { _, _, _ -> },
    onPlayHttp: (FileSource) -> Unit = {},
    probeCredential: suspend (
        FileSourceType, List<String>,
    ) -> Pair<String?, String> = { _, _ -> null to "" },
    onScrapeFolder: (FileSource, FileEntry) -> Unit = { _, _ -> },
) {
    var screen by remember { mutableStateOf<FsScreen>(FsScreen.SourceList) }

    BackHandler(enabled = screen !is FsScreen.SourceList) {
        screen = when (val current = screen) {
            is FsScreen.Form -> FsScreen.TypePicker
            else -> FsScreen.SourceList
        }
    }

    when (val current = screen) {
        FsScreen.SourceList -> SourceListScreen(
            sources = sources,
            currentSourceId = currentSourceId,
            groups = groups,
            groupsTitle = groupsTitle,
            groupsLoading = groupsLoading,
            onBack = onBack,
            onAddLocalTree = onAddLocalTree,
            onAddLocalFiles = onAddLocalFiles,
            onAdd = { screen = FsScreen.TypePicker },
            onOpen = { source ->
                screen = if (source.type == FileSourceType.HTTP) {
                    FsScreen.HttpOpen(source)
                } else {
                    FsScreen.Browser(source)
                }
            },
            onRemoveSource = onRemoveSource,
            onSetCurrent = onSetCurrent,
            onOpenGroups = onOpenGroups,
            onPlayGroup = onPlayGroup,
        )
        FsScreen.TypePicker -> FileSourceTypePickerScreen(
            onBack = { screen = FsScreen.SourceList },
            onPick = { screen = FsScreen.Form(it) },
        )
        is FsScreen.Form -> FileSourceFormScreen(
            type = current.type,
            onBack = { screen = FsScreen.TypePicker },
            probeCredential = probeCredential,
            onSave = { source ->
                onAddSource(source)
                screen = FsScreen.SourceList
            },
        )
        is FsScreen.Browser -> FileBrowserScreen(
            source = current.source,
            progress = progress,
            onBack = { screen = FsScreen.SourceList },
            listDirectory = listDirectory,
            progressKeyOf = progressKeyOf,
            isFavorite = isFavorite,
            onToggleFavorite = onToggleFavorite,
            onDownload = onDownload,
            onPlay = onPlay,
            onScrapeFolder = { source, entry ->
                onScrapeFolder(source, entry)
                screen = FsScreen.SourceList
            },
        )
        is FsScreen.HttpOpen -> HttpSourceOpenScreen(
            source = current.source,
            onBack = { screen = FsScreen.SourceList },
            onPlay = { onPlayHttp(current.source) },
            onDownload = {
                onDownload(
                    current.source,
                    FileEntry(
                        name = current.source.name,
                        href = current.source.url,
                        isDirectory = false,
                    ),
                )
            },
        )
    }
}

@Composable
private fun FsTopBar(
    title: String,
    onBack: () -> Unit,
    trailing: @Composable () -> Unit = {},
) {
    Row(
        Modifier.fillMaxWidth().padding(8.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Box(
            Modifier.size(36.dp)
                .glassSurface(RoundedCornerShape(50), elevation = 2.dp)
                .clickable { onBack() },
            contentAlignment = Alignment.Center,
        ) {
            LvIconView(
                LvIcon.CHEVRON_LEFT, size = 18.dp,
                tint = MaterialTheme.colorScheme.onSurface,
            )
        }
        Spacer(Modifier.width(10.dp))
        Text(
            title, fontSize = 19.sp, fontWeight = FontWeight.Bold,
            maxLines = 1, overflow = TextOverflow.Ellipsis,
            modifier = Modifier.weight(1f),
        )
        trailing()
    }
}

/** 源列表（对齐 iOS 资源页文件源行 + FileSourceRow）。 */
@Composable
private fun SourceListScreen(
    sources: List<FileSource>,
    currentSourceId: String,
    groups: List<ScrapeGroup>,
    groupsTitle: String,
    groupsLoading: Boolean,
    onBack: () -> Unit,
    onAddLocalTree: () -> Unit,
    onAddLocalFiles: () -> Unit,
    onAdd: () -> Unit,
    onOpen: (FileSource) -> Unit,
    onRemoveSource: (FileSource) -> Unit,
    onSetCurrent: (FileSource) -> Unit,
    onOpenGroups: (FileSource) -> Unit,
    onPlayGroup: (ScrapeGroup, Int) -> Unit,
) {
    var expandedGroup by remember { mutableStateOf<String?>(null) }
    Column(Modifier.fillMaxSize()) {
        FsTopBar("文件源", onBack)
        Row(
            Modifier.padding(horizontal = 16.dp),
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            GlassChip("添加文件源") { onAdd() }
            GlassChip("选本地目录") { onAddLocalTree() }
            GlassChip("选本地文件") { onAddLocalFiles() }
        }
        if (sources.isEmpty()) {
            EmptyState(
                "还没有文件源",
                description = "添加天翼/移动/夸克云盘、WebDAV、" +
                    "HTTP 直链、FTP，或选本地目录/文件",
            )
            return@Column
        }
        LazyColumn(
            Modifier.fillMaxSize(),
            contentPadding = PaddingValues(12.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            items(sources, key = { it.id }) { source ->
                var menuOpen by remember(source.id) {
                    mutableStateOf(false)
                }
                GlassCard(Modifier.fillMaxWidth()) {
                    Row(
                        Modifier.padding(14.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        LvIconView(
                            if (source.nativeMode) {
                                LvIcon.CLOUD
                            } else {
                                LvIcon.DRIVE
                            },
                            size = 22.dp,
                            tint = MaterialTheme.colorScheme.primary,
                        )
                        Spacer(Modifier.width(12.dp))
                        Column(Modifier.weight(1f)) {
                            Row(
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement =
                                    Arrangement.spacedBy(6.dp),
                            ) {
                                Text(
                                    source.name,
                                    fontWeight = FontWeight.Medium,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis,
                                )
                                if (source.id == currentSourceId) {
                                    Box(
                                        Modifier
                                            .clip(RoundedCornerShape(50))
                                            .glassSurface(
                                                RoundedCornerShape(50),
                                                elevation = 1.dp,
                                            )
                                            .padding(
                                                horizontal = 6.dp,
                                                vertical = 2.dp,
                                            )
                                    ) {
                                        Text("当前", fontSize = 10.sp)
                                    }
                                }
                            }
                            Text(
                                "${source.type.label} · ${source.host}",
                                fontSize = 12.sp,
                                color = MaterialTheme.colorScheme
                                    .onSurfaceVariant,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                            )
                        }
                        OutlinedButton(onClick = { onOpen(source) }) {
                            Text("打开")
                        }
                        Box {
                            TextButton(onClick = { menuOpen = true }) {
                                Text("更多")
                            }
                            DropdownMenu(
                                expanded = menuOpen,
                                onDismissRequest = { menuOpen = false },
                            ) {
                                if (source.id != currentSourceId) {
                                    DropdownMenuItem(
                                        text = { Text("设为当前") },
                                        onClick = {
                                            menuOpen = false
                                            onSetCurrent(source)
                                        },
                                    )
                                }
                                DropdownMenuItem(
                                    text = { Text("刮削分组片库") },
                                    onClick = {
                                        menuOpen = false
                                        onOpenGroups(source)
                                    },
                                )
                                DropdownMenuItem(
                                    text = { Text("删除") },
                                    onClick = {
                                        menuOpen = false
                                        onRemoveSource(source)
                                    },
                                )
                            }
                        }
                    }
                }
            }
            if (groupsLoading) {
                item {
                    Box(
                        Modifier.fillMaxWidth().padding(24.dp),
                        Alignment.Center,
                    ) {
                        Column(horizontalAlignment = Alignment.CenterHorizontally) {
                            CircularProgressIndicator()
                            Spacer(Modifier.height(10.dp))
                            Text(
                                "正在刮削分组…",
                                fontSize = 13.sp,
                                color = MaterialTheme.colorScheme
                                    .onSurfaceVariant,
                            )
                        }
                    }
                }
            }
            if (groupsTitle.isNotEmpty() && groups.isNotEmpty()) {
                item {
                    Text(
                        "片库 · $groupsTitle（${groups.size} 部）",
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
                                    Modifier
                                        .size(width = 48.dp, height = 64.dp)
                                        .clip(RoundedCornerShape(8.dp)),
                                )
                                Spacer(Modifier.width(12.dp))
                                Column(Modifier.weight(1f)) {
                                    Text(
                                        group.title,
                                        fontWeight = FontWeight.Medium,
                                        maxLines = 2,
                                        overflow = TextOverflow.Ellipsis,
                                    )
                                    Text(
                                        if (group.episodes.size > 1) {
                                            "共 ${group.episodes.size} 集 · 点开选集"
                                        } else {
                                            group.episodes.firstOrNull()
                                                ?.let {
                                                    if (it.size > 0) {
                                                        formatBytes(it.size)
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
                                LvIconView(
                                    LvIcon.PLAY, size = 16.dp,
                                    tint = MaterialTheme.colorScheme
                                        .onSurfaceVariant,
                                )
                            }
                            if (expandedGroup == group.title) {
                                Spacer(Modifier.height(10.dp))
                                group.episodes.forEachIndexed { index, entry ->
                                    Row(
                                        Modifier.fillMaxWidth()
                                            .clickable {
                                                onPlayGroup(group, index)
                                            }
                                            .padding(vertical = 7.dp),
                                        verticalAlignment =
                                            Alignment.CenterVertically,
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
                                        if (entry.size > 0) {
                                            Text(
                                                formatBytes(entry.size),
                                                fontSize = 11.sp,
                                                color = MaterialTheme
                                                    .colorScheme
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

/** 类型选择（对齐 iOS FileSourceTypePickerView 顺序与副标题）。 */
@Composable
private fun FileSourceTypePickerScreen(
    onBack: () -> Unit,
    onPick: (FileSourceType) -> Unit,
) {
    Column(Modifier.fillMaxSize()) {
        FsTopBar("添加文件源", onBack)
        LazyColumn(
            Modifier.fillMaxSize(),
            contentPadding = PaddingValues(12.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            items(FileSourceType.pickerOrder, key = { it.rawValue }) { type ->
                GlassCard(
                    Modifier.fillMaxWidth(),
                    onClick = { onPick(type) },
                ) {
                    Row(
                        Modifier.padding(16.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Column(Modifier.weight(1f)) {
                            Text(type.label, fontWeight = FontWeight.Medium)
                            Text(
                                when (type) {
                                    FileSourceType.TIANYI,
                                    FileSourceType.MOBILE ->
                                        "网页登录（实验）/ WebDAV 挂载"
                                    FileSourceType.QUARK -> "网页登录（实验）"
                                    FileSourceType.WEBDAV -> "WebDAV 服务器"
                                    FileSourceType.HTTP ->
                                        "单个媒体文件的直链地址"
                                    FileSourceType.FTP -> "FTP 服务器"
                                    FileSourceType.LOCAL -> "本地"
                                },
                                fontSize = 12.sp,
                                color = MaterialTheme.colorScheme
                                    .onSurfaceVariant,
                            )
                        }
                        LvIconView(
                            LvIcon.CHEVRON_RIGHT, size = 16.dp,
                            tint = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                }
            }
        }
    }
}

/**
 * 添加文件源表单（对齐 iOS FileSourceFormView）：字段随类型/接入
 * 方式变化；天翼/移动可选原生登录/WebDAV 挂载，夸克恒原生。
 */
@Composable
private fun FileSourceFormScreen(
    type: FileSourceType,
    onBack: () -> Unit,
    probeCredential: suspend (
        FileSourceType, List<String>,
    ) -> Pair<String?, String>,
    onSave: (FileSource) -> Unit,
) {
    var name by remember { mutableStateOf("") }
    var server by remember { mutableStateOf("") }
    var username by remember { mutableStateOf("") }
    var password by remember { mutableStateOf("") }
    var url by remember { mutableStateOf("") }
    var portText by remember { mutableStateOf("") }
    var path by remember { mutableStateOf("") }
    var mode by remember { mutableStateOf(FileSourceMode.NATIVE) }
    var credential by remember { mutableStateOf("") }
    var loginDone by remember { mutableStateOf(false) }
    var showLogin by remember { mutableStateOf(false) }

    val isCloud = type == FileSourceType.TIANYI ||
        type == FileSourceType.MOBILE || type == FileSourceType.QUARK
    val canPickMode = type == FileSourceType.TIANYI ||
        type == FileSourceType.MOBILE
    val canSave = name.isNotBlank() && when (type) {
        FileSourceType.HTTP -> url.isNotBlank()
        FileSourceType.FTP, FileSourceType.WEBDAV -> server.isNotBlank()
        else -> if (mode == FileSourceMode.NATIVE) {
            credential.isNotBlank()
        } else {
            server.isNotBlank()
        }
    }

    if (showLogin) {
        CloudLoginScreen(
            type = type,
            probeCredential = probeCredential,
            onBack = { showLogin = false },
            onCredential = { captured ->
                credential = captured
                loginDone = true
                showLogin = false
            },
        )
        return
    }

    Column(Modifier.fillMaxSize()) {
        FsTopBar("添加${type.label}", onBack) {
            TextButton(
                enabled = canSave,
                onClick = {
                    onSave(
                        FileSource(
                            id = newFileSourceId(),
                            name = name.trim(),
                            type = type,
                            server = server.trim(),
                            username = username.trim(),
                            password = password,
                            url = url.trim(),
                            mode = when {
                                type == FileSourceType.QUARK ->
                                    FileSourceMode.NATIVE
                                isCloud -> mode
                                else -> FileSourceMode.WEBDAV
                            },
                            cookie = credential.trim(),
                            port = portText.trim().toIntOrNull() ?: 0,
                            path = path.trim(),
                        )
                    )
                },
            ) { Text("保存", fontWeight = FontWeight.Bold) }
        }
        Column(
            Modifier.fillMaxSize().verticalScroll(rememberScrollState())
                .padding(16.dp),
            verticalArrangement = Arrangement.spacedBy(14.dp),
        ) {
            FormSection("名称") {
                OutlinedTextField(
                    name, { name = it }, Modifier.fillMaxWidth(),
                    placeholder = { Text("显示名称") }, singleLine = true,
                )
            }
            if (canPickMode) {
                FormSection("接入方式") {
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        GlassChip(
                            "原生登录（实验）",
                            selected = mode == FileSourceMode.NATIVE,
                        ) { mode = FileSourceMode.NATIVE }
                        GlassChip(
                            "WebDAV 挂载",
                            selected = mode == FileSourceMode.WEBDAV,
                        ) { mode = FileSourceMode.WEBDAV }
                    }
                }
            }
            when (type) {
                FileSourceType.HTTP -> FormSection("直链地址") {
                    OutlinedTextField(
                        url, { url = it }, Modifier.fillMaxWidth(),
                        placeholder = { Text("https://…/video.mp4") },
                        singleLine = true,
                        keyboardOptions = KeyboardOptions(
                            keyboardType = KeyboardType.Uri,
                        ),
                    )
                }
                FileSourceType.FTP -> {
                    ServerSection(server) { server = it }
                    FormSection("端口与目录") {
                        OutlinedTextField(
                            portText, { portText = it },
                            Modifier.fillMaxWidth(),
                            placeholder = { Text("端口（留空 = 21）") },
                            singleLine = true,
                            keyboardOptions = KeyboardOptions(
                                keyboardType = KeyboardType.Number,
                            ),
                        )
                        Spacer(Modifier.height(8.dp))
                        OutlinedTextField(
                            path, { path = it }, Modifier.fillMaxWidth(),
                            placeholder = {
                                Text("初始目录（留空 = 根目录）")
                            },
                            singleLine = true,
                        )
                    }
                    AccountSection(
                        username, { username = it },
                        password, { password = it },
                    )
                }
                FileSourceType.WEBDAV -> {
                    ServerSection(server) { server = it }
                    AccountSection(
                        username, { username = it },
                        password, { password = it },
                    )
                }
                else -> {
                    if (mode == FileSourceMode.NATIVE) {
                        FormSection("原生登录（实验）") {
                            OutlinedButton(
                                onClick = { showLogin = true },
                                modifier = Modifier.fillMaxWidth(),
                            ) {
                                Text(
                                    if (loginDone) {
                                        "已读取登录状态（点此可重登）"
                                    } else {
                                        "打开网页登录"
                                    }
                                )
                            }
                            Spacer(Modifier.height(10.dp))
                            Text(
                                "或手动粘贴凭据（备用方式）：",
                                fontSize = 12.sp,
                                color = MaterialTheme.colorScheme
                                    .onSurfaceVariant,
                            )
                            Spacer(Modifier.height(6.dp))
                            OutlinedTextField(
                                credential, { credential = it },
                                Modifier.fillMaxWidth().height(96.dp),
                                placeholder = {
                                    Text(
                                        if (type == FileSourceType.MOBILE) {
                                            "authorization 令牌或整段 Cookie"
                                        } else {
                                            "Cookie 整段"
                                        }
                                    )
                                },
                            )
                            Spacer(Modifier.height(8.dp))
                            Text(
                                when (type) {
                                    FileSourceType.TIANYI ->
                                        "天翼用 Cookie 整段；保存前建议" +
                                            "先用网页登录自动验证。"
                                    FileSourceType.QUARK ->
                                        "夸克用 Cookie 整段；保存前建议" +
                                            "先用网页登录自动验证。"
                                    else ->
                                        "移动用 authorization 令牌" +
                                            "（Authorization: Basic 后面的" +
                                            "内容），或整段 Cookie，" +
                                            "客户端会自动判断。"
                                },
                                fontSize = 12.sp,
                                color = MaterialTheme.colorScheme
                                    .onSurfaceVariant,
                            )
                        }
                    } else {
                        ServerSection(server) { server = it }
                        AccountSection(
                            username, { username = it },
                            password, { password = it },
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun FormSection(title: String, content: @Composable () -> Unit) {
    Column {
        Text(
            title, fontSize = 13.sp, fontWeight = FontWeight.Medium,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
            modifier = Modifier.padding(bottom = 6.dp, start = 4.dp),
        )
        GlassCard(Modifier.fillMaxWidth()) {
            Column(Modifier.padding(14.dp)) { content() }
        }
    }
}

@Composable
private fun ServerSection(server: String, onChange: (String) -> Unit) {
    FormSection("服务器") {
        OutlinedTextField(
            server, onChange, Modifier.fillMaxWidth(),
            placeholder = { Text("服务器地址") }, singleLine = true,
            keyboardOptions = KeyboardOptions(
                keyboardType = KeyboardType.Uri,
            ),
        )
    }
}

@Composable
private fun AccountSection(
    username: String,
    onUsername: (String) -> Unit,
    password: String,
    onPassword: (String) -> Unit,
) {
    FormSection("账号") {
        OutlinedTextField(
            username, onUsername, Modifier.fillMaxWidth(),
            placeholder = { Text("用户名") }, singleLine = true,
        )
        Spacer(Modifier.height(8.dp))
        OutlinedTextField(
            password, onPassword, Modifier.fillMaxWidth(),
            placeholder = { Text("密码") }, singleLine = true,
            visualTransformation = PasswordVisualTransformation(),
        )
    }
}

/**
 * 文件浏览器（对齐 iOS FileBrowserView）：逐层目录、顶部当前路径、
 * 加载/空/失败态（可重试）、视频行下载按钮、长按收藏/下载、
 * 文件夹长按刮削此文件夹、进度副标题、移动云盘免流提示。
 */
@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun FileBrowserScreen(
    source: FileSource,
    progress: Map<String, FileProgress>,
    onBack: () -> Unit,
    listDirectory: suspend (FileSource, String?) -> List<FileEntry>,
    progressKeyOf: (FileSource, FileEntry) -> String,
    isFavorite: (FileSource, FileEntry) -> Boolean,
    onToggleFavorite: (FileSource, FileEntry) -> Unit,
    onDownload: (FileSource, FileEntry) -> Unit,
    onPlay: (FileSource, List<FileEntry>, Int) -> Unit,
    onScrapeFolder: (FileSource, FileEntry) -> Unit,
) {
    // 目录栈：(定位符, 显示名)；首层定位符 null = 源根目录
    var stack by remember(source.id) {
        mutableStateOf<List<Pair<String?, String>>>(
            listOf(null to "/")
        )
    }
    var entries by remember(source.id) {
        mutableStateOf<List<FileEntry>?>(null)
    }
    var errorText by remember(source.id) { mutableStateOf<String?>(null) }
    var loading by remember(source.id) { mutableStateOf(true) }
    var notice by remember(source.id) { mutableStateOf<String?>(null) }
    var reloadTick by remember(source.id) { mutableIntStateOf(0) }
    val currentPath = stack.last().first
    val pathLabel = stack.last().second

    BackHandler(enabled = stack.size > 1) {
        stack = stack.dropLast(1)
    }

    LaunchedEffect(source.id, currentPath, reloadTick) {
        loading = true
        errorText = null
        try {
            entries = listDirectory(source, currentPath)
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            errorText = e.message ?: "无法打开这个文件源"
            entries = null
        } finally {
            loading = false
        }
    }

    Column(Modifier.fillMaxSize()) {
        FsTopBar(source.name, {
            if (stack.size > 1) stack = stack.dropLast(1) else onBack()
        }) {
            Text(
                pathLabel, fontSize = 12.sp,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                maxLines = 1, overflow = TextOverflow.Ellipsis,
                modifier = Modifier.width(120.dp),
            )
            TextButton(onClick = { reloadTick++ }) { Text("刷新") }
        }
        when {
            loading -> Column(
                Modifier.fillMaxSize(),
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.Center,
            ) {
                CircularProgressIndicator()
                Spacer(Modifier.height(12.dp))
                Text(
                    "正在打开「${source.name}」",
                    fontSize = 14.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
            errorText != null -> EmptyState(
                "无法打开这个文件源",
                actionLabel = "重试",
                onAction = { reloadTick++ },
                description = errorText ?: "",
            )
            entries.isNullOrEmpty() -> EmptyState(
                "这个文件夹是空的",
                description = "没有可显示的文件夹或文件。",
            )
            else -> {
                val list = entries ?: emptyList()
                LazyColumn(
                    Modifier.fillMaxSize(),
                    contentPadding = PaddingValues(12.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    if (source.type == FileSourceType.MOBILE &&
                        source.nativeMode
                    ) {
                        item {
                            Text(
                                "蜂窝网络播放移动云盘视频，可能计入" +
                                    "中国移动云盘定向免流，以中国移动" +
                                    "实际计费为准。",
                                fontSize = 12.sp,
                                color = MaterialTheme.colorScheme
                                    .onSurfaceVariant,
                                modifier = Modifier.padding(4.dp),
                            )
                        }
                    }
                    if (notice != null) {
                        item {
                            Text(
                                notice ?: "", fontSize = 12.sp,
                                color = MaterialTheme.colorScheme
                                    .onSurfaceVariant,
                                modifier = Modifier.padding(4.dp),
                            )
                        }
                    }
                    items(list, key = { it.id }) { entry ->
                        var menuOpen by remember(entry.id) {
                            mutableStateOf(false)
                        }
                        GlassCard(Modifier.fillMaxWidth()) {
                            Row(
                                Modifier.fillMaxWidth()
                                    .combinedClickable(
                                        onClick = {
                                            when {
                                                entry.isDirectory ->
                                                    stack = stack +
                                                        (entry.href to
                                                            if (source.nativeMode ||
                                                                source.isLocal
                                                            ) {
                                                                entry.name
                                                            } else {
                                                                runCatching {
                                                                    java.net.URLDecoder
                                                                        .decode(
                                                                            entry.href,
                                                                            "UTF-8",
                                                                        )
                                                                }.getOrDefault(
                                                                    entry.href
                                                                )
                                                            })
                                                entry.isVideo -> {
                                                    val videos = list
                                                        .filter { it.isVideo }
                                                    onPlay(
                                                        source, videos,
                                                        videos.indexOf(entry)
                                                            .coerceAtLeast(0),
                                                    )
                                                }
                                                else -> notice =
                                                    "暂不支持播放这个文件类型"
                                            }
                                        },
                                        onLongClick = { menuOpen = true },
                                    )
                                    .padding(14.dp),
                                verticalAlignment = Alignment.CenterVertically,
                            ) {
                                LvIconView(
                                    when {
                                        entry.isDirectory -> LvIcon.FOLDER
                                        entry.isVideo -> LvIcon.PLAY
                                        else -> LvIcon.FILE
                                    },
                                    size = 20.dp,
                                    tint = if (entry.isDirectory) {
                                        MaterialTheme.colorScheme.primary
                                    } else {
                                        MaterialTheme.colorScheme
                                            .onSurfaceVariant
                                    },
                                )
                                Spacer(Modifier.width(12.dp))
                                Column(Modifier.weight(1f)) {
                                    Text(
                                        entry.name, maxLines = 1,
                                        overflow = TextOverflow.Ellipsis,
                                    )
                                    Text(
                                        entrySubtitle(
                                            entry,
                                            if (entry.isVideo) {
                                                progress[
                                                    progressKeyOf(
                                                        source, entry,
                                                    )
                                                ]
                                            } else {
                                                null
                                            },
                                        ),
                                        fontSize = 12.sp,
                                        color = MaterialTheme.colorScheme
                                            .onSurfaceVariant,
                                    )
                                }
                                if (entry.isVideo && !source.isLocal) {
                                    Box(
                                        Modifier.size(36.dp)
                                            .clickable {
                                                onDownload(source, entry)
                                            },
                                        contentAlignment = Alignment.Center,
                                    ) {
                                        LvIconView(
                                            LvIcon.DOWNLOAD, size = 20.dp,
                                            tint = MaterialTheme
                                                .colorScheme.primary,
                                        )
                                    }
                                }
                                LvIconView(
                                    if (entry.isDirectory) {
                                        LvIcon.CHEVRON_RIGHT
                                    } else {
                                        LvIcon.PLAY
                                    },
                                    size = 16.dp,
                                    tint = MaterialTheme.colorScheme
                                        .onSurfaceVariant,
                                )
                                DropdownMenu(
                                    expanded = menuOpen,
                                    onDismissRequest = { menuOpen = false },
                                ) {
                                    if (entry.isDirectory) {
                                        DropdownMenuItem(
                                            text = { Text("刮削此文件夹") },
                                            onClick = {
                                                menuOpen = false
                                                onScrapeFolder(source, entry)
                                            },
                                        )
                                    }
                                    if (entry.isVideo) {
                                        DropdownMenuItem(
                                            text = {
                                                Text(
                                                    if (isFavorite(
                                                            source, entry,
                                                        )
                                                    ) {
                                                        "取消收藏"
                                                    } else {
                                                        "收藏"
                                                    }
                                                )
                                            },
                                            onClick = {
                                                menuOpen = false
                                                onToggleFavorite(
                                                    source, entry,
                                                )
                                            },
                                        )
                                        if (!source.isLocal) {
                                            DropdownMenuItem(
                                                text = { Text("下载") },
                                                onClick = {
                                                    menuOpen = false
                                                    onDownload(source, entry)
                                                },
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

private fun entrySubtitle(
    entry: FileEntry,
    progress: FileProgress?,
): String {
    if (entry.isDirectory) return "文件夹"
    if (entry.isVideo) {
        val parts = ArrayList<String>()
        if (entry.size > 0) parts.add(formatBytes(entry.size))
        if (progress != null && !progress.finished &&
            progress.position > 0
        ) {
            parts.add("看到 ${clockText(progress.position)}")
        }
        if (progress?.favorite == true) parts.add("已收藏")
        return if (parts.isEmpty()) "视频" else parts.joinToString(" · ")
    }
    return "文件"
}

private fun clockText(seconds: Double): String {
    val total = seconds.toLong()
    val h = total / 3600
    val m = (total % 3600) / 60
    val s = total % 60
    return if (h > 0) {
        "%d:%02d:%02d".format(h, m, s)
    } else {
        "%d:%02d".format(m, s)
    }
}

/** HTTP 直链打开页（对齐 iOS FileSourceOpenView http 分支）。 */
@Composable
private fun HttpSourceOpenScreen(
    source: FileSource,
    onBack: () -> Unit,
    onPlay: () -> Unit,
    onDownload: () -> Unit,
) {
    Column(Modifier.fillMaxSize()) {
        FsTopBar(source.name, onBack)
        Column(
            Modifier.fillMaxSize().padding(24.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.Center,
        ) {
            LvIconView(
                LvIcon.LINK, size = 44.dp,
                tint = MaterialTheme.colorScheme.onSurfaceVariant,
            )
            Spacer(Modifier.height(16.dp))
            Text(source.name, fontWeight = FontWeight.Bold, fontSize = 17.sp)
            Spacer(Modifier.height(6.dp))
            Text(
                source.url, fontSize = 12.sp,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                maxLines = 2, overflow = TextOverflow.Ellipsis,
            )
            Spacer(Modifier.height(20.dp))
            Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                Button(onClick = onPlay) { Text("播放") }
                OutlinedButton(onClick = onDownload) { Text("下载") }
            }
        }
    }
}

/**
 * 云盘网页登录（实验，对齐 iOS CloudLoginView / Flutter
 * CloudLoginPage）：官方页登录 → 读 CookieManager 该域名全部
 * Cookie（移动另扫 localStorage/sessionStorage 令牌）→ 逐个
 * 探活 → 通过才回传凭据。未经真实账号验证。
 */
@Composable
private fun CloudLoginScreen(
    type: FileSourceType,
    probeCredential: suspend (
        FileSourceType, List<String>,
    ) -> Pair<String?, String>,
    onBack: () -> Unit,
    onCredential: (String) -> Unit,
) {
    val home = when (type) {
        FileSourceType.TIANYI -> "https://cloud.189.cn/"
        FileSourceType.QUARK -> "https://pan.quark.cn/"
        else -> "https://yun.139.com/"
    }
    var status by remember {
        mutableStateOf("在官方页面里完成登录，然后点右上角「完成」。")
    }
    var busy by remember { mutableStateOf(false) }
    var webViewRef by remember { mutableStateOf<WebView?>(null) }
    val scope = rememberCoroutineScope()

    fun refreshHint(url: String) {
        if (busy) return
        val lower = url.lowercase()
        if (lower.contains("login") || lower.contains("passport") ||
            lower.contains("signin")
        ) {
            status = "请先在页面里完成登录，成功进入网盘后再点右上角「完成」。"
            return
        }
        val cookieMap = readCookieMap(type)
        val hasKeyCookie = when (type) {
            FileSourceType.TIANYI ->
                url.contains("cloud.189.cn") && cookieMap.isNotEmpty()
            FileSourceType.QUARK ->
                url.contains("pan.quark.cn") && cookieMap.isNotEmpty()
            else -> cookieMap.keys.any {
                it.lowercase() == "authorization"
            }
        }
        status = if (hasKeyCookie) {
            "检测到已进入网盘页面，点右上角「完成」读取登录状态。"
        } else {
            "请先在页面里完成登录，成功进入网盘后再点右上角「完成」。"
        }
    }

    Column(Modifier.fillMaxSize()) {
        FsTopBar("登录${type.label}（实验）", onBack) {
            if (busy) {
                CircularProgressIndicator(Modifier.size(20.dp))
            } else {
                TextButton(onClick = {
                    busy = true
                    status = "正在读取登录状态并验证…"
                    scope.launch {
                        val cookieMap = readCookieMap(type)
                        val cookieHeader = cookieMap.entries
                            .joinToString("; ") { "${it.key}=${it.value}" }
                        val candidates = ArrayList<String>()
                        fun addCandidate(value: String?) {
                            val v = value?.trim() ?: ""
                            if (v.isNotEmpty() && v !in candidates) {
                                candidates.add(v)
                            }
                        }
                        if (type == FileSourceType.MOBILE) {
                            for ((name, value) in cookieMap) {
                                if (name.lowercase() == "authorization") {
                                    addCandidate(stripBasic(value.trim()))
                                }
                            }
                            val webView = webViewRef
                            if (webView != null) {
                                val stored = withTimeoutOrNull(5_000L) {
                                    readStoredTokens(webView)
                                } ?: emptyList()
                                for (token in stored) {
                                    addCandidate(token)
                                }
                            }
                        }
                        addCandidate(cookieHeader)
                        if (candidates.isEmpty()) {
                            busy = false
                            status = "没有读到任何登录信息，可能还没登录" +
                                "成功，或登录态存在读不到的地方。可以" +
                                "再试一次，或返回用备用粘贴方式。"
                            return@launch
                        }
                        val (credential, error) =
                            probeCredential(type, candidates)
                        busy = false
                        if (credential != null) {
                            onCredential(credential)
                        } else {
                            status = "读到了登录信息，但接口验证没通过：" +
                                "$error。可以再试一次，或返回用备用" +
                                "粘贴方式。"
                        }
                    }
                }) { Text("完成", fontWeight = FontWeight.Bold) }
            }
        }
        AndroidView(
            factory = { ctx ->
                WebView(ctx).apply {
                    settings.javaScriptEnabled = true
                    settings.domStorageEnabled = true
                    // 标准 iPhone Safari UA：移动/天翼登录页的短信
                    // 验证码接口会按 UA 拦截 WebView 默认 UA（同 iOS）
                    settings.userAgentString =
                        "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 " +
                            "like Mac OS X) AppleWebKit/605.1.15 " +
                            "(KHTML, like Gecko) Version/18.0 " +
                            "Mobile/15E148 Safari/604.1"
                    webViewClient = object : WebViewClient() {
                        override fun onPageFinished(
                            view: WebView?,
                            url: String?,
                        ) {
                            refreshHint(url ?: "")
                        }
                    }
                    webViewRef = this
                    loadUrl(home)
                }
            },
            modifier = Modifier.weight(1f).fillMaxWidth(),
        )
        Text(
            status, fontSize = 12.sp,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
            modifier = Modifier.fillMaxWidth()
                .padding(horizontal = 16.dp, vertical = 10.dp),
        )
    }
}

private fun stripBasic(value: String): String =
    if (value.startsWith("Basic ")) {
        value.substring(6).trim()
    } else {
        value
    }

/** 读 CookieManager 里该服务域名下的全部 Cookie（名称 → 值）。 */
private fun readCookieMap(type: FileSourceType): Map<String, String> {
    val urls = when (type) {
        FileSourceType.TIANYI -> listOf(
            "https://cloud.189.cn/", "https://api.cloud.189.cn/",
        )
        FileSourceType.QUARK -> listOf(
            "https://pan.quark.cn/", "https://drive.quark.cn/",
        )
        else -> listOf(
            "https://yun.139.com/",
            "https://personal-kd-njs.yun.139.com/",
            "https://caiyun.139.com/",
        )
    }
    val manager = CookieManager.getInstance()
    val byName = LinkedHashMap<String, String>()
    for (url in urls) {
        val header = manager.getCookie(url) ?: continue
        for (part in header.split(";")) {
            val cut = part.indexOf('=')
            if (cut < 0) continue
            val name = part.substring(0, cut).trim()
            val value = part.substring(cut + 1).trim()
            if (name.isNotEmpty() && name !in byName) {
                byName[name] = value
            }
        }
    }
    return byName
}

/**
 * 移动云盘令牌兜底扫描：localStorage + sessionStorage 逐键看
 * （脚本逐字对齐 iOS/Dart 版）。
 */
private suspend fun readStoredTokens(webView: WebView): List<String> {
    val script =
        "(function(){var out=[];var seen={};" +
            "function push(v){if(typeof v!==\"string\")return;" +
            "v=v.trim();if(v.length>=16&&!seen[v]){seen[v]=1;" +
            "out.push(v);}}" +
            "function walk(k,v){if(typeof v===\"string\"){" +
            "if(/auth|token/i.test(k))push(v);}" +
            "else if(v&&typeof v===\"object\"){" +
            "for(var kk in v)walk(kk,v[kk]);}}" +
            "function scan(store){if(!store)return;" +
            "for(var i=0;i<store.length;i++){var k=store.key(i);" +
            "var raw=store.getItem(k);if(raw==null)continue;" +
            "try{walk(k,JSON.parse(raw));}catch(e){}" +
            "if(/auth|token/i.test(k))push(raw);}}" +
            "try{scan(localStorage);}catch(e){}" +
            "try{scan(sessionStorage);}catch(e){}" +
            "return JSON.stringify(out);})()"
    val raw = suspendCoroutine<String?> { continuation ->
        webView.evaluateJavascript(script) { value ->
            continuation.resume(value)
        }
    } ?: return emptyList()
    // evaluateJavascript 返回 JSON 编码的字符串结果
    val text = runCatching {
        org.json.JSONTokener(raw).nextValue() as? String
    }.getOrNull() ?: raw
    val array = runCatching { JSONArray(text) }.getOrNull()
        ?: return emptyList()
    val out = ArrayList<String>()
    for (i in 0 until array.length()) {
        val value = array.optString(i).trim()
        if (value.length >= 16) out.add(stripBasic(value))
    }
    return out
}
