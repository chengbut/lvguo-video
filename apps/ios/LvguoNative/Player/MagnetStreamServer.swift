import Foundation
import Network

/// 磁力边下边播的字节源抽象：本地流服务器只认
/// 「总长 / 某段是否已下载到可安全读 / 读一段 /
/// 登记当前播放窗口」，不认 libtorrent 本体。
/// 真实现见 MagnetEngine.swift 的
/// MagnetTorrentByteSource；无 LibTorrent 框架时
/// 本文件仍可独立编译（服务器不被启用）。
protocol MagnetByteSource: AnyObject {
    /// 选中视频文件总字节数（元数据到齐后固定）
    var magnetFileSize: Int64 { get }
    /// 文件扩展名（小写无点，如 mkv），拼流地址与
    /// Content-Type 用；未知为空串
    var magnetFileExtension: String { get }
    /// 会话是否还活着（退出播放/换磁力后为假，
    /// 服务器据此收尾在途连接，不无限等 piece）
    var magnetIsAlive: Bool { get }
    /// 从 offset 起连续已下载、可安全读的字节数
    /// （上限 limit）：piece 未到齐的区段返回 0，
    /// 服务器挂起等待而不是把稀疏文件零字节喂给
    /// 解码器（零字节进 FFmpeg 只会定性成格式损坏）
    func magnetAvailableLength(
        from offset: Int64, limit: Int64
    ) -> Int64
    /// 读一段已确认可用的字节；读不到返回 nil
    func magnetRead(offset: Int64, length: Int64) -> Data?
    /// 登记/更新一条连接的当前读取窗口起点
    /// （seek 换 Range 时窗口随之移动，引擎据此
    /// 给窗口 piece 设 deadline 优先下载）
    func magnetRegisterInterest(
        id: UUID, offset: Int64
    )
    func magnetUnregisterInterest(id: UUID)
}

/// 极简回环 HTTP 流服务器（磁力专用）：只绑
/// 127.0.0.1 随机端口、只认带随机 token 的
/// /magnet/<token>/stream.<ext> 路径、只做
/// GET/HEAD + 单段 Range。响应按 piece 到达
/// 节奏分块下发：请求区段还没下到就挂起连接
/// 等待（FFmpeg 的 Range 读会自然停在那里），
/// 下到一段发一段；客户端断开（seek 换 Range
/// 时 FFmpeg 会关旧连接）立即收尾，不空转。
/// 与 Downloads.swift 的 LocalFileServer 分工：
/// 那台是下载文件/远端代理，本台只服务正在
/// 边下边播的单个磁力文件，生命周期随磁力
/// 会话起停，不进全局注册表。
final class MagnetStreamServer {
    private let source: MagnetByteSource
    private let token: String
    private let queue = DispatchQueue(
        label: "lvguo.magnet.stream")
    private var listener: NWListener?
    private var connections: [UUID: NWConnection] = [:]
    private let lock = NSLock()
    private(set) var port: UInt16 = 0

    init(source: MagnetByteSource) {
        self.source = source
        self.token = UUID().uuidString
            .replacingOccurrences(of: "-", with: "")
            .lowercased()
    }

    /// 启动并返回可喂播放器的回环地址；起不来
    /// 返回 nil（调用方按磁力失败收尾，不回退
    /// 直连 magnet:——播放器不认该 scheme）
    func start() -> URL? {
        do {
            let parameters = NWParameters.tcp
            parameters.requiredInterfaceType = .loopback
            parameters.allowLocalEndpointReuse = true
            let created = try NWListener(using: parameters)
            listener = created
            created.newConnectionHandler = { [weak self] conn in
                self?.accept(conn)
            }
            let ready = DispatchSemaphore(value: 0)
            created.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .ready:
                    self.port = created.port?.rawValue ?? 0
                    ready.signal()
                case .failed, .cancelled:
                    ready.signal()
                default:
                    break
                }
            }
            created.start(queue: queue)
            _ = ready.wait(timeout: .now() + 2)
            guard created.state == .ready, port != 0 else {
                created.cancel()
                listener = nil
                return nil
            }
            let ext = source.magnetFileExtension
            let name = ext.isEmpty
                ? "stream" : "stream.\(ext)"
            return URL(
                string: "http://127.0.0.1:\(port)"
                    + "/magnet/\(token)/\(name)")
        } catch {
            return nil
        }
    }

    func stop() {
        lock.lock()
        let active = Array(connections.values)
        connections.removeAll()
        lock.unlock()
        for conn in active { conn.cancel() }
        listener?.cancel()
        listener = nil
        port = 0
    }

    // MARK: 连接处理

    private func accept(_ connection: NWConnection) {
        let id = UUID()
        lock.lock()
        connections[id] = connection
        lock.unlock()
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled:
                self?.forget(id: id)
            default:
                break
            }
        }
        connection.start(queue: queue)
        receiveHead(
            connection: connection, id: id,
            buffer: Data())
    }

    private func forget(id: UUID) {
        lock.lock()
        connections.removeValue(forKey: id)
        lock.unlock()
        source.magnetUnregisterInterest(id: id)
    }

    /// 收请求头（上限 64KB，防异常连接无限喂）：
    /// 头齐（\r\n\r\n）后解析方法/路径/Range
    private func receiveHead(
        connection: NWConnection, id: UUID, buffer: Data
    ) {
        connection.receive(
            minimumIncompleteLength: 1,
            maximumLength: 65536
        ) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            var buffer = buffer
            if let data { buffer.append(data) }
            if let range = buffer.range(
                of: Data("\r\n\r\n".utf8)) {
                let head = buffer[..<range.lowerBound]
                self.handle(
                    head: head, connection: connection,
                    id: id)
                return
            }
            if error != nil || isComplete
                || buffer.count > 65536 {
                self.close(connection: connection, id: id)
                return
            }
            self.receiveHead(
                connection: connection, id: id,
                buffer: buffer)
        }
    }

    private func handle(
        head: Data, connection: NWConnection, id: UUID
    ) {
        let text = String(
            decoding: head, as: UTF8.self)
        let lines = text.split(
            separator: "\r\n", omittingEmptySubsequences: false)
        guard let requestLine = lines.first else {
            close(connection: connection, id: id)
            return
        }
        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2 else {
            close(connection: connection, id: id)
            return
        }
        let method = String(parts[0]).uppercased()
        let path = String(parts[1])
        guard method == "GET" || method == "HEAD",
              path.hasPrefix("/magnet/\(token)/")
        else {
            respondText(
                connection: connection, id: id,
                status: "404 Not Found", body: "not found")
            return
        }
        var rangeHeader: String?
        for line in lines.dropFirst() {
            let pair = line.split(
                separator: ":", maxSplits: 1)
            guard pair.count == 2 else { continue }
            if pair[0].trimmingCharacters(in: .whitespaces)
                .lowercased() == "range" {
                rangeHeader = pair[1]
                    .trimmingCharacters(in: .whitespaces)
            }
        }
        let total = source.magnetFileSize
        guard total > 0 else {
            respondText(
                connection: connection, id: id,
                status: "503 Service Unavailable",
                body: "metadata not ready")
            return
        }
        // Range 解析：只认单段 bytes=a-b / a- / -n；
        // 多段或写坏按全量 200 回（FFmpeg 只发单段，
        // 多段回全量比 416 更不容易把内核打死）
        var start: Int64 = 0
        var end: Int64 = total - 1
        var isRange = false
        if let rangeHeader,
           let parsed = Self.parseRange(
               rangeHeader, total: total) {
            start = parsed.0
            end = parsed.1
            isRange = true
        } else if rangeHeader != nil,
                  Self.rangeStartBeyondEnd(
                      rangeHeader!, total: total) {
            let headText = "HTTP/1.1 416 Range Not Satisfiable\r\n"
                + "Content-Range: bytes */\(total)\r\n"
                + "Content-Length: 0\r\n"
                + "Connection: close\r\n\r\n"
            sendAndClose(
                connection: connection, id: id,
                data: Data(headText.utf8))
            return
        }
        let length = end - start + 1
        var header = isRange
            ? "HTTP/1.1 206 Partial Content\r\n"
            : "HTTP/1.1 200 OK\r\n"
        header += "Content-Type: \(Self.contentType(for: source.magnetFileExtension))\r\n"
        header += "Accept-Ranges: bytes\r\n"
        header += "Content-Length: \(length)\r\n"
        if isRange {
            header += "Content-Range: bytes \(start)-\(end)/\(total)\r\n"
        }
        header += "Connection: close\r\n\r\n"
        source.magnetRegisterInterest(id: id, offset: start)
        if method == "HEAD" {
            sendAndClose(
                connection: connection, id: id,
                data: Data(header.utf8))
            return
        }
        connection.send(
            content: Data(header.utf8),
            completion: .contentProcessed { [weak self] error in
                guard let self, error == nil else {
                    self?.close(connection: connection, id: id)
                    return
                }
                self.streamBody(
                    connection: connection, id: id,
                    offset: start, end: end)
            })
    }

    /// 分块下发正文：每块先问字节源连续可用量，
    /// 有多少发多少（至少等到 64KB 或到段尾），
    /// 一点没有就 150ms 一拍挂起等待；会话结束
    /// 或客户端断开立即收尾。窗口登记随偏移推进，
    /// 引擎的 piece deadline 窗口跟着播放点走
    private func streamBody(
        connection: NWConnection, id: UUID,
        offset: Int64, end: Int64
    ) {
        guard offset <= end else {
            close(connection: connection, id: id)
            return
        }
        guard source.magnetIsAlive else {
            close(connection: connection, id: id)
            return
        }
        let remaining = end - offset + 1
        let want = min(remaining, 262144)
        let available = source.magnetAvailableLength(
            from: offset, limit: want)
        if available <= 0 {
            queue.asyncAfter(deadline: .now() + 0.15) {
                [weak self] in
                self?.streamBody(
                    connection: connection, id: id,
                    offset: offset, end: end)
            }
            return
        }
        // 前沿只下到一小截时攒一攒再发，免得
        // FFmpeg 收到碎字节反复重试；段尾不足
        // 64KB 是正常收尾，直接发
        if available < 65536, remaining > available,
           available < want {
            queue.asyncAfter(deadline: .now() + 0.15) {
                [weak self] in
                self?.streamBody(
                    connection: connection, id: id,
                    offset: offset, end: end)
            }
            return
        }
        guard let data = source.magnetRead(
            offset: offset, length: available),
              !data.isEmpty
        else {
            queue.asyncAfter(deadline: .now() + 0.15) {
                [weak self] in
                self?.streamBody(
                    connection: connection, id: id,
                    offset: offset, end: end)
            }
            return
        }
        source.magnetRegisterInterest(
            id: id, offset: offset + Int64(data.count))
        connection.send(
            content: data,
            completion: .contentProcessed { [weak self] error in
                guard let self, error == nil else {
                    self?.close(connection: connection, id: id)
                    return
                }
                self.streamBody(
                    connection: connection, id: id,
                    offset: offset + Int64(data.count),
                    end: end)
            })
    }

    private func respondText(
        connection: NWConnection, id: UUID,
        status: String, body: String
    ) {
        let text = "HTTP/1.1 \(status)\r\n"
            + "Content-Type: text/plain\r\n"
            + "Content-Length: \(body.utf8.count)\r\n"
            + "Connection: close\r\n\r\n" + body
        sendAndClose(
            connection: connection, id: id,
            data: Data(text.utf8))
    }

    private func sendAndClose(
        connection: NWConnection, id: UUID, data: Data
    ) {
        connection.send(
            content: data,
            completion: .contentProcessed { [weak self] _ in
                self?.close(connection: connection, id: id)
            })
    }

    private func close(connection: NWConnection, id: UUID) {
        forget(id: id)
        connection.cancel()
    }

    // MARK: Range / 类型

    static func parseRange(
        _ header: String, total: Int64
    ) -> (Int64, Int64)? {
        let text = header.trimmingCharacters(
            in: .whitespaces).lowercased()
        guard text.hasPrefix("bytes=") else { return nil }
        let spec = text.dropFirst("bytes=".count)
        guard !spec.contains(",") else { return nil }
        let pair = spec.split(
            separator: "-", omittingEmptySubsequences: false)
        guard pair.count == 2 else { return nil }
        let left = pair[0].trimmingCharacters(in: .whitespaces)
        let right = pair[1].trimmingCharacters(in: .whitespaces)
        if left.isEmpty {
            // 后缀段 -n：末尾 n 字节（尾部索引预读
            // 与 MKV cues 定位都走这一形）
            guard let count = Int64(right), count > 0
            else { return nil }
            return (max(0, total - count), total - 1)
        }
        guard let start = Int64(left), start >= 0,
              start < total else { return nil }
        if right.isEmpty { return (start, total - 1) }
        guard let rawEnd = Int64(right), rawEnd >= start
        else { return nil }
        return (start, min(rawEnd, total - 1))
    }

    static func rangeStartBeyondEnd(
        _ header: String, total: Int64
    ) -> Bool {
        let text = header.trimmingCharacters(
            in: .whitespaces).lowercased()
        guard text.hasPrefix("bytes=") else { return false }
        let spec = text.dropFirst("bytes=".count)
        let pair = spec.split(
            separator: "-", omittingEmptySubsequences: false)
        guard pair.count == 2,
              let start = Int64(pair[0]
                  .trimmingCharacters(in: .whitespaces))
        else { return false }
        return start >= total
    }

    static func contentType(for ext: String) -> String {
        switch ext.lowercased() {
        case "mkv": return "video/x-matroska"
        case "mp4", "m4v": return "video/mp4"
        case "mov": return "video/quicktime"
        case "avi": return "video/x-msvideo"
        case "webm": return "video/webm"
        case "ts", "m2ts": return "video/mp2t"
        case "wmv": return "video/x-ms-wmv"
        case "flv": return "video/x-flv"
        case "mpg", "mpeg": return "video/mpeg"
        case "3gp": return "video/3gpp"
        default: return "application/octet-stream"
        }
    }
}
