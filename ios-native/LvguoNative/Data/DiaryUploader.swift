import Foundation
import Security

/// 日记上报令牌的 Keychain 存取（2.2.6 线 3）：App 内此前
/// 没有 Keychain 存取层（云盘凭据走 FileSources 的 JSON
/// 落盘，不是同一套），故在此新建最小实现专供上报令牌。
/// 令牌只进 Keychain，绝不进 UserDefaults / 设置 JSON 明文
enum DiaryUploadKeychain {
    private static let service = "com.lvguo.video.diary-upload"
    private static let account = "github-token"

    private static var baseQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    static func readToken() -> String {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item)
                == errSecSuccess,
              let data = item as? Data,
              let text = String(data: data, encoding: .utf8) else {
            return ""
        }
        return text
    }

    static func writeToken(_ token: String) {
        SecItemDelete(baseQuery as CFDictionary)
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let data = trimmed.data(using: .utf8) else { return }
        var attributes = baseQuery
        attributes[kSecValueData as String] = data
        SecItemAdd(attributes as CFDictionary, nil)
    }
}

/// 日记自动上报器（2.2.6 线 3，用户全权授权）：把播放日记
/// 最近 500 行发到用户私有仓库的 issue，Muse 侧经
/// GitHub 直接读取——用户不必再截图/导出日记。
///
/// 触发与播放侧解耦：所有「落失败页」都会先经 DiaryStore
/// 写下带标记的日记行，DiaryStore.append 检出标记后回调
/// 本类装在 DiaryStore.failurePageHook 上的钩子；播放引擎
/// 与播放页对上报零感知（那两处文件本轮并行线在改，不碰）。
///
/// 纪律：开关关或令牌为空 = 完全静默（不发、不置标记）；
/// 网络走 URLSession 异步，绝不在播放热路径同步执行；
/// 失败静默置未发送标记、下次启动补发，绝不弹用户可见
/// 错误；上报内容只有日记原文与版本号，不附账号/设备标识。
/// 自记的两行日记不含失败页标记、且 DiaryStore 侧显式排
/// 除「日记自动上报」行，不会自触发递归
@MainActor
final class DiaryUploader {
    static let shared = DiaryUploader()

    private var settings: SettingsStore?
    private var debounceTask: Task<Void, Never>?
    private var isUploading = false
    /// 触发计数：上传期间又来了新失败时不清未发送标记，
    /// 上传完再防抖补发一轮（内容取届时最新日记）
    private var triggerCount = 0

    private static let pendingKey = "diaryUploadPendingV1"
    /// GitHub issue body 上限 65536 字符：单片 60000 留出
    /// 截断说明与续篇前缀的余量，余量拆评论续发
    private static let chunkLimit = 60_000

    private init() {}

    /// App 启动装配（LvguoNativeApp.init 调用）：装日记钩
    /// 子 + 有未发送标记时补发（延迟 5 秒，避开启动高峰）
    static func bootstrap(settings: SettingsStore) {
        Task { @MainActor in
            shared.install(settings: settings)
        }
    }

    private func install(settings: SettingsStore) {
        self.settings = settings
        DiaryStore.failurePageHook = {
            Task { @MainActor in
                DiaryUploader.shared.noteFailurePage()
            }
        }
        guard hasPending, canSend else { return }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            await DiaryUploader.shared.performUpload()
        }
    }

    // MARK: - 触发

    /// DiaryStore 检出落失败页行时回调（主线程）：开关与
    /// 令牌不满足时完全静默；满足则置未发送标记并防抖
    /// 30 秒——同一场失败的多行日记只发一轮
    func noteFailurePage() {
        guard canSend else { return }
        triggerCount += 1
        setPending()
        scheduleDebounce()
    }

    private func scheduleDebounce() {
        debounceTask?.cancel()
        debounceTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 30_000_000_000)
            if Task.isCancelled { return }
            await DiaryUploader.shared.performUpload()
        }
    }

    // MARK: - 发送条件与未发送标记

    private var canSend: Bool {
        guard let settings, settings.diaryUploadEnabled else {
            return false
        }
        return repoParts != nil && !DiaryUploadKeychain.readToken().isEmpty
    }

    /// 上报仓库拆 owner/repo：形式不对视为不可发（静默）
    private var repoParts: (owner: String, repo: String)? {
        guard let raw = settings?.diaryUploadRepo else { return nil }
        let parts = raw.trimmingCharacters(in: .whitespaces)
            .split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }
        let owner = String(parts[0]).trimmingCharacters(in: .whitespaces)
        let repo = String(parts[1]).trimmingCharacters(in: .whitespaces)
        // 只放行 GitHub 仓库名合法字符集（字母/数字/-/_/.）：
        // 既防怪字符让下方 URL 构造失败，也挡住把路径
        // 拼歪的输入
        let allowed = CharacterSet(
            charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_."
        )
        guard !owner.isEmpty, !repo.isEmpty,
              owner.unicodeScalars.allSatisfy(allowed.contains),
              repo.unicodeScalars.allSatisfy(allowed.contains) else {
            return nil
        }
        return (owner, repo)
    }

    private var hasPending: Bool {
        UserDefaults.standard.bool(forKey: Self.pendingKey)
    }

    private func setPending() {
        UserDefaults.standard.set(true, forKey: Self.pendingKey)
    }

    private func clearPending() {
        UserDefaults.standard.set(false, forKey: Self.pendingKey)
    }

    // MARK: - 上传

    private func performUpload() async {
        guard !isUploading, canSend,
              let parts = repoParts else { return }
        isUploading = true
        defer { isUploading = false }
        let triggerSnapshot = triggerCount
        let diary = DiaryStore.shared
        let lineCount = diary.entries.count
        let chunks = Self.chunkText(diary.fullText)
        guard !chunks.isEmpty else { return }
        let token = DiaryUploadKeychain.readToken()
        do {
            var firstBody = chunks[0]
            if chunks.count > 1 {
                firstBody += "\n\n（日记共 \(lineCount) 行，超过单条上限，其余在后续评论）"
            }
            let number = try await createIssue(
                parts: parts, token: token,
                title: Self.issueTitle(), body: firstBody
            )
            for index in chunks.indices.dropFirst() {
                let body = "（续 \(index)/\(chunks.count - 1)）\n" + chunks[index]
                try await addComment(
                    parts: parts, token: token,
                    number: number, body: body
                )
            }
            if triggerCount == triggerSnapshot {
                clearPending()
            }
            DiaryStore.shared.add("日记自动上报：已发送（\(lineCount) 行）")
            if triggerCount != triggerSnapshot {
                // 上传期间又有新失败：标记保留，再防抖一轮
                scheduleDebounce()
            }
        } catch {
            setPending()
            DiaryStore.shared.add("日记自动上报失败（静默，下次启动重试）")
        }
    }

    private static func issueTitle() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "播放日记 \(formatter.string(from: Date())) · 绿果 \(version)(\(build))"
    }

    /// 按行切分正文为 ≤chunkLimit 的片（单行超限时硬切），
    /// 保证组装顺序与原文一致
    static func chunkText(_ text: String) -> [String] {
        guard !text.isEmpty else { return [] }
        var chunks: [String] = []
        var current = ""
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let piece = String(line)
            if piece.count > chunkLimit {
                if !current.isEmpty {
                    chunks.append(current)
                    current = ""
                }
                var rest = piece
                while rest.count > chunkLimit {
                    let cut = rest.index(rest.startIndex, offsetBy: chunkLimit)
                    chunks.append(String(rest[..<cut]))
                    rest = String(rest[cut...])
                }
                current = rest
                continue
            }
            let candidate = current.isEmpty ? piece : current + "\n" + piece
            if candidate.count > chunkLimit {
                chunks.append(current)
                current = piece
            } else {
                current = candidate
            }
        }
        if !current.isEmpty {
            chunks.append(current)
        }
        return chunks
    }

    // MARK: - GitHub API

    private func createIssue(
        parts: (owner: String, repo: String), token: String,
        title: String, body: String
    ) async throws -> Int {
        let url = URL(
            string: "https://api.github.com/repos/\(parts.owner)/\(parts.repo)/issues"
        )!
        let object = try await postJSON(
            url: url, token: token,
            payload: ["title": title, "body": body]
        )
        guard let number = object["number"] as? Int else {
            throw URLError(.badServerResponse)
        }
        return number
    }

    private func addComment(
        parts: (owner: String, repo: String), token: String,
        number: Int, body: String
    ) async throws {
        let url = URL(
            string: "https://api.github.com/repos/\(parts.owner)/\(parts.repo)/issues/\(number)/comments"
        )!
        _ = try await postJSON(
            url: url, token: token, payload: ["body": body]
        )
    }

    private func postJSON(
        url: URL, token: String, payload: [String: Any]
    ) async throws -> [String: Any] {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue(
            "Bearer \(token)", forHTTPHeaderField: "Authorization"
        )
        request.setValue(
            "application/vnd.github+json", forHTTPHeaderField: "Accept"
        )
        request.setValue(
            "application/json", forHTTPHeaderField: "Content-Type"
        )
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        let object = try JSONSerialization.jsonObject(with: data)
        return object as? [String: Any] ?? [:]
    }
}
