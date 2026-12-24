package com.lvguo.video.ui

/**
 * 477 通用转圈/停滞判定（宿主层，不认任何单个源）：
 * 只吃播放器通用信号——位置是否推进、缓冲末端是否推进、
 * 在途字节是否到达、缓冲领先多少、近窗缓冲占比——
 * 输出提示或进恢复链的定性。恢复动作本身（换内核/
 * 换备用线路/重取址/失败页）仍走 PlayerScreen 既有
 * 恢复链，本文件只决定「什么时候算停滞、是哪类停滞」。
 */
enum class StallAction {
    NONE,
    /** 位置冻结已久但还在供数：先给用户看得见的提示。 */
    HINT,
    /** 位置冻结且缓冲/字节都停了：线路无供给，换线优先。 */
    RECOVER_NO_SUPPLY,
    /** 缓冲领先充足位置仍冻结：数据够、解码/渲染卡住，换内核优先。 */
    RECOVER_DECODE,
    /** 反复缓冲、近窗推进太少：供给跟不上播放，换线优先。 */
    RECOVER_SLOW_SUPPLY,
}

fun evaluateStall(
    frozenMs: Long,
    @Suppress("UNUSED_PARAMETER") buffering: Boolean,
    bufferedLeadMs: Long,
    supplyActiveRecently: Boolean,
    windowMs: Long,
    windowBufferingMs: Long,
    windowAdvanceMs: Long,
): StallAction {
    if (frozenMs < 3_000L) return StallAction.NONE
    // 数据已经够播 5 秒以上、位置却冻结 6 秒：不是网速
    // 问题，继续等供给没用，按解码停滞处理。
    if (bufferedLeadMs >= 5_000L && frozenMs >= 6_000L) {
        return StallAction.RECOVER_DECODE
    }
    // 近 30 秒窗口里缓冲占一半以上、位置推进不到 12 秒，
    // 且当前又冻住 3 秒：单次缓冲都不长、合起来就是
    // 一直转圈，供给跟不上，换备用线路。
    if (windowMs >= 30_000L &&
        windowBufferingMs >= 15_000L &&
        windowAdvanceMs < 12_000L
    ) {
        return StallAction.RECOVER_SLOW_SUPPLY
    }
    // 冻结 10 秒且近 6 秒缓冲末端/在途字节都没动静：
    // 线路无供给。还在供数则延长观察，但冻结满 20 秒
    // 封顶进恢复链，绝不无声无限转圈。
    if (frozenMs >= 20_000L) {
        return if (bufferedLeadMs >= 5_000L) {
            StallAction.RECOVER_DECODE
        } else {
            StallAction.RECOVER_NO_SUPPLY
        }
    }
    if (frozenMs >= 10_000L && !supplyActiveRecently) {
        return StallAction.RECOVER_NO_SUPPLY
    }
    // 冻结满 3 秒就提示，哪怕不在缓冲态（冻帧无转圈
    // 同样不能无声）；暂停/拖进度/播完由调用方守卫。
    return StallAction.HINT
}

/**
 * 首帧看门狗延长判定：缓冲末端实涨或在途字节持续到达
 * 说明慢启动还在供数，不按固定超时误杀；延长有上限，
 * 供数太慢（涨幅不够）或等太久仍进恢复链换线/换核。
 * 调用方（PlayerScreen 轮询）：首判手机 6s / TV 10s，
 * 每延长一轮按首判时长顺延；bytesGrowth 喂
 * TrafficStats.getTotalRxBytes() 差值（不支持时喂 0，
 * 只认缓冲涨幅），bufferedGrowthMs 喂缓冲末端涨幅，
 * 两者都自上一判定点起算。
 */
fun firstFrameShouldExtend(
    bufferedGrowthMs: Long,
    bytesGrowth: Long,
    extensionsUsed: Int,
): Boolean =
    extensionsUsed < 3 &&
        (bufferedGrowthMs >= 1_500L || bytesGrowth >= 256_000L)
