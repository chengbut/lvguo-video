import CryptoKit
import Foundation

/// 应用内增量更新：SideStore 签名限制下能做到的真增量——
/// 只下载差分包（变更文件 zip），sha256 校验后与本机已装
/// 的 .app 合并重组为完整未签名 IPA，再交 SideStore 签名
/// 覆盖安装（数据保留）。差分缺失/校验失败/合并失败一律
/// 回落全量 IPA 直链（镜像优先）。
///
/// 差分包约定（发布侧生成，挂在 altstore 源 version 条目）：
/// "delta": {"fromBuild":"93","url":"https://github.com/.../
/// lvguo-2.6.2-ios-delta-93-100.zip","sha256":"<zip hex>",
/// "size":12345}
/// zip 内：delta.json {fromBuild,toBuild,files:[{path,
/// sha256}],deleted:[path]} + 变更文件本体，path 为
/// Payload/<App>.app/... 相对路径。
struct AppUpdateInfo {
    var version: String
    var build: String
    var downloadURL: String
    var size: Int
    var deltaFromBuild: String?
    var deltaURL: String?
    var deltaSHA256: String?
    var deltaSize: Int

    var hasDelta: Bool {
        deltaURL != nil && !(deltaSHA256 ?? "").isEmpty
    }
}

enum AppUpdate {
    static let sourceURL = "https://raw.githubusercontent.com/"
        + "chengbut/lvguo-video/native-rewrite/altstore-source.json"

    private static let mirrorPrefixes = [
        "https://gh-proxy.com/", "https://ghfast.top/",
        "https://gh.noki.icu/", "https://ghproxy.vip/",
        "https://ghproxy.net/", "https://mirror.ghproxy.com/",
        "https://ghps.cc/", "https://gh.ddlc.top/",
    ]

    static var currentVersion: String {
        Bundle.main.object(
            forInfoDictionaryKey: "CFBundleShortVersionString"
        ) as? String ?? ""
    }

    static var currentBuild: String {
        Bundle.main.object(
            forInfoDictionaryKey: "CFBundleVersion"
        ) as? String ?? ""
    }

    private static func candidates(_ url: String) -> [String] {
        guard url.hasPrefix("https://github.com/")
            || url.hasPrefix("https://raw.githubusercontent.com/")
        else { return [url] }
        return mirrorPrefixes.map { $0 + url } + [url]
    }

    /// 拉 altstore 源最新条目（镜像竞速，首个有效胜出）
    static func check() async throws -> AppUpdateInfo {
        let urls = [sourceURL] + mirrorPrefixes.map { $0 + sourceURL }
        return try await withThrowingTaskGroup(
            of: Result<AppUpdateInfo, Error>.self
        ) { group in
            for url in urls {
                group.addTask {
                    do { return .success(try await fetchInfo(url)) }
                    catch { return .failure(error) }
                }
            }
            var lastError: Error?
            while let result = try await group.next() {
                switch result {
                case .success(let info):
                    group.cancelAll()
                    return info
                case .failure(let error):
                    lastError = error
                }
            }
            throw lastError ?? UpdateError.message("检查更新失败")
        }
    }

    private static func fetchInfo(_ url: String) async throws
        -> AppUpdateInfo {
        guard let target = URL(string: url) else {
            throw UpdateError.message("更新源地址无效")
        }
        var request = URLRequest(url: target)
        request.timeoutInterval = 15
        let (data, response) = try await URLSession.shared
            .data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              data.count < 512 * 1024,
              let root = try JSONSerialization.jsonObject(
                with: data) as? [String: Any],
              let apps = root["apps"] as? [[String: Any]],
              let versions = apps.first?["versions"]
                as? [[String: Any]],
              let latest = versions.first,
              let version = latest["version"] as? String,
              let download = latest["downloadURL"] as? String
        else { throw UpdateError.message("更新源响应无效") }
        let delta = latest["delta"] as? [String: Any]
        return AppUpdateInfo(
            version: version,
            build: latest["buildVersion"] as? String ?? "",
            downloadURL: download,
            size: latest["size"] as? Int ?? 0,
            deltaFromBuild: delta?["fromBuild"] as? String,
            deltaURL: delta?["url"] as? String,
            deltaSHA256: (delta?["sha256"] as? String)?
                .lowercased(),
            deltaSize: delta?["size"] as? Int ?? 0)
    }

    static func isNewer(_ info: AppUpdateInfo) -> Bool {
        let new = Int(info.build) ?? 0
        let current = Int(currentBuild) ?? 0
        if new != current { return new > current }
        return info.version.compare(
            currentVersion, options: .numeric) == .orderedDescending
    }

    /// 全量直链（镜像优先），增量失败回落用
    static func fullDownloadURL(_ info: AppUpdateInfo) -> URL? {
        candidates(info.downloadURL).first.flatMap(URL.init)
    }

    /// 增量：下载差分包→校验→合并重组 IPA，返回本地文件。
    /// 任一步失败抛错，调用方回落全量。
    static func downloadDeltaIPA(
        _ info: AppUpdateInfo,
        progress: @escaping @Sendable (String) -> Void
    ) async throws -> URL {
        guard info.hasDelta, let deltaURL = info.deltaURL,
              info.deltaFromBuild == currentBuild else {
            throw UpdateError.message("无匹配当前版本的增量包")
        }
        progress("下载增量包…")
        var zipData: Data?
        var lastError: Error?
        for candidate in candidates(deltaURL) {
            guard let url = URL(string: candidate) else { continue }
            do {
                var request = URLRequest(url: url)
                request.timeoutInterval = 60
                let (data, response) = try await URLSession.shared
                    .data(for: request)
                guard (response as? HTTPURLResponse)?
                    .statusCode == 200 else { continue }
                zipData = data
                break
            } catch { lastError = error }
        }
        guard let zipData else {
            throw lastError ?? UpdateError.message("增量包下载失败")
        }
        progress("校验增量包…")
        guard sha256Hex(zipData) == info.deltaSHA256 else {
            throw UpdateError.message("增量包校验失败")
        }
        let archive = try ZipArchive(data: zipData)
        guard let manifestEntry = archive.entries.first(
            where: { $0.name == "delta.json" }),
              let manifest = try JSONSerialization.jsonObject(
                with: archive.extract(manifestEntry))
                as? [String: Any],
              manifest["fromBuild"] as? String == currentBuild,
              manifest["toBuild"] as? String == info.build
        else { throw UpdateError.message("增量包清单无效") }

        var replacements: [String: Data] = [:]
        for file in manifest["files"] as? [[String: Any]] ?? [] {
            guard let path = file["path"] as? String,
                  path.hasPrefix("Payload/"),
                  !path.contains(".."),
                  let entry = archive.entries.first(
                    where: { $0.name == path })
            else { throw UpdateError.message("增量包文件缺失") }
            let data = try archive.extract(entry)
            if let expected = (file["sha256"] as? String)?
                .lowercased(), sha256Hex(data) != expected {
                throw UpdateError.message("增量文件校验失败")
            }
            replacements[path] = data
        }
        let deleted = Set(
            (manifest["deleted"] as? [String] ?? [])
                .filter { $0.hasPrefix("Payload/") })

        progress("合并安装包…")
        return try mergeIPA(
            info: info, replacements: replacements,
            deleted: deleted)
    }

    /// 本机 .app + 差分变更 → 未签名 IPA（store 写出，
    /// 去旧签名，SideStore 重签）。流式写文件不整包进内存。
    private static func mergeIPA(
        info: AppUpdateInfo,
        replacements: [String: Data],
        deleted: Set<String>
    ) throws -> URL {
        let bundleURL = Bundle.main.bundleURL
        let appName = bundleURL.lastPathComponent
        let prefix = "Payload/\(appName)/"
        let fm = FileManager.default
        let output = fm.temporaryDirectory.appendingPathComponent(
            "lvguo-\(info.version)-ios-unsigned.ipa")
        try? fm.removeItem(at: output)
        fm.createFile(atPath: output.path, contents: nil)
        let handle = try FileHandle(forWritingTo: output)
        defer { try? handle.close() }
        var writer = StreamingZipWriter(handle: handle)

        var written = Set<String>()
        let enumerator = fm.enumerator(
            at: bundleURL,
            includingPropertiesForKeys: [.isRegularFileKey])
        while let fileURL = enumerator?.nextObject() as? URL {
            let relative = String(
                fileURL.path.dropFirst(bundleURL.path.count + 1))
            if relative.hasPrefix("_CodeSignature/")
                || relative.hasPrefix("SC_Info/")
                || relative == "embedded.mobileprovision"
                || relative.contains("/_CodeSignature/") {
                continue
            }
            let path = prefix + relative
            if deleted.contains(path) { continue }
            let isFile = (try? fileURL.resourceValues(
                forKeys: [.isRegularFileKey]))?.isRegularFile
            guard isFile == true else { continue }
            if let data = replacements[path] {
                try writer.add(name: path, data: data)
            } else {
                try writer.add(name: path, fileURL: fileURL)
            }
            written.insert(path)
        }
        for (path, data) in replacements where !written.contains(path) {
            try writer.add(name: path, data: data)
        }
        try writer.finish()
        return output
    }

    private static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data)
            .map { String(format: "%02x", $0) }.joined()
    }

    enum UpdateError: Error, LocalizedError {
        case message(String)
        var errorDescription: String? {
            switch self { case .message(let text): return text }
        }
    }
}

/// 流式 ZIP 写出（store）：逐文件写，不整包驻内存；
/// 可执行位按原文件权限写 external attrs。
private struct StreamingZipWriter {
    let handle: FileHandle
    private var central = Data()
    private var count = 0
    private var offset: UInt64 = 0

    init(handle: FileHandle) { self.handle = handle }

    mutating func add(name: String, data: Data) throws {
        let handle = self.handle
        try writeEntry(name: name, size: data.count,
                       crc: Self.crc32(data) ^ 0xFFFF_FFFF,
                       executable: false) {
            try handle.write(contentsOf: data)
        }
    }

    mutating func add(name: String, fileURL: URL) throws {
        let attrs = try FileManager.default
            .attributesOfItem(atPath: fileURL.path)
        let size = (attrs[.size] as? NSNumber)?.intValue ?? 0
        let permissions = (attrs[.posixPermissions] as? NSNumber)?
            .intValue ?? 0o644
        let reader = try FileHandle(forReadingFrom: fileURL)
        defer { try? reader.close() }
        var crc: UInt32 = 0xFFFF_FFFF
        while let chunk = try reader.read(upToCount: 1 << 20),
              !chunk.isEmpty {
            crc = Self.crc32(chunk, seed: crc)
        }
        try reader.seek(toOffset: 0)
        let handle = self.handle
        try writeEntry(
            name: name, size: size, crc: crc ^ 0xFFFF_FFFF,
            executable: permissions & 0o111 != 0) {
            while let chunk = try reader.read(upToCount: 1 << 20),
                  !chunk.isEmpty {
                try handle.write(contentsOf: chunk)
            }
        }
    }

    private mutating func writeEntry(
        name: String, size: Int, crc: UInt32,
        executable: Bool, body: () throws -> Void
    ) throws {
        let nameBytes = [UInt8](name.utf8)
        var local = Data()
        local.appendLE32(0x0403_4b50)
        local.appendLE16(20)
        local.appendLE16(0x0800)
        local.appendLE16(0)
        local.appendLE16(0)
        local.appendLE16(0x21)
        local.appendLE32(crc)
        local.appendLE32(UInt32(size))
        local.appendLE32(UInt32(size))
        local.appendLE16(UInt16(nameBytes.count))
        local.appendLE16(0)
        local.append(contentsOf: nameBytes)
        try handle.write(contentsOf: local)
        try body()

        var record = Data()
        record.appendLE32(0x0201_4b50)
        record.appendLE16(0x0314)
        record.appendLE16(20)
        record.appendLE16(0x0800)
        record.appendLE16(0)
        record.appendLE16(0)
        record.appendLE16(0x21)
        record.appendLE32(crc)
        record.appendLE32(UInt32(size))
        record.appendLE32(UInt32(size))
        record.appendLE16(UInt16(nameBytes.count))
        record.appendLE16(0)
        record.appendLE16(0)
        record.appendLE16(0)
        record.appendLE16(0)
        record.appendLE32(
            UInt32(executable ? 0o100755 : 0o100644) << 16)
        record.appendLE32(UInt32(offset))
        record.append(contentsOf: nameBytes)
        central.append(record)
        offset += UInt64(local.count + size)
        count += 1
    }

    mutating func finish() throws {
        try handle.write(contentsOf: central)
        var end = Data()
        end.appendLE32(0x0605_4b50)
        end.appendLE16(0)
        end.appendLE16(0)
        end.appendLE16(UInt16(count))
        end.appendLE16(UInt16(count))
        end.appendLE32(UInt32(central.count))
        end.appendLE32(UInt32(offset))
        end.appendLE16(0)
        try handle.write(contentsOf: end)
    }

    private static let table: [UInt32] = (0..<256).map { value in
        var crc = UInt32(value)
        for _ in 0..<8 {
            crc = crc & 1 == 1
                ? 0xEDB8_8320 ^ (crc >> 1) : crc >> 1
        }
        return crc
    }

    static func crc32(_ data: Data, seed: UInt32 = 0xFFFF_FFFF)
        -> UInt32 {
        var crc = seed
        for byte in data {
            crc = table[Int((crc ^ UInt32(byte)) & 0xFF)]
                ^ (crc >> 8)
        }
        return crc
    }
}

private extension Data {
    mutating func appendLE16(_ value: UInt16) {
        append(UInt8(value & 0xFF))
        append(UInt8(value >> 8))
    }
    mutating func appendLE32(_ value: UInt32) {
        appendLE16(UInt16(value & 0xFFFF))
        appendLE16(UInt16(value >> 16))
    }
}
