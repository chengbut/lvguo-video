import Foundation
import Network
import UIKit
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
    case insufficientDisk(freeMB: Int64, fileMB: Int64)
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
        case .insufficientDisk(let freeMB, let fileMB):
            return "手机剩余空间不足，磁力边下边播"
                + "需要先落盘（剩余约 "
                + "\(MagnetPlaybackCoordinator.sizeText(freeMB * 1048576))，"
                + "本集约 "
                + "\(MagnetPlaybackCoordinator.sizeText(fileMB * 1048576))）。"
                + "请清理空间后重试，或换其他源。"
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
    /// 1.0.5：种子内全部正片文件名（整季包
    /// 可见性/选集定性用，排序后下发）
    var videoFileNames: [String] = []
    /// 1.0.5：同种子外挂字幕文件（已随正片
    /// 一并下载，不再 dontDownload 丢弃；
    /// 落盘路径供软件内核挂载，文件可能在
    /// 交播放器后才下完，监视任务下完记日记）
    var subtitleFileNames: [String] = []
    var subtitleFileURLs: [URL] = []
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
    /// 大小文案 (1.0.8): GB/MB 一眼看清,
    /// 大文件不再报五位数 MB 让用户猜
    static func sizeText(_ bytes: Int64) -> String {
        if bytes >= 1073741824 {
            return String(
                format: "%.1f GB",
                Double(bytes) / 1073741824)
        }
        return "\(max(1, bytes / 1048576)) MB"
    }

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
    /// 1.0.5：ensureSession 专用锁。旧版查-放
    /// 锁-建-赋值四步无串行，两条 prepare 并发
    /// 可双建 Session（一份泄漏、告警线程/DHT
    /// 双跑，清扫还可能删掉在跑会话的目录）
    private let sessionLock = NSLock()
    /// 1.0.5：最近一次 stop 的磁力与时刻。
    /// removeTorrent 是异步的，刚停就同磁力
    /// 重加会拿到正在删除文件的旧 handle
    private var lastStoppedURI = ""
    private var lastStoppedAt = Date.distantPast
    /// 1.0.5：后台墙钟扣除（prepare 期限只算
    /// 前台时间；切后台 BT 被系统挂起、墙钟照
    /// 走，旧版回前台即误判元数据/片头超时）
    private var backgroundSince: Date?
    private var accumulatedBackground: TimeInterval = 0
    private var lifecycleObservers: [NSObjectProtocol] = []
    /// 1.0.5：暂停/播完/过热时由协调器暂停
    /// torrent 的标记，恢复只认自己暂停的
    private var pausedByCoordinator = false
    /// 用户暂停意图（热恢复/磁盘恢复不许
    /// 顶掉用户暂停把 torrent 续起来）
    private var userPaused = false
    private var pauseGraceTask: Task<Void, Never>?
    private var thermalPaused = false
    private var lowPowerNoted = false
    private var diskFullNoted = false
    private var pathMonitor: NWPathMonitor?
    private var onCellular = false
    private var pendingSubtitles:
        [(name: String, url: URL, size: Int64)] = []
    /// 本轮 prepare 起点（1.0.4）：播放页加载
    /// 看门狗据此与元数据 120 秒上限对齐——
    /// 找节点阶段 0 节点文案不推进，旧版 30 秒
    /// 通用看门狗在元数据期限一半就落失败页
    /// （日记 #827：19:24:40 加任务，19:25:37
    /// 落页，120 秒期限只走了一半）
    private var prepareStartedAt: Date?
    private var prepareBackgroundBaseline:
        TimeInterval = 0

    /// 距本轮磁力 prepare 开始的秒数；不在
    /// prepare（未开始/已就绪/已停）回 nil
    var prepareElapsed: TimeInterval? {
        lock.lock()
        guard !preparingURI.isEmpty,
              let prepareStartedAt else {
            lock.unlock()
            return nil
        }
        let baseline = prepareBackgroundBaseline
        lock.unlock()
        // 1.0.5：与 prepare 期限同口径，只算
        // 前台时间，后台回来不误报已超时
        return foregroundElapsed(
            since: prepareStartedAt, baseline: baseline)
    }

    /// 是否正在等元数据/片头（1.0.4 合并）：
    /// 播放页看门狗让行判据，覆盖片头阶段
    var isPreparing: Bool {
        lock.lock()
        defer { lock.unlock() }
        return !preparingURI.isEmpty
    }

    private init() {
        // 1.0.5：后台区间记账，prepare 期限
        // 按前台时间算（见 backgroundSince 注）
        let center = NotificationCenter.default
        lifecycleObservers.append(center.addObserver(
            forName: UIApplication
                .didEnterBackgroundNotification,
            object: nil, queue: nil
        ) { [weak self] _ in
            guard let self else { return }
            self.lock.lock()
            if self.backgroundSince == nil {
                self.backgroundSince = Date()
            }
            self.lock.unlock()
        })
        lifecycleObservers.append(center.addObserver(
            forName: UIApplication
                .willEnterForegroundNotification,
            object: nil, queue: nil
        ) { [weak self] _ in
            guard let self else { return }
            self.lock.lock()
            if let since = self.backgroundSince {
                self.accumulatedBackground +=
                    Date().timeIntervalSince(since)
                self.backgroundSince = nil
            }
            self.lock.unlock()
        })
    }

    /// 后台累计基线（期限起点时取，之后
    /// 新增的后台区间才从期限里扣）
    private func backgroundBaseline() -> TimeInterval {
        lock.lock()
        defer { lock.unlock() }
        return accumulatedBackground
    }

    /// 自 start 起的前台秒数（扣 start 之后
    /// 的后台区间；当前在后台时后台段实时
    /// 扣除，期限冻结）
    private func foregroundElapsed(
        since start: Date, baseline: TimeInterval
    ) -> TimeInterval {
        lock.lock()
        let accumulated = accumulatedBackground
        let since = backgroundSince
        lock.unlock()
        var elapsed = Date().timeIntervalSince(start)
            - (accumulated - baseline)
        if let since {
            elapsed -= Date().timeIntervalSince(since)
        }
        return max(0, elapsed)
    }

    /// 恢复链判据（1.0.5）：该磁力的回环流
    /// 是否仍由在跑会话供数。会话已被停
    /// （退出/清缓存/换磁力）时旧 streamURL
    /// 是死地址，恢复链必须重新 prepare，
    /// 不许对着死回环重开
    func hasReadySession(magnetURI: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return !magnetURI.isEmpty
            && activeMagnetURI == magnetURI
            && readyInfo != nil
            && server != nil
    }

    /// 清缓存前停任务（1.0.5）：设置页清
    /// Caches 会整目录删 lvguo-magnet，正在
    /// 播时必须先停 torrent/服务器再删，
    /// 否则删的是正在写的文件、回环流当场死
    func stopForCacheClear() {
        if hasActiveSession {
            stop(reason: "清理缓存")
        }
    }

    /// 用户暂停（1.0.5）：宽限 45 秒再暂停
    /// torrent——短暂停顿不打断下载势头
    /// （老板保速度口径），长暂停停下省电/
    /// 省流量/停上传做种；低电量模式不等宽限
    func notePlaybackPaused() {
        lock.lock()
        userPaused = true
        let active = handle != nil
        lock.unlock()
        guard active else { return }
        pauseGraceTask?.cancel()
        if ProcessInfo.processInfo.isLowPowerModeEnabled {
            pauseTorrent(reason: "暂停且低电量模式")
            return
        }
        pauseGraceTask = Task { [weak self] in
            try? await Task.sleep(
                nanoseconds: 45_000_000_000)
            guard !Task.isCancelled, let self
            else { return }
            self.pauseTorrent(reason: "暂停超过 45 秒")
        }
    }

    /// 恢复播放：撤宽限；协调器暂停过的
    /// torrent 立即恢复并重新 announce
    func notePlaybackResumed() {
        pauseGraceTask?.cancel()
        pauseGraceTask = nil
        lock.lock()
        userPaused = false
        // 过热暂停不被点播顶掉：监视任务在
        // 温度恢复后自动续下（见 startMonitor）
        if thermalPaused {
            lock.unlock()
            DiaryStore.shared.add(
                "磁力引擎：机身过热暂停中，"
                    + "温度恢复后自动续下")
            return
        }
        let wasPaused = pausedByCoordinator
        let current = handle
        if wasPaused { pausedByCoordinator = false }
        lock.unlock()
        if wasPaused, let current {
            current.resume()
            current.forceReannounce()
            DiaryStore.shared.add(
                "磁力引擎：恢复播放，BT 任务已恢复")
        }
    }

    /// 播完（1.0.5）：立即暂停 torrent，
    /// 不再全速下载/上传做种；自动连播切
    /// 集会走新装载停旧任务或复用会话恢复
    func notePlaybackEnded() {
        pauseGraceTask?.cancel()
        pauseGraceTask = nil
        pauseTorrent(reason: "本集播完")
    }

    private func pauseTorrent(reason: String) {
        lock.lock()
        let current = handle
        let already = pausedByCoordinator
        if current != nil { pausedByCoordinator = true }
        lock.unlock()
        guard let current, !already else { return }
        current.pause()
        DiaryStore.shared.add(
            "磁力引擎：BT 任务已暂停（\(reason)）")
    }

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
        // 1.0.5：记下刚停的磁力，同磁力立刻
        // 重加时等 removeTorrent 落地（异步删
        // 文件期间 addTorrent 会回旧 handle）
        let stoppedURI = !activeMagnetURI.isEmpty
            ? activeMagnetURI : preparingURI
        if !stoppedURI.isEmpty {
            lastStoppedURI = stoppedURI
            lastStoppedAt = Date()
        }
        pausedByCoordinator = false
        userPaused = false
        thermalPaused = false
        lowPowerNoted = false
        diskFullNoted = false
        pendingSubtitles = []
        pauseGraceTask?.cancel()
        pauseGraceTask = nil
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
        // #833: 退出播放同步停服务器+删文件
        // 卡主线程>5秒被watchdog杀(0x8BADF00D)。
        // 重活丢后台串行队列，stop立即返回
        DispatchQueue.global(qos: .utility).async {
            oldSource?.markDead()
            oldServer?.stop()
            if let oldHandle, let oldSession {
                oldHandle.pause()
                oldSession.removeTorrent(
                    oldHandle, deleteFiles: false) // #833删文件交sweep
            }
        }
        if had {
            DiaryStore.shared.add(
                "磁力引擎：任务已停（\(reason)）")
        }
    }

    /// 只停自己这一代的会话（1.0.5）：旧
    /// prepare 的超时收尾不许停掉已经接替
    /// 它的新会话（旧版无条件 stop()，慢一
    /// 拍的超时能把新磁力一起杀掉）
    @discardableResult
    private func stopIfGeneration(
        _ gen: Int, reason: String
    ) -> Bool {
        lock.lock()
        let current = generation == gen
        lock.unlock()
        if current { stop(reason: reason) }
        return current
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
        episodeHint: String = "",
        progress: @escaping (String) -> Void
    ) async throws -> MagnetStreamInfo {
        DiaryStore.shared.add("磁力引擎：prepare \(Self.engineMarker)")
        return try await prepareWithLibTorrent(
            magnetURI: magnetURI,
            startPosition: startPosition,
            expectedDuration: expectedDuration,
            episodeHint: episodeHint,
            progress: progress)
    }

    private func prepareWithLibTorrent(
        magnetURI: String,
        startPosition: Double,
        expectedDuration: Double,
        episodeHint: String,
        progress: @escaping (String) -> Void
    ) async throws -> MagnetStreamInfo {
        // 同磁力复用：恢复链重取址/手动重试拿到
        // 同一 magnet 时，已下 piece 与服务器都
        // 还在，直接交回同一流地址
        lock.lock()
        if activeMagnetURI == magnetURI,
           let readyInfo,
           Self.episodeMatches(
               fileName: readyInfo.fileName,
               hint: episodeHint) {
            lock.unlock()
            DiaryStore.shared.add(
                "磁力引擎：复用在跑会话（同磁力）")
            // 播完/长暂停后同磁力复用：被协调
            // 器暂停的 torrent 先恢复再交流
            notePlaybackResumed()
            return readyInfo
        }
        // 1.0.5：同磁力但集数提示对不上在播
        // 文件（整季包切集）不复用旧流，走下
        // 面停旧开新按集选文件；同 torrent 内
        // 换文件免重下元数据/节点属后续优化，
        // 先保证不播错集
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
        prepareBackgroundBaseline = accumulatedBackground
        lock.unlock()
        defer {
            lock.lock()
            // 1.0.5：只清自己这一代的标记；
            // 同 URI 新一轮 prepare 已接替时
            // 旧 defer 不许把新标记清掉
            if generation == gen,
               preparingURI == magnetURI {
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
        // 1.0.5：同磁力刚被停（退出重进/切集
        // 回来），removeTorrent 异步删文件未
        // 落地时 addTorrent 会返回正在删除的
        // 旧 handle。等满 3 秒窗口再加
        lock.lock()
        let removalWait = lastStoppedURI == magnetURI
            ? 3.0 - Date().timeIntervalSince(
                lastStoppedAt) : 0
        lock.unlock()
        if removalWait > 0 {
            try await Task.sleep(nanoseconds:
                UInt64(removalWait * 1_000_000_000))
            try checkGeneration(gen)
        }
        progress("正在连接磁力节点…")
        // #838: addTorrent 前再认代次，退出/
        // 切集已停的 prepare 不许把任务加回去
        try checkGeneration(gen)
        DiaryStore.shared.add("磁力引擎：addTorrent前")
        guard let handle = session.addTorrent(magnet)
        else {
            throw MagnetPlaybackError.sessionFailed(
                "addTorrent 返回空")
        }
        lock.lock()
        let stillCurrent = gen == generation
        if stillCurrent {
            self.handle = handle
            activeMagnetURI = magnetURI
        }
        lock.unlock()
        // 1.0.5 孤儿 torrent 竞态：addTorrent
        // 期间 stop() 已推进代次时，旧版只跳
        // 过赋值、torrent 却留在 session 里无
        // 人移除，永久后台下载+做种。过期即
        // 当场暂停并移除自己刚加的任务
        guard stillCurrent else {
            handle.pause()
            session.removeTorrent(
                handle, deleteFiles: true)
            throw MagnetPlaybackError.cancelled
        }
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
        // 1.0.10 安全版系统announce: #851实锤
        // 停用后节点0/tracker更新中26全卡非标准
        // 端口。串行逐个tracker、全局去重封顶30、
        // 逐个查代次+间隔注入, 不再三路并发回调
        // 同时connectPeer (1.0.7闪退嫌疑面)
        DiaryStore.shared.add(
            "磁力引擎：系统announce安全版启动(串行限量)")
        Task { [weak self] in
            await self?.announceViaSystemNetwork(
                magnetURI: magnetURI,
                handle: handle, gen: gen)
        }

        // 等元数据（文件清单）：上限 120 秒，
        // 每 0.5 秒刷快照报节点数；无节点长
        // 时间不动也照等满——DHT 冷启动找节点
        // 本来就慢，提前判死会误杀慢热种子
        var snapshot: TorrentHandle.Snapshot?
        var lastPeers = 0
        var lastAnnounceBucket = 0
        var systemAnnounceRetried = false
        // 1.0.5：120 秒只算前台时间，切后台
        // 回来不误杀（墙钟旧版回前台即超时）
        let metadataStartedAt = Date()
        let metadataBaseline = backgroundBaseline()
        while foregroundElapsed(
            since: metadataStartedAt,
            baseline: metadataBaseline) < 120 {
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
            let waited = Int(foregroundElapsed(
                since: metadataStartedAt,
                baseline: metadataBaseline))
            if waited >= 15,
               waited / 15 > lastAnnounceBucket {
                lastAnnounceBucket = waited / 15
                // #833: tracker 更新中23个时每15秒
                // forceReannounce 会重置 announce，
                // 永不完成、已知恒0。只在45/90秒
                // 且无更新中 tracker 时才催
                let updating = snap.trackers.contains {
                    $0.state == .updating
                }
                if lastPeers == 0, !updating,
                   waited == 45 || waited == 90 {
                    handle.forceReannounce()
                }
                // 1.0.10: 30秒仍0节点串行重试一次
                if lastPeers == 0, waited >= 30,
                   !systemAnnounceRetried {
                    systemAnnounceRetried = true
                    Task { [weak self] in
                        await self?
                            .announceViaSystemNetwork(
                                magnetURI: magnetURI,
                                handle: handle,
                                gen: gen)
                    }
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
            // 1.0.5：只停自己这一代，不误杀
            // 已接替的新会话
            if !stopIfGeneration(
                gen, reason: "元数据超时") {
                throw MagnetPlaybackError.cancelled
            }
            throw MagnetPlaybackError.metadataTimeout(
                peers: lastPeers)
        }

        // 只选最大视频文件：其余文件全部
        // dontDownload（字幕/样本/说明文件不下，
        // 带宽全给正片）；样本片（sample/trailer
        // 且明显小于最大文件）不参与竞选
        let files = metaSnapshot.files
        guard let chosen = Self.chooseVideoFile(
            files, episodeHint: episodeHint)
        else {
            stopIfGeneration(gen, reason: "无视频文件")
            throw MagnetPlaybackError.noVideoFile
        }
        // 1.0.5 磁盘空间检查：旧版不查，空间
        // 不够时 libtorrent 中途因写盘失败暂
        // 停任务、界面只剩转圈。剩余 <1GB 必
        // 死提前定性；不够整集先记日记警告，
        // 监视任务在剩余 <256MB 时暂停任务
        // 保系统（见 startMonitor）
        // 1.0.8 大小提示说清: 选定即报本集约
        // 多大 (超大文件用户当场能决定退不退),
        // 片头进度行持续带大小不被刷掉
        progress(
            "磁力文件约 \(Self.sizeText(Int64(chosen.size)))，"
                + "正在准备边下边播…")
        let freeBytes = Self.freeDiskBytes()
        if freeBytes > 0, freeBytes < 1073741824 {
            stopIfGeneration(
                gen, reason: "磁盘空间不足")
            throw MagnetPlaybackError.insufficientDisk(
                freeMB: freeBytes / 1048576,
                fileMB: Int64(chosen.size) / 1048576)
        }
        if freeBytes > 0,
           freeBytes < Int64(chosen.size) + 536870912 {
            DiaryStore.shared.add(
                "磁力引擎：剩余空间约 "
                    + "\(freeBytes / 1048576) MB，"
                    + "本集约 \(chosen.size / 1048576) MB，"
                    + "可能下不完整集")
        }
        handle.setAllFilesPriority(.dontDownload)
        // FileEntry.index 是 ObjC int（Swift Int32），
        // setFilePriority 的 at: 是 NSInteger（Int），
        // 不显式转换编译不过
        handle.setFilePriority(
            .topPriority, at: Int(chosen.index))
        // 1.0.5 外挂字幕不丢弃：同种子字幕
        // 文件（优先中文）一并下载，体积小
        // 给 topPriority 尽快到齐，路径随
        // MagnetStreamInfo 交播放侧挂载
        let subtitleEntries = Self.chooseSubtitleFiles(
            files, videoName: chosen.name)
        for entry in subtitleEntries {
            handle.setFilePriority(
                .topPriority, at: Int(entry.index))
        }
        if !subtitleEntries.isEmpty {
            // 日记脱敏: 字幕文件名不入日记, 只记个数
            DiaryStore.shared.add(
                "磁力引擎：外挂字幕一并下载 "
                    + "\(subtitleEntries.count) 个")
        }
        // 1.0.5 DV/HDR/Atmos 定性：文件名带
        // DV/Atmos 标记先记日记，失败时能区
        // 分是内核不支持还是网络问题（选文件
        // 已优先避开 DV 版，见 chooseVideoFile）
        let chosenLower = chosen.name.lowercased()
        if chosenLower.contains("dovi")
            || chosenLower.contains("dolby.vision")
            || chosenLower.contains(".dv.")
            || chosenLower.contains("atmos") {
            DiaryStore.shared.add(
                "磁力引擎：选中文件带 DV/Atmos 标记"
                    + "（约 \(Self.sizeText(Int64(chosen.size)))），"
                    + "内核不支持时画面/声音可能异常，"
                    + "可换 SDR 版种子")
        }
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
            stopIfGeneration(
                gen, reason: "本地流服务器启动失败")
            throw MagnetPlaybackError.sessionFailed(
                "回环流服务器起不来")
        }
        lock.lock()
        let serverCurrent = gen == generation
        if serverCurrent {
            byteSource = source
            self.server = server
        }
        lock.unlock()
        // 1.0.5：起服务器期间被 stop 推进代
        // 次时，旧版服务器无人持有也无人停，
        // 监听端口与连接循环泄漏。过期即自停
        guard serverCurrent else {
            source.markDead()
            server.stop()
            throw MagnetPlaybackError.cancelled
        }
        // 日记脱敏: 磁力文件名不入日记, 只留
        // 大小/扩展名/piece/文件序号定位
        DiaryStore.shared.add(
            "磁力引擎：已选文件"
                + "（约 \(Self.sizeText(Int64(chosen.size)))，"
                + "扩展名 \((chosen.name as NSString).pathExtension.lowercased())，"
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
        // 1.0.5：240 秒只算前台时间（同元数据）
        let headStartedAt = Date()
        let headBaseline = backgroundBaseline()
        var lastRate: UInt64 = 0
        var lastPeersNow = 0
        while foregroundElapsed(
            since: headStartedAt,
            baseline: headBaseline) < 240 {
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
                "磁力下载中…本集约 "
                    + "\(Self.sizeText(Int64(chosen.size))) · "
                    + "片头 \(percent)% · "
                    + "\(lastPeersNow) 节点 · "
                    + "\(lastRate / 1024) KB/s")
            refreshDeadlines(
                source: source, handle: handle)
            try await Task.sleep(
                nanoseconds: 500_000_000)
            if foregroundElapsed(
                since: headStartedAt,
                baseline: headBaseline) >= 240 {
                // 1.0.5：先认代次，旧 prepare 的
                // 超时不许停新会话
                if !stopIfGeneration(
                    gen, reason: "片头超时") {
                    throw MagnetPlaybackError.cancelled
                }
                throw MagnetPlaybackError.headTimeout(
                    peers: lastPeersNow, rate: lastRate)
            }
        }
        try checkGeneration(gen)

        let subtitleURLs = subtitleEntries.map {
            downloadRoot.appendingPathComponent($0.path)
        }
        lock.lock()
        if gen == generation {
            pendingSubtitles = zip(
                subtitleEntries, subtitleURLs
            ).map { entry, url in
                (name: entry.name, url: url,
                 size: Int64(entry.size))
            }
        }
        lock.unlock()
        let info = MagnetStreamInfo(
            streamURL: streamURL,
            magnetURI: magnetURI,
            fileName: chosen.name,
            fileSize: Int64(chosen.size),
            videoFileNames: Self.videoFileNames(files),
            subtitleFileNames:
                subtitleEntries.map(\.name),
            subtitleFileURLs: subtitleURLs)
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

    /// 系统网络 tracker announce（#838）：
    /// URLSession 向 443/80 口 tracker 要
    /// compact 节点表，逐个 connectPeer
    /// 注入 libtorrent。libtorrent 自有
    /// tracker socket 被 TUN/运营商拦时，
    /// 这是唯一与网页同路的找节点通道；
    /// 节点连接本身仍走 BT 直连保速度
    private func announceViaSystemNetwork(
        magnetURI: String,
        handle: TorrentHandle, gen: Int
    ) async {
        guard let infoHash = Self.infoHashBytes(magnetURI)
        else { return }
        // 80/443 与网页同路优先; 串行逐个问,
        // 任一拿到够量节点即停, 不并发注入
        let trackers = [
            "https://tracker.opentrackr.org:443/announce",
            "http://tracker.opentrackr.org:80/announce",
            "http://tracker.dler.org:80/announce",
        ]
        let peerID = "-LT2000-" + String(
            (0..<12).map { _ in
                Character(String(Int.random(in: 0...9)))
            })
        var seenPeers = Set<String>()
        var injected = 0
        for tracker in trackers {
            if injected >= 30 { break }
            lock.lock()
            let current = generation == gen
            lock.unlock()
            guard current else { return }
            // 1.0.11: 不用 percentEncodedQuery
            // setter (非法字符 fatal 不可 catch),
            // 手动拼串 + URL(string:) 失败跳过
            let query =
                "info_hash=" + Self.percentEncode(infoHash)
                + "&peer_id=" + peerID
                + "&port=6881&uploaded=0&downloaded=0"
                + "&left=100000000&compact=1"
                + "&event=started&numwant=100"
            guard let url = URL(
                string: tracker + "?" + query)
            else { continue }
            DiaryStore.shared.add(
                "磁力引擎：系统announce请求 "
                    + (URL(string: tracker)?.host
                        ?? "tracker"))
            var request = URLRequest(url: url)
            request.timeoutInterval = 12
            request.setValue(
                "libtorrent/2.0",
                forHTTPHeaderField: "User-Agent")
            let host = URL(string: tracker)?.host
                ?? "tracker"
            do {
                let (data, _) = try await URLSession
                    .shared.data(for: request)
                guard let peers =
                    Self.parseCompactPeers(data),
                    !peers.isEmpty
                else {
                    DiaryStore.shared.add(
                        "磁力引擎：系统announce无节点 "
                            + host)
                    continue
                }
                DiaryStore.shared.add(
                    "磁力引擎：系统announce拿到"
                        + "\(peers.count)个节点，串行注入 "
                        + host)
                for peer in peers {
                    if injected >= 30 { break }
                    let key = peer.host + ":\(peer.port)"
                    guard seenPeers.insert(key).inserted
                    else { continue }
                    lock.lock()
                    let stillCurrent =
                        generation == gen
                    lock.unlock()
                    guard stillCurrent else { return }
                    // 桥内 is_valid+try/catch 已护
                    // (1.0.8); 这里再串行+间隔,
                    // 不与 removeTorrent 并发竞态
                    handle.connectPeer(
                        peer.host, port: peer.port)
                    injected += 1
                    try? await Task.sleep(
                        nanoseconds: 50_000_000)
                }
                DiaryStore.shared.add(
                    "磁力引擎：系统announce注入完成 "
                        + "累计\(injected)个 " + host)
            } catch {
                DiaryStore.shared.add(
                    "磁力引擎：系统announce失败 "
                        + host + " 错误码"
                        + "\((error as NSError).code)")
            }
        }
    }

    /// magnet xt=urn:btih: 解析 20 字节
    /// infohash（hex40 / base32-32 两形）
    private static func infoHashBytes(
        _ uri: String
    ) -> [UInt8]? {
        guard let range = uri.range(
            of: "urn:btih:", options: .caseInsensitive)
        else { return nil }
        let tail = uri[range.upperBound...]
        let token = tail.prefix {
            $0.isLetter || $0.isNumber
        }
        if token.count == 40 {
            var bytes: [UInt8] = []
            var idx = token.startIndex
            while idx < token.endIndex {
                let next = token.index(idx, offsetBy: 2)
                guard let byte = UInt8(
                    token[idx..<next], radix: 16)
                else { return nil }
                bytes.append(byte)
                idx = next
            }
            return bytes.count == 20 ? bytes : nil
        }
        if token.count == 32 {
            let alphabet = Array(
                "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")
            var bits = 0
            var value = 0
            var bytes: [UInt8] = []
            for ch in token.uppercased() {
                guard let digit = alphabet.firstIndex(
                    of: ch) else { return nil }
                value = (value << 5) | digit
                bits += 5
                if bits >= 8 {
                    bits -= 8
                    bytes.append(UInt8(
                        (value >> bits) & 0xFF))
                }
            }
            return bytes.count == 20 ? bytes : nil
        }
        return nil
    }

    private static func percentEncode(
        _ bytes: [UInt8]
    ) -> String {
        // 1.0.11 根因修复 (#854 atos 符号化+
        // Mac 复现): CharacterSet.alphanumerics
        // 含非 ASCII 字母 (0xAA ª/0xB5 µ/0xBA º),
        // infohash 含此类字节时旧版原样输出,
        // percentEncodedQuery setter 对非法字符
        // 直接 fatal SIGTRAP (1.0.7/1.0.10 同崩)。
        // 只认 ASCII 字母数字与 -._~, 其余 %XX
        bytes.map { byte in
            let isASCIIAlnum =
                (byte >= 48 && byte <= 57)
                || (byte >= 65 && byte <= 90)
                || (byte >= 97 && byte <= 122)
            if isASCIIAlnum
                || byte == 45 || byte == 46
                || byte == 95 || byte == 126 {
                return String(
                    UnicodeScalar(byte))
            }
            return String(
                format: "%%%02X", Int(byte))
        }.joined()
    }

    /// bencode tracker 响应里抽 compact
    /// peers（每 6 字节 IPv4+端口大端）；
    /// peers6（每 18 字节）一并认
    private static func parseCompactPeers(
        _ data: Data
    ) -> [(host: String, port: Int)]? {
        let bytes = [UInt8](data)
        func extract(
            _ key: String, stride: Int, v6: Bool
        ) -> [(host: String, port: Int)] {
            let needle = [UInt8](
                "\(key.count):\(key)".utf8)
            guard bytes.count > needle.count else {
                return []
            }
            for start in 0...(bytes.count - needle.count)
            where Array(bytes[start..<start + needle.count])
                == needle {
                var idx = start + needle.count
                var length = 0
                var sawDigit = false
                while idx < bytes.count,
                      bytes[idx] >= 48, bytes[idx] <= 57 {
                    // 1.0.8: 长度数字过长会 Int 溢出
                    // 直接闪退，超 9 位判坏响应
                    guard length < 100_000_000 else {
                        return []
                    }
                    length = length * 10
                        + Int(bytes[idx] - 48)
                    sawDigit = true
                    idx += 1
                }
                guard sawDigit, idx < bytes.count,
                      bytes[idx] == 58,
                      idx + 1 + length <= bytes.count
                else { return [] }
                let blob = Array(
                    bytes[idx + 1..<idx + 1 + length])
                var peers: [(host: String, port: Int)] = []
                var offset = 0
                while offset + stride <= blob.count {
                    let port = Int(blob[offset + stride - 2])
                        << 8 | Int(blob[offset + stride - 1])
                    if port > 0 {
                        if v6 {
                            let groups = (0..<8).map { g in
                                String(
                                    format: "%x",
                                    Int(blob[offset + g * 2]) << 8
                                        | Int(blob[offset + g * 2 + 1]))
                            }
                            peers.append((
                                groups.joined(separator: ":"),
                                port))
                        } else {
                            let host = (0..<4).map {
                                String(blob[offset + $0])
                            }.joined(separator: ".")
                            if host != "0.0.0.0" {
                                peers.append((host, port))
                            }
                        }
                    }
                    offset += stride
                }
                return peers
            }
            return []
        }
        let v4 = extract("peers", stride: 6, v6: false)
        let v6 = extract("peers6", stride: 18, v6: true)
        let all = v4 + v6
        return all.isEmpty ? nil : all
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
        // 1.0.10: 源magnet自带一堆非标准端口
        // tracker (1337/6969等) 在Loon TUN下全卡
        // 更新中 (#851 更新中26/节点0), 还拖住
        // announce队列。剥掉源tr, 只留80/443
        // 同网页路 + 少数UDP公共口, 短名单快完成
        let trackers = [
            "http://tracker.opentrackr.org:80/announce",
            "http://tracker.dler.org:80/announce",
            "udp://open.stealth.si:80/announce",
            "udp://tracker.torrent.eu.org:451/announce",
            "udp://tracker.opentrackr.org:1337/announce",
        ]
        var parts = uri.split(
            separator: "&", omittingEmptySubsequences: false
        ).map(String.init).filter {
            !$0.hasPrefix("tr=")
        }
        if parts.isEmpty { parts = [uri] }
        var out = parts.joined(separator: "&")
        for tracker in trackers {
            let encoded = tracker.addingPercentEncoding(
                withAllowedCharacters:
                    .alphanumerics
                    .union(CharacterSet(
                        charactersIn: "-._~"))) ?? tracker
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
        // 1.0.5：整段建会话串行化。旧版查完
        // 放锁再建，两条 prepare 并发双建
        // Session，后赋值者覆盖先者、先者泄漏
        // （告警线程/DHT 双跑，清扫目录还可
        // 能删在跑会话的文件）
        sessionLock.lock()
        defer { sessionLock.unlock() }
        lock.lock()
        if let session {
            lock.unlock()
            return session
        }
        lock.unlock()
        Self.sweepStaleCache()
        let root = Self.magnetRoot()
        let settings = Session.Settings()
        // 1.0.5 隐私：agentName/peer 指纹旧版
        // 把 App 名与版本报给每个 peer 与
        // tracker，改 libtorrent 通用标识
        settings.agentName = "libtorrent/2.0"
        settings.peerFingerprint = "-LT2000-"
        settings.preallocateStorage = false
        settings.maxActiveTorrents = 2
        settings.maxDownloadingTorrents = 1
        settings.maxUploadingTorrents = 1
        settings.maxDownloadSpeed = 0
        settings.maxUploadSpeed = 0
        settings.isDhtEnabled = true
        // 1.0.5 隐私：LSD 向局域网广播正在下
        // 的 infohash，公网种子用不上，关。
        // UPnP/NAT-PMP 保留（老板拍板直连保
        // 速度：入站连接对找节点/速度有实
        // 益），代价是路由器上留端口映射
        settings.isLsdEnabled = false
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
        startPathMonitorIfNeeded()
        DiaryStore.shared.add(
            "磁力引擎：Session 已建"
                + "（DHT/uTP/UPnP/NAT 开，LSD 关）")
        return created
    }

    /// 蜂窝感知（1.0.5）：只记日记不定速——
    /// 老板拍板直连保速度，蜂窝下不降下载
    /// 速度；上传上限由桥注入统一封顶（见
    /// build-libtorrent.sh 补丁 4），防蜂窝
    /// 上传流量失控
    private func startPathMonitorIfNeeded() {
        lock.lock()
        let exists = pathMonitor != nil
        lock.unlock()
        guard !exists else { return }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            let cellular = path.status == .satisfied
                && path.usesInterfaceType(.cellular)
            self.lock.lock()
            let changed = cellular != self.onCellular
            self.onCellular = cellular
            self.lock.unlock()
            if changed, cellular,
               self.hasActiveSession {
                DiaryStore.shared.add(
                    "磁力引擎：当前蜂窝网络，"
                        + "下载不限速（保速度口径），"
                        + "上传已封顶")
            }
        }
        monitor.start(queue: DispatchQueue(
            label: "lvguo.magnet.path"))
        lock.lock()
        pathMonitor = monitor
        lock.unlock()
    }

    /// 磁力目录所在卷剩余空间（字节）；
    /// 读不到回 0（不据此误杀）
    static func freeDiskBytes() -> Int64 {
        let root = magnetRoot()
        let values = try? root.resourceValues(
            forKeys: [
                .volumeAvailableCapacityForImportantUsageKey
            ])
        return values?
            .volumeAvailableCapacityForImportantUsage ?? 0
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
                // 1.0.5 热降级：机身过热（serious/
                // critical）暂停 torrent 降温，恢
                // 复到 fair/nominal 自动续下；只认
                // 自己因过热暂停的，不顶用户暂停
                let thermal = ProcessInfo.processInfo
                    .thermalState
                self.lock.lock()
                let wasThermalPaused = self.thermalPaused
                self.lock.unlock()
                if thermal == .serious
                    || thermal == .critical {
                    if !wasThermalPaused {
                        self.lock.lock()
                        self.thermalPaused = true
                        self.lock.unlock()
                        self.pauseTorrent(
                            reason: "机身过热降级")
                    }
                } else if wasThermalPaused {
                    self.lock.lock()
                    self.thermalPaused = false
                    // 用户还暂停着就不续 torrent，
                    // 等用户点播走 notePlaybackResumed
                    let coordinatorPaused =
                        self.pausedByCoordinator
                        && !self.userPaused
                    if coordinatorPaused {
                        self.pausedByCoordinator = false
                    }
                    self.lock.unlock()
                    if coordinatorPaused {
                        handle.resume()
                        handle.forceReannounce()
                        DiaryStore.shared.add(
                            "磁力引擎：温度恢复，"
                                + "BT 任务已恢复")
                    }
                }
                // 1.0.5 低电量：每会话记一行定性；
                // 暂停时已走不等宽限立即停（见
                // notePlaybackPaused），播放中不
                // 强停（保速度/保播放）
                if ProcessInfo.processInfo
                    .isLowPowerModeEnabled {
                    self.lock.lock()
                    let noted = self.lowPowerNoted
                    self.lowPowerNoted = true
                    self.lock.unlock()
                    if !noted {
                        DiaryStore.shared.add(
                            "磁力引擎：低电量模式，"
                                + "暂停时 BT 立即停，"
                                + "播放中不限速")
                    }
                }
                if tick % 8 == 0 {
                    // 1.0.5 磁盘保底：剩余 <256MB
                    // 暂停任务，防写满系统卷拖垮
                    // 其他 App；用户清理后点播恢复
                    let free = Self.freeDiskBytes()
                    if free > 0, free < 268435456 {
                        self.lock.lock()
                        let noted = self.diskFullNoted
                        self.diskFullNoted = true
                        self.lock.unlock()
                        if !noted {
                            self.pauseTorrent(
                                reason: "剩余空间不足"
                                    + " \(free / 1048576) MB")
                        }
                    }
                    // 1.0.5 外挂字幕下完记日记，
                    // 播放侧据此可挂载
                    self.lock.lock()
                    let pending = self.pendingSubtitles
                    self.lock.unlock()
                    if !pending.isEmpty {
                        var remaining:
                            [(name: String, url: URL,
                              size: Int64)] = []
                        for sub in pending {
                            let attrs = try? FileManager
                                .default
                                .attributesOfItem(
                                    atPath: sub.url.path)
                            let size = (attrs?[
                                .size] as? NSNumber)?
                                .int64Value ?? 0
                            if sub.size > 0,
                               size >= sub.size {
                                DiaryStore.shared.add(
                                    "磁力引擎：外挂字幕"
                                        + "已下载一个（约 "
                                        + "\(Self.sizeText(sub.size))）")
                            } else {
                                remaining.append(sub)
                            }
                        }
                        self.lock.lock()
                        self.pendingSubtitles = remaining
                        self.lock.unlock()
                    }
                }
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

    /// 集数标记解析（1.0.5）：S01E05 / E05 /
    /// 第5集 / EP05 统一成集号；解析不到回 nil
    static func episodeNumber(
        in text: String
    ) -> Int? {
        let lower = text.lowercased()
        // 第N集（中文数字只认阿拉伯数字形态，
        // 源标题与种子名绝大多数如此）
        if let range = lower.range(
            of: "第\\s*([0-9]{1,3})\\s*集",
            options: .regularExpression) {
            let digits = lower[range].filter(
                \.isNumber)
            if let value = Int(digits) { return value }
        }
        for pattern in [
            "s[0-9]{1,2}e([0-9]{1,3})",
            "(?:^|[^a-z])ep?\\.?([0-9]{1,3})(?:[^0-9]|$)",
        ] {
            if let regex = try? NSRegularExpression(
                pattern: pattern),
               let match = regex.firstMatch(
                in: lower,
                range: NSRange(
                    lower.startIndex..., in: lower)),
               match.numberOfRanges > 1,
               let range = Range(
                match.range(at: 1), in: lower),
               let value = Int(lower[range]) {
                return value
            }
        }
        return nil
    }

    /// 文件名集数是否与提示一致（1.0.5）：
    /// 提示无集号或文件名无集号都不拦截
    /// （单集种子/电影不误伤）
    static func episodeMatches(
        fileName: String, hint: String
    ) -> Bool {
        guard let wanted = episodeNumber(in: hint),
              let actual = episodeNumber(in: fileName)
        else { return true }
        return wanted == actual
    }

    private static func isDolbyVisionName(
        _ name: String
    ) -> Bool {
        let lower = name.lowercased()
        return lower.contains("dovi")
            || lower.contains("dolby.vision")
            || lower.contains(".dv.")
            || lower.contains(" dv ")
    }

    /// 全部正片文件名（1.0.5，整季包可见性）
    static func videoFileNames(
        _ files: [FileEntry]
    ) -> [String] {
        files.filter {
            Self.videoExtensions.contains(
                ($0.name as NSString).pathExtension
                    .lowercased()) && $0.size > 0
        }.map(\.name).sorted()
    }

    private static let videoExtensions: Set<String> = [
        "mkv", "mp4", "avi", "mov", "webm",
        "ts", "m2ts", "wmv", "flv", "rmvb",
        "mpg", "mpeg", "m4v", "3gp",
    ]

    /// 外挂字幕竞选（1.0.5）：字幕扩展名内
    /// 优先中文（chs/cht/简/繁/zh/chi），
    /// 最多 3 个，防整季字幕包全下
    static func chooseSubtitleFiles(
        _ files: [FileEntry], videoName: String
    ) -> [FileEntry] {
        let subtitleExts: Set<String> = [
            "srt", "ass", "ssa", "vtt", "sub", "smi",
        ]
        let subs = files.filter {
            subtitleExts.contains(
                ($0.name as NSString).pathExtension
                    .lowercased()) && $0.size > 0
                && $0.size < 16 * 1048576
        }
        func score(_ file: FileEntry) -> Int {
            let name = file.name.lowercased()
            var value = 0
            if name.contains("chs")
                || name.contains("简")
                || name.contains("zh")
                || name.contains("chi")
                || name.contains("cht")
                || name.contains("繁") {
                value += 10
            }
            // 与正片同集的字幕优先（整季包）
            if episodeMatches(
                fileName: file.name, hint: videoName),
               episodeNumber(in: videoName) != nil {
                value += 5
            }
            return value
        }
        return Array(subs.sorted {
            score($0) > score($1)
        }.prefix(3))
    }

    /// 视频文件竞选（1.0.5 升级）：先按集数
    /// 提示过滤（整季包旧版只取最大文件，
    /// 常播错集/播到最大那集），同集多版本
    /// 优先非 DV 版（MKV DV P7 软件内核多
    /// 数出绿紫/回退基础层，HDR10/SDR 版
    /// 更稳），再取最大；样本/预告片在有
    /// 正片候选时排除；没有视频扩展名时退
    /// 而取最大文件（>10MB 才算数）
    static func chooseVideoFile(
        _ files: [FileEntry],
        episodeHint: String = ""
    ) -> FileEntry? {
        let videos = files.filter {
            Self.videoExtensions.contains(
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
            var pool = nonSample.isEmpty
                ? videos : nonSample
            // 集数过滤：有同集候选才收窄，
            // 没有（提示解析错/命名怪）不误杀
            if let wanted = episodeNumber(
                in: episodeHint) {
                let matched = pool.filter {
                    episodeNumber(in: $0.name)
                        == wanted
                }
                if !matched.isEmpty { pool = matched }
            }
            // DV 避让：有非 DV 候选时不用 DV 版
            let nonDV = pool.filter {
                !isDolbyVisionName($0.name)
            }
            if !nonDV.isEmpty { pool = nonDV }
            // 1.0.8 超大文件不自动选: 同集有
            // <60GiB 候选时, >=60GiB 的 Remux
            // 不参与自动竞选 (旧版同集取最大,
            // 超大 Remux 必然被选中边下边播);
            // 只有超大版时照选, 大小提示说清
            let underCap = pool.filter {
                $0.size < 64_424_509_440
            }
            if !underCap.isEmpty { pool = underCap }
            return pool.max(by: { $0.size < $1.size })
                ?? largest
        }
        // 无视频扩展名兜底同口径: 有 <60GiB
        // 的够格文件时不自动选超大文件
        let eligible = files.filter {
            $0.size > 10 * 1048576
        }
        let underCap = eligible.filter {
            $0.size < 64_424_509_440
        }
        guard let largest = (underCap.isEmpty
            ? eligible : underCap).max(by: {
            $0.size < $1.size
        }) else {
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
