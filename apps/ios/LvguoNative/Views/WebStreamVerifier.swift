import AVFoundation
import Foundation

/// 截流验流（同安卓 421 fail-closed）：清单
/// EXTINF 求和 / DASH 时长 / MP4 元数据时长，
/// 未知时长一律拒、<=100 秒一律拒（贴片/预告/
/// 单个分片不许当整集切进原生播放器）；master
/// 清单下钻最高码率变体验总时长
enum WebStreamVerifier {
    /// 清单相对地址绝对化（185）：分片行与
    /// URI="..." 属性按基准解析，清单型变体
    /// url 置空后引擎仍能找到分片
    static func absolutizePlaylist(
        _ text: String, base: URL
    ) -> String {
        text.split(separator: "\n", omittingEmptySubsequences: false)
            .map { rawLine in
                let line = String(rawLine)
                let trimmed = line.trimmingCharacters(
                    in: .whitespaces)
                if trimmed.isEmpty || trimmed.hasPrefix("#") {
                    if let range = line.range(of: "URI=\""),
                       let end = line[range.upperBound...]
                           .firstIndex(of: "\"") {
                        let uri = String(
                            line[range.upperBound..<end])
                        if !uri.hasPrefix("http"),
                           let abs = URL(
                               string: uri, relativeTo: base)?
                               .absoluteString {
                            return line.replacingOccurrences(
                                of: "URI=\"" + uri + "\"",
                                with: "URI=\"" + abs + "\"")
                        }
                    }
                    return line
                }
                if trimmed.hasPrefix("http") { return line }
                return URL(string: trimmed, relativeTo: base)?
                    .absoluteString ?? line
            }
            .joined(separator: "\n")
    }

    static func verify(
        url: URL?, playlistText: String,
        headers: [String: String], referer: URL
    ) async -> CapturedStreamCandidate? {
        // 官方源内嵌清单文本：EXTINF 总时长验正片，
        // 变体 url 作相对分片解析基准（官方页地址）
        if playlistText.contains("#EXTM3U") {
            // 清单文本试看标记绝不切本地（桥入口
            // 查过原始文本，转义还原前再查一遍，
            // 防标记藏在转义层里漏过）
            guard !WebStreamCapture.hasTrialMarker(
                url: url, playlist: playlistText)
            else { return nil }
            // JSON 转义还原（185 官方源）：清单在
            // JSON 里换行是字面 \n，不还原整表
            // 是一行注释、切本地必黑屏横跳
            let playlistText = playlistText
                .replacingOccurrences(of: "\\n", with: "\n")
                .replacingOccurrences(of: "\\r", with: "")
                .replacingOccurrences(of: "\\\"", with: "\"")
                .replacingOccurrences(of: "\\/", with: "/")
            // 内嵌 master 清单（181）：无 EXTINF
            // 只有变体行，旧版 extinfSum=0 直接拒；
            // 下钻最高档变体清单验时长，候选直接
            // 用最高档 media 清单起播（master 作
            // 备用），不让 ABR 从低档爬
            if playlistText.contains("#EXT-X-STREAM-INF"),
               extinfSum(playlistText) <= 0 {
                guard let best = bestVariant(
                        in: playlistText,
                        base: url ?? referer),
                      let sub = await parseHLS(
                        url: best.url, headers: headers,
                        depth: 1),
                      sub.duration > 100
                else { return nil }
                let height = max(best.height, sub.height)
                let bandwidth = max(
                    best.bandwidth, sub.bandwidth)
                // 独立音轨组（198）：候选播 master
                // 清单本体（绝对化），播放器按
                // AUDIO 组配音轨；拆最高变体单播
                // 会丢音轨或拼错轨（官方源实证）。
                // 无独立音轨才拆变体直达最高档
                let audio = audioPairing(
                    in: playlistText, variant: best)
                guard audio.paired else { return nil }
                let variant = PlaybackVariant(
                    quality: WebStreamCapture.quality(
                        height: height,
                        bandwidth: bandwidth),
                    url: audio.separate ? nil : best.url,
                    backupUrls: audio.separate
                        ? []
                        : (url.map { [$0] } ?? []),
                    playlistText: audio.separate
                        ? absolutizePlaylist(
                            playlistText,
                            base: url ?? referer)
                        : nil,
                    headers: headers)
                return CapturedStreamCandidate(
                    variant: variant,
                    duration: sub.duration,
                    isManifest: true,
                    bandwidth: bandwidth, height: height,
                    audioPaired: audio.paired)
            }
            let duration = extinfSum(playlistText)
            guard duration > 100 else { return nil }
            let height = maxResolutionHeight(playlistText)
            let bandwidth = maxBandwidth(playlistText)
            let variant = PlaybackVariant(
                quality: WebStreamCapture.quality(
                    height: height, bandwidth: bandwidth),
                // url 置空（185）：清单型变体 url
                // 填官方页会被软件内核当流打开；
                // 相对分片先按基准绝对化
                url: nil,
                playlistText: absolutizePlaylist(
                    playlistText, base: url ?? referer),
                headers: headers)
            return CapturedStreamCandidate(
                variant: variant, duration: duration,
                isManifest: true,
                bandwidth: bandwidth, height: height)
        }
        guard let url,
              let kind = WebStreamCapture.kind(for: url)
        else { return nil }
        var duration = -1.0
        var height = 0
        var bandwidth: Int64 = 0
        var playURL = url
        var backupURLs: [URL] = []
        switch kind {
        case .hls:
            guard let parsed = await parseHLS(
                url: url, headers: headers, depth: 0)
            else { return nil }
            duration = parsed.duration
            height = parsed.height
            bandwidth = parsed.bandwidth
            // master 强制最高档起播（181）：候选
            // 地址换成最高码率变体 media 清单，
            // master 留作同档备用（弱网/签名过期
            // 恢复链可切回 ABR），旧版直接播
            // master，系统核 ABR 常从低档爬起
            // 独立音轨组（198）：播 master 本体
            // 让播放器配音轨，不拆变体；配不上
            // （变体 AUDIO 组无对应音轨）拒切
            guard parsed.audioPaired else { return nil }
            if !parsed.hasSeparateAudio,
               let bestURL = parsed.bestVariantURL,
               bestURL != url {
                playURL = bestURL
                backupURLs = [url]
            }
            // 独立音轨不设备用变体（198 核验）：
            // 恢复链切无音轨变体等于绕过配对
        case .dash:
            // DASH 不当候选（181）：系统内核不能
            // 播 mpd，切原生必失败再横跳回网页；
            // 留网页播放，等 HLS/MP4 候选
            return nil
        case .mp4:
            guard let probed = await probeMP4(
                url: url, headers: headers)
            else { return nil }
            duration = probed.duration
            height = probed.height
            // 无音轨 MP4 不切（198）：多半是无声
            // 分段/预览，音画不对齐留网页
            guard probed.hasAudio else { return nil }
        }
        guard duration > 100 else { return nil }
        let variant = PlaybackVariant(
            quality: WebStreamCapture.quality(
                height: height, bandwidth: bandwidth),
            url: playURL, backupUrls: backupURLs,
            headers: headers)
        return CapturedStreamCandidate(
            variant: variant, duration: duration,
            isManifest: kind != .mp4,
            bandwidth: bandwidth, height: height)
    }

    private struct Parsed {
        var duration: Double
        var height: Int
        var bandwidth: Int64
        var bestVariantURL: URL? = nil
        var hasSeparateAudio: Bool = false
        var audioPaired: Bool = true
    }

    /// 音轨配对判定（198）：扫 EXT-X-MEDIA
    /// TYPE=AUDIO 的 GROUP-ID 集合；变体带
    /// AUDIO="组" 时组必须存在才算配对；
    /// 变体无 AUDIO 但清单有独立音轨组 =
    /// 音画分离未声明配对，按配不上拒（宁留
    /// 网页不切错轨）。无音轨组 = 音画同清单
    static func audioPairing(
        in text: String,
        variant: (url: URL, bandwidth: Int64,
                  height: Int, audioGroup: String)
    ) -> (separate: Bool, paired: Bool) {
        var groups = Set<String>()
        for rawLine in text.split(separator: "\n") {
            let line = rawLine.trimmingCharacters(
                in: .whitespaces)
            guard line.hasPrefix("#EXT-X-MEDIA"),
                  line.uppercased().contains("TYPE=AUDIO")
            else { continue }
            if let group = firstText(
                pattern: "(?i)GROUP-ID=\"([^\"]+)\"",
                in: line) {
                groups.insert(group)
            }
        }
        if groups.isEmpty {
            return (separate: false, paired: true)
        }
        guard !variant.audioGroup.isEmpty,
              groups.contains(variant.audioGroup)
        else { return (separate: true, paired: false) }
        return (separate: true, paired: true)
    }

    private static func firstText(
        pattern: String, in text: String
    ) -> String? {
        guard let regex = try? NSRegularExpression(
                pattern: pattern),
              let match = regex.firstMatch(
                in: text,
                range: NSRange(
                    text.startIndex..., in: text)),
              match.numberOfRanges > 1,
              let range = Range(
                match.range(at: 1), in: text)
        else { return nil }
        return String(text[range])
    }

    private static func parseHLS(
        url: URL, headers: [String: String], depth: Int
    ) async -> Parsed? {
        guard let text = await fetchText(url, headers: headers),
              text.contains("#EXTM3U"),
              // 拉回的清单/最高档变体地址带试看
              // 标记绝不切本地（桥入口只查得到
              // 原始地址，变体地址在这里才露面）
              !WebStreamCapture.hasTrialMarker(
                  url: url, playlist: text)
        else { return nil }
        var parsed = Parsed(
            duration: extinfSum(text),
            height: maxResolutionHeight(text),
            bandwidth: maxBandwidth(text))
        if depth == 0,
           text.contains("#EXT-X-STREAM-INF"),
           let best = bestVariant(in: text, base: url) {
            let audio = audioPairing(
                in: text, variant: best)
            parsed.hasSeparateAudio = audio.separate
            parsed.audioPaired = audio.paired
            parsed.bestVariantURL = best.url
            parsed.height = max(parsed.height, best.height)
            parsed.bandwidth = max(
                parsed.bandwidth, best.bandwidth)
            if parsed.duration <= 0,
               let sub = await parseHLS(
                   url: best.url, headers: headers,
                   depth: depth + 1) {
                parsed.duration = sub.duration
                parsed.height = max(
                    parsed.height, sub.height)
                parsed.bandwidth = max(
                    parsed.bandwidth, sub.bandwidth)
            }
        }
        return parsed
    }

    /// master 清单最高档变体（181）：码率优先、
    /// 同码率比分辨率高度；相对地址按清单地址
    /// 解析。无变体行返回 nil
    private static func bestVariant(
        in text: String, base: URL
    ) -> (url: URL, bandwidth: Int64, height: Int,
          audioGroup: String)? {
        var best: (bandwidth: Int64, height: Int,
                   url: URL, audioGroup: String)?
        var pendingBandwidth: Int64 = 0
        var pendingHeight = 0
        var pendingAudio = ""
        var pending = false
        for rawLine in text.split(separator: "\n") {
            let line = rawLine.trimmingCharacters(
                in: .whitespaces)
            if line.hasPrefix("#EXT-X-STREAM-INF") {
                pending = true
                pendingBandwidth = firstInt(
                    pattern: "(?i)BANDWIDTH=(\\d+)",
                    in: line) ?? 0
                pendingHeight = Int(firstInt(
                    pattern: "RESOLUTION=\\d+x(\\d+)",
                    in: line) ?? 0)
                pendingAudio = firstText(
                    pattern: "(?i)AUDIO=\"([^\"]+)\"",
                    in: line) ?? ""
                continue
            }
            if line.isEmpty || line.hasPrefix("#") {
                continue
            }
            if pending,
               let resolved = URL(
                   string: line, relativeTo: base)?
                   .absoluteURL {
                let better = best == nil
                    || pendingBandwidth > best!.bandwidth
                    || (pendingBandwidth
                            == best!.bandwidth
                        && pendingHeight > best!.height)
                if better {
                    best = (pendingBandwidth,
                            pendingHeight, resolved,
                            pendingAudio)
                }
            }
            pending = false
            pendingBandwidth = 0
            pendingHeight = 0
            pendingAudio = ""
        }
        guard let best else { return nil }
        return (url: best.url,
                bandwidth: best.bandwidth,
                height: best.height,
                audioGroup: best.audioGroup)
    }

    /// MP4 元数据探针：AVURLAsset 带请求头读
    /// 时长/视频轨高度，6 秒超时按验不过处理
    /// （留网页兜底，不无限等）
    private static func probeMP4(
        url: URL, headers: [String: String]
    ) async -> (duration: Double, height: Int,
                hasAudio: Bool)? {
        var options: [String: Any] = [:]
        if !headers.isEmpty {
            // 键名即 AVURLAssetHTTPHeaderFieldsKey，
            // 该常量在 Swift 导入里不可见（引擎同口径）
            options["AVURLAssetHTTPHeaderFieldsKey"] = headers
        }
        let asset = AVURLAsset(url: url, options: options)
        let work: () async
            -> (Double, Int, Bool)? = {
            do {
                let duration = try await asset.load(.duration)
                let seconds = duration.seconds
                guard seconds.isFinite, seconds > 0
                else { return nil }
                var height = 0
                var hasAudio = false
                let tracks = try await asset.load(.tracks)
                for track in tracks {
                    if track.mediaType == .audio {
                        hasAudio = true
                    }
                    guard track.mediaType == .video
                    else { continue }
                    let size = try await track.load(
                        .naturalSize)
                    height = max(
                        height, Int(abs(size.height)))
                }
                return (seconds, height, hasAudio)
            } catch {
                return nil
            }
        }
        guard let result = await withTimeout(
            seconds: 6, work: work),
            let probed = result
        else { return nil }
        return (duration: probed.0, height: probed.1,
                hasAudio: probed.2)
    }

    /// 超时竞速：先到先得，迟到结果丢弃（探针
    /// 任务本身可能继续跑完，不阻塞发布判定）
    private static func withTimeout<T>(
        seconds: Double,
        work: @escaping () async -> T
    ) async -> T? {
        await withCheckedContinuation { continuation in
            let once = ResumeOnce(continuation)
            Task { once.resume(await work()) }
            DispatchQueue.global().asyncAfter(
                deadline: .now() + seconds
            ) {
                once.resume(nil)
            }
        }
    }

    private final class ResumeOnce<T> {
        private let lock = NSLock()
        private var continuation:
            CheckedContinuation<T?, Never>?

        init(_ continuation: CheckedContinuation<T?, Never>) {
            self.continuation = continuation
        }

        func resume(_ value: T?) {
            lock.lock()
            let pending = continuation
            continuation = nil
            lock.unlock()
            pending?.resume(returning: value)
        }
    }

    private static func fetchText(
        _ url: URL, headers: [String: String]
    ) async -> String? {
        var request = URLRequest(url: url)
        request.timeoutInterval = 6
        for (name, value) in headers {
            request.setValue(value, forHTTPHeaderField: name)
        }
        guard let (data, response) = try? await URLSession
            .shared.data(for: request),
            let http = response as? HTTPURLResponse,
            (200..<400).contains(http.statusCode)
        else { return nil }
        return String(
            decoding: data.prefix(2_000_000),
            as: UTF8.self)
    }

    static func extinfSum(_ text: String) -> Double {
        allMatches(
            pattern: "#EXTINF:([0-9.]+)", in: text
        ).reduce(0) { $0 + (Double($1) ?? 0) }
    }

    private static func maxResolutionHeight(
        _ text: String
    ) -> Int {
        Int(allInts(
            pattern: "RESOLUTION=\\d+x(\\d+)",
            in: text).max() ?? 0)
    }

    private static func maxBandwidth(_ text: String) -> Int64 {
        allInts(
            pattern: "(?i)BANDWIDTH=\"?(\\d+)",
            in: text).max() ?? 0
    }

    private static func allMatches(
        pattern: String, in text: String
    ) -> [String] {
        guard let regex = try? NSRegularExpression(
            pattern: pattern) else { return [] }
        let range = NSRange(
            text.startIndex..., in: text)
        return regex.matches(in: text, range: range)
            .compactMap { match in
                guard match.numberOfRanges > 1,
                      let group = Range(
                          match.range(at: 1), in: text)
                else { return nil }
                return String(text[group])
            }
    }

    private static func allInts(
        pattern: String, in text: String
    ) -> [Int64] {
        allMatches(pattern: pattern, in: text)
            .compactMap { Int64($0) }
    }

    private static func firstInt(
        pattern: String, in text: String
    ) -> Int64? {
        allInts(pattern: pattern, in: text).first
    }

    /// 首个匹配的全部捕获组（无匹配组为空串）
    private static func firstMatch(
        pattern: String, in text: String
    ) -> [String]? {
        guard let regex = try? NSRegularExpression(
            pattern: pattern),
            let match = regex.firstMatch(
                in: text,
                range: NSRange(text.startIndex..., in: text))
        else { return nil }
        return (0..<match.numberOfRanges).map { index in
            guard let range = Range(
                match.range(at: index), in: text)
            else { return "" }
            return String(text[range])
        }
    }
}
