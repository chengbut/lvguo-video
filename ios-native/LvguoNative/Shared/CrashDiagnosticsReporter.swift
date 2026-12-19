import Foundation
import MetricKit

/// 崩溃取证（2.3.0 闪退修复）：系统原生 MetricKit 订阅者，不引第三方崩溃 SDK。
/// 闪退是进程死亡，进程内写的日记留不下崩溃栈——MetricKit 在下次启动时把上次
/// 崩溃的诊断（MXCrashDiagnostic）送回来，随日记一起上报，下次再闪就能拿到栈、
/// 不用再靠「首帧后几秒重启」间接推断。订阅点在 LvguoNativeApp.init，越早越好。
/// 只记崩溃诊断：信号、异常类型/异常码、终止原因、内存区域信息、归因线程前 10 帧
/// （二进制名 + 段内偏移，可凭 dSYM 符号化）；不含任何用户隐私（无账号、设备标识、
/// 播放内容、地址原文——栈帧只记二进制名与偏移，不记绝对地址）。
/// 去重：同一条崩溃摘要只记一次（pastDiagnosticPayloads 每次启动都会再给一遍）。
/// 送达时机：iOS 15+ 起诊断在下次启动时送达（此前按日聚合）；MetricKit 只收用户
/// 已同意共享分析数据的设备上的诊断，关了共享就收不到——收不到不代表没闪退。
final class CrashDiagnosticsReporter: NSObject, MXMetricManagerSubscriber {
    static let shared = CrashDiagnosticsReporter()

    /// 已记过的崩溃摘要键（UserDefaults 持久化，最多留 20 条）
    private static let loggedKeysDefaultsKey =
        "lvguo.crashDiagnostics.loggedKeys"
    private static let loggedKeysLimit = 20
    /// 归因线程帧数上限（日记环只有 500 行，栈不能整段倒进来）
    private static let maxFrames = 10
    /// 栈行截断（与本仓其他日记行的 300 字口径一致）
    private static let maxLineLength = 300

    /// 解析队列：start() 在 App.init（主线程）调用，
    /// pastDiagnosticPayloads 的栈 JSON 解析不能堵启动；
    /// 系统回调也在此队列串行处理，去重表只在此触碰
    private let queue = DispatchQueue(
        label: "com.lvguo.video.crash-diagnostics", qos: .userInitiated
    )
    private var started = false

    private override init() { super.init() }

    /// 订阅（LvguoNativeApp.init 里调用）：订阅后系统把待发的诊断送过来，
    /// 并补读订阅前已送达的旧诊断（pastDiagnosticPayloads）——本版之前
    /// 闪过的崩溃同样能补记，不丢
    func start() {
        queue.async { [self] in
            guard !started else { return }
            started = true
            MXMetricManager.shared.add(self)
            process(MXMetricManager.shared.pastDiagnosticPayloads)
        }
    }

    // MARK: - MXMetricManagerSubscriber

    /// 性能指标不在本轮收集范围（只要崩溃诊断），空实现占位——
    /// 协议要求两个 didReceive 都实现
    func didReceive(_ payloads: [MXMetricPayload]) {}

    /// 诊断送达（系统在后台队列回调）：转投解析队列
    /// 与 start 的补读串行，去重表无竞态
    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        queue.async { [self] in process(payloads) }
    }

    /// 只在解析队列调用。去重表整批只读一次、至多写
    /// 一次（旧版每条崩溃都读+写一遍 UserDefaults）
    private func process(_ payloads: [MXDiagnosticPayload]) {
        var keys = loggedKeys()
        var changed = false
        for payload in payloads {
            guard let crashes = payload.crashDiagnostics else { continue }
            for crash in crashes {
                if logCrash(crash, payloadEnd: payload.timeStampEnd,
                            keys: &keys) {
                    changed = true
                }
            }
        }
        if changed {
            UserDefaults.standard.set(
                keys, forKey: Self.loggedKeysDefaultsKey
            )
        }
    }

    // MARK: - 崩溃摘要

    /// 返回是否新记了一条（调用方据此决定是否落盘去重表）
    private func logCrash(
        _ crash: MXCrashDiagnostic, payloadEnd: Date,
        keys: inout [String]
    ) -> Bool {
        let signal = Self.signalText(crash.signal)
        let exceptionType = Self.exceptionTypeText(crash.exceptionType)
        let exceptionCode = crash.exceptionCode?.stringValue ?? "无"
        // 终止原因/内存区域原文可能很长：与栈行同口径
        // 截断，别让一条崩溃占掉日记环好几行预算
        let termination = Self.truncated(
            crash.terminationReason ?? "无", limit: 200
        )
        let frames = Self.attributedThreadFrames(crash.callStackTree)
        // 崩溃时版本（221，日记 #545/#546 教训）：日志
        // 缓冲跨版本、标题版本是上报时版本，两窗崩溃
        // 到底是哪个 build 只能靠时间线猜。MetricKit
        // 诊断自带崩溃时 applicationVersion，必须落行
        let crashVersion = crash.applicationVersion
        // NSException 原因（221）：SIGABRT 多为未捕获
        // ObjC 异常（KVO/条目重复挂载等），exceptionReason
        // 给异常名与 composedMessage，是定位 abort 的
        // 第一证据；旧版没记，只剩无符号帧偏移
        var exceptionText = ""
        if let reason = crash.exceptionReason {
            let composed = Self.truncated(
                reason.composedMessage, limit: 160)
            exceptionText = " · ObjC异常 \(reason.exceptionName)"
                + "：\(composed)"
        }
        let summary = "崩溃取证（MetricKit）：信号 \(signal)"
            + " · 异常类型 \(exceptionType) · 异常码 \(exceptionCode)"
            + " · 崩溃时版本 \(crashVersion)"
            + exceptionText
            + " · 终止原因 \(termination)"
            + " · 帧 \(frames)"
        // 去重键带 App build：同签名崩溃在新版再
        // 发生要重新记（旧版键永久留存，修没修好
        // 都再也看不到）；同版同签名仍只记一次
        // 去重键用崩溃时版本而非当前版本（221）：
        // 升级后补记的旧版崩溃与新版同签名崩溃是两
        // 件事，不能互相吞掉
        let dedupKey = "\(crashVersion)|\(signal)|\(exceptionType)"
            + "|\(exceptionCode)|\(frames)"
        guard !keys.contains(dedupKey) else { return false }
        keys.append(dedupKey)
        while keys.count > Self.loggedKeysLimit {
            keys.removeFirst()
        }
        DiaryStore.shared.add(summary)
        if let region = crash.virtualMemoryRegionInfo, !region.isEmpty {
            DiaryStore.shared.add(
                "崩溃取证：内存区域 \(Self.truncated(region, limit: Self.maxLineLength))"
            )
        }
        DiaryStore.shared.add(
            "崩溃取证：诊断窗口结束 \(Self.dateText(payloadEnd))（崩溃发生在该窗口内）"
        )
        return true
    }

    private static func truncated(_ text: String, limit: Int) -> String {
        text.count > limit ? String(text.prefix(limit)) + "…" : text
    }

    /// 归因线程的帧（callStackTree JSON 解析，防御式取值）：
    /// 优先 threadAttributed=true 的那条栈，否则取第一条；沿每层首个 subFrames
    /// 下钻（崩溃栈是线性链），取前 maxFrames 帧，格式「二进制名+段内偏移」
    private static func attributedThreadFrames(_ tree: MXCallStackTree) -> String {
        let data = tree.jsonRepresentation()
        guard let json = try? JSONSerialization.jsonObject(with: data)
                as? [String: Any],
              let stacks = json["callStacks"] as? [[String: Any]],
              !stacks.isEmpty else {
            return "无（栈解析失败）"
        }
        let stack = stacks.first(where: {
            ($0["threadAttributed"] as? Bool) == true
        }) ?? stacks[0]
        // 先多收集再挑：优先保留 LvguoNative 自家帧
        // （系统帧再多也定位不到本 App 代码），同时
        // 保留栈顶 3 帧看崩溃点；按原序输出
        var allFrames: [String] = []
        var currentLevel = stack["callStackRootFrames"] as? [[String: Any]]
        while let level = currentLevel, !level.isEmpty,
              allFrames.count < 40 {
            guard let frame = level.first else { break }
            allFrames.append(frameText(frame))
            currentLevel = frame["subFrames"] as? [[String: Any]]
        }
        guard !allFrames.isEmpty else { return "无" }
        var picked = Set<Int>()
        for index in allFrames.indices
        where index < 3 || allFrames[index].contains("LvguoNative") {
            picked.insert(index)
            if picked.count >= maxFrames { break }
        }
        if picked.count < maxFrames {
            for index in allFrames.indices where !picked.contains(index) {
                picked.insert(index)
                if picked.count >= maxFrames { break }
            }
        }
        let frames = allFrames.indices
            .filter { picked.contains($0) }
            .map { allFrames[$0] }
        return truncated(frames.joined(separator: " ← "), limit: maxLineLength)
    }

    private static func frameText(_ frame: [String: Any]) -> String {
        let binary = (frame["binaryName"] as? String) ?? "?"
        if let offset = frame["offsetIntoBinaryTextSegment"] as? NSNumber {
            return "\(binary)+0x\(String(offset.uint64Value, radix: 16))"
        }
        // 无偏移时只记二进制名：旧版回退记绝对地址，
        // 与文件头「不记绝对地址」的口径自相矛盾
        return binary
    }

    /// 信号数字 → 常见信号名（signal.h；未列出的只记数字）
    private static func signalText(_ signal: NSNumber?) -> String {
        guard let value = signal?.intValue else { return "无" }
        switch value {
        case 4: return "SIGILL(4)"
        case 5: return "SIGTRAP(5)"
        case 6: return "SIGABRT(6)"
        case 8: return "SIGFPE(8)"
        case 10: return "SIGBUS(10)"
        case 11: return "SIGSEGV(11)"
        default: return "\(value)"
        }
    }

    /// Mach 异常类型数字 → 常见异常名（mach/exception_types.h；未列出的只记数字）
    private static func exceptionTypeText(_ type: NSNumber?) -> String {
        guard let value = type?.intValue else { return "无" }
        switch value {
        case 1: return "EXC_BAD_ACCESS(1)"
        case 2: return "EXC_BAD_INSTRUCTION(2)"
        case 3: return "EXC_ARITHMETIC(3)"
        case 5: return "EXC_SOFTWARE(5)"
        case 6: return "EXC_BREAKPOINT(6)"
        case 10: return "EXC_CRASH(10)"
        case 11: return "EXC_RESOURCE(11)"
        case 12: return "EXC_GUARD(12)"
        default: return "\(value)"
        }
    }

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter
    }()

    private static func dateText(_ date: Date) -> String {
        dateFormatter.string(from: date)
    }

    // MARK: - 去重

    private func loggedKeys() -> [String] {
        UserDefaults.standard.stringArray(
            forKey: Self.loggedKeysDefaultsKey) ?? []
    }
}
