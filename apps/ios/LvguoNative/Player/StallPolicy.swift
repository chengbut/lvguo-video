import Foundation

/// 通用转圈/停滞判定（243，宿主层，不认任何单个
/// 源）：只吃播放器通用信号——位置冻结多久、是否
/// 在缓冲、缓冲领先多少、近窗供给是否活跃、近
/// 30 秒窗口缓冲占比与位置推进——输出提示或进
/// 恢复链的定性。恢复动作本身（换内核/换备用线
/// 路/回网页/失败页）仍走 PlaybackEngine 既有恢
/// 复链，本文件只决定「什么时候算停滞、是哪类」。
/// 阈值与安卓 477 StallPolicy 同口径，三端一致。
enum StallAction: Equatable {
    case none
    /// 位置冻结已久但还在供数：先给看得见的提示
    case hint
    /// 位置冻结且缓冲/字节都停了：线路无供给，
    /// 换备用线路优先（走既有恢复链）
    case recoverNoSupply
    /// 缓冲领先充足位置仍冻结：数据够、解码/
    /// 渲染卡住，换内核优先（走既有恢复链）
    case recoverDecode
    /// 反复缓冲、近窗推进太少：供给跟不上播放，
    /// 换备用线路优先。单次冻结凑不满 10 秒的
    /// 「一直转圈」靠这条定性，旧版永远不触发
    case recoverSlowSupply

    var isRecovery: Bool {
        switch self {
        case .recoverNoSupply, .recoverDecode,
             .recoverSlowSupply:
            return true
        case .none, .hint:
            return false
        }
    }

    /// 日记定性词（与恢复链 reason 区分，不改既有
    /// reason 名，恢复链阶梯口径不变）
    var diaryLabel: String {
        switch self {
        case .none: return "无停滞"
        case .hint: return "停滞提示"
        case .recoverNoSupply: return "线路无供给"
        case .recoverDecode: return "解码/渲染停滞"
        case .recoverSlowSupply: return "供给跟不上播放"
        }
    }
}

enum StallPolicy {
    /// 冻结满 3 秒才出提示：短缓冲不出字防闪烁
    static let hintAfterSeconds: Double = 3
    /// 缓冲领先 5 秒以上、冻结 6 秒：不是网速问题
    static let decodeLeadSeconds: Double = 5
    static let decodeFrozenSeconds: Double = 6
    /// 冻结 10 秒且近 6 秒无供给：线路无供给。
    /// 还在供数则延长观察，冻结满 20 秒封顶进
    /// 恢复链，绝不无声无限转圈（慢启动/慢供给
    /// 不被固定超时误杀，官方源桌面页 17.5 秒起播
    /// 是网页线口径，原生线同理给供数留活路）
    static let noSupplyFrozenSeconds: Double = 10
    static let frozenCapSeconds: Double = 20
    /// 近 30 秒窗口缓冲占一半以上、位置推进不到
    /// 12 秒、当前又冻住 3 秒：反复转圈定性
    static let windowSeconds: Double = 30
    static let windowBufferingSeconds: Double = 15
    static let windowAdvanceSeconds: Double = 12

    static func evaluate(
        frozenSeconds: Double,
        buffering: Bool,
        bufferedLeadSeconds: Double,
        supplyActiveRecently: Bool,
        windowSeconds: Double,
        windowBufferingSeconds: Double,
        windowAdvanceSeconds: Double
    ) -> StallAction {
        if frozenSeconds < hintAfterSeconds {
            return .none
        }
        if bufferedLeadSeconds >= decodeLeadSeconds,
           frozenSeconds >= decodeFrozenSeconds {
            return .recoverDecode
        }
        if windowSeconds >= Self.windowSeconds,
           windowBufferingSeconds
               >= Self.windowBufferingSeconds,
           windowAdvanceSeconds
               < Self.windowAdvanceSeconds {
            return .recoverSlowSupply
        }
        if frozenSeconds >= frozenCapSeconds {
            return bufferedLeadSeconds
                >= decodeLeadSeconds
                ? .recoverDecode : .recoverNoSupply
        }
        if frozenSeconds >= noSupplyFrozenSeconds,
           !supplyActiveRecently {
            return .recoverNoSupply
        }
        return buffering ? .hint : .none
    }

    /// 提示文案：克制、说清在等什么。解码形态
    /// （缓冲够还冻）与线路形态分开说，用户能分
    /// 清是网慢还是画面卡住
    static func hintText(
        frozenSeconds: Double,
        bufferedLeadSeconds: Double,
        supplyActiveRecently: Bool
    ) -> String {
        if bufferedLeadSeconds >= decodeLeadSeconds {
            return "画面卡住，正在处理…"
        }
        if frozenSeconds >= noSupplyFrozenSeconds,
           supplyActiveRecently {
            return "线路较慢，正在缓冲…"
        }
        return "正在缓冲…"
    }
}
