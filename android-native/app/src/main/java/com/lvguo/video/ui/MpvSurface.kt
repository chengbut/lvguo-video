package com.lvguo.video.ui

import android.view.SurfaceHolder
import android.view.SurfaceView
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.viewinterop.AndroidView
import com.lvguo.video.playback.MpvEngine

/**
 * libmpv 画面层：裸 SurfaceView，holder 生命周期直连
 * engine attach/detach。SurfaceView 在窗口之下（同
 * PlayerView 的 surface），Compose 海报/控件覆盖层画在
 * 其上，首帧前撤海报的时序与 ExoPlayer 路径一致。
 * aspectMode: fit / fill / stretch（见 MpvEngine）。
 */
@Composable
fun MpvSurface(
    engine: MpvEngine,
    aspectMode: String = "fit",
    modifier: Modifier = Modifier,
    onView: (SurfaceView) -> Unit = {},
) {
    AndroidView(
        factory = { ctx ->
            SurfaceView(ctx).apply {
                onView(this)
                holder.addCallback(object : SurfaceHolder.Callback {
                    override fun surfaceCreated(holder: SurfaceHolder) {
                        engine.attachSurface(holder.surface)
                        val f = holder.surfaceFrame
                        engine.setSurfaceSize(f.width(), f.height())
                    }

                    override fun surfaceChanged(
                        holder: SurfaceHolder,
                        format: Int,
                        width: Int,
                        height: Int,
                    ) {
                        // 尺寸变化（横竖屏/PiP）必须告知 mpv，
                        // 否则 vo 按旧尺寸渲染比例全错
                        engine.attachSurface(holder.surface)
                        engine.setSurfaceSize(width, height)
                    }

                    override fun surfaceDestroyed(holder: SurfaceHolder) {
                        engine.detachSurface()
                    }
                })
            }
        },
        update = { engine.setAspectMode(aspectMode) },
        modifier = modifier,
    )
}
