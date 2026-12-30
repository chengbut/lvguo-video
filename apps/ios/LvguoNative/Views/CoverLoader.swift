import ImageIO
import SwiftUI
import UIKit

/// 封面地址规整：模块给的地址可能带空格/中文/竖线
/// 等非法字符或协议相对写法，URL(string:) 直接
/// 返回 nil 封面就整片消失；这里先规整再编码兜底
enum CoverURL {
    /// 规整结果备忘：网格每格每次重算都调 make
    /// （去空格+URL 解析+编码兜底），同封面地址
    /// 反复付；NSCache 线程安全、上限 512 条
    private static let memo: NSCache<NSString, NSURL> = {
        let cache = NSCache<NSString, NSURL>()
        cache.countLimit = 512
        return cache
    }()

    static func make(_ text: String) -> URL? {
        if let hit = memo.object(forKey: text as NSString) {
            return hit as URL
        }
        let made = makeUncached(text)
        if let made {
            memo.setObject(made as NSURL, forKey: text as NSString)
        }
        return made
    }

    private static func makeUncached(_ text: String) -> URL? {
        var value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }
        if value.hasPrefix("//") { value = "https:" + value }
        // http 封面会被 ATS 直接拦下整片灰格；图床
        // 普遍支持 https，统一升级（模块偶尔回 http
        // 地址，catalog/search 已转、account 路径未转）
        if value.hasPrefix("http://") {
            value = "https://" + value.dropFirst("http://".count)
        }
        if let url = URL(string: value), url.host != nil { return url }
        let allowed = CharacterSet.urlFragmentAllowed
            .union(.urlQueryAllowed)
            .union(.urlPathAllowed)
            .union(CharacterSet(charactersIn: ":@%"))
        guard let encoded = value.addingPercentEncoding(
            withAllowedCharacters: allowed
        ) else { return nil }
        return URL(string: encoded)
    }
}

/// 封面加载器（修复轮 15，F1）：替换四处系统 AsyncImage。
/// AsyncImage 只有 URLCache 磁盘缓存、无内存缓存、无按
/// 显示尺寸降采样，列表滚动时格子复用即重载、整块跳图、
/// 大图全尺寸解码吃内存与帧率——是滚动不跟手的最大
/// 单一来源。本加载器：NSCache 内存缓存（按 URL 键）+
/// 后台队列经 ImageIO 按目标像素降采样解码 + 载入淡入。
/// 磁盘层（修复轮 26）：自建文件缓存，不看图床的缓存
/// 头（旧版只靠 URLCache，no-store 的封面重开 App 即
/// 全量重下，2.0.9 真机历史页整页灰格）；同一 URL 的
/// 并发请求合并成一次。「清理缓存」连本层一并清。
/// 占位与 coverBlur 修饰行为由调用点保持。
/// 封面下载并发闸门：上限内直通，超限排队，
/// 可见加载（高优先）排在预取（低优先）前面
final class CoverDownloadGate {
    private let limit: Int
    private let lock = NSLock()
    private var active = 0
    private var highWaiters: [CheckedContinuation<Void, Never>] = []
    private var lowWaiters: [CheckedContinuation<Void, Never>] = []

    init(limit: Int) { self.limit = limit }

    func acquire(highPriority: Bool) async {
        await withCheckedContinuation { continuation in
            lock.lock()
            if active < limit, highWaiters.isEmpty, lowWaiters.isEmpty {
                active += 1
                lock.unlock()
                continuation.resume()
            } else if highPriority {
                highWaiters.append(continuation)
                lock.unlock()
            } else {
                lowWaiters.append(continuation)
                lock.unlock()
            }
        }
    }

    func release() {
        lock.lock()
        // 有等待者时名额直接转交，active 不变
        if !highWaiters.isEmpty {
            let next = highWaiters.removeFirst()
            lock.unlock()
            next.resume()
        } else if !lowWaiters.isEmpty {
            let next = lowWaiters.removeFirst()
            lock.unlock()
            next.resume()
        } else {
            active = max(0, active - 1)
            lock.unlock()
        }
    }
}

final class CoverImageCache {
    static let shared = CoverImageCache()

    private let cache = NSCache<NSString, UIImage>()
    /// 在途合并表（修复轮 26）：同一 URL 并发只发一
    /// 次请求——旧版每个格子各拉一遍，整页封面互相
    /// 抢带宽（2.0.9 真机历史页整页灰格的一环）
    private let lock = NSLock()
    /// 值带创建者令牌：只有创建者能清自己的登记。
    /// 旧版每个等待者醒来都无条件清表——先醒者清掉
    /// 后新登记的请求会被后醒者误删，同一封面随即
    /// 重复下载（滚动快滑时整页封面互相抢带宽）
    private var inFlight: [String: (token: UUID, bucket: Int, task: Task<UIImage?, Never>)] = [:]

    private init() {
        cache.countLimit = 300
        // 夜班精简（内存）：上限按物理内存缩放夹
        // 16~64MB——旧版全机型固定 64MB，低内存机
        // 型占比过高；4GB 机仍 64MB 不缩水，2GB 机
        // 32MB、1GB 机 16MB（对齐安卓已落地口径）
        let scaled = Int(ProcessInfo.processInfo.physicalMemory / 64)
        cache.totalCostLimit = min(max(scaled, 16 << 20), 64 << 20)
        // 磁盘层超限清扫（修复轮 26）：启动后后台跑
        Task.detached(priority: .background) {
            Self.trimDiskCache()
        }
    }

    /// 清空缓存（「清理缓存」调用）：内存 + 自建磁盘
    /// 层一并清
    static func clear() {
        shared.cache.removeAllObjects()
        // 磁盘层可能数百 MB：先改名隔离（主线程只付
        // 一次 rename），后台再删，不冻设置页
        let dir = diskDirectory
        let trash = dir.deletingLastPathComponent()
            .appendingPathComponent(
                "cover-cache-trash-\(UUID().uuidString)")
        if (try? FileManager.default.moveItem(
            at: dir, to: trash)) != nil {
            Task.detached(priority: .background) {
                try? FileManager.default.removeItem(at: trash)
            }
        }
    }

    /// 只清内存层（内存警告让位用）：磁盘层保留，
    /// 警告过后封面从磁盘秒回、不重新走网络
    static func clearMemory() {
        shared.cache.removeAllObjects()
    }

    /// 尺寸分桶（build265 分档扩到高清）：
    /// 小格 320/384、竖卡/横卡 540、背景 720、
    /// 全宽 Hero/详情横版图 1080、大布局全屏
    /// 1440。旧版封顶 720，全宽 390pt@3x 需
    /// 约 1170px，Hero/详情头放大必糊；分开
    /// 缓存防小图顶大图糊、大图顶小格吃内存。
    /// 磁盘层只存原图一份，各档从原图降采样，
    /// 升档不重复下载
    static func bucket(for maxPixelSize: CGFloat) -> Int {
        switch maxPixelSize {
        case ...320: return 320
        case ...448: return 384
        case ...640: return 540
        case ...900: return 720
        case ...1260: return 1080
        default: return 1440
        }
    }

    private static func cacheKey(_ url: URL, bucket: Int) -> NSString {
        "\(bucket)|\(url.absoluteString)" as NSString
    }

    func image(for url: URL, maxPixelSize: CGFloat) -> UIImage? {
        let bucket = Self.bucket(for: maxPixelSize)
        if let hit = cache.object(
            forKey: Self.cacheKey(url, bucket: bucket)) {
            return hit
        }
        // 已有更大桶直接复用（显示时系统缩放），
        // 不为小格再解一遍；小桶绝不顶大图
        for larger in [1440, 1080, 720, 540, 384]
        where larger > bucket {
            if let hit = cache.object(
                forKey: Self.cacheKey(url, bucket: larger)) {
                return hit
            }
        }
        return nil
    }

    func image(for url: URL) -> UIImage? {
        image(for: url, maxPixelSize: 384)
    }

    /// 同步秒显（build251）：内存命中直出；磁盘命中
    /// 当场降采样解码并回填内存，格子首帧即有图——
    /// 旧版磁盘命中也要等 .task 调度+后台任务，
    /// 重开 App/内存被清后整页先灰格再逐张冒图，
    /// 名称封面一起显得慢。只对网格级尺寸（≤540）
    /// 同步解，大图背景仍走异步不堵主线程；磁盘
    /// 文件超 1MB 不同步读（异常大图走异步管线）
    func syncImage(
        for url: URL, maxPixelSize: CGFloat
    ) -> UIImage? {
        if let hit = image(for: url, maxPixelSize: maxPixelSize) {
            return hit
        }
        guard maxPixelSize <= 540 else { return nil }
        let file = Self.diskFileURL(for: url)
        let size = (try? file.resourceValues(
            forKeys: [.fileSizeKey]
        ))?.fileSize ?? 0
        guard size > 0, size <= 1 << 20,
              let data = try? Data(contentsOf: file),
              let decoded = Self.downsampledImage(
                  data: data, maxPixelSize: maxPixelSize)
        else { return nil }
        store(decoded, for: url,
              bucket: Self.bucket(for: maxPixelSize))
        return decoded
    }

    private func store(
        _ image: UIImage, for url: URL, bucket: Int
    ) {
        let cost = Int(
            image.size.width * image.size.height
                * image.scale * image.scale * 4
        )
        cache.setObject(
            image, forKey: Self.cacheKey(url, bucket: bucket),
            cost: cost)
    }

    /// 取图：内存 → 自建磁盘层 → 网络（回填两层）。
    /// 磁盘层（修复轮 26）：URLSession 的 HTTP 缓存
    /// 会被图床的 no-store 头绕过，旧版重开 App 即
    /// 全量重下；自建文件层不看响应头，看过的封面
    /// 重开秒出。在途请求合并、只发一次
    func load(
        url: URL, maxPixelSize: CGFloat,
        priority: TaskPriority = .userInitiated,
        staleCheck: (@Sendable () -> Bool)? = nil
    ) async -> UIImage? {
        let bucket = Self.bucket(for: maxPixelSize)
        if let cached = image(for: url, maxPixelSize: maxPixelSize) {
            return cached
        }
        let key = url.absoluteString
        lock.lock()
        if let existing = inFlight[key], existing.bucket >= bucket {
            lock.unlock()
            return await existing.task.value
        }
        if let existing = inFlight[key] {
            // 在途的是小桶：等它落盘后再按大桶解，
            // 不并发重复下载同一封面
            lock.unlock()
            _ = await existing.task.value
            return await load(
                url: url, maxPixelSize: maxPixelSize,
                priority: priority, staleCheck: staleCheck)
        }
        let token = UUID()
        let task = Task.detached(priority: priority) {
            [self] () -> UIImage? in
            var image: UIImage?
            if let data = Self.diskData(for: url) {
                image = Self.downsampledImage(
                    data: data, maxPixelSize: maxPixelSize
                )
                if image == nil {
                    // 磁盘层毒缓存自愈：旧版把图床回的
                    // 错误页/截断数据也落盘，解不出图还
                    // 永远命中，封面永久消失；删掉重下
                    Self.removeDiskData(for: url)
                }
            }
            if image == nil {
                // 下载+解码一体判定：拿到数据却解不出
                // （AVIF/错误页）也算失败，换请求头变体
                // 重试，而不是拿着坏数据直接灰格
                await Self.downloadGate.acquire(
                    highPriority: priority == .userInitiated
                )
                // 排队期间预取已作废（build251）：detached
                // 任务不继承取消，旧版靠 Task.isCancelled
                // 永远查不到作废，过期预取排队拿到名额照
                // 样下载、占闸门拖慢可见格；改查代次，
                // 作废即让闸门给可见格、不发请求
                if staleCheck?() == true {
                    Self.downloadGate.release()
                } else {
                    // 预取超时短于可见（5s vs 8s）：慢图床
                    // 预取早点让位，不长占闸门名额
                    let timeout: TimeInterval =
                        priority == .background ? 5 : 8
                    var downloaded = await Self.downloadDecoded(
                        url, maxPixelSize: maxPixelSize,
                        logFailure: false, timeout: timeout
                    )
                    if downloaded == nil,
                       let fallback =
                           CoverCryptoRegistry.fallback(for: url),
                       fallback != url {
                        // 候选拉不到/解不出回退原图一次
                        // （216 coverFallback，同样解密）；
                        // 明文仍按候选地址落盘，下次直接
                        // 命中缓存不重复走回退
                        downloaded = await Self.downloadDecoded(
                            fallback,
                            maxPixelSize: maxPixelSize,
                            logFailure: true, timeout: timeout)
                    } else if downloaded == nil {
                        Self.noteCoverFailure(url)
                    }
                    Self.downloadGate.release()
                    if let downloaded {
                        image = downloaded.image
                        // 只落盘能解出图的数据，错误页不进
                        // 缓存；落盘丢后台，不阻塞上屏淡入
                        let data = downloaded.data
                        Task.detached(priority: .background) {
                            Self.storeDiskData(data, for: url)
                        }
                    }
                }
            }
            // 回填内存缓存在任务内完成：等待者醒来前
            // 缓存已就绪，后续同 URL 请求直接命中，
            // 不再依赖某个等待者醒来后补写
            if let image {
                store(image, for: url, bucket: bucket)
            }
            // 任务内先摘登记：等小桶的等待者醒来递归
            // 大桶时不会再撞见已完成的旧登记打转
            lock.lock()
            if inFlight[key]?.token == token {
                inFlight[key] = nil
            }
            lock.unlock()
            return image
        }
        inFlight[key] = (token, bucket, task)
        lock.unlock()
        let loaded = await task.value
        lock.lock()
        if inFlight[key]?.token == token {
            inFlight[key] = nil
        }
        lock.unlock()
        return loaded
    }

    /// 下载并发闸门（对齐安卓 DOWNLOAD_CONCURRENCY=8）：
    /// 可见格子+预取共用，可见优先于预取排队——旧版
    /// 无封顶，整页格子+42 条预取同时打图床互相抢
    /// 带宽，首屏封面反而最慢
    private static let downloadGate = CoverDownloadGate(limit: 12) // 改动4：并发8→12可见格更快

    private struct CoverRequestVariant {
        var referer: String?
        var userAgent: String
    }

    /// 字节系图床域名：封面 host 多为 douyinpic/
    /// byteimg/bdxiguaimg 等，不含 "douyin" 字样的
    /// 旧版 Referer 给成图床自身域名，防盗链直接
    /// 403、裸请求重试同样被拒，抖音网格整片灰格
    private static func isByteDanceImageHost(_ host: String) -> Bool {
        let suffixes = [
            "douyinpic.com", "byteimg.com", "bdxiguaimg.com",
            "bytecdn.cn", "pstatp.com", "snssdk.com",
            "douyinstatic.com", "ixigua.com", "toutiaocdn.com",
        ]
        return suffixes.contains { host == $0 || host.hasSuffix("." + $0) }
    }

    /// 请求头变体链：主变体（正确 Referer+Safari UA）
    /// → 无 Referer+Chrome UA（对齐安卓封面口径，
    /// 安卓无 Referer 可正常出图）→ 图床自身 Referer。
    /// 任一变体拿到能解码的图即停，正常只发一次请求
    private static func requestVariants(
        for url: URL
    ) -> [CoverRequestVariant] {
        let host = url.host ?? ""
        let primary = isByteDanceImageHost(host)
            || host.contains("douyin")
            ? "https://www.douyin.com/"
            : "https://\(host)/"
        let chromeUA = "Mozilla/5.0 (Linux; Android) "
            + "AppleWebKit/537.36 (KHTML, like Gecko) "
            + "Chrome/120.0 Mobile Safari/537.36"
        var variants = [
            CoverRequestVariant(
                referer: primary,
                userAgent: ModuleHostBridge.defaultUserAgent
            ),
            CoverRequestVariant(referer: nil, userAgent: chromeUA),
        ]
        let hostReferer = "https://\(host)/"
        if hostReferer != primary {
            variants.append(CoverRequestVariant(
                referer: hostReferer,
                userAgent: ModuleHostBridge.defaultUserAgent
            ))
        }
        return variants
    }

    /// 下载并解码判定一体：HTTP 成功但解不出图
    /// （AVIF/错误页/截断）也换变体重试。单图
    /// 12MB 封顶（封面正常远小于此），超限放弃。
    /// 加密封面（216）：先试原数据解码，失败且
    /// host 在 coverCrypto 注册表里再解密重试，
    /// 返回的永远是明文，密文不进磁盘缓存
    private static func downloadDecoded(
        _ url: URL, maxPixelSize: CGFloat,
        logFailure: Bool = true, timeout: TimeInterval = 8
    ) async -> (data: Data, image: UIImage)? {
        var lastStatus: Int?
        var lastBytes = 0
        var triedDecrypt = false
        for variant in requestVariants(for: url) {
            let result = await downloadOnce(
                url, variant: variant, timeout: timeout)
            lastStatus = result.status ?? lastStatus
            lastBytes = max(lastBytes, result.bytes)
            guard let data = result.data else { continue }
            if let image = downsampledImage(
                data: data, maxPixelSize: maxPixelSize) {
                return (data, image)
            }
            if let proto = CoverCryptoRegistry
                .protocolFor(host: url.host) {
                triedDecrypt = true
                if let plain = proto.decrypt(data),
                   let image = downsampledImage(
                       data: plain,
                       maxPixelSize: maxPixelSize) {
                    return (plain, image)
                }
            }
        }
        if logFailure {
            CoverFailureDiary.note(
                host: url.host ?? "", status: lastStatus,
                bytes: lastBytes, decrypted: triedDecrypt)
        } else {
            // 有回退可走时先不记：最终失败由回退
            // 那次或 noteCoverFailure 记，不双计
            stashFailure(
                url, status: lastStatus, bytes: lastBytes,
                decrypted: triedDecrypt)
        }
        return nil
    }

    /// 无回退条目的失败证据暂存（downloadDecoded
    /// 先压着，load 确认没回退再记一条）
    private static let failureLock = NSLock()
    private static var stashedFailures:
        [String: (status: Int?, bytes: Int, decrypted: Bool)] = [:]

    private static func stashFailure(
        _ url: URL, status: Int?, bytes: Int, decrypted: Bool
    ) {
        failureLock.lock()
        if stashedFailures.count >= 256 {
            stashedFailures.removeAll()
        }
        stashedFailures[url.absoluteString] =
            (status, bytes, decrypted)
        failureLock.unlock()
    }

    private static func noteCoverFailure(_ url: URL) {
        failureLock.lock()
        let stashed = stashedFailures
            .removeValue(forKey: url.absoluteString)
        failureLock.unlock()
        CoverFailureDiary.note(
            host: url.host ?? "", status: stashed?.status,
            bytes: stashed?.bytes ?? 0,
            decrypted: stashed?.decrypted ?? false)
    }

    /// 封面会话：挂 IP 字面量证书放行 delegate
    /// （网飞猫配套，口径见 IPLiteralTLS）——封面
    /// 地址模块任意给，落在 https://IP:端口 主机
    /// 上时 shared 会话证书校验必拒、整片灰格；
    /// 且 CoverURL 会把 http 升 https，IP 封面
    /// 更躲不开。域名封面照常校验
    private static let sessionLock = NSLock()
    private static var cachedSession: URLSession?
    private static var cachedGeneration = -1

    /// 封面会话跟随代理设置：代理代次变化即重建
    /// （旧版静态会话永不读 ProxySettings，手动/
    /// 直连对封面不生效）。旧会话 finishTasks 不
    /// 打断在途封面
    private static func coverSession() -> URLSession {
        let generation = ProxySettings.generation
        sessionLock.lock()
        defer { sessionLock.unlock() }
        if let cachedSession, cachedGeneration == generation {
            return cachedSession
        }
        let configuration = URLSessionConfiguration.default
        ProxySettings.configure(
            configuration,
            effective: ProxySettings.effective(forModule: nil))
        let session = URLSession(
            configuration: configuration,
            delegate: IPLiteralTLS.sharedDelegate,
            delegateQueue: nil
        )
        cachedSession?.finishTasksAndInvalidate()
        cachedSession = session
        cachedGeneration = generation
        return session
    }

    private struct CoverDownload {
        var data: Data?
        var status: Int?
        var bytes: Int = 0
    }

    private static func downloadOnce(
        _ url: URL, variant: CoverRequestVariant,
        timeout: TimeInterval = 8
    ) async -> CoverDownload {
        let limit = 12 << 20
        var request = URLRequest(url: url)
        // 8 秒超时对齐安卓：旧版无超时，死连接格子
        // 长时间灰着还占在途表；忽略本地 HTTP 缓存，
        // 防签名过期/错误响应被 URLCache 毒化复用
        request.timeoutInterval = timeout
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue(
            variant.userAgent, forHTTPHeaderField: "User-Agent"
        )
        // 不声明 AVIF：抖音图床按 Accept 回 AVIF 时
        // ImageIO 缩略图解码失败、整片灰格（安卓
        // BitmapFactory 同样不吃 AVIF 且不声明）
        request.setValue(
            "image/jpeg,image/png,image/webp,image/*,*/*;q=0.8",
            forHTTPHeaderField: "Accept"
        )
        if let referer = variant.referer {
            request.setValue(referer, forHTTPHeaderField: "Referer")
        }
        // 缓冲整读：旧版 AsyncBytes 逐字节 append，
        // 一张几百 KB 封面几十万次迭代，整页并发时
        // CPU 全耗在拼字节上、封面迟迟不上屏
        guard let (data, response) = try? await coverSession()
            .data(for: request) else {
            return CoverDownload()
        }
        let status = (response as? HTTPURLResponse)?.statusCode
        var result = CoverDownload(
            status: status, bytes: data.count)
        if let status, !(200..<300).contains(status) {
            return result
        }
        guard !data.isEmpty, data.count <= limit else {
            return result
        }
        result.data = data
        return result
    }

    /// 预取代次：新一轮预取取代旧轮未开始的排队
    /// ——旧版每翻页/切类都新起一轮，旧轮几十张
    /// 低优先排队不散，与新网格封面抢闸门名额
    private static let prefetchLock = NSLock()
    private static var prefetchGeneration = 0

    private static func nextPrefetchGeneration() -> Int {
        prefetchLock.lock()
        defer { prefetchLock.unlock() }
        prefetchGeneration += 1
        return prefetchGeneration
    }

    private static func isCurrentPrefetch(_ generation: Int) -> Bool {
        prefetchLock.lock()
        defer { prefetchLock.unlock() }
        return generation == prefetchGeneration
    }

    /// 预取（修复轮 15，F4）：可见区外的封面先入缓存，
    /// 快滑时不再白格等网络
    static func prefetch(urls: [URL], maxPixelSize: CGFloat = 384) {
        // 去重 + 只取未缓存的。滑动窗口 4 路（build251
        // 由 6 降）：预取占满下载闸门时可见格排队等
        // 名额，4 路留一半闸门给可见格；旧版
        // 4 张一批整批等最慢一张才推进下一批，慢图
        // 堵住整条管线；改任一完成即补下一张，管线
        // 恒满。降采样 384 与网格格子实际像素对齐
        // （见 CoverFrame），命中即用不二次解码
        var seen = Set<URL>()
        let pending = urls.filter {
            seen.insert($0).inserted && shared.image(for: $0, maxPixelSize: maxPixelSize) == nil
        }
        guard !pending.isEmpty else { return }
        let generation = nextPrefetchGeneration()
        Task.detached(priority: .background) {
            await withTaskGroup(of: Void.self) { group in
                var nextIndex = 0
                let width = min(4, pending.count)
                while nextIndex < width {
                    let url = pending[nextIndex]
                    nextIndex += 1
                    group.addTask {
                        _ = await shared.load(
                            url: url, maxPixelSize: maxPixelSize,
                            priority: .background,
                            staleCheck: {
                                !isCurrentPrefetch(generation)
                            }
                        )
                    }
                }
                while await group.next() != nil {
                    // 已被新一轮预取取代：不再补新图，
                    // 在途的等其自然完成（下载已合并）
                    guard isCurrentPrefetch(generation) else {
                        group.cancelAll()
                        break
                    }
                    if nextIndex < pending.count {
                        let url = pending[nextIndex]
                        nextIndex += 1
                        group.addTask {
                            _ = await shared.load(
                                url: url, maxPixelSize: maxPixelSize,
                                priority: .background,
                                staleCheck: {
                                    !isCurrentPrefetch(generation)
                                }
                            )
                        }
                    }
                }
            }
        }
    }

    // MARK: - 磁盘层（修复轮 26）

    /// 封面磁盘目录（Caches/cover-cache）：键 = URL
    /// 的 FNV-1a 64 位哈希 + 长度，同 URL 恒同文件
    private static var diskDirectory: URL {
        let base = FileManager.default.urls(
            for: .cachesDirectory, in: .userDomainMask
        )[0]
        return base.appendingPathComponent(
            "cover-cache", isDirectory: true
        )
    }

    private static func diskFileURL(for url: URL) -> URL {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in url.absoluteString.utf8 {
            hash ^= UInt64(byte)
            hash &*= 0x0000_0100_0000_01b3
        }
        let hex = String(hash, radix: 16)
        let padded = String(repeating: "0", count: max(0, 16 - hex.count)) + hex
        return diskDirectory.appendingPathComponent(
            "\(padded)-\(url.absoluteString.count)"
        )
    }

    private static func diskData(for url: URL) -> Data? {
        let file = diskFileURL(for: url)
        // 与下载封顶同口径：超 12MB 的旧缓存不整份
        // 读入，清掉后走网络封顶路径
        let size = (try? file.resourceValues(
            forKeys: [.fileSizeKey]
        ))?.fileSize ?? 0
        if size > 12 << 20 {
            try? FileManager.default.removeItem(at: file)
            return nil
        }
        guard let data = try? Data(contentsOf: file) else { return nil }
        // 命中刷新修改时间，淘汰按最久未用排序——但
        // 只在距上次刷新超过一天时才写元数据：旧版每
        // 次命中都 setAttributes，整页封面滚动命中即
        // 整页文件元数据写，纯浪费 IO；一天粒度对
        // 200MB 上限的淘汰排序已经足够
        let modified = (try? file.resourceValues(
            forKeys: [.contentModificationDateKey]
        ))?.contentModificationDate
        if modified == nil
            || Date().timeIntervalSince(modified ?? .distantPast) > 86_400 {
            try? FileManager.default.setAttributes(
                [.modificationDate: Date()], ofItemAtPath: file.path
            )
        }
        return data
    }

    private static func removeDiskData(for url: URL) {
        try? FileManager.default.removeItem(at: diskFileURL(for: url))
    }

    private static func storeDiskData(_ data: Data, for url: URL) {
        // 目录已存在时不再走 createDirectory（每次落盘
        // 都付一遍建目录的系统调用）
        if !FileManager.default.fileExists(atPath: diskDirectory.path) {
            try? FileManager.default.createDirectory(
                at: diskDirectory, withIntermediateDirectories: true
            )
        }
        try? data.write(to: diskFileURL(for: url), options: .atomic)
    }

    /// 磁盘层上限约 200MB：超出时按修改时间删最旧
    private static func trimDiskCache() {
        let manager = FileManager.default
        let keys: [URLResourceKey] = [
            .fileSizeKey, .contentModificationDateKey,
        ]
        guard let files = try? manager.contentsOfDirectory(
            at: diskDirectory, includingPropertiesForKeys: keys
        ) else { return }
        var entries: [(url: URL, size: Int, date: Date)] = []
        var total = 0
        for file in files {
            let values = try? file.resourceValues(forKeys: Set(keys))
            let size = values?.fileSize ?? 0
            total += size
            entries.append(
                (file, size, values?.contentModificationDate ?? .distantPast)
            )
        }
        let limit = 200 << 20
        guard total > limit else { return }
        for entry in entries.sorted(by: { $0.date < $1.date }) {
            if total <= limit { break }
            try? manager.removeItem(at: entry.url)
            total -= entry.size
        }
    }

    /// ImageIO 降采样解码：只解到目标像素尺寸，
    /// 不把原图全尺寸搬进内存
    static func downsampledImage(
        data: Data, maxPixelSize: CGFloat
    ) -> UIImage? {
        let sourceOptions: [CFString: Any] = [
            kCGImageSourceShouldCache: false,
        ]
        guard let source = CGImageSourceCreateWithData(
            data as CFData, sourceOptions as CFDictionary
        ) else {
            return UIImage(data: data)
        }
        let thumbOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(
            source, 0, thumbOptions as CFDictionary
        ) else {
            return UIImage(data: data)
        }
        return UIImage(cgImage: cgImage)
    }
}

/// 封面图视图：未载入时显示占位图标（与旧 AsyncImage
/// 的 default 阶段一致），网络载入完成淡入；命中缓存
/// 直接显示、不淡入（避免滚动复用时反复闪烁）
struct CoverImageView: View {
    let url: URL?
    // 夜班精简：网格格子约 110pt 宽，@3x 也只需
    // 约 330px，384 足够清晰；单张解码内存比 512
    // 少约 44%。feed/播放页背景显式传 720 不受影响
    var maxPixelSize: CGFloat = 384
    /// 加载优先级：推荐流非当前条传 .utility，封面
    /// 下载/解码让位当前条播放与影子预热
    var priority: TaskPriority = .userInitiated
    /// build272 海报完整显示：默认 .fill 与旧版一
    /// 致（网格/背景裁切填满）；首页大海报与详情
    /// 竖版海报传 .fit，整张图等比放进框内不裁
    /// 任何一边，框内余白由调用方模糊底衬托
    var contentMode: ContentMode = .fill

    @Environment(\.accessibilityReduceMotion)
    private var reduceMotion
    @State private var image: UIImage?
    @State private var fadedIn = false

    init(
        url: URL?, maxPixelSize: CGFloat = 384,
        priority: TaskPriority = .userInitiated,
        contentMode: ContentMode = .fill
    ) {
        self.url = url
        self.maxPixelSize = maxPixelSize
        self.priority = priority
        self.contentMode = contentMode
        // 命中缓存同步上屏（build251 含磁盘层）：旧版
        // 初始 nil、等 .task 调度才赋值，滚动中每格先
        // 闪占位图标再换图，多一轮 body+布局；磁盘命
        // 中也当场解码秒显，不等后台任务
        let cached = url.flatMap {
            CoverImageCache.shared.syncImage(
                for: $0, maxPixelSize: maxPixelSize)
        }
        _image = State(initialValue: cached)
        _fadedIn = State(initialValue: cached != nil)
    }

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
                    .opacity(fadedIn ? 1 : 0)
            } else {
                Image(systemName: "photo")
                    .foregroundStyle(.secondary)
            }
        }
        .task(id: "\(url?.absoluteString ?? "")|\(Int(maxPixelSize))") { await load() }
    }

    @MainActor
    private func load() async {
        guard let url else {
            image = nil
            fadedIn = false
            return
        }
        if let cached = CoverImageCache.shared.image(
            for: url, maxPixelSize: maxPixelSize) {
            image = cached
            fadedIn = true
            return
        }
        // 格子复用到新 URL 时先撤旧图：旧版不复位，
        // 新封面载入前（或载入失败时）一直顶着上一
        // 条的封面，快滑时串图、失败时错图常驻
        image = nil
        fadedIn = false
        let loaded = await CoverImageCache.shared.load(
            url: url, maxPixelSize: maxPixelSize,
            priority: priority
        )
        guard !Task.isCancelled, let loaded else { return }
        image = loaded
        if reduceMotion {
            fadedIn = true
        } else {
            withAnimation(.easeOut(duration: 0.12)) {
                fadedIn = true
            }
        }
    }
}
