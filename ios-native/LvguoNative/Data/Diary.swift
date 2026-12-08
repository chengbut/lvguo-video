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
    /// 落盘专用串行队列：append/clear/rewrite 的文件 IO
    /// 全部挪出主线程（旧版每条同步 write、每 100 条在
    /// 主线程整表重写+关开句柄，播放热路径上记一行就
    /// 可能卡一帧）。串行队列保证与主线程 append 顺序
    /// 一致；fileHandle 只在此队列触碰（init 除外，
    /// 那时 shared 尚未发布）
    private let ioQueue = DispatchQueue(
        label: "com.lvguo.video.diary-io", qos: .utility
    )
    /// 单行上限：模块/网络错误偶尔塞进整段响应，一行
    /// 几十 KB 会撑爆环形文件与上报分片。超限截断并
    /// 标注原长，现场关键信息在行首、不受影响
    private static let maxEntryLength = 2_000
    /// 启动载回只读文件尾部：正常文件 ≤600 行很小，但
    /// 旧版/异常涨大的文件不能在启动时整份读进内存
    private static let maxLoadBytes = 512 * 1024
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
        if let handle = try? FileHandle(forReadingFrom: url) {
            let size = (try? handle.seekToEnd()) ?? 0
            let start = size > UInt64(Self.maxLoadBytes)
                ? size - UInt64(Self.maxLoadBytes) : 0
            try? handle.seek(toOffset: start)
            if let data = try? handle.readToEnd() {
                // 容错解码：尾读起点可能切在多字节字符
                // 中间，严格解码会整表载回失败
                let text = String(decoding: data, as: UTF8.self)
                var lines = text.split(separator: "\n").map(String.init)
                if start > 0, !lines.isEmpty {
                    lines.removeFirst() // 尾读截断的首行不完整
                }
                entries = Array(lines.suffix(Self.limit))
            }
            try? handle.close()
        }
        fileHandle = try? FileHandle(forWritingTo: url)
        _ = try? fileHandle?.seekToEnd()
    }

    var fullText: String { entries.joined(separator: "\n") }

    func add(_ message: String) {
        // 失败标记在截断前检出：标记万一不在行首，
        // 截断也不能把落失败页钩子吞掉
        let isFailure = !message.contains("日记自动上报")
            && message.contains("播放失败：")
        // 换行压成一行：消息里带 \n 会把一条日记拆成
        // 多行，载回/计数/上报行数全对不上
        var line = message
        if line.contains("\n") || line.contains("\r") {
            line = line
                .replacingOccurrences(of: "\r\n", with: " ⏎ ")
                .replacingOccurrences(of: "\n", with: " ⏎ ")
                .replacingOccurrences(of: "\r", with: " ⏎ ")
        }
        if line.count > Self.maxEntryLength {
            line = String(line.prefix(Self.maxEntryLength))
                + "…（截断，原 \(line.count) 字）"
        }
        let entry = "[\(Self.clock(Date()))] \(line)"
        if Thread.isMainThread {
            append(entry, isFailure: isFailure)
        } else {
            DispatchQueue.main.async { [weak self] in
                self?.append(entry, isFailure: isFailure)
            }
        }
    }

    func clear() {
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self] in self?.clear() }
            return
        }
        entries = []
        appendsSinceRewrite = 0
        // 落盘清走 ioQueue 与追写同序：先排队的追写
        // 先落、再截断，不会清完又被旧追写写回来
        ioQueue.async { [weak self] in
            guard let self else { return }
            try? self.fileHandle?.truncate(atOffset: 0)
            try? self.fileHandle?.synchronize()
        }
    }

    private func append(_ entry: String, isFailure: Bool) {
        entries.append(entry)
        if entries.count > Self.limit {
            entries.removeFirst(entries.count - Self.limit)
        }
        // 即时追写落盘（修复轮 31）：改投 ioQueue 异步
        // 写，主线程只做内存环更新。强退时队列里至多
        // 积压极少数行（utility 队列写小文件很快），
        // 换播放热路径不被文件 IO 卡帧
        if let data = (entry + "\n").data(using: .utf8) {
            ioQueue.async { [weak self] in
                try? self?.fileHandle?.write(contentsOf: data)
            }
        }
        // 落失败页钩子（检出口径见 add）：上报器自记行
        // 已在 add 侧排除，防自触发递归
        if isFailure {
            Self.failurePageHook?()
        }
        // 文件侧也要守上限：内存环到上限后每 100 次
        // 追写整表重写一次，文件行数不无限涨。重写
        // 快照在主线程取（数组 COW 廉价），拼串与写
        // 盘在 ioQueue，且与追写同序——重写后排队的
        // 追写落在新文件尾部，不丢行
        if entries.count >= Self.limit {
            appendsSinceRewrite += 1
            if appendsSinceRewrite >= 100 {
                appendsSinceRewrite = 0
                let snapshot = entries
                ioQueue.async { [weak self] in
                    self?.rewriteFile(snapshot: snapshot)
                }
            }
        }
    }

    /// 只在 ioQueue 调用
    private func rewriteFile(snapshot: [String]) {
        let text = snapshot.joined(separator: "\n") + "\n"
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
