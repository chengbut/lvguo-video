package com.lvguo.video.data

import android.app.ActivityManager
import android.content.Context
import com.lvguo.video.ui.isTvDevice

/**
 * 低端设备分档（TV 版配齐）：按内存分档，不按 isTv 一刀切——
 * 旗舰电视与 1-2GB 盒子差一个数量级，手机低端机同样受益。
 * 判据收紧防误伤：正常 4K 电视常见 2GB 物理内存但堆上限
 * 宽裕，单凭 totalMem<=2GB 全降（池/缓冲/封面一起砍）是
 * 误伤。故低端档须系统信号佐证：isLowRamDevice、或
 * memoryClass<=128MB、或 memoryClass<=192MB 且
 * totalMem<=2GB、或 totalMem<=1.5GB（真低内存盒子）。
 * 2GB+memoryClass>=256 的电视走正常档。结果进程内缓存，
 * 只算一次；取不到系统服务时按非低端（保持原有激进
 * 参数，不误伤正常设备）。
 *
 * 用方：ModuleEngine 实例池、MpvEngine 预热/缓存、
 * Kernel Exo 缓冲、CoverLoader 缓存/并发。影子预开与
 * AppState 预取不在本线文件内，未接本分档。
 */
object LowEndTier {
    /**
     * 受限档：低端机或 TV。电视 SoC/GPU 普遍弱于手机，
     * 内存分档又常把 2GB 电视判正常档，引擎池/封面并发
     * 按手机旗舰规格跑是真机整机卡主因；TV 一律受限档
     * （只用于并发/缓存规格，不砍画质与缓冲）。
     */
    fun isConstrained(context: Context): Boolean =
        isLowEnd(context) ||
            context.isTvDevice()

    @Volatile
    private var cached: Boolean? = null

    fun isLowEnd(context: Context): Boolean {
        cached?.let { return it }
        val result = runCatching {
            val am = context.applicationContext
                .getSystemService(Context.ACTIVITY_SERVICE)
                as? ActivityManager ?: return@runCatching false
            if (am.isLowRamDevice) return@runCatching true
            val memoryClass = am.memoryClass
            if (memoryClass in 1..128) return@runCatching true
            val info = ActivityManager.MemoryInfo()
            am.getMemoryInfo(info)
            val totalMem = info.totalMem
            if (totalMem in 1..(3L shl 29)) {
                // <=1.5GB：真低内存，不看堆上限
                return@runCatching true
            }
            // 1.5-2GB 须堆上限也紧才算低端；2GB 电视
            // memoryClass 宽裕时不误伤
            memoryClass in 1..192 &&
                totalMem in 1..(2L shl 30)
        }.getOrDefault(false)
        cached = result
        return result
    }
}
