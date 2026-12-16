package com.lvguo.video.ui

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import com.lvguo.video.playback.CastDevice
import com.lvguo.video.playback.DlnaCast
import com.lvguo.video.playback.HeadedMediaProxy
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/**
 * 投屏面板（4.27 DLNA）：发现局域网电视/盒子 → 点选投放当前集
 * （带请求头的流经 HeadedMediaProxy 局域网地址转发，电视直拉
 * 原址会丢 Referer/Cookie）→ 面板内暂停/继续/±10 秒/停止，
 * 进度每 2 秒轮询 GetPositionInfo。Chromecast 需 Play Services
 * Cast 依赖，本批未接（见报告），面板只列 DLNA 设备、不假装。
 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
fun CastSheet(
    variantUrl: String,
    headers: Map<String, String>,
    title: String,
    sourceId: String?,
    startPositionMs: Long,
    onDismiss: () -> Unit,
    onCastingStarted: (deviceName: String) -> Unit = {},
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var searching by remember { mutableStateOf(true) }
    var devices by remember { mutableStateOf<List<CastDevice>>(emptyList()) }
    var active by remember { mutableStateOf<CastDevice?>(null) }
    var statusText by remember { mutableStateOf("") }
    var castPlaying by remember { mutableStateOf(false) }
    var castPositionMs by remember { mutableLongStateOf(0L) }
    var castDurationMs by remember { mutableLongStateOf(0L) }
    var searchTick by remember { mutableStateOf(0) }

    LaunchedEffect(searchTick) {
        searching = true
        devices = withContext(Dispatchers.IO) { DlnaCast.discover(context) }
        searching = false
    }

    // 投放中轮询进度/状态（设备侧暂停/播完能反映回来）
    LaunchedEffect(active) {
        val device = active ?: return@LaunchedEffect
        while (true) {
            val snapshot = withContext(Dispatchers.IO) {
                DlnaCast.position(device) to DlnaCast.transportState(device)
            }
            snapshot.first?.let { (position, duration) ->
                castPositionMs = position
                castDurationMs = duration
            }
            when (snapshot.second) {
                "PLAYING", "TRANSITIONING" -> castPlaying = true
                "PAUSED_PLAYBACK", "PAUSED_RECORDING" -> castPlaying = false
                "STOPPED" -> {
                    castPlaying = false
                    statusText = "电视已停止播放"
                }
            }
            delay(2_000)
        }
    }

    fun castTo(device: CastDevice) {
        statusText = "正在投到「${device.name}」…"
        scope.launch {
            val ok = withContext(Dispatchers.IO) {
                // 366 IP 证书线无头也必须走本机代理：直给电视
                // 电视自己校验 IP 证书照样挂；代理侧单连接放行
                val needProxy = headers.isNotEmpty() ||
                    com.lvguo.video.data.TlsCompat
                        .isIpLiteralHttps(variantUrl)
                val playUrl = if (!needProxy) {
                    variantUrl
                } else {
                    val token = HeadedMediaProxy.register(
                        variantUrl, headers, sourceId,
                    )
                    HeadedMediaProxy.lanUrl(token)?.let { lan ->
                        // 代理地址无扩展名电视误判 mp4 拒播；
                        // HLS 补后缀（代理只认首段 token，兼容）
                        if (variantUrl.substringBefore("?")
                                .endsWith(".m3u8", true)
                        ) {
                            "$lan/index.m3u8"
                        } else {
                            lan
                        }
                    }
                }
                if (playUrl.isNullOrEmpty()) {
                    false
                } else {
                    val started = DlnaCast.play(device, playUrl, title)
                    if (started && startPositionMs > 5_000) {
                        // 多数电视要等起播后才认 Seek，稍等再跳续播点
                        delay(1_500)
                        DlnaCast.seek(device, startPositionMs)
                    }
                    started
                }
            }
            if (ok) {
                active = device
                castPlaying = true
                castPositionMs = startPositionMs
                statusText = "正在「${device.name}」播放"
                onCastingStarted(device.name)
            } else {
                statusText = "投屏失败：设备没接受播放（可能不支持该流格式）"
            }
        }
    }

    fun control(action: (CastDevice) -> Boolean, after: () -> Unit = {}) {
        val device = active ?: return
        scope.launch {
            val ok = withContext(Dispatchers.IO) { action(device) }
            if (ok) after() else statusText = "电视没响应刚才的操作"
        }
    }

    GlassCard(Modifier.fillMaxWidth().padding(horizontal = 16.dp)) {
        Column(Modifier.padding(16.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(
                    "投屏（DLNA）", fontWeight = FontWeight.Bold,
                    modifier = Modifier.weight(1f),
                )
                TextButton(
                    onClick = { searchTick++ }, enabled = !searching,
                    modifier = Modifier.tvFocusHighlight(RoundedCornerShape(50)),
                ) {
                    Text("重新搜索")
                }
                TextButton(
                    onClick = onDismiss,
                    modifier = Modifier.tvFocusHighlight(RoundedCornerShape(50)),
                ) { Text("关闭") }
            }
            when {
                searching -> Row(verticalAlignment = Alignment.CenterVertically) {
                    CircularProgressIndicator(Modifier.size(18.dp))
                    Spacer(Modifier.size(10.dp))
                    Text("正在搜索局域网电视…", fontSize = 13.sp)
                }
                devices.isEmpty() -> Text(
                    "没找到可投屏的电视。确认电视与手机在同一 Wi-Fi，" +
                        "且电视已开启 DLNA/投屏功能。",
                    fontSize = 13.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
                else -> devices.forEachIndexed { index, device ->
                    Row(
                        Modifier.fillMaxWidth()
                            .heightIn(min = 48.dp)
                            // TV 遥控：首台初始焦点 + 焦点高亮
                            .then(
                                if (index == 0) {
                                    Modifier.tvInitialFocus(device.controlUrl)
                                } else {
                                    Modifier
                                }
                            )
                            .tvFocusHighlight(RoundedCornerShape(12.dp))
                            .semantics {
                                role = Role.Button
                                selected =
                                    active?.controlUrl == device.controlUrl
                            }
                            .clickable { castTo(device) }
                            .padding(vertical = 12.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Text(
                            if (active?.controlUrl == device.controlUrl) {
                                "● "
                            } else {
                                "○ "
                            },
                            color = MaterialTheme.colorScheme.primary,
                        )
                        Text(
                            device.name, fontSize = 15.sp, maxLines = 1,
                            overflow = androidx.compose.ui.text.style
                                .TextOverflow.Ellipsis,
                            modifier = Modifier.weight(1f),
                        )
                    }
                }
            }
            if (statusText.isNotEmpty()) {
                Spacer(Modifier.height(6.dp))
                Text(
                    statusText, fontSize = 12.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
            if (active != null) {
                Spacer(Modifier.height(8.dp))
                Text(
                    "${formatTime(castPositionMs)} / ${formatTime(castDurationMs)}",
                    fontSize = 12.sp,
                )
                FlowRow(
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    OutlinedButton(
                        modifier = Modifier.heightIn(min = 44.dp).tvFocusHighlight(RoundedCornerShape(50)),
                        onClick = {
                        control({ DlnaCast.seek(it, (castPositionMs - 10_000).coerceAtLeast(0)) })
                    }) { Text("-10秒") }
                    OutlinedButton(
                        modifier = Modifier.heightIn(min = 44.dp).tvFocusHighlight(RoundedCornerShape(50)),
                        onClick = {
                        if (castPlaying) {
                            control({ DlnaCast.pause(it) }) { castPlaying = false }
                        } else {
                            control({ DlnaCast.resume(it) }) { castPlaying = true }
                        }
                    }) { Text(if (castPlaying) "暂停" else "继续") }
                    OutlinedButton(
                        modifier = Modifier.heightIn(min = 44.dp).tvFocusHighlight(RoundedCornerShape(50)),
                        onClick = {
                        control({ DlnaCast.seek(it, castPositionMs + 10_000) })
                    }) { Text("+10秒") }
                    OutlinedButton(
                        modifier = Modifier.heightIn(min = 44.dp).tvFocusHighlight(RoundedCornerShape(50)),
                        onClick = {
                        control({ DlnaCast.stop(it) }) {
                            active = null
                            castPlaying = false
                            statusText = "已停止投屏"
                        }
                    }) { Text("停止投屏") }
                }
            }
        }
    }
    Spacer(Modifier.height(8.dp))
}
