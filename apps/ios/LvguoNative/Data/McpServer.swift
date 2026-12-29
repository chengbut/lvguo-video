import Foundation
import Network
import Security

/// 界面布局受控调整（MCP 操作手）：页签显隐、
/// 我的入口顺序/显隐。界面无入口，MCP 鉴权后改，
/// 落盘 UserDefaults，重启保留
final class McpLayoutStore: ObservableObject {
    static let mineIds = ["homeRecommend", "playback", "appearance",
                          "storage", "push", "sleepTimer", "about"]
    @Published var hiddenTabs: [String] { didSet { save() } }
    @Published var mineOrder: [String] { didSet { save() } }
    @Published var hiddenMineEntries: [String] { didSet { save() } }
    private var loading = true
    init() {
        let d = UserDefaults.standard
        hiddenTabs = d.stringArray(forKey: "lvguo.mcp.hiddenTabs") ?? []
        let order = d.stringArray(forKey: "lvguo.mcp.mineOrder") ?? []
        mineOrder = order.filter { Self.mineIds.contains($0) }
            + Self.mineIds.filter { !order.contains($0) }
        hiddenMineEntries =
            d.stringArray(forKey: "lvguo.mcp.hiddenMine") ?? []
        loading = false
    }
    private func save() {
        guard !loading else { return }
        let d = UserDefaults.standard
        d.set(hiddenTabs, forKey: "lvguo.mcp.hiddenTabs")
        d.set(mineOrder, forKey: "lvguo.mcp.mineOrder")
        d.set(hiddenMineEntries, forKey: "lvguo.mcp.hiddenMine")
    }
    func reset() {
        hiddenTabs = []; mineOrder = Self.mineIds; hiddenMineEntries = []
    }
    var json: [String: Any] {
        ["hiddenTabs": hiddenTabs, "mineOrder": mineOrder,
         "hiddenMineEntries": hiddenMineEntries,
         "mineEntryIds": Self.mineIds,
         "tabIds": ["home", "favorites", "history", "mine", "search"]]
    }
}

/// 内置隐藏 MCP（build264 老板定）：界面不体现、
/// 零配置、只绑回环 18765，令牌首次启动自动生成
/// 存应用私有 UserDefaults 不进界面/日记/同步。
/// 记录类只读；除记录外界面调整/设置/源管理/
/// 入口整合受控鉴权可操控
@MainActor
final class McpServer {
    static let shared = McpServer()
    private var listener: NWListener?
    private weak var modules: ModuleStore?
    private weak var history: HistoryStore?
    private weak var settings: SettingsStore?
    private weak var appearance: AppearanceStore?
    private weak var layout: McpLayoutStore?
    private var token = ""
    private var authFails: [Date] = []
    private var lockedUntil: Date?

    func start(modules: ModuleStore, history: HistoryStore,
               settings: SettingsStore,
               appearance: AppearanceStore,
               layout: McpLayoutStore) {
        self.modules = modules; self.history = history
        self.settings = settings; self.appearance = appearance
        self.layout = layout
        guard listener == nil else { return }
        token = Self.loadOrCreateToken()
        guard let port = NWEndpoint.Port(rawValue: 18765),
              let l = try? NWListener(using: .tcp, on: port)
        else { return }
        // 只绑回环：局域网/公网够不到
        l.parameters.requiredLocalEndpoint =
            .hostPort(host: "127.0.0.1", port: port)
        l.newConnectionHandler = { [weak self] conn in
            conn.start(queue: .global(qos: .utility))
            self?.receive(conn, buffer: Data())
        }
        l.start(queue: .global(qos: .utility))
        listener = l
    }

    private static func loadOrCreateToken() -> String {
        let key = "lvguo.mcp.token"
        if let t = UserDefaults.standard.string(forKey: key),
           t.count >= 32 { return t }
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        let t = bytes.map { String(format: "%02x", $0) }.joined()
        UserDefaults.standard.set(t, forKey: key)
        return t
    }

    private nonisolated func receive(_ conn: NWConnection,
                                     buffer: Data) {
        conn.receive(minimumIncompleteLength: 1,
                     maximumLength: 65536) { [weak self] data, _, done, _ in
            guard let self else { conn.cancel(); return }
            var buf = buffer
            if let data { buf.append(data) }
            if let req = Self.parse(buf) {
                Task { @MainActor in
                    let resp = self.handle(req)
                    conn.send(content: resp, completion:
                        .contentProcessed { _ in conn.cancel() })
                }
            } else if done || buf.count > 131072 {
                conn.cancel()
            } else {
                self.receive(conn, buffer: buf)
            }
        }
    }

    private struct Request {
        var method: String; var path: String
        var headers: [String: String]; var body: Data
    }
    private nonisolated static func parse(_ buf: Data) -> Request? {
        guard let sep = buf.range(of: Data("\r\n\r\n".utf8))
        else { return nil }
        let head = String(decoding: buf[..<sep.lowerBound],
                          as: UTF8.self)
        var lines = head.split(separator: "\r\n").map(String.init)
        guard !lines.isEmpty else { return nil }
        let first = lines.removeFirst().split(separator: " ")
        guard first.count >= 2 else { return nil }
        var headers: [String: String] = [:]
        for line in lines {
            if let c = line.firstIndex(of: ":") {
                headers[line[..<c].lowercased()] =
                    line[line.index(after: c)...]
                        .trimmingCharacters(in: .whitespaces)
            }
        }
        let length = Int(headers["content-length"] ?? "0") ?? 0
        let bodyStart = sep.upperBound
        guard buf.count - bodyStart >= length else { return nil }
        return Request(
            method: String(first[0]),
            path: String(first[1]).split(separator: "?")
                .first.map(String.init) ?? "/",
            headers: headers,
            body: Data(buf[bodyStart..<(bodyStart + length)]))
    }

    private func respond(_ status: Int, _ obj: Any?) -> Data {
        let body = obj.flatMap {
            try? JSONSerialization.data(withJSONObject: $0)
        } ?? Data()
        let head = "HTTP/1.1 \(status) OK\r\n"
            + "Content-Type: application/json\r\n"
            + "Content-Length: \(body.count)\r\n"
            + "Connection: close\r\n\r\n"
        return Data(head.utf8) + body
    }
    private func rpcError(_ id: Any?, _ code: Int,
                          _ msg: String, status: Int = 200) -> Data {
        respond(status, ["jsonrpc": "2.0", "id": id ?? NSNull(),
                         "error": ["code": code, "message": msg]])
    }

    private func handle(_ req: Request) -> Data {
        if req.headers["origin"] != nil {
            return rpcError(nil, -32001, "origin denied", status: 403)
        }
        let host = (req.headers["host"] ?? "")
            .split(separator: ":").first.map(String.init)?
            .lowercased() ?? ""
        guard host == "127.0.0.1" || host == "localhost" else {
            return rpcError(nil, -32001, "bad host", status: 403)
        }
        if req.path == "/health" && req.method == "GET" {
            return respond(200, ["ok": true, "service": "lvguo-mcp"])
        }
        guard req.path == "/mcp" else {
            return rpcError(nil, -32601, "not found", status: 404)
        }
        guard req.method == "POST" else {
            return rpcError(nil, -32600, "method not allowed",
                            status: 405)
        }
        let bearer = req.headers["authorization"]?
            .hasPrefix("Bearer ") == true
            ? String(req.headers["authorization"]!.dropFirst(7)) : ""
        let given = bearer.isEmpty
            ? (req.headers["x-mcp-token"] ?? "") : bearer
        if let until = lockedUntil, until > Date() {
            return rpcError(nil, -32001, "rate limited", status: 429)
        }
        guard !token.isEmpty, Self.constantEqual(given, token) else {
            let now = Date()
            authFails = authFails.filter {
                now.timeIntervalSince($0) < 60 } + [now]
            if authFails.count >= 10 {
                lockedUntil = now.addingTimeInterval(300)
                authFails = []
            }
            return rpcError(nil, -32001, "unauthorized", status: 401)
        }
        authFails = []
        guard req.body.count <= 65536,
              let obj = try? JSONSerialization.jsonObject(
                with: req.body) as? [String: Any],
              let method = obj["method"] as? String
        else { return rpcError(nil, -32700, "parse error",
                               status: 400) }
        let id = obj["id"]
        let params = obj["params"] as? [String: Any] ?? [:]
        switch method {
        case "initialize":
            return respond(200, ["jsonrpc": "2.0", "id": id ?? NSNull(),
                "result": ["protocolVersion": "2025-03-26",
                           "capabilities": ["tools": [:] as [String: Any]],
                           "serverInfo": ["name": "lvguo-ios",
                                          "version": AppVersion.display]]])
        case "notifications/initialized", "notifications/cancelled":
            return respond(202, nil)
        case "ping":
            return respond(200, ["jsonrpc": "2.0", "id": id ?? NSNull(),
                                 "result": [:] as [String: Any]])
        case "tools/list":
            return respond(200, ["jsonrpc": "2.0", "id": id ?? NSNull(),
                                 "result": ["tools": Self.toolDefs]])
        case "tools/call":
            let name = params["name"] as? String ?? ""
            let args = params["arguments"] as? [String: Any] ?? [:]
            let writeTools: Set<String> = ["lvguo_layout_set",
                "lvguo_settings_set", "lvguo_source_set_current",
                "lvguo_source_set_enabled",
                "lvguo_source_set_preferred",
                "lvguo_shared_sources_set", "lvguo_home_mode_set"]
            if writeTools.contains(name) { saveSnapshot() }
            guard let payload = callTool(name, args) else {
                return rpcError(id, -32602, "unknown tool: \(name)")
            }
            if writeTools.contains(name) { logOp(name) }
            let text = (try? JSONSerialization.data(
                withJSONObject: payload))
                .map { String(decoding: $0, as: UTF8.self) } ?? "{}"
            return respond(200, ["jsonrpc": "2.0", "id": id ?? NSNull(),
                "result": ["content": [["type": "text", "text": text]],
                           "structuredContent": payload,
                           "isError": false]])
        default:
            return rpcError(id, -32601, "method not found: \(method)")
        }
    }

    private static func constantEqual(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        var diff = x.count ^ y.count
        for i in 0..<max(x.count, y.count) {
            diff |= Int((i < x.count ? x[i] : 0)
                        ^ (i < y.count ? y[i] : 0))
        }
        return diff == 0
    }

    private static let toolDefs: [[String: Any]] = [
        "lvguo_status", "lvguo_history", "lvguo_favorites",
        "lvguo_progress", "lvguo_sources", "lvguo_layout_get",
        "lvguo_layout_set", "lvguo_settings_get",
        "lvguo_settings_set", "lvguo_source_set_current",
        "lvguo_source_set_enabled", "lvguo_source_set_preferred",
        "lvguo_shared_sources_set", "lvguo_home_mode_set",
        "lvguo_ops", "lvguo_rollback",
    ].map { ["name": $0, "description": $0,
             "inputSchema": ["type": "object",
                             "properties": [:] as [String: Any]]] }

    private func visibleHistory() -> [StationHistoryEntry] {
        let adult = Set((modules?.modules ?? [])
            .filter { $0.manifest?.adult == true }.map(\.id))
        return (history?.entries ?? [])
            .filter { !adult.contains($0.source) }
    }
    private func entryJSON(_ e: StationHistoryEntry) -> [String: Any] {
        ["dramaId": e.dramaId, "source": e.source, "title": e.title,
         "totalEpisodes": e.totalEpisodes,
         "episodeIndex": e.episodeIndex,
         "episodeNumber": e.episodeIndex + 1,
         "episodeLabel": e.episodeLabel,
         "positionSeconds": e.position,
         "durationSeconds": e.duration,
         "favorite": e.favorite,
         "updatedAt": e.updatedAt.timeIntervalSince1970 * 1000,
         "favoriteUpdatedAt":
            (e.favoriteUpdatedAt?.timeIntervalSince1970 ?? 0) * 1000]
    }

    private func callTool(_ name: String,
                          _ args: [String: Any]) -> [String: Any]? {
        let limit = min(200, max(1, (args["limit"] as? NSNumber)?
            .intValue ?? 50))
        switch name {
        case "lvguo_status":
            let vis = visibleHistory()
            return ["version": AppVersion.display,
                    "currentSource": modules?.currentSourceId ?? "",
                    "historyCount": vis.count,
                    "favoriteCount": vis.filter(\.favorite).count,
                    "sourceCount": modules?.modules.count ?? 0]
        case "lvguo_history":
            let src = args["source"] as? String ?? ""
            return ["items": visibleHistory()
                .filter { src.isEmpty || $0.source == src }
                .sorted { $0.updatedAt > $1.updatedAt }
                .prefix(limit).map(entryJSON)]
        case "lvguo_favorites":
            return ["items": visibleHistory().filter(\.favorite)
                .sorted {
                    max($0.updatedAt, $0.favoriteUpdatedAt ?? .distantPast)
                        > max($1.updatedAt,
                              $1.favoriteUpdatedAt ?? .distantPast)
                }.prefix(limit).map(entryJSON)]
        case "lvguo_progress":
            let q = (args["query"] as? String ?? "")
                .trimmingCharacters(in: .whitespaces)
            guard !q.isEmpty else { return ["items": []] }
            return ["items": visibleHistory()
                .filter { $0.dramaId == q
                    || $0.title.localizedCaseInsensitiveContains(q) }
                .sorted { $0.updatedAt > $1.updatedAt }
                .prefix(20).map(entryJSON)]
        case "lvguo_sources":
            return ["items": (modules?.modules ?? []).map {
                ["id": $0.id, "name": $0.name,
                 "version": $0.manifest?.version ?? "",
                 "enabled": $0.enabled,
                 "current": $0.id == modules?.currentSourceId,
                 "adult": $0.manifest?.adult == true] as [String: Any]
            }]
        case "lvguo_layout_get":
            return layout?.json ?? [:]
        case "lvguo_layout_set":
            guard let layout else { return ["ok": false] }
            if (args["reset"] as? Bool) == true { layout.reset() }
            if let v = args["hiddenTabs"] as? [String] {
                // 首页/我的不可隐藏，防把自己锁死
                layout.hiddenTabs = v.filter {
                    ["favorites", "history", "search"].contains($0) }
            }
            if let v = args["mineOrder"] as? [String] {
                layout.mineOrder = v.filter {
                    McpLayoutStore.mineIds.contains($0) }
                    + McpLayoutStore.mineIds.filter { !v.contains($0) }
            }
            if let v = args["hiddenMineEntries"] as? [String] {
                layout.hiddenMineEntries = v.filter {
                    McpLayoutStore.mineIds.contains($0) && $0 != "about" }
            }
            return ["ok": true, "layout": layout.json]
        case "lvguo_settings_get":
            return settingsJSON()
        case "lvguo_settings_set":
            return ["ok": applySettings(args),
                    "settings": settingsJSON()]
        case "lvguo_source_set_current":
            let id = args["id"] as? String ?? ""
            modules?.setCurrent(id)
            return ["ok": modules?.currentSourceId == id,
                    "currentSource": modules?.currentSourceId ?? ""]
        case "lvguo_source_set_enabled":
            let id = args["id"] as? String ?? ""
            modules?.setEnabled(id, (args["enabled"] as? Bool) ?? true)
            return ["ok": true]
        case "lvguo_source_set_preferred":
            settings?.preferredSourceId = args["id"] as? String ?? ""
            return ["ok": true,
                    "preferredSourceId": settings?.preferredSourceId ?? ""]
        case "lvguo_shared_sources_set":
            let ids = (args["ids"] as? [String] ?? []).filter { id in
                modules?.modules.first { $0.id == id }?
                    .manifest?.adult != true }
            settings?.sharedHistorySources = ids
            return ["ok": true, "sharedHistorySources": ids]
        case "lvguo_home_mode_set":
            let id = args["id"] as? String
                ?? modules?.currentSourceId ?? ""
            let mode = (args["mode"] as? String) == "grid"
                ? "grid" : "feed"
            settings?.moduleHomeModes[id] = mode
            return ["ok": true, "id": id, "mode": mode]
        case "lvguo_ops":
            return ["items": UserDefaults.standard
                .array(forKey: "lvguo.mcp.ops") ?? []]
        case "lvguo_rollback":
            return ["ok": rollback(), "layout": layout?.json ?? [:],
                    "settings": settingsJSON()]
        default:
            return nil
        }
    }

    private func saveSnapshot() {
        let snap: [String: Any] = [
            "layout": layout?.json ?? [:],
            "settings": settingsJSON(),
            "currentSource": modules?.currentSourceId ?? ""]
        if let data = try? JSONSerialization.data(
            withJSONObject: snap) {
            UserDefaults.standard.set(data,
                forKey: "lvguo.mcp.snapshot")
        }
    }
    private func logOp(_ tool: String) {
        var ops = UserDefaults.standard
            .array(forKey: "lvguo.mcp.ops") ?? []
        ops.append(["tool": tool,
                    "at": Date().timeIntervalSince1970 * 1000])
        UserDefaults.standard.set(Array(ops.suffix(50)),
                                  forKey: "lvguo.mcp.ops")
    }
    private func rollback() -> Bool {
        guard let data = UserDefaults.standard.data(
                forKey: "lvguo.mcp.snapshot"),
              let snap = try? JSONSerialization.jsonObject(
                with: data) as? [String: Any] else { return false }
        if let l = snap["layout"] as? [String: Any], let layout {
            layout.hiddenTabs = l["hiddenTabs"] as? [String] ?? []
            if let order = l["mineOrder"] as? [String] {
                layout.mineOrder = order }
            layout.hiddenMineEntries =
                l["hiddenMineEntries"] as? [String] ?? []
        }
        if let st = snap["settings"] as? [String: Any] {
            var writable = st
            writable.removeValue(forKey: "preferredSourceId")
            writable.removeValue(forKey: "sharedHistorySources")
            _ = applySettings(writable)
            settings?.preferredSourceId =
                st["preferredSourceId"] as? String ?? ""
            settings?.sharedHistorySources =
                st["sharedHistorySources"] as? [String] ?? []
        }
        if let cur = snap["currentSource"] as? String, !cur.isEmpty {
            modules?.setCurrent(cur)
        }
        logOp("lvguo_rollback")
        return true
    }

    private func settingsJSON() -> [String: Any] {
        guard let s = settings, let a = appearance else { return [:] }
        return ["speed": s.speed, "boostSpeed": s.boostSpeed,
                "skipIntroSeconds": s.skipIntroSeconds,
                "skipOutroSeconds": s.skipOutroSeconds,
                "autoAdvance": s.autoAdvance,
                "backgroundPlaybackEnabled": s.backgroundPlaybackEnabled,
                "homeTrueRandom": s.homeTrueRandom,
                "homeHeroCarousel": s.homeHeroCarousel,
                "homeHeroAutoplay": s.homeHeroAutoplay,
                "homeWideCardColumns": s.homeWideCardColumns,
                "homePullRefresh": s.homePullRefresh,
                "preferredSourceId": s.preferredSourceId,
                "sharedHistorySources": s.sharedHistorySources,
                "themeMode": a.themeMode, "pureBlack": a.pureBlack,
                "launchOnFavorites": a.launchOnFavorites,
                "youthMode": a.youthMode, "eyeCareMode": a.eyeCareMode,
                "privacyMode": a.privacyMode]
    }
    /// 设置白名单写入（记录类不在内）
    private func applySettings(_ args: [String: Any]) -> Bool {
        guard let s = settings, let a = appearance else { return false }
        for (k, v) in args {
            switch k {
            case "speed": if let n = v as? NSNumber {
                s.speed = min(4, max(0.25, n.doubleValue)) }
            case "boostSpeed": if let n = v as? NSNumber {
                s.boostSpeed = min(4, max(1, n.doubleValue)) }
            case "skipIntroSeconds": if let n = v as? NSNumber {
                s.skipIntroSeconds = min(600, max(0, n.intValue)) }
            case "skipOutroSeconds": if let n = v as? NSNumber {
                s.skipOutroSeconds = min(600, max(0, n.intValue)) }
            case "autoAdvance": if let b = v as? Bool { s.autoAdvance = b }
            case "backgroundPlaybackEnabled":
                if let b = v as? Bool { s.backgroundPlaybackEnabled = b }
            case "homeTrueRandom":
                if let b = v as? Bool { s.homeTrueRandom = b }
            case "homeHeroCarousel":
                if let b = v as? Bool { s.homeHeroCarousel = b }
            case "homeHeroAutoplay":
                if let b = v as? Bool { s.homeHeroAutoplay = b }
            case "homeWideCardColumns": if let n = v as? NSNumber {
                s.homeWideCardColumns = min(6, max(1, n.intValue)) }
            case "homePullRefresh":
                if let b = v as? Bool { s.homePullRefresh = b }
            case "themeMode": if let t = v as? String,
                ["light", "dark", "system"].contains(t) { a.themeMode = t }
            case "pureBlack": if let b = v as? Bool { a.pureBlack = b }
            case "launchOnFavorites":
                if let b = v as? Bool { a.launchOnFavorites = b }
            case "youthMode": if let b = v as? Bool { a.youthMode = b }
            case "eyeCareMode": if let b = v as? Bool { a.eyeCareMode = b }
            case "privacyMode": if let b = v as? Bool { a.privacyMode = b }
            default: return false
            }
        }
        return true
    }
}
