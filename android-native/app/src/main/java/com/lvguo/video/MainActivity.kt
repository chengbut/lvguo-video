package com.lvguo.video

import android.content.Intent
import android.content.res.Configuration
import android.net.Uri
import android.os.Bundle
import android.provider.OpenableColumns
import androidx.activity.ComponentActivity
import androidx.activity.compose.BackHandler
import androidx.activity.compose.setContent
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.NavigationRail
import androidx.compose.material3.NavigationRailItem
import androidx.compose.material3.Snackbar
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.core.content.FileProvider
import com.lvguo.video.data.AppState
import com.lvguo.video.ui.DetailScreen
import com.lvguo.video.ui.DiagnosticsScreen
import com.lvguo.video.ui.DownloadsScreen
import com.lvguo.video.ui.FavoritesScreen
import com.lvguo.video.ui.FileSourcesScreen
import com.lvguo.video.ui.GlassBottomBar
import com.lvguo.video.ui.HistoryScreen
import com.lvguo.video.ui.HomeScreen
import com.lvguo.video.ui.LocalIsTv
import com.lvguo.video.ui.LibrarySettingsScreen
import com.lvguo.video.ui.LibraryShowScreen
import com.lvguo.video.ui.LoginWebViewScreen
import com.lvguo.video.ui.RebindShowScreen
import com.lvguo.video.ui.MineScreen
import com.lvguo.video.ui.PipController
import com.lvguo.video.ui.PlayRequest
import com.lvguo.video.ui.PlayerScreen
import com.lvguo.video.ui.ResourcesScreen
import com.lvguo.video.ui.UiDrama
import com.lvguo.video.ui.rememberIsTv
import dev.chrisbanes.haze.HazeState
import dev.chrisbanes.haze.hazeSource
import kotlinx.coroutines.delay
import java.io.File

enum class Tab(val label: String, val icon: com.lvguo.video.ui.LvIcon) {
    HOME("首页", com.lvguo.video.ui.LvIcon.HOUSE),
    HISTORY("历史", com.lvguo.video.ui.LvIcon.HISTORY),
    FAVORITES("收藏", com.lvguo.video.ui.LvIcon.STAR_FILL),
    DOWNLOADS("下载", com.lvguo.video.ui.LvIcon.DOWNLOAD),
    MINE("我的", com.lvguo.video.ui.LvIcon.PERSON),
}

class MainActivity : ComponentActivity() {
    private val appState by lazy { AppState(this) }

    private val installFileLauncher =
        registerForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
            if (uri != null) appState.installFromUri(uri)
        }

    private val restoreFileLauncher =
        registerForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
            if (uri != null) appState.restoreFromUri(uri)
        }

    private val localTreeLauncher =
        registerForActivityResult(ActivityResultContracts.OpenDocumentTree()) { uri ->
            if (uri != null) {
                runCatching {
                    contentResolver.takePersistableUriPermission(
                        uri,
                        Intent.FLAG_GRANT_READ_URI_PERMISSION,
                    )
                }
                val name = Uri.decode(uri.lastPathSegment ?: "")
                    .substringAfterLast(':').substringAfterLast('/')
                    .ifEmpty { "本地目录" }
                appState.addLocalTreeSource(uri, name)
            }
        }

    private val localFilesLauncher =
        registerForActivityResult(
            ActivityResultContracts.OpenMultipleDocuments()
        ) { uris ->
            if (uris.isNotEmpty()) {
                val files = uris.map { uri ->
                    runCatching {
                        contentResolver.takePersistableUriPermission(
                            uri,
                            Intent.FLAG_GRANT_READ_URI_PERMISSION,
                        )
                    }
                    uri.toString() to displayName(uri)
                }
                appState.addLocalFilesSource(files)
            }
        }

    private fun displayName(uri: Uri): String {
        contentResolver.query(
            uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null,
        )?.use { cursor ->
            if (cursor.moveToFirst()) {
                cursor.getString(0)?.let { return it }
            }
        }
        return Uri.decode(uri.lastPathSegment ?: "视频")
            .substringAfterLast('/')
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        appState.load()
        setContent {
            LvguoApp(
                appState = appState,
                onInstallFromFile = { installFileLauncher.launch(arrayOf("*/*")) },
                onRestoreFromFile = {
                    restoreFileLauncher.launch(arrayOf("application/json", "*/*"))
                },
                onAddLocalTree = { localTreeLauncher.launch(null) },
                onAddLocalFiles = {
                    localFilesLauncher.launch(arrayOf("video/*", "*/*"))
                },
                onShare = { drama -> shareDrama(drama) },
                onShareFile = { path -> shareFile(path) },
            )
        }
    }

    /** 回前台：日记待发标记立即补发（对齐 iOS scenePhase 回 active）。 */
    override fun onResume() {
        super.onResume()
        appState.onForeground()
    }

    /** 退后台：播放页登记了自动小窗动作时进 PiP。 */
    override fun onUserLeaveHint() {
        super.onUserLeaveHint()
        PipController.enterPip?.invoke()
    }

    override fun onPictureInPictureModeChanged(
        isInPictureInPictureMode: Boolean,
        newConfig: Configuration,
    ) {
        super.onPictureInPictureModeChanged(isInPictureInPictureMode, newConfig)
        PipController.isInPip.value = isInPictureInPictureMode
        if (!isInPictureInPictureMode) {
            // 点窗回 App（restore）保持播放；点 X 关闭则 Activity 随即 stop，
            // 延迟一拍判定，避免误杀
            window.decorView.postDelayed({
                if (!isFinishing &&
                    lifecycle.currentState == androidx.lifecycle.Lifecycle.State.CREATED
                ) {
                    com.lvguo.video.playback.PlaybackHolder.release(this)
                }
            }, 300)
        }
    }

    override fun onDestroy() {
        appState.close()
        super.onDestroy()
    }

    private fun shareDrama(drama: UiDrama) {
        val intent = Intent(Intent.ACTION_SEND).apply {
            type = "text/plain"
            putExtra(Intent.EXTRA_SUBJECT, drama.title)
            putExtra(Intent.EXTRA_TEXT, drama.title)
        }
        startActivity(Intent.createChooser(intent, "分享"))
    }

    private fun shareFile(path: String) {
        val file = File(path)
        if (!file.isFile) return
        val uri = FileProvider.getUriForFile(
            this, "com.lvguo.video.fileprovider", file,
        )
        val intent = Intent(Intent.ACTION_SEND).apply {
            type = when {
                path.endsWith(".zip") -> "application/zip"
                path.endsWith(".mp4") -> "video/mp4"
                path.endsWith(".mkv") -> "video/x-matroska"
                path.endsWith(".ts") -> "video/mp2t"
                path.endsWith(".ipa") -> "application/octet-stream"
                else -> "application/json"
            }
            putExtra(Intent.EXTRA_STREAM, uri)
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
        startActivity(Intent.createChooser(intent, "分享文件"))
    }
}

/** 主题种子色（设置 themeColor 生效点）。 */
// 对照 iOS ThemeColorOption.seed：暖橙/玫红/琥珀/青/蓝/紫
private fun seedColor(name: String): Color = when (name) {
    "green", "teal" -> Color(0xFF009C85)
    "blue" -> Color(0xFF008AD1)
    "purple", "violet" -> Color(0xFF7870D6)
    "pink", "rose" -> Color(0xFFC25485)
    "amber" -> Color(0xFFB37000)
    else -> Color(0xFFFF664F)
}

@Composable
fun LvguoApp(
    appState: AppState,
    onInstallFromFile: () -> Unit = {},
    onRestoreFromFile: () -> Unit = {},
    onAddLocalTree: () -> Unit = {},
    onAddLocalFiles: () -> Unit = {},
    onShare: (UiDrama) -> Unit = {},
    onShareFile: (String) -> Unit = {},
) {
    // 初始页签：打开应用时显示收藏页开则进收藏（启动读一次，同 iOS）
    var tab by remember {
        mutableStateOf(
            if (appState.settings.launchOnFavorites) Tab.FAVORITES
            else Tab.HOME
        )
    }
    var detailDrama by remember { mutableStateOf<UiDrama?>(null) }
    var playRequest by remember { mutableStateOf<PlayRequest?>(null) }
    var showResources by remember { mutableStateOf(false) }
    var showFileSources by remember { mutableStateOf(false) }
    var showDiagnostics by remember { mutableStateOf(false) }
    var libraryShowId by remember { mutableStateOf<String?>(null) }
    var rebindShowId by remember { mutableStateOf<String?>(null) }
    var showLibrarySettings by remember { mutableStateOf(false) }
    var fileBrowserSourceId by remember { mutableStateOf<String?>(null) }
    var lastSharedBackup by remember { mutableStateOf("") }

    val isTv = rememberIsTv()
    val context = LocalContext.current
    val settings = appState.settings
    val dark = when (settings.appearance) {
        "深色" -> true; "浅色" -> false
        else -> LocalConfiguration.current.uiMode and
            Configuration.UI_MODE_NIGHT_MASK == Configuration.UI_MODE_NIGHT_YES
    }
    val seed = seedColor(settings.themeColor)
    val baseScheme = if (dark) darkColorScheme() else lightColorScheme()
    // 对照 iOS 系统色：浅色分组底 #F2F2F7/白面，深色黑底/#1C1C1E 面
    val scheme = baseScheme.copy(
        primary = seed,
        onPrimary = Color.White,
        primaryContainer = seed.copy(alpha = if (dark) 0.35f else 0.18f),
        onPrimaryContainer = if (dark) Color.White else seed,
        background = when {
            dark && settings.pureBlack -> Color.Black
            dark -> Color.Black
            else -> Color(0xFFF2F2F7)
        },
        surface = if (dark) Color(0xFF1C1C1E) else Color.White,
        onSurface = if (dark) Color.White else Color.Black,
        onSurfaceVariant = if (dark) Color(0xFF98989F) else Color(0xFF6C6C70),
        surfaceVariant = if (dark) Color(0xFF2C2C2E) else Color(0xFFE5E5EA),
    )
    val visibleTabs = Tab.entries.filter {
        it != Tab.HISTORY || settings.historyTab
    }
    LaunchedEffect(settings.historyTab) {
        if (!settings.historyTab && tab == Tab.HISTORY) tab = Tab.HOME
    }
    val message = appState.message
    LaunchedEffect(message) {
        if (message != null) {
            delay(3500)
            appState.clearMessage()
        }
    }
    // 备份导出完成后自动弹分享
    val backupPath = appState.backupFilePath
    LaunchedEffect(backupPath) {
        if (backupPath.isNotEmpty() && backupPath != lastSharedBackup) {
            lastSharedBackup = backupPath
            onShareFile(backupPath)
        }
    }

    MaterialTheme(colorScheme = scheme, typography = androidx.compose.material3.Typography(
        bodyLarge = androidx.compose.ui.text.TextStyle(fontSize = 17.sp, lineHeight = 22.sp),
        bodyMedium = androidx.compose.ui.text.TextStyle(fontSize = 15.sp, lineHeight = 20.sp),
        bodySmall = androidx.compose.ui.text.TextStyle(fontSize = 13.sp, lineHeight = 18.sp),
        titleLarge = androidx.compose.ui.text.TextStyle(fontSize = 22.sp, lineHeight = 28.sp, fontWeight = FontWeight.Bold),
        titleMedium = androidx.compose.ui.text.TextStyle(fontSize = 17.sp, lineHeight = 22.sp, fontWeight = FontWeight.SemiBold),
        titleSmall = androidx.compose.ui.text.TextStyle(fontSize = 15.sp, lineHeight = 20.sp, fontWeight = FontWeight.SemiBold),
        labelLarge = androidx.compose.ui.text.TextStyle(fontSize = 15.sp, lineHeight = 20.sp, fontWeight = FontWeight.Medium),
        labelMedium = androidx.compose.ui.text.TextStyle(fontSize = 12.sp, lineHeight = 16.sp),
        labelSmall = androidx.compose.ui.text.TextStyle(fontSize = 11.sp, lineHeight = 13.sp),
    )) {
      CompositionLocalProvider(LocalIsTv provides isTv) {
        fun openDrama(d: UiDrama) {
            detailDrama = d
            appState.openDrama(d)
        }
        fun play(d: UiDrama, chapters: List<com.lvguo.video.ui.UiChapter>,
                 index: Int, pos: Long = 0L) {
            appState.beginPlay(d, index)
            playRequest = PlayRequest(
                drama = d, chapters = chapters, chapterIndex = index,
                variants = appState.playVariants,
                variantsChapterIndex = appState.playVariantsChapter,
                startPositionMs = pos,
            )
        }
        val login = appState.loginRequest
        BackHandler(
            enabled = login != null || playRequest != null ||
                detailDrama != null || showResources ||
                showFileSources || showDiagnostics ||
                libraryShowId != null || rebindShowId != null ||
                showLibrarySettings
        ) {
            when {
                login != null -> appState.onLoginClosed()
                playRequest != null -> {
                    com.lvguo.video.playback.PlaybackHolder.release(context)
                    playRequest = null
                }
                rebindShowId != null -> rebindShowId = null
                showLibrarySettings -> showLibrarySettings = false
                libraryShowId != null -> libraryShowId = null
                showDiagnostics -> showDiagnostics = false
                showFileSources -> {
                    showFileSources = false
                    fileBrowserSourceId = null
                }
                showResources -> showResources = false
                else -> detailDrama = null
            }
        }
        val hazeState = remember { HazeState() }
        Box(Modifier.fillMaxSize().background(scheme.background)) {
          Row(
            Modifier.fillMaxSize().padding(
                if (isTv && playRequest == null && login == null) {
                    PaddingValues(horizontal = 48.dp, vertical = 27.dp)
                } else {
                    PaddingValues(0.dp)
                }
            )
          ) {
            if (isTv && playRequest == null && login == null) NavigationRail {
                visibleTabs.forEach { t ->
                    NavigationRailItem(selected = tab == t, onClick = {
                        tab = t; detailDrama = null; showResources = false
                        showFileSources = false; showDiagnostics = false
                        libraryShowId = null; rebindShowId = null
                        showLibrarySettings = false
                        fileBrowserSourceId = null
                    }, icon = { com.lvguo.video.ui.LvIconView(t.icon, size = 22.dp) }, label = { Text(t.label) })
                }
            }
            Box(Modifier.weight(1f).fillMaxSize().hazeSource(hazeState)) {
                val req = playRequest
                val detail = detailDrama
                when {
                    login != null -> LoginWebViewScreen(
                        moduleName = login.moduleName,
                        url = login.url,
                        onClose = { appState.onLoginClosed() },
                    )
                    req != null -> {
                        val effective = if (
                            appState.playDramaId == req.drama.id &&
                            (req.chapterVariants.isEmpty() ||
                                req.fileRefs.isNotEmpty())
                        ) {
                            req.copy(
                                variants = appState.playVariants,
                                variantsChapterIndex = appState.playVariantsChapter,
                                chapters = req.chapters.ifEmpty {
                                    appState.chaptersFor(req.drama.id)
                                },
                            )
                        } else {
                            req
                        }
                        PlayerScreen(
                            request = effective,
                            defaultSpeed = settings.defaultSpeed,
                            longPressSpeed = settings.longPressSpeed,
                            skipIntroSec = settings.skipIntroSec,
                            skipOutroSec = settings.skipOutroSec,
                            backgroundPlay = settings.backgroundPlay,
                            autoPip = settings.autoPip,
                            showClock = settings.showClock,
                            showSpeedMeter = settings.showSpeedMeter,
                            swipeLevels = settings.swipeLevels,
                            startMuted = settings.startMuted,
                            keepScreenAwake = settings.keepScreenAwake,
                            recordHistory = settings.recordHistory,
                            doubleTapSeek = settings.doubleTapSeek,
                            swipeEpisodes = settings.swipeEpisodes,
                            longPressBoostEnabled = settings.longPressBoostEnabled,
                            boostZone = settings.boostZone,
                            boostZoneWidth = settings.boostZoneWidth,
                            videoFit = settings.videoFit,
                            autoAdvance = settings.autoAdvance,
                            danmakuEnabled = settings.danmakuEnabled,
                            danmakuPrefs = settings.danmakuPrefs,
                            kernelPreference = settings.kernelPreference,
                            onPeekVariants = {
                                if (req.fileRefs.isEmpty() &&
                                    req.chapterVariants.isEmpty()
                                ) {
                                    appState.peekVariants(req.drama, it)
                                } else {
                                    emptyList()
                                }
                            },
                            onLoadDanmaku = { chapterIndex, callback ->
                                if (req.fileRefs.isEmpty()) {
                                    appState.loadDanmaku(
                                        req.drama, chapterIndex, callback,
                                    )
                                }
                            },
                            onError = { reason ->
                                appState.notePlaybackFailure(reason)
                            },
                            isFavorite = appState.isFavorite(req.drama.id),
                            onBack = { playRequest = null },
                            onChapterChange = {
                                when {
                                    req.fileRefs.isNotEmpty() ->
                                        appState.resolveFileChapter(req, it)
                                    req.chapterVariants.isEmpty() ->
                                        appState.resolveForPlayer(
                                            req.drama, it,
                                        )
                                }
                            },
                            onNeedVariants = {
                                if (req.fileRefs.isNotEmpty()) {
                                    appState.resolveFileChapter(req, it)
                                } else {
                                    appState.resolveForPlayer(req.drama, it)
                                }
                            },
                            onRecoverResolve = {
                                if (req.fileRefs.isNotEmpty()) {
                                    appState.resolveFileForRecovery(req, it)
                                } else {
                                    appState.resolveForRecovery(req.drama, it)
                                }
                            },
                            onPrefetchNeighbors = {
                                if (req.fileRefs.isEmpty()) {
                                    appState.prefetchNeighbors(
                                        req.drama, it, req.chapters.size,
                                    )
                                }
                            },
                            onSpeedChange = { speed ->
                                appState.updateSettings(
                                    settings.copy(defaultSpeed = speed)
                                )
                            },
                            onProgress = { idx, pos, dur ->
                                when {
                                    req.fileRefs.isNotEmpty() ->
                                        appState.recordFileProgress(
                                            req, idx, pos, dur,
                                        )
                                    req.chapterVariants.isEmpty() ->
                                        appState.recordProgress(
                                            req.drama, idx, pos, dur,
                                        )
                                }
                            },
                            onToggleFavorite = { appState.toggleFavorite(req.drama) },
                            onDownloadChapter = { idx ->
                                when {
                                    req.fileRefs.isNotEmpty() -> {
                                        val source = appState.fileSources
                                            .firstOrNull {
                                                it.id == req.fileSourceId
                                            }
                                        val ref = req.fileRefs
                                            .getOrNull(idx)
                                        if (source != null && ref != null) {
                                            appState.enqueueFileDownload(
                                                source,
                                                com.lvguo.video.data
                                                    .FileEntry(
                                                        name = req.chapters
                                                            .getOrNull(idx)
                                                            ?.title ?: "",
                                                        href = ref,
                                                        isDirectory = false,
                                                    ),
                                            )
                                        }
                                    }
                                    req.chapterVariants.isNotEmpty() ->
                                        appState.showMessage(
                                            "本地文件无需下载"
                                        )
                                    else ->
                                        appState.downloadChapter(
                                            req.drama, idx,
                                        )
                                }
                            },
                        )
                    }
                    showDiagnostics -> DiagnosticsScreen(
                        text = appState.diagnosticsText,
                        onBack = { showDiagnostics = false },
                        onRefresh = { appState.refreshDiagnostics() },
                        onClearCache = { appState.clearCache() },
                    )
                    rebindShowId != null -> {
                        val show = appState.libraryStore.shows
                            .firstOrNull { it.id == rebindShowId }
                        if (show == null) {
                            LaunchedEffect(rebindShowId) {
                                rebindShowId = null
                            }
                        } else {
                            RebindShowScreen(
                                show = show,
                                hasTmdbKey = appState.tmdbApiKeys.isNotEmpty(),
                                onSearch = { appState.searchMetadata(it) },
                                onApply = { appState.applyRebind(show, it) },
                                onBack = { rebindShowId = null },
                            )
                        }
                    }
                    showLibrarySettings -> {
                        val source = appState.currentFileSource
                        if (source == null) {
                            LaunchedEffect(Unit) {
                                showLibrarySettings = false
                            }
                        } else {
                            LibrarySettingsScreen(
                                source = source,
                                tmdbApiKeys = appState.tmdbApiKeys,
                                watchedFolders = appState.libraryStore
                                    .watchedFoldersForSource(source.id),
                                onAddKey = { appState.addTmdbKey(it) },
                                onRemoveKey = { appState.removeTmdbKey(it) },
                                onRemoveWatched = {
                                    appState.removeWatchedFolder(source.id, it)
                                },
                                onAddFolder = {
                                    showLibrarySettings = false
                                    fileBrowserSourceId = source.id
                                    showFileSources = true
                                },
                                onBack = { showLibrarySettings = false },
                            )
                        }
                    }
                    libraryShowId != null -> LibraryShowScreen(
                        show = appState.libraryStore.shows
                            .firstOrNull { it.id == libraryShowId },
                        onBack = { libraryShowId = null },
                        onPlay = { show, flat, index ->
                            appState.prepareLibraryPlay(show, flat, index) {
                                playRequest = it
                            }
                        },
                        onRebind = { rebindShowId = it.id },
                        onRescrape = { show ->
                            val source = appState.fileSources
                                .firstOrNull { it.id == show.sourceId }
                            if (source != null) {
                                appState.enqueueScrape(
                                    source, show.folderRef,
                                    show.folderName, force = true,
                                )
                            } else {
                                appState.showMessage(
                                    "这个文件源已被删除，无法重刮。"
                                )
                            }
                        },
                        onRemove = { appState.removeLibraryShow(it) },
                    )
                    showFileSources -> FileSourcesScreen(
                        sources = appState.fileSources,
                        currentSourceId = appState.currentFileSourceId,
                        progress = appState.fileProgress,
                        initialSource = appState.fileSources.firstOrNull {
                            it.id == fileBrowserSourceId
                        },
                        onBack = {
                            showFileSources = false
                            fileBrowserSourceId = null
                        },
                        onAddLocalTree = onAddLocalTree,
                        onAddLocalFiles = onAddLocalFiles,
                        onAddSource = { appState.addFileSource(it) },
                        onRemoveSource = { appState.removeFileSource(it) },
                        onSetCurrent = { appState.setCurrentFileSource(it) },
                        onOpenGroups = { appState.openFileSource(it) },
                        listDirectory = { source, path ->
                            appState.listFileDirectory(source, path)
                        },
                        progressKeyOf = { source, entry ->
                            appState.progressKeyOf(source, entry)
                        },
                        isFavorite = { source, entry ->
                            appState.isFileFavorite(source, entry)
                        },
                        onToggleFavorite = { source, entry ->
                            appState.toggleFileFavorite(source, entry)
                        },
                        onDownload = { source, entry ->
                            appState.enqueueFileDownload(source, entry)
                        },
                        onPlay = { source, videos, index ->
                            appState.prepareFilePlay(
                                source, videos, index,
                            ) { playRequest = it }
                        },
                        onPlayHttp = { source ->
                            appState.prepareHttpPlay(source) {
                                playRequest = it
                            }
                        },
                        probeCredential = { type, candidates ->
                            appState.probeCloudCredential(type, candidates)
                        },
                        onScrapeFolder = { source, entry ->
                            appState.enqueueScrape(
                                source, entry.href, entry.name,
                            )
                            appState.showMessage(
                                "已开始后台刮削「${entry.name}」"
                            )
                        },
                    )
                    showResources -> ResourcesScreen(
                        modules = appState.modules,
                        fileSources = appState.fileSources,
                        currentFileSourceId = appState.currentFileSourceId,
                        homeFollowKind = appState.homeFollowKind,
                        moduleHomeModes = appState.moduleHomeModes,
                        fileHomeModes = appState.fileHomeModes,
                        onBack = { showResources = false },
                        onSetCurrent = { appState.setCurrentModule(it) },
                        onToggleEnabled = { m, on -> appState.setModuleEnabled(m, on) },
                        onCycleHomeMode = { appState.cycleHomeMode() },
                        onSetModuleHomeMode = { m, mode ->
                            appState.setModuleHomeMode(m.id, mode)
                        },
                        onInstallFromUrl = { appState.installFromUrl(it) },
                        onInstallFromFile = onInstallFromFile,
                        onRemove = { appState.removeModule(it) },
                        onModuleLogin = { appState.moduleAccountAction(it) },
                        onOpenFileSources = {
                            fileBrowserSourceId = null
                            showFileSources = true
                        },
                        onSetCurrentFileSource = {
                            appState.setCurrentFileSource(it)
                        },
                        onRemoveFileSource = {
                            appState.removeFileSource(it)
                        },
                        onSetFileHomeMode = { source, mode ->
                            appState.setFileHomeMode(source.id, mode)
                        },
                        onOpenFileSource = { source ->
                            fileBrowserSourceId = source.id
                            showFileSources = true
                        },
                    )
                    detail != null -> {
                        val last = appState.historyItems
                            .firstOrNull { it.drama.id == detail.id }
                        val chapters = if (appState.detailDrama?.id == detail.id) {
                            appState.detailChapters
                        } else {
                            emptyList()
                        }
                        DetailScreen(
                            drama = if (appState.detailDrama?.id == detail.id) {
                                appState.detailDrama ?: detail
                            } else {
                                detail
                            },
                            chapters = chapters,
                            loading = appState.detailLoading,
                            isFavorite = appState.isFavorite(detail.id),
                            lastChapterIndex = last?.chapterIndex ?: -1,
                            lastPositionMs = last?.positionMs ?: 0L,
                            lastDurationMs = last?.durationMs ?: 0L,
                            // chapterTitle 形如「第 3 集」，抽集号给续播匹配
                            lastEpisodeLabel = last?.chapterTitle
                                ?.filter { it.isDigit() } ?: "",
                            // 详情失败时错误进页内错误卡（摘要/分类/重试，3.9）
                            errorText = if (!appState.detailLoading &&
                                chapters.isEmpty()
                            ) {
                                appState.message
                            } else {
                                null
                            },
                            onBack = { detailDrama = null },
                            onPlayAt = { index, pos -> play(detail, chapters, index, pos) },
                            onSwitchSeason = { openDrama(it) },
                            onLookupSeasons = { appState.lookupSeasons(it) },
                            blurCover = appState.blursCover(explore = false),
                            // 入口预热（3.7）：prefetchNeighbors 预解析 index±1，
                            // 传 resume-1 即预热续播集本身（缓存新鲜度去重、
                            // 失败静默都在 AppState 内）
                            onWarmStart = { index ->
                                appState.prefetchNeighbors(detail, index - 1, chapters.size)
                            },
                            onRetryDetail = { appState.openDrama(detail) },
                            onToggleFavorite = { appState.toggleFavorite(detail) },
                            onDownloadAll = { appState.downloadAll(detail) },
                            onDownloadChapter = { idx ->
                                appState.downloadChapter(detail, idx)
                            },
                            onShare = { onShare(detail) },
                        )
                    }
                    else -> when (tab) {
                        Tab.HOME -> HomeScreen(
                            sourceName = appState.currentSourceName,
                            categories = appState.categories,
                            selectedCategoryId = appState.selectedCategoryId,
                            items = appState.homeItems,
                            loading = appState.homeLoading,
                            hasMore = appState.homeHasMore,
                            warning = appState.homeWarning,
                            initialMode = appState.homeMode,
                            searchResults = appState.searchResults,
                            searchHistory = appState.searchHistory,
                            feedVariants = appState.feedVariants,
                            feedErrors = appState.feedErrors,
                            feedLoadingIds = appState.feedLoadingIds,
                            blurCovers = appState.blursCover(explore = true),
                            showBlurButton = settings.blurCoversButton,
                            coverBlurred = appState.coverBlurMode != "off",
                            onToggleBlur = { appState.toggleCoverBlur() },
                            hasModule = appState.modules.any { it.isCurrent },
                            onOpenResources = { showResources = true },
                            // 推荐流暂停仲裁：首页 tab 且无子页覆盖才播
                            feedActive = tab == Tab.HOME &&
                                detailDrama == null && playRequest == null &&
                                !showResources && !showFileSources &&
                                !showDiagnostics && login == null &&
                                appState.homeFollowKind != "file" &&
                                libraryShowId == null &&
                                !showLibrarySettings,
                            initialFeedIndex = appState.feedPageIndex,
                            initialFeedItemId = appState.feedPageItemId,
                            searchQuery = appState.searchQuery,
                            searchLoading = appState.searchLoading,
                            searchLoadingMore = appState.searchLoadingMore,
                            searchHasMore = appState.searchHasMore,
                            searchError = appState.searchError,
                            onLoadMoreSearch = { appState.loadMoreSearch() },
                            onRetrySearch = { appState.retrySearch() },
                            onClearSearchHistory = {
                                appState.clearSearchHistory()
                            },
                            onResetSearch = { appState.resetSearch() },
                            onCategory = { appState.selectCategory(it) },
                            onSearch = { appState.search(it) },
                            onOpenDrama = { openDrama(it) },
                            onPlayFeed = { drama, pos ->
                                playRequest = appState.feedPlayRequest(drama, pos)
                            },
                            onRefresh = { appState.refreshHome() },
                            onLoadMore = { appState.loadMoreHome() },
                            onModeChange = { appState.updateHomeMode(it) },
                            onFeedPageChanged = { appState.onFeedPageChanged(it) },
                            onFeedRetry = { appState.retryFeed(it) },
                            onFeedProgress = { drama, pos, dur ->
                                appState.recordProgress(drama, 0, pos, dur)
                            },
                            fileMode = appState.homeFollowKind == "file",
                            fileSource = appState.currentFileSource,
                            fileHomeMode = appState.currentFileSource
                                ?.let { appState.fileHomeMode(it.id) }
                                ?: "grid",
                            libraryShows = appState.currentFileSource
                                ?.let {
                                    appState.libraryStore
                                        .showsForSource(it.id)
                                } ?: emptyList(),
                            libraryStore = appState.libraryStore,
                            onOpenLibraryShow = { libraryShowId = it.id },
                            onOpenLibrarySettings = {
                                showLibrarySettings = true
                            },
                            onBrowseFiles = {
                                fileBrowserSourceId =
                                    appState.currentFileSource?.id
                                showFileSources = true
                            },
                        )
                        Tab.HISTORY -> HistoryScreen(
                            items = appState.historyItems,
                            sourceName = appState.currentSourceName,
                            blurCovers = appState.blursCover(explore = false),
                            onOpen = { openDrama(it.drama) },
                            onDelete = { appState.deleteHistory(it) },
                            onClearAll = { appState.clearHistory() },
                            onSyncHistory = appState.modules
                                .firstOrNull { it.hasLogin }?.let { m ->
                                    { appState.syncHistory(m) }
                                },
                            followFile =
                                appState.homeFollowKind == "file",
                            currentSourceId = if (
                                appState.homeFollowKind == "file"
                            ) {
                                appState.currentFileSource?.id ?: ""
                            } else {
                                appState.modules
                                    .firstOrNull { it.isCurrent }?.id ?: ""
                            },
                            fileItems = appState.fileHistoryItems,
                            onToggleFavorite = {
                                appState.toggleHistoryFavorite(it)
                            },
                            onOpenFile = { item ->
                                appState.openFileHistory(item) { request ->
                                    playRequest = request
                                }
                            },
                            onDeleteFile = {
                                appState.deleteFileHistory(it)
                            },
                            onToggleFileFavorite = {
                                appState.toggleFileHistoryFavorite(it)
                            },
                            onClearFile = {
                                appState.clearFileHistory(false)
                            },
                        )
                        Tab.FAVORITES -> HistoryScreen(
                            items = appState.historyItems,
                            sourceName = appState.currentSourceName,
                            blurCovers = appState.blursCover(explore = false),
                            onOpen = { openDrama(it.drama) },
                            onDelete = { appState.deleteHistory(it) },
                            onClearAll = { appState.clearFavorites() },
                            favoritesOnly = true,
                            followFile =
                                appState.homeFollowKind == "file",
                            currentSourceId = if (
                                appState.homeFollowKind == "file"
                            ) {
                                appState.currentFileSource?.id ?: ""
                            } else {
                                appState.modules
                                    .firstOrNull { it.isCurrent }?.id ?: ""
                            },
                            fileItems = appState.fileHistoryItems,
                            onToggleFavorite = {
                                appState.toggleHistoryFavorite(it)
                            },
                            onOpenFile = { item ->
                                appState.openFileHistory(item) { request ->
                                    playRequest = request
                                }
                            },
                            onDeleteFile = {
                                appState.deleteFileHistory(it)
                            },
                            onToggleFileFavorite = {
                                appState.toggleFileHistoryFavorite(it)
                            },
                            onClearFile = {
                                appState.clearFileHistory(true)
                            },
                        )
                        Tab.DOWNLOADS -> DownloadsScreen(
                            items = appState.downloads,
                            blurCovers = appState.blursCover(explore = false),
                            onPlay = { d ->
                                appState.localPlayRequest(d)?.let {
                                    playRequest = it
                                }
                            },
                            onPauseResume = { appState.pauseResumeDownload(it) },
                            onRetry = { appState.retryDownload(it) },
                            onDelete = { appState.deleteDownload(it) },
                            onClearDone = { appState.clearDoneDownloads() },
                            onPauseAll = { appState.pauseAllDownloads() },
                            onResumeAll = {
                                appState.resumeAllDownloads()
                            },
                            onExport = { item ->
                                if (item.localPath.isNotEmpty()) {
                                    onShareFile(item.localPath)
                                }
                            },
                        )
                        Tab.MINE -> MineScreen(
                            settings = settings,
                            modules = appState.modules,
                            onSettingsChange = { appState.updateSettings(it) },
                            onOpenResources = { showResources = true },
                            onOpenFileSources = {
                                fileBrowserSourceId = null
                                showFileSources = true
                            },
                            onModuleLogin = { appState.moduleAccountAction(it) },
                            onSyncHistory = { appState.syncHistory(it) },
                            onDiagnostics = {
                                appState.refreshDiagnostics()
                                showDiagnostics = true
                            },
                            onCheckUpdate = {
                                appState.showMessage("当前版本 ${AppState.APP_VERSION}")
                            },
                            onBackup = { appState.exportBackup() },
                            onRestore = {
                                if (appState.hasBackup()) {
                                    appState.restoreLatestBackup()
                                } else {
                                    onRestoreFromFile()
                                }
                            },
                            diaryTokenDraft = appState.diaryTokenDraft,
                            diaryTokenSaveFailed =
                                appState.diaryTokenSaveFailed,
                            diaryConnStatusText =
                                appState.diaryConnStatusText,
                            diaryUploadStatusText =
                                appState.diaryUploadStatusText,
                            diaryBusy = appState.diaryBusy,
                            onDiaryTokenChange = {
                                appState.updateDiaryToken(it)
                            },
                            onDiaryValidate = {
                                appState.validateDiaryConnection()
                            },
                            onDiaryManualUpload = {
                                appState.manualDiaryUpload()
                            },
                            onOpenHistory = { tab = Tab.HISTORY },
                            storage = appState.storageBreakdown,
                            onRefreshStorage = {
                                appState.refreshStorage()
                            },
                            onClearCache = { appState.clearCache() },
                            onDeleteAllData = {
                                appState.deleteAllData()
                            },
                        )
                    }
                }
                if (message != null) {
                    Snackbar(
                        modifier = Modifier.align(Alignment.BottomCenter)
                            .padding(horizontal = 16.dp, vertical = 92.dp),
                        action = {
                            TextButton(onClick = { appState.clearMessage() }) {
                                Text("知道了")
                            }
                        },
                    ) { Text(message) }
                }
            }
          }
          // 悬浮玻璃胶囊底栏：内容延伸到其下透出
          if (!isTv && playRequest == null && login == null) {
              Box(
                  Modifier.align(Alignment.BottomCenter),
                  contentAlignment = Alignment.Center,
              ) {
                  GlassBottomBar(hazeState) {
                      visibleTabs.forEach { t ->
                          val selected = tab == t && detailDrama == null &&
                              !showResources && !showFileSources &&
                              !showDiagnostics && libraryShowId == null &&
                              !showLibrarySettings
                          Column(
                              Modifier.clip(RoundedCornerShape(50))
                                  .background(
                                      if (selected) {
                                          // 玻璃高亮亮面（对照 iOS 选中胶囊），非彩色填充
                                          if (dark) Color.White.copy(alpha = 0.24f)
                                          else Color.White.copy(alpha = 0.85f)
                                      } else {
                                          Color.Transparent
                                      }
                                  )
                                  .clickable {
                                      tab = t; detailDrama = null
                                      showResources = false
                                      showFileSources = false
                                      showDiagnostics = false
                                      libraryShowId = null
                                      rebindShowId = null
                                      showLibrarySettings = false
                                      fileBrowserSourceId = null
                                  }
                                  .padding(horizontal = 16.dp, vertical = 6.dp),
                              horizontalAlignment = Alignment.CenterHorizontally,
                              verticalArrangement = Arrangement.Center,
                          ) {
                              com.lvguo.video.ui.LvIconView(
                                  t.icon, size = 23.dp,
                                  tint = if (selected) scheme.primary
                                      else scheme.onSurfaceVariant,
                              )
                              Text(
                                  t.label, fontSize = 10.sp,
                                  fontWeight = if (selected) {
                                      FontWeight.Bold
                                  } else {
                                      FontWeight.Normal
                                  },
                                  color = if (selected) {
                                      scheme.onSurface
                                  } else {
                                      scheme.onSurfaceVariant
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
