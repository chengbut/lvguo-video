import Foundation
// MAGNET_PIECE_DEADLINES 只在 CI 注入 LibTorrent 框架时由
// ci-build.sh 设置。用它做引擎开关而非 canImport：Xcode 显式
// 模块扫描不吃命令行 OTHER_SWIFT_FLAGS 的 -F，arm64 池上
// canImport 静默为假、引擎被排除（#431-#433 实测）；开关为真
// 时 import 失败会直接编译报错，不再静默出无磁力包。
import LibTorrent

/// 磁力边下边播失败定性：文案直接上失败页，
/// 不让用户对着内核笼统错误猜。每一类都对应
/// 一条真实可走的下一步（换种子/换清晰度/重试）
enum MagnetPlaybackError: LocalizedError {
    /// 本包未编入 LibTorrent 框架（CI 未产出
    /// xcframework 或本地无框架构建）：磁力源
    /// 计划照常展示，点播明确报未启用，不假装
    /// 在连接
    case engineUnavailable
    case invalidMagnet
    case metadataTimeout(peers: Int)
    case noVideoFile
    case headTimeout(peers: Int, rate: UInt64)
    case cancelled
    case sessionFailed(String)

    var errorDescription: String? {
        switch self {
        case .engineUnavailable:
            return "磁力播放引擎未编入本包（LibTorrent "
                + "框架缺失），磁力线路暂时播不了。"
                + "可换其他源或等带磁力引擎的包。"
        case .invalidMagnet:
            return "磁力链接无效，源返回的地址解析不了。"
                + "可换一集或换其他源。"
        case .metadataTimeout(let peers):
            return "磁力种子长时间拿不到文件清单"
                + "（当前连接 \(peers) 个节点）。"
                + "多半是种子没人做种，可换一条磁力"
                + "线路或其他源。"
        case .noVideoFile:
            return "这个种子里没有可播放的视频文件。"
                + "可换一条磁力线路或其他源。"
        case .headTimeout(let peers, let rate):
            return "磁力下载太慢，片头长时间下不齐"
                + "（\(peers) 个节点，约 "
                + "\(rate / 1024) KB/s）。可稍后重试"
                + "或换一条做种更多的磁力线路。"
        case .cancelled:
            return "磁力播放已取消。"
        case .sessionFailed(let detail):
            return "磁力引擎启动失败：\(detail)。"
                + "可重试或换其他源。"
        }
    }
}

/// 磁力会话就绪结果：回环流地址喂现有播放器，
/// 其余字段供日记与失败定性，不进界面拼装
struct MagnetStreamInfo {
    var streamURL: URL
    var magnetURI: String
    var fileName: String
    var fileSize: Int64
}

/// iOS 宿主 BT 边下边播协调器（单会话串行）：
/// 全 App 同时只跑一个磁力任务——新磁力进来
/// 先停旧任务再开新的（两条磁力同抢带宽只会
/// 两边都卡，播放器也只有一个）。同一磁力
/// 重复 prepare（恢复链重取址拿到同一 magnet）
/// 直接复用在跑会话与已下 piece，不从零再来。
///
/// 选型 LibTorrent-Swift（XITRIX，iTorrent 同
/// 作者，ObjC++ 桥 libtorrent）：公开 API 只有
/// Session / TorrentHandle / MagnetURI /
/// FileEntry / Snapshot 这一层，没有 piece 级
/// 优先接口——顺序下载与头尾优先走它自带的
/// setSequentialDownload / setFirstLastPriority
/// Download，当前窗口优先靠 CI 给上游打的
/// 小补丁补 setPieceDeadline（见
/// scripts/build-libtorrent.sh，编译开关
/// MAGNET_PIECE_DEADLINES）；补丁没打上时自动
/// 降级为纯顺序+头尾，seek 到未下区段要等
/// 顺序下到那里，行为差异写进日记不藏。
///
/// Session 只建一份、App 生命周期内不销毁：
/// 上游 Session 的告警线程是 while(true) 且
/// dealloc 直接 delete lt::session，销毁与
/// 线程竞态有崩溃面（iTorrent 同样全程持有
/// 一份）。换磁力只 removeTorrent，不重建
/// Session。下载目录固定在 Caches/lvguo-magnet
/// （系统可清、退出删文件、启动清扫残留），
/// 不进用户下载目录冒充已下载文件。
final class MagnetPlaybackCoordinator {
    static let engineMarker = "lvguo-magnet"
    static let shared = MagnetPlaybackCoordinator()

    private let lock = NSLock()
    /// 会话代次：stop/换磁力即推进，prepare 的
    /// 轮询与迟到回调按代次落空，不复活旧会话
    private var generation = 0
    private var activeMagnetURI = ""
    private var readyInfo: MagnetStreamInfo?
    private var preparingURI = ""
    private var session: Session?
    private var handle: TorrentHandle?
    private var byteSource: MagnetTorrentByteSource?
    private var server: MagnetStreamServer?
    private var monitorTask: Task<Void, Never>?
    /// 本轮 prepare 起点（1.0.4）：播放页加载
    /// 看门狗据此与元数据 120 秒上限对齐——
    /// 找节点阶段 0 节点文案不推进，旧版 30 秒
    /// 通用看门狗在元数据期限一半就落失败页
    /// （日记 #827：19:24:40 加任务，19:25:37
    /// 落页，120 秒期限只走了一半）
    private var prepareStartedAt: Date?

    /// 距本轮磁力 prepare 开始的秒数；不在
    /// prepare（未开始/已就绪/已停）回 nil
    var prepareElapsed: TimeInterval? {
        lock.lock()
        defer { lock.unlock() }
        guard !preparingURI.isEmpty,
              let prepareStartedAt else { return nil }
        return Date().timeIntervalSince(prepareStartedAt)
    }

    /// 是否正在等元数据/片头（1.0.4 合并）：
    /// 播放页看门狗让行判据，覆盖片头阶段
    var isPreparing: Bool {
        lock.lock()
        defer { lock.unlock() }
        return !preparingURI.isEmpty
    }

    private init() {}

    /// 当前是否有磁力会话在跑/已就绪（引擎
    /// 判断退出时要不要停任务用）
    var hasActiveSession: Bool {
        lock.lock()
        defer { lock.unlock() }
        return !activeMagnetURI.isEmpty
            || !preparingURI.isEmpty
    }

    /// 当前下载速度（字节/秒）：首帧看门狗
    /// 判断磁力回环流是否仍在进数据用；
    /// 无会话/无任务回 0
    var downloadRate: UInt64 {
        lock.lock()
        let current = handle
        lock.unlock()
        guard let current else { return 0 }
        current.updateSnapshot()
        return current.snapshot.downloadRate
    }

    /// 停当前磁力任务（退出播放页/切非磁力
    /// 内容/换磁力前调用）：停服务器、移除
    /// torrent 并删已下文件。幂等，无会话时
    /// 直接返回。Session 本体保留复用（见类注）
    func stop(reason: String) {
        lock.lock()
        generation += 1
        let had = !activeMagnetURI.isEmpty
            || !preparingURI.isEmpty
        activeMagnetURI = ""
        preparingURI = ""
        prepareStartedAt = nil
        readyInfo = nil
        let oldServer = server
        let oldHandle = handle
        let oldSession = session
        let oldSource = byteSource
        server = nil
        handle = nil
        byteSource = nil
        monitorTask?.cancel()
        monitorTask = nil
        lock.unlock()
        oldSource?.markDead()
        oldServer?.stop()
        if let oldHandle, let oldSession {
            oldHandle.pause()
            oldSession.removeTorrent(
                oldHandle, deleteFiles: true)
        }
        if had {
            DiaryStore.shared.add(
                "磁力引擎：任务已停（\(reason)）")
        }
    }

    /// 准备一条磁力流：加任务→等元数据→只选
    /// 最大视频文件（其余 dontDownload）→顺序
    /// +头尾优先→起回环服务器→等片头与尾部
    /// 索引 piece 到齐才交播放器（交早了 FFmpeg
    /// 打开 MKV 要读尾部 cues、读不到就定性
    /// 格式失败，恢复链再怎么重开都一样）。
    /// progress 回主线程更新加载文案（节点数/
    /// 速度/片头进度），让等待可见而不是死圈
    func prepare(
        magnetURI: String,
        startPosition: Double,
        expectedDuration: Double,
        progress: @escaping (String) -> Void
    ) async throws -> MagnetStreamInfo {
        DiaryStore.shared.add("磁力引擎：prepare \(Self.engineMarker)")
        return try await prepareWithLibTorrent(
            magnetURI: magnetURI,
            startPosition: startPosition,
            expectedDuration: expectedDuration,
            progress: progress)
    }

    private func prepareWithLibTorrent(
        magnetURI: String,
        startPosition: Double,
        expectedDuration: Double,
        progress: @escaping (String) -> Void
    ) async throws -> MagnetStreamInfo {
        // 同磁力复用：恢复链重取址/手动重试拿到
        // 同一 magnet 时，已下 piece 与服务器都
        // 还在，直接交回同一流地址
        lock.lock()
        if activeMagnetURI == magnetURI,
           let readyInfo {
            lock.unlock()
            DiaryStore.shared.add(
                "磁力引擎：复用在跑会话（同磁力）")
            return readyInfo
        }
        let reusePreparing = preparingURI == magnetURI
        lock.unlock()
        if reusePreparing {
            // 同磁力正在准备（连点/恢复链重入）：
            // 等它就绪或失败，不开第二份任务
            for _ in 0..<480 {
                try await Task.sleep(
                    nanoseconds: 500_000_000)
                lock.lock()
                let info = readyInfo
                let still = preparingURI == magnetURI
                    || activeMagnetURI == magnetURI
                lock.unlock()
                if let info,
                   info.magnetURI == magnetURI {
                    return info
                }
                if !still {
                    throw MagnetPlaybackError.cancelled
                }
            }
            throw MagnetPlaybackError.metadataTimeout(
                peers: 0)
        }

        // 单会话串行：新磁力先停旧任务
        stop(reason: "切换磁力任务")
        lock.lock()
        generation += 1
        let gen = generation
        preparingURI = magnetURI
        prepareStartedAt = Date()
        lock.unlock()
        defer {
            lock.lock()
            if preparingURI == magnetURI {
                preparingURI = ""
            }
            lock.unlock()
        }

        // 1.0.3 找节点：源下发的 magnet 可能只有
        // infohash、tracker 不全，0 节点时 DHT 冷
        // 启动又慢。统一补齐公共 UDP tracker
        // （库为 encryption=OFF，只用 UDP），
        // 已有 tracker 不重复添加
        let enrichedURI = Self.enrichTrackers(magnetURI)
        guard let magnetURL = URL(string: enrichedURI),
              magnetURL.scheme?.lowercased() == "magnet",
              let magnet = MagnetURI(with: magnetURL)
        else {
            throw MagnetPlaybackError.invalidMagnet
        }

        let session = try ensureSession()
        progress("正在连接磁力节点…")
        guard let handle = session.addTorrent(magnet)
        else {
            throw MagnetPlaybackError.sessionFailed(
                "addTorrent 返回空")
        }
        lock.lock()
        if gen == generation {
            self.handle = handle
            activeMagnetURI = magnetURI
        }
        lock.unlock()
        // 顺序下载 + 头尾优先在元数据到达前就
        // 置位：上游在 metadata_received 时会按
        // firstLast 标记重算 piece 优先，片头与
        // 尾部索引从第一批 piece 起就排前面
        handle.setSequentialDownload(true)
        handle.setFirstLastPriorityDownload(true)
        handle.resume()
        handle.forceReannounce()
        let trackerCount = enrichedURI
            .components(separatedBy: "&tr=").count - 1
        DiaryStore.shared.add(
            "磁力引擎：任务已加（顺序+头尾优先，"
                + "tracker \(trackerCount) 个），等元数据")

        // 等元数据（文件清单）：上限 120 秒，
        // 每 0.5 秒刷快照报节点数；无节点长
        // 时间不动也照等满——DHT 冷启动找节点
        // 本来就慢，提前判死会误杀慢热种子
        var snapshot: TorrentHandle.Snapshot?
        var lastPeers = 0
        var lastAnnounceBucket = 0
        let metadataDeadline = Date()
            .addingTimeInterval(120)
        while Date() < metadataDeadline {
            try checkGeneration(gen)
            handle.updateSnapshot()
            let snap = handle.snapshot
            lastPeers = Int(snap.numberOfPeers)
            if snap.hasMetadata, !snap.files.isEmpty {
                snapshot = snap
                break
            }
            progress(
                "正在找磁力节点…（已连 \(lastPeers) 个）")
            // 每 15 秒 forceReannounce 真催
            // tracker 重新 announce（1.0.3 只
            // resume，resume 不触发 announce，
            // 催了个寂寞）；日记带 tracker 状态
            // 分布与已知节点总数，区分「tracker
            // 全不可达（UDP 被拦）/ tracker 通但
            // 无做种 / 已知节点连不上」三类根因，
            // 不再只有恒 0 一个数（1.0.4）
            let waited = Int(
                Date().timeIntervalSince(
                    metadataDeadline
                        .addingTimeInterval(-120)))
            if waited >= 15,
               waited / 15 > lastAnnounceBucket {
                lastAnnounceBucket = waited / 15
                if lastPeers == 0 {
                    handle.forceReannounce()
                }
                DiaryStore.shared.add(
                    "磁力引擎：等元数据 \(waited) 秒，"
                        + "节点 \(lastPeers)"
                        + "（已知 \(snap.numberOfTotalPeers)，"
                        + "暂停 \(snap.isPaused ? "是" : "否")，"
                        + "tracker \(Self.trackerSummary(snap))）")
            }
            try await Task.sleep(
                nanoseconds: 500_000_000)
        }
        guard let metaSnapshot = snapshot else {
            stop(reason: "元数据超时")
            throw MagnetPlaybackError.metadataTimeout(
                peers: lastPeers)
        }

        // 只选最大视频文件：其余文件全部
        // dontDownload（字幕/样本/说明文件不下，
        // 带宽全给正片）；样本片（sample/trailer
        // 且明显小于最大文件）不参与竞选
        let files = metaSnapshot.files
        guard let chosen = Self.chooseVideoFile(files)
        else {
            stop(reason: "无视频文件")
            throw MagnetPlaybackError.noVideoFile
        }
        handle.setAllFilesPriority(.dontDownload)
        // FileEntry.index 是 ObjC int（Swift Int32），
        // setFilePriority 的 at: 是 NSInteger（Int），
        // 不显式转换编译不过
        handle.setFilePriority(
            .topPriority, at: Int(chosen.index))
        // 文件优先变更会按 firstLast 标记重算
        // piece 优先（上游 applyPriority 配置），
        // 再置一次顺序/头尾保证标记不被覆盖
        handle.setSequentialDownload(true)
        handle.setFirstLastPriorityDownload(true)
        handle.resume()

        let pieceLength = Self.derivePieceLength(
            totalSize: metaSnapshot.total,
            pieceCount: metaSnapshot.pieces?.count ?? 0)
        let downloadRoot = metaSnapshot.downloadPath
            ?? Self.magnetRoot()
                .appendingPathComponent("download")
        let fileURL = downloadRoot
            .appendingPathComponent(chosen.path)
        let source = MagnetTorrentByteSource(
            handle: handle,
            fileIndex: Int(chosen.index),
            beginPiece: Int(chosen.begin_idx),
            endPiece: Int(chosen.end_idx),
            fileSize: Int64(chosen.size),
            fileURL: fileURL,
            fileExtension: (chosen.name as NSString)
                .pathExtension.lowercased(),
            pieceLength: pieceLength)
        let server = MagnetStreamServer(source: source)
        guard let streamURL = server.start() else {
            stop(reason: "本地流服务器启动失败")
            throw MagnetPlaybackError.sessionFailed(
                "回环流服务器起不来")
        }
        lock.lock()
        if gen == generation {
            byteSource = source
            self.server = server
        }
        lock.unlock()
        DiaryStore.shared.add(
            "磁力引擎：选中《\(chosen.name)》"
                + "（\(chosen.size / 1048576) MB，"
                + "piece \(pieceLength / 1024) KB，"
                + "文件 \(chosen.index + 1)/\(files.count)），"
                + "回环流已起")

        // 续播点窗口先登记：从中间续播时窗口
        // piece 与片头/尾部一起排优先，不等
        // FFmpeg seek 过来才开始下那一段
        if startPosition > 5, expectedDuration > 0 {
            let ratio = min(
                0.98, startPosition / expectedDuration)
            let offset = Int64(
                Double(chosen.size) * ratio)
            source.magnetRegisterInterest(
                id: Self.resumeInterestID, offset: offset)
        }
        source.magnetRegisterInterest(
            id: Self.headInterestID, offset: 0)
        source.magnetRegisterInterest(
            id: Self.tailInterestID,
            offset: max(0, Int64(chosen.size) - 1))
        refreshDeadlines(source: source, handle: handle)

        // 等片头 + 尾部索引到齐：片头取
        // max(4MB, 2 个 piece) 与文件大小的
        // 小者（1.0.2 提前边下边播：旧 8MB/
        // 4 piece 在 793KB/s 下光片头就要等
        // 10 秒以上；回环流缺片会等 piece 到
        // 齐再发，4MB 足够 FFmpeg 探容器起播），
        // 尾部取最后 2 个 piece。上限 240 秒；
        // 期间报速度/节点/片头进度
        let headTarget = min(
            Int64(chosen.size),
            max(4 * 1048576, pieceLength * 2))
        let headDeadline = Date()
            .addingTimeInterval(240)
        var lastRate: UInt64 = 0
        var lastPeersNow = 0
        while Date() < headDeadline {
            try checkGeneration(gen)
            handle.updateSnapshot()
            let snap = handle.snapshot
            lastRate = snap.downloadRate
            lastPeersNow = Int(snap.numberOfPeers)
            source.refreshBitfield(from: snap)
            let headReady = source.magnetAvailableLength(
                from: 0, limit: headTarget) >= headTarget
            let tailReady = source.isTailReady()
            if headReady, tailReady { break }
            if snap.isFinished { break }
            let headHave = source.magnetAvailableLength(
                from: 0, limit: headTarget)
            let percent = headTarget > 0
                ? Int(headHave * 100 / headTarget) : 0
            progress(
                "磁力下载中…片头 \(percent)% · "
                    + "\(lastPeersNow) 节点 · "
                    + "\(lastRate / 1024) KB/s")
            refreshDeadlines(
                source: source, handle: handle)
            try await Task.sleep(
                nanoseconds: 500_000_000)
            if Date() >= headDeadline {
                stop(reason: "片头超时")
                throw MagnetPlaybackError.headTimeout(
                    peers: lastPeersNow, rate: lastRate)
            }
        }
        try checkGeneration(gen)

        let info = MagnetStreamInfo(
            streamURL: streamURL,
            magnetURI: magnetURI,
            fileName: chosen.name,
            fileSize: Int64(chosen.size))
        lock.lock()
        if gen == generation {
            readyInfo = info
            preparingURI = ""
        }
        lock.unlock()
        startMonitor(
            generation: gen, handle: handle,
            source: source)
        DiaryStore.shared.add(
            "磁力引擎：片头与尾部索引就绪，交播放器"
                + "（\(lastPeersNow) 节点 · "
                + "\(lastRate / 1024) KB/s）")
        return info
    }

    private func checkGeneration(_ gen: Int) throws {
        lock.lock()
        let current = generation
        lock.unlock()
        if gen != current || Task.isCancelled {
            throw MagnetPlaybackError.cancelled
        }
    }

    /// 补齐公共 tracker（1.0.4）：UDP 一组 +
    /// HTTP(TCP) 一组。UDP tracker 与 DHT 在
    /// Loon TUN/运营商网络下可能整条被拦
    /// （日记 #827 节点恒 0），HTTP announce
    /// 走 TCP 与普通网页同路，是 UDP 全灭时
    /// 唯一的找节点通道（库 encryption=OFF
    /// 只不支持 HTTPS，HTTP 照常）。HTTP 三个
    /// 均已实测 announce 返回 200。去重同时
    /// 认原文与百分号编码形态——源下发的
    /// magnet 已带编码版 tracker，旧版只认
    /// 原文、每条重复补一遍
    private static func enrichTrackers(
        _ uri: String
    ) -> String {
        let trackers = [
            "http://tracker.opentrackr.org:1337/announce",
            "http://tracker.bittor.pw:1337/announce",
            "http://tracker.dler.org:6969/announce",
            "udp://tracker.opentrackr.org:1337/announce",
            "udp://open.stealth.si:80/announce",
            "udp://tracker.torrent.eu.org:451/announce",
            "udp://tracker.bittor.pw:1337/announce",
            "udp://public.popcorn-tracker.org:6969/announce",
            "udp://tracker.dler.org:6969/announce",
            "udp://tracker.openbittorrent.com:6969/announce",
            "udp://exodus.desync.com:6969/announce",
            "udp://tracker.moeking.me:6969/announce",
            "udp://explodie.org:6969/announce",
        ]
        var out = uri
        for tracker in trackers {
            let encoded = tracker.addingPercentEncoding(
                withAllowedCharacters:
                    .alphanumerics
                    .union(CharacterSet(
                        charactersIn: "-._~"))) ?? tracker
            if out.contains(tracker)
                || out.contains(encoded) { continue }
            out += "&tr=" + encoded
        }
        return out
    }

    /// tracker 状态分布一行（日记定性用）：
    /// 工作/更新中/未联系/不可达/报错各几个。
    /// 全不可达=UDP/网络被拦；有工作但节点
    /// 0=种子真没人做种；全未联系=announce
    /// 没发出去（session 层问题）
    private static func trackerSummary(
        _ snap: TorrentHandle.Snapshot
    ) -> String {
        var counts: [String: Int] = [:]
        for tracker in snap.trackers {
            let key: String
            switch tracker.state {
            case .working: key = "工作"
            case .updating: key = "更新中"
            case .notContacted: key = "未联系"
            case .notWorking: key = "不工作"
            case .trackerError: key = "报错"
            case .unreachable: key = "不可达"
            @unknown default: key = "未知"
            }
            counts[key, default: 0] += 1
        }
        if counts.isEmpty { return "无" }
        return counts.sorted { $0.value > $1.value }
            .map { "\($0.key)\($0.value)" }
            .joined(separator: "/")
    }

    /// 建/复用唯一 Session：设置必须逐项写满
    /// ——上游 SessionSettings 默认全关/全 0
    /// （DHT/LSD/uTP/UPnP/NAT 全关、active
    /// 上限 0），不写就是连不上节点的空壳；
    /// iTorrent 靠偏好设置逐项下发，这里按
    /// 单任务边播写死最优口径
    private func ensureSession() throws -> Session {
        lock.lock()
        if let session {
            lock.unlock()
            return session
        }
        lock.unlock()
        Self.sweepStaleCache()
        let root = Self.magnetRoot()
        let settings = Session.Settings()
        settings.agentName = "Lvguo/1.0.4 libtorrent"
        settings.peerFingerprint = "-LV1000-"
        settings.preallocateStorage = false
        settings.maxActiveTorrents = 2
        settings.maxDownloadingTorrents = 1
        settings.maxUploadingTorrents = 1
        settings.maxDownloadSpeed = 0
        settings.maxUploadSpeed = 0
        settings.isDhtEnabled = true
        settings.isLsdEnabled = true
        settings.isUtpEnabled = true
        settings.isUpnpEnabled = true
        settings.isNatEnabled = true
        // 库本体以 encryption=OFF 构建（见
        // build-libtorrent.sh 补丁 2，无 MSE/HTTPS
        // tracker），策略同步关，不假装能加密
        settings.encryptionPolicy = .disabled
        settings.validateHttpsTrackers = false
        // 1.0.3：固定 6881 易被运营商/路由器
        // 拦截或占用，改随机端口（0=系统分配）
        settings.listenInterfaces =
            "0.0.0.0:0,[::]:0"
        // 桥把 portBindRetries 直写
        // max_retry_port_bind，不设即 0：
        // listen 绑定首试失败就不再重试、
        // 无监听 socket 则 DHT/UDP tracker
        // 全灭（listen socket 同时是 outgoing
        // UDP 与 DHT 的出口）。给满重试（1.0.4）
        settings.portBindRetries = 10
        settings.outgoingInterfaces = ""
        let created = Session(
            root.appendingPathComponent("download"),
            torrentsPath: root
                .appendingPathComponent("torrents"),
            fastResumePath: root
                .appendingPathComponent("fastresume"),
            settings: settings,
            storages: [:])
        lock.lock()
        session = created
        lock.unlock()
        DiaryStore.shared.add(
            "磁力引擎：Session 已建"
                + "（DHT/LSD/uTP/UPnP/NAT 全开）")
        return created
    }

    /// 播放期监视：每 2 秒刷 piece 位图给
    /// 服务器可用性判定、按活跃窗口重设
    /// deadline、15 秒一行进度日记。会话停
    /// 或代次变更即退出，不自持泄漏
    private func startMonitor(
        generation gen: Int,
        handle: TorrentHandle,
        source: MagnetTorrentByteSource
    ) {
        lock.lock()
        monitorTask?.cancel()
        lock.unlock()
        let task = Task { [weak self] in
            var tick = 0
            while !Task.isCancelled {
                try? await Task.sleep(
                    nanoseconds: 2_000_000_000)
                guard let self else { return }
                self.lock.lock()
                let current = self.generation
                self.lock.unlock()
                guard current == gen,
                      source.magnetIsAlive else { return }
                handle.updateSnapshot()
                let snap = handle.snapshot
                source.refreshBitfield(from: snap)
                self.refreshDeadlines(
                    source: source, handle: handle)
                tick += 1
                if tick % 8 == 0 {
                    DiaryStore.shared.add(
                        "磁力引擎：进度 "
                            + "\(Int(snap.progressWanted * 100))%"
                            + " · \(snap.numberOfPeers) 节点"
                            + " · \(snap.downloadRate / 1024) KB/s")
                }
            }
        }
        lock.lock()
        monitorTask = task
        lock.unlock()
    }

    /// 当前窗口优先：把每个活跃读取窗口
    /// （片头/尾部/续播点/各连接当前偏移）
    /// 起点往后约 16MB 的 piece 设 deadline，
    /// 越靠前期限越紧。补丁 API 不在时本函数
    /// 为空转，靠顺序+头尾优先（见类注）
    private func refreshDeadlines(
        source: MagnetTorrentByteSource,
        handle: TorrentHandle
    ) {
        let pieces = source.windowPieces(
            windowBytes: 16 * 1048576)
        guard !pieces.isEmpty else { return }
        handle.clearPieceDeadlines()
        for (order, piece) in pieces.enumerated() {
            handle.setPieceDeadline(
                piece, deadlineMs: 500 + order * 250)
        }
    }

    private static let headInterestID = UUID(
        uuidString: "00000000-0000-0000-0000-000000000001")!
    private static let tailInterestID = UUID(
        uuidString: "00000000-0000-0000-0000-000000000002")!
    private static let resumeInterestID = UUID(
        uuidString: "00000000-0000-0000-0000-000000000003")!

    static func magnetRoot() -> URL {
        let caches = FileManager.default.urls(
            for: .cachesDirectory, in: .userDomainMask
        ).first ?? FileManager.default.temporaryDirectory
        return caches.appendingPathComponent(
            "lvguo-magnet", isDirectory: true)
    }

    /// 启动清扫：上次崩溃/强杀留下的已下文件
    /// 与 resume 数据整目录清掉（磁力会话不
    /// 跨启动续传，留着只占空间还会被上游
    /// restoreSession 自动恢复成后台任务）
    private static func sweepStaleCache() {
        let root = magnetRoot()
        try? FileManager.default.removeItem(at: root)
        for name in ["download", "torrents", "fastresume"] {
            try? FileManager.default.createDirectory(
                at: root.appendingPathComponent(name),
                withIntermediateDirectories: true)
        }
    }

    /// 最大视频文件竞选：视频扩展名内取最大；
    /// 样本/预告片在有正片候选时排除；没有
    /// 视频扩展名时退而取最大文件（>10MB 才
    /// 算数，防把说明文件当正片交播放器）
    static func chooseVideoFile(
        _ files: [FileEntry]
    ) -> FileEntry? {
        let videoExts: Set<String> = [
            "mkv", "mp4", "avi", "mov", "webm",
            "ts", "m2ts", "wmv", "flv", "rmvb",
            "mpg", "mpeg", "m4v", "3gp",
        ]
        let videos = files.filter {
            videoExts.contains(
                ($0.name as NSString).pathExtension
                    .lowercased()) && $0.size > 0
        }
        if let largest = videos.max(by: {
            $0.size < $1.size
        }) {
            let nonSample = videos.filter { file in
                let name = file.name.lowercased()
                let isSample = name.contains("sample")
                    || name.contains("trailer")
                return !isSample
                    || file.size * 20 >= largest.size
            }
            return nonSample.max(by: { $0.size < $1.size })
                ?? largest
        }
        guard let largest = files.max(by: {
            $0.size < $1.size
        }), largest.size > 10 * 1048576 else {
            return nil
        }
        return largest
    }

    /// piece 长度推导：上游快照不暴露
    /// piece_length，但 piece 长度恒为 2 的幂，
    /// 且总长/piece 数落在 (piece/2, piece]
    /// （piece 数 ≥2 时），向上取 2 的幂即
    /// 真值。单 piece 种子推导可能偏小，但
    /// 那时整文件一个 piece、可用性判定不
    /// 依赖长度精度。字节→piece 映射另有
    /// ±1 piece 安全边距（见字节源），推导
    /// 误差不进解码器
    static func derivePieceLength(
        totalSize: UInt64, pieceCount: Int
    ) -> Int64 {
        guard totalSize > 0, pieceCount > 0 else {
            return 1048576
        }
        let raw = (Int64(totalSize) + Int64(pieceCount) - 1)
            / Int64(pieceCount)
        var value: Int64 = 16384
        while value < raw, value < 67108864 {
            value *= 2
        }
        return value
    }
}

/// 选中文件的字节源：可用性认 piece 位图
/// （快照 pieces），读认磁盘文件。字节偏移
/// →piece 映射是近似的（文件在种子内的起始
/// 偏移不暴露，误差 <1 piece），故可用判定
/// 要求目标区段前后各多一个 piece 也已到齐
/// 才放行——宁可多等一拍，不把稀疏零字节
/// 喂给解码器。文件头/尾在种子边界上时
/// 边距自然钳制，不误等不存在的 piece
final class MagnetTorrentByteSource: MagnetByteSource {
    let magnetFileSize: Int64
    let magnetFileExtension: String
    private let handle: TorrentHandle
    private let fileIndex: Int
    private let beginPiece: Int
    private let endPiece: Int
    private let fileURL: URL
    private let pieceLength: Int64
    private let lock = NSLock()
    private var bitfield: [Bool] = []
    private var interests: [UUID: Int64] = [:]
    private var alive = true
    private var lastRefresh = Date.distantPast

    init(
        handle: TorrentHandle,
        fileIndex: Int,
        beginPiece: Int,
        endPiece: Int,
        fileSize: Int64,
        fileURL: URL,
        fileExtension: String,
        pieceLength: Int64
    ) {
        self.handle = handle
        self.fileIndex = fileIndex
        self.beginPiece = beginPiece
        self.endPiece = max(endPiece, beginPiece + 1)
        self.magnetFileSize = fileSize
        self.fileURL = fileURL
        self.magnetFileExtension = fileExtension
        self.pieceLength = max(pieceLength, 16384)
    }

    var magnetIsAlive: Bool {
        lock.lock()
        defer { lock.unlock() }
        return alive
    }

    func markDead() {
        lock.lock()
        alive = false
        interests.removeAll()
        lock.unlock()
    }

    /// 快照位图刷新（协调器监视/等待循环调）：
    /// 位图是全局 piece 序，本文件区段靠
    /// begin/end 切片认领
    func refreshBitfield(
        from snapshot: TorrentHandle.Snapshot
    ) {
        guard let pieces = snapshot.pieces else { return }
        lock.lock()
        bitfield = pieces.map { $0.boolValue }
        lastRefresh = Date()
        lock.unlock()
    }

    /// 服务器高频问可用性时自刷一拍（250ms
    /// 节流）：监视任务 2 秒一刷对起播前沿
    /// 太慢，服务器挂起等待的 150ms 节拍里
    /// 顺手刷，piece 一到就放行
    private func refreshIfStale() {
        lock.lock()
        let stale = Date().timeIntervalSince(
            lastRefresh) > 0.25
        let isAlive = alive
        lock.unlock()
        guard stale, isAlive else { return }
        handle.updateSnapshot()
        refreshBitfield(from: handle.snapshot)
    }

    private func pieceIndex(forOffset offset: Int64) -> Int {
        beginPiece + Int(offset / pieceLength)
    }

    private func hasPiece(_ index: Int) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard index >= 0, index < bitfield.count
        else { return false }
        return bitfield[index]
    }

    func magnetAvailableLength(
        from offset: Int64, limit: Int64
    ) -> Int64 {
        guard offset >= 0, offset < magnetFileSize,
              limit > 0 else { return 0 }
        refreshIfStale()
        // 起点 piece（含前一 piece 边距）没到齐
        // 整段不可用；文件首 piece 无前边距
        let firstPiece = pieceIndex(forOffset: offset)
        if firstPiece > beginPiece,
           !hasPiece(firstPiece - 1) {
            return 0
        }
        if !hasPiece(firstPiece) { return 0 }
        // 从起点 piece 往后数连续到齐的 piece，
        // 换算成字节并扣掉末尾一个 piece 边距
        // （映射误差只可能让真实边界差一个
        // piece，扣掉它保证放行区段全是真数据；
        // 到文件尾时不扣，尾 piece 到齐即全真）
        var piece = firstPiece
        while piece < endPiece, hasPiece(piece) {
            piece += 1
        }
        let frontierPiece = piece
        var safeEnd: Int64
        if frontierPiece >= endPiece {
            safeEnd = magnetFileSize
        } else {
            safeEnd = Int64(frontierPiece - 1 - beginPiece)
                * pieceLength
        }
        guard safeEnd > offset else { return 0 }
        return min(limit, safeEnd - offset)
    }

    func magnetRead(
        offset: Int64, length: Int64
    ) -> Data? {
        guard length > 0,
              let fileHandle = try? FileHandle(
                  forReadingFrom: fileURL)
        else { return nil }
        defer { try? fileHandle.close() }
        do {
            try fileHandle.seek(
                toOffset: UInt64(offset))
            return try fileHandle.read(
                upToCount: Int(length))
        } catch {
            return nil
        }
    }

    func magnetRegisterInterest(
        id: UUID, offset: Int64
    ) {
        lock.lock()
        interests[id] = offset
        lock.unlock()
    }

    func magnetUnregisterInterest(id: UUID) {
        lock.lock()
        interests.removeValue(forKey: id)
        lock.unlock()
    }

    /// 尾部索引就绪：最后 2 个 piece 到齐
    /// （MKV cues / MP4 moov 在尾时打开即读）
    func isTailReady() -> Bool {
        refreshIfStale()
        let last = endPiece - 1
        if !hasPiece(last) { return false }
        if last - 1 >= beginPiece,
           !hasPiece(last - 1) {
            return false
        }
        return true
    }

    /// 活跃窗口 piece 列表（deadline 用）：
    /// 每窗口起点往后 windowBytes，未到齐的
    /// piece 按窗口序+片内序排，封顶 64 个
    /// 防 deadline 列表爆炸稀释优先级
    func windowPieces(windowBytes: Int64) -> [Int] {
        lock.lock()
        let offsets = Array(interests.values)
        lock.unlock()
        var seen = Set<Int>()
        var result: [Int] = []
        for offset in offsets.sorted() {
            let start = pieceIndex(
                forOffset: max(0, offset))
            let count = Int(
                windowBytes / pieceLength) + 2
            for piece in start..<(start + count) {
                guard piece >= beginPiece,
                      piece < endPiece,
                      !hasPiece(piece),
                      seen.insert(piece).inserted
                else { continue }
                result.append(piece)
                if result.count >= 64 { return result }
            }
        }
        return result
    }
}
