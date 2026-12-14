package com.lvguo.video.ui

import android.view.Surface
import android.view.SurfaceHolder
import android.view.SurfaceView
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.viewinterop.AndroidView
import com.lvguo.video.playback.MpvEngine

/** 261: holder 回调读当前 engine（旧闭包绑死旧 engine，
 * feed 换源后新引擎无 surface 黑屏）；changed 只发尺寸；
 * detach 带 surface 身份校验防 PiP 晚到摘新 surface。 */
private class MpvSurfaceState {
    var engine: MpvEngine? = null
    var surface: Surface? = null
    var aspectMode: String = ""
}

@Composable
fun MpvSurface(
    engine: MpvEngine,
    aspectMode: String = "fit",
    modifier: Modifier = Modifier,
    onView: (SurfaceView) -> Unit = {},
) {
    val state = remember { MpvSurfaceState() }
    AndroidView(
        factory = { ctx ->
            SurfaceView(ctx).apply {
                onView(this)
                holder.addCallback(object : SurfaceHolder.Callback {
                    override fun surfaceCreated(holder: SurfaceHolder) {
                        state.surface = holder.surface
                        state.engine?.attachSurface(holder.surface)
                        val f = holder.surfaceFrame
                        state.engine?.setSurfaceSize(f.width(), f.height())
                    }
                    override fun surfaceChanged(holder: SurfaceHolder, format: Int, width: Int, height: Int) {
                        if (state.surface !== holder.surface) {
                            state.surface = holder.surface
                            state.engine?.attachSurface(holder.surface)
                        }
                        state.engine?.setSurfaceSize(width, height)
                    }
                    override fun surfaceDestroyed(holder: SurfaceHolder) {
                        if (state.surface === holder.surface) {
                            // 266 带身份 detach：引擎侧再校验
                            // 一遍，晚到回调摘不掉新 surface
                            state.engine?.detachSurface(holder.surface)
                            state.surface = null
                        }
                    }
                })
            }
        },
        update = { view ->
            if (state.engine !== engine) {
                val old = state.engine
                state.engine = engine
                // 266 只摘本视图挂给旧引擎的那张 surface；
                // aspect 记忆清零，新引擎必须重新收到比例
                // （池复用引擎 aspect 已清零，不重发会拉伸）
                state.surface?.let { old?.detachSurface(it) }
                state.aspectMode = ""
                val surface = state.surface ?: view.holder.surface?.takeIf { it.isValid }
                if (surface != null) {
                    state.surface = surface
                    engine.attachSurface(surface)
                    val f = view.holder.surfaceFrame
                    engine.setSurfaceSize(f.width(), f.height())
                }
            }
            if (state.aspectMode != aspectMode) {
                state.aspectMode = aspectMode
                engine.setAspectMode(aspectMode)
            }
        },
        modifier = modifier,
    )
}
