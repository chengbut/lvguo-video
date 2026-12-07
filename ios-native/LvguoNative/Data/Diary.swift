import Foundation

/// 应用版本号（设置/诊断/日记/失败页共用）：避免旧包截图
/// 被误判成新包的问题复现——每张问题截图都自带版本。
enum AppVersion {
    static var display: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "绿果视频原生版 \(version)（build \(build)）"
    }
}

/// 播放调试日记：环形日志（上限 500 条，条目格式
/// [HH:mm:ss.S] 消息），应用事件、模块日志、播放与
/// 下载失败都汇到这里，诊断页可查看、复制、导出与
/// 清空。落盘（修复轮 31）：旧版纯内存、重启即清——
/// 2.0.13 真机「继续播放白屏」时用户只能强退，白屏
/// 那一刻的记录随进程一起没了、事后无从定位。现每
/// 条即时追写 diary-log.txt，启动时载回，强退也留
/// 得下现场
final class DiaryStore: ObservableObject {
    static let shared = DiaryStore()

    @Published private(set) var entries: [String] = []

    static let limit = 500

    /// 落失败页钩子（2.2.6 线 3，日记自动上报）：上报器
    /// 启动时装上。失败页真正呈现时引擎必写一行带
    /// 「播放失败：」的日记（failNow 终局，见
    /// PlaybackEngine:6621，全仓唯一写入点），append
    /// 检出该标记即回调——上报器与播放引擎/播放页零
    /// 耦合，那两处无需感知上报存在。2.2.18 收紧：
    /// 旧口径另含「落失败页」子串，作废/终局/被拦等
    /// 未呈现失败页的行（如「整链作废，不呈现失败页」）
    /// 也会误触（#63 实证）——现只认「播放失败：」
    static var failurePageHook: (() -> Void)?

    private var fileHandle: FileHandle?
    /// 落盘重写计数（修复轮 31）：内存环到上限后文件
    /// 只追写会涨过 500 条，每 100 次追写整表重写一次
    private var appendsSinceRewrite = 0

    private static var logFileURL: URL {
        AppData.directory.appendingPathComponent("diary-log.txt")
    }

    private init() {
        let url = Self.logFileURL
        try? FileManager.default.createDirectory(
            at: AppData.directory, withIntermediateDirectories: true
        )
        if !FileManager.default.fileExists(atPath: url.path) {
            FileManager.default.createFile(atPath: url.path, contents: nil)
        }
        if let text = try? String(contentsOf: url, encoding: .utf8) {
            let lines = text.split(separator: "\n").map(String.init)
            entries = Array(lines.suffix(Self.limit))
        }
        fileHandle = try? FileHandle(forWritingTo: url)
        _ = try? fileHandle?.seekToEnd()
    }

    var fullText: String { entries.joined(separator: "\n") }

    func add(_ message: String) {
        let entry = "[\(Self.clock(Date()))] \(message)"
        if Thread.isMainThread {
            append(entry)
        } else {
            DispatchQueue.main.async { [weak self] in
                self?.append(entry)
            }
        }
    }

    func clear() {
        entries = []
        // 落盘同步清（修复轮 31）：内存与文件始终一致
        try? fileHandle?.truncate(atOffset: 0)
        try? fileHandle?.synchronize()
    }

    private func append(_ entry: String) {
        entries.append(entry)
        if entries.count > Self.limit {
            entries.removeFirst(entries.count - Self.limit)
        }
        // 即时追写落盘（修复轮 31）：append 只在主线程
        // 跑（add 已收口），文件句柄无需额外同步
        if let data = (entry + "\n").data(using: .utf8) {
            try? fileHandle?.write(contentsOf: data)
        }
        // 落失败页检出（2.2.6 线 3，2.2.18 收紧）：只认
        // 真正呈现失败页的标记「播放失败：」（failNow
        // 终局唯一写入点）。旧口径另含「落失败页」子
        // 串，作废/终局/被拦行也会误触（#63 实证）。
        // 上报器自记的两行（「日记自动上报…」）不含标
        // 记、且在此显式排除，防自触发递归
        if !entry.contains("日记自动上报"),
           entry.contains("播放失败：") {
            Self.failurePageHook?()
        }
        // 文件侧也要守上限：内存环到上限后每 100 次
        // 追写整表重写一次，文件行数不无限涨
        if entries.count >= Self.limit {
            appendsSinceRewrite += 1
            if appendsSinceRewrite >= 100 {
                appendsSinceRewrite = 0
                rewriteFile()
            }
        }
    }

    private func rewriteFile() {
        let text = entries.joined(separator: "\n") + "\n"
        try? text.write(to: Self.logFileURL, atomically: true, encoding: .utf8)
        try? fileHandle?.close()
        fileHandle = try? FileHandle(forWritingTo: Self.logFileURL)
        _ = try? fileHandle?.seekToEnd()
    }

    private static func clock(_ date: Date) -> String {
        let components = Calendar.current.dateComponents(
            [.hour, .minute, .second, .nanosecond], from: date
        )
        return String(
            format: "%02d:%02d:%02d.%d",
            components.hour ?? 0, components.minute ?? 0,
            components.second ?? 0, (components.nanosecond ?? 0) / 100_000_000
        )
    }
}
