package com.lvguo.video

import android.content.Intent
import android.content.res.Configuration
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.BackHandler
import androidx.activity.compose.setContent
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.NavigationBar
import androidx.compose.material3.NavigationBarItem
import androidx.compose.material3.NavigationRail
import androidx.compose.material3.NavigationRailItem
import androidx.compose.material3.Scaffold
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
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.unit.dp
import com.lvguo.video.data.AppState
import com.lvguo.video.ui.DetailScreen
import com.lvguo.video.ui.DownloadsScreen
import com.lvguo.video.ui.FavoritesScreen
import com.lvguo.video.ui.HistoryScreen
import com.lvguo.video.ui.HomeScreen
import com.lvguo.video.ui.LocalIsTv
import com.lvguo.video.ui.MineScreen
import com.lvguo.video.ui.PlayRequest
import com.lvguo.video.ui.PlayerScreen
import com.lvguo.video.ui.ResourcesScreen
import com.lvguo.video.ui.rememberIsTv
import com.lvguo.video.ui.UiDrama
import kotlinx.coroutines.delay

enum class Tab(val label: String, val glyph: String) {
    HOME("首页", "⌂"), HISTORY("历史", "◷"), FAVORITES("收藏", "★"),
    DOWNLOADS("下载", "↓"), MINE("我的", "☺"),
}

class MainActivity : ComponentActivity() {
    private val appState by lazy { AppState(this) }

    private val installFileLauncher =
        registerForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
            if (uri != null) appState.installFromUri(uri)
        }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        appState.load()
        setContent {
            LvguoApp(
                appState = appState,
                onInstallFromFile = { installFileLauncher.launch(arrayOf("*/*")) },
                onShare = { drama -> shareDrama(drama) },
            )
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
}

@Composable
fun LvguoApp(
    appState: AppState,
    onInstallFromFile: () -> Unit = {},
    onShare: (UiDrama) -> Unit = {},
) {
    // 导航状态留 UI 层；数据全部来自 AppState（模块/历史/收藏/设置真实状态）
    var tab by remember { mutableStateOf(Tab.HOME) }
    var detailDrama by remember { mutableStateOf<UiDrama?>(null) }
    var playRequest by remember { mutableStateOf<PlayRequest?>(null) }
    var showResources by remember { mutableStateOf(false) }

    val isTv = rememberIsTv()
    val settings = appState.settings
    val dark = when (settings.appearance) {
        "深色" -> true; "浅色" -> false
        else -> LocalConfiguration.current.uiMode and
            Configuration.UI_MODE_NIGHT_MASK == Configuration.UI_MODE_NIGHT_YES
    }
    // 一次性提示自动消失
    val message = appState.message
    LaunchedEffect(message) {
        if (message != null) {
            delay(3500)
            appState.clearMessage()
        }
    }

    MaterialTheme(colorScheme = if (dark) darkColorScheme() else lightColorScheme()) {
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
        BackHandler(enabled = playRequest != null || detailDrama != null || showResources) {
            when {
                playRequest != null -> playRequest = null
                showResources -> showResources = false
                else -> detailDrama = null
            }
        }
        Scaffold(bottomBar = {
            if (!isTv && playRequest == null) NavigationBar {
                Tab.entries.forEach { t ->
                    NavigationBarItem(selected = tab == t, onClick = {
                        tab = t; detailDrama = null; showResources = false
                    }, icon = { Text(t.glyph) }, label = { Text(t.label) })
                }
            }
        }) { padding ->
          Row(
            Modifier.padding(padding).fillMaxSize().padding(
                if (isTv && playRequest == null) {
                    PaddingValues(horizontal = 48.dp, vertical = 27.dp)
                } else {
                    PaddingValues(0.dp)
                }
            )
          ) {
            if (isTv && playRequest == null) NavigationRail {
                Tab.entries.forEach { t ->
                    NavigationRailItem(selected = tab == t, onClick = {
                        tab = t; detailDrama = null; showResources = false
                    }, icon = { Text(t.glyph) }, label = { Text(t.label) })
                }
            }
            Box(Modifier.weight(1f).fillMaxSize()) {
                val req = playRequest
                val detail = detailDrama
                when {
                    req != null -> {
                        // 变体以 AppState 为准（resolve 完成/切集后实时注入）
                        val effective = if (appState.playDramaId == req.drama.id) {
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
                            skipIntroSec = settings.skipIntroSec,
                            isFavorite = appState.isFavorite(req.drama.id),
                            onBack = { playRequest = null },
                            onChapterChange = { appState.resolveForPlayer(req.drama, it) },
                            onNeedVariants = { appState.resolveForPlayer(req.drama, it) },
                            onProgress = { idx, pos, dur ->
                                appState.recordProgress(req.drama, idx, pos, dur)
                            },
                            onToggleFavorite = { appState.toggleFavorite(req.drama) },
                            onDownloadChapter = {
                                appState.showMessage("下载暂未接入安卓版")
                            },
                        )
                    }
                    showResources -> ResourcesScreen(
                        modules = appState.modules,
                        onBack = { showResources = false },
                        onSetCurrent = { appState.setCurrentModule(it) },
                        onToggleEnabled = { m, on -> appState.setModuleEnabled(m, on) },
                        onCycleHomeMode = { appState.cycleHomeMode() },
                        onInstallFromUrl = { appState.installFromUrl(it) },
                        onInstallFromFile = onInstallFromFile,
                        onRemove = { appState.removeModule(it) },
                        onModuleLogin = { appState.moduleAccountAction(it) },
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
                            onBack = { detailDrama = null },
                            onPlay = { play(detail, chapters, it,
                                if (last != null && it == last.chapterIndex) last.positionMs else 0L) },
                            onToggleFavorite = { appState.toggleFavorite(detail) },
                            onDownloadAll = { appState.showMessage("下载暂未接入安卓版") },
                            onDownloadChapter = { appState.showMessage("下载暂未接入安卓版") },
                            onShare = { onShare(detail) },
                        )
                    }
                    else -> when (tab) {
                        Tab.HOME -> HomeScreen(
                            sourceName = appState.currentSourceName,
                            categories = appState.categories,
                            selectedCategoryId = appState.selectedCategoryId,
                            items = appState.homeItems,
                            loading = appState.homeLoading || appState.searchLoading,
                            hasMore = appState.homeHasMore,
                            warning = appState.homeWarning,
                            initialMode = appState.homeMode,
                            searchResults = appState.searchResults,
                            searchHistory = appState.searchHistory,
                            feedVariants = appState.feedVariants,
                            feedErrors = appState.feedErrors,
                            feedLoadingIds = appState.feedLoadingIds,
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
                        )
                        Tab.HISTORY -> HistoryScreen(
                            items = appState.historyItems,
                            sourceName = appState.currentSourceName,
                            onOpen = { openDrama(it.drama) },
                            onDelete = { appState.deleteHistory(it) },
                            onClearAll = { appState.clearHistory() },
                            onSyncHistory = appState.modules
                                .firstOrNull { it.hasLogin }?.let { m ->
                                    { appState.moduleAccountAction(m) }
                                },
                        )
                        Tab.FAVORITES -> FavoritesScreen(
                            items = appState.favorites,
                            sourceName = appState.currentSourceName,
                            onOpen = { openDrama(it) },
                            onRemove = { appState.toggleFavorite(it) },
                            onClearAll = { appState.clearFavorites() },
                        )
                        Tab.DOWNLOADS -> DownloadsScreen(
                            items = appState.downloads,
                            onPlay = { d -> play(d.drama, emptyList(), 0) },
                            onPauseResume = { appState.showMessage("下载暂未接入安卓版") },
                            onRetry = { appState.showMessage("下载暂未接入安卓版") },
                            onDelete = { appState.showMessage("下载暂未接入安卓版") },
                            onClearDone = { appState.showMessage("下载暂未接入安卓版") },
                        )
                        Tab.MINE -> MineScreen(
                            settings = settings,
                            modules = appState.modules,
                            onSettingsChange = { appState.updateSettings(it) },
                            onOpenResources = { showResources = true },
                            onModuleLogin = { appState.moduleAccountAction(it) },
                            onSyncHistory = { appState.moduleAccountAction(it) },
                            onDiagnostics = { appState.showMessage("诊断暂未接入安卓版") },
                            onCheckUpdate = {
                                appState.showMessage("当前版本 ${AppState.APP_VERSION}")
                            },
                            onBackup = { appState.showMessage("备份暂未接入安卓版") },
                            onRestore = { appState.showMessage("恢复暂未接入安卓版") },
                        )
                    }
                }
                if (message != null) {
                    Snackbar(
                        modifier = Modifier.align(Alignment.BottomCenter)
                            .padding(horizontal = 16.dp, vertical = 12.dp),
                        action = {
                            TextButton(onClick = { appState.clearMessage() }) {
                                Text("知道了")
                            }
                        },
                    ) { Text(message) }
                }
            }
          }
        }
      }
    }
}
