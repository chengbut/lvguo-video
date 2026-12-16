import SwiftUI
import UIKit
import WebKit
import CryptoKit

/// 模块网页数据存储（webPlayback 内嵌播放配套）：
/// 按模块 id 派生固定 UUID 的持久化
/// WKWebsiteDataStore，登录页与内嵌网页播放页共用
/// 同一个——登录一次 cookie 就留在该模块自己的库
/// 里，点集内嵌打开官方播放页即已登录状态、会员
/// 画质直接生效，不用跳官方 App、不用重复登录。
/// 各模块互相隔离（不同 UUID 不同库），退出登录
/// 时整库清空（ModuleLoginSessionBox.clearForLogout）
enum ModuleWebDataStore {
    static func store(for moduleId: String) -> WKWebsiteDataStore {
        let digest = SHA256.hash(
            data: Data("lvguo-webstore-\(moduleId)".utf8))
        var bytes = Array(digest.prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x40
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        let uuid = UUID(uuid: (
            bytes[0], bytes[1], bytes[2], bytes[3],
            bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11],
            bytes[12], bytes[13], bytes[14], bytes[15]))
        return WKWebsiteDataStore(forIdentifier: uuid)
    }

    /// 退出登录整库清空（cookie/缓存/本地存储全清）
    static func clear(moduleId: String) {
        let store = store(for: moduleId)
        store.removeData(
            ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(),
            modifiedSince: .distantPast
        ) {}
    }
}

/// 内嵌网页播放呈现目标（三平台 webPlayback）：
/// 官方播放页地址 + 标题/平台 + 官方 App 深链
/// （兜底按钮用，默认不跳）
struct WebPlaybackTarget: Identifiable {
    let id = UUID()
    let url: URL
    let title: String
    let platform: String
    let moduleId: String
    var appURL: URL? = nil
    /// 多账号平台 id + cookie 域名 + 需重登标记
    /// （三平台 1.0.2）：需重登时页内提示，关页把
    /// 页内新登录会话 pullSession 回传源，状态才
    /// 能从失效变已登录，不反复提示
    var accountId: String = ""
    var cookieDomains: [String] = []
    var needsRelogin: Bool = false
    var userAgent: String = ""
}

/// 内嵌网页无感播放页：全屏官方播放页（与登录共
/// 用模块持久化 cookie 库），自动播放、页面试图
/// 拉起官方 App 的深链一律拦下留在页内；顶部只
/// 留关闭/标题/刷新/官方 App 兜底，播放控件用
/// 官方页自己的（画质/选集/弹幕都在页内）
struct WebPlaybackView: View {
    let target: WebPlaybackTarget
    @Environment(\.dismiss) private var dismiss
    @State private var loading = true
    @State private var errorText: String?
    @State private var reloadToken = 0

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 32, height: 32)
                        .background(
                            Color.white.opacity(0.12),
                            in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("关闭")
                VStack(alignment: .leading, spacing: 1) {
                    Text(target.title)
                        .font(.headline)
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    if target.needsRelogin {
                        Text("登录已失效，可在页内重新登录")
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .lineLimit(1)
                    } else if !target.platform.isEmpty {
                        Text(target.platform)
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.55))
                            .lineLimit(1)
                    }
                }
                Spacer()
                Button {
                    errorText = nil
                    loading = true
                    reloadToken += 1
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 32, height: 32)
                        .background(
                            Color.white.opacity(0.12),
                            in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("刷新")
                if let app = target.appURL {
                    Button("官方App") {
                        Task { @MainActor in
                            _ = await UIApplication.shared.open(app)
                        }
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(Color.accentColor, in: Capsule())
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 12)
            ZStack {
                WebPlaybackWebView(
                    target: target,
                    reloadToken: reloadToken,
                    onLoading: { loading = $0 },
                    onError: { errorText = $0 })
                if loading, errorText == nil {
                    ProgressView()
                        .controlSize(.large)
                        .tint(.white)
                }
                if let errorText {
                    VStack(spacing: 12) {
                        Text("播放页加载失败")
                            .font(.headline)
                            .foregroundStyle(.white)
                        Text(errorText)
                            .font(.footnote)
                            .foregroundStyle(.white.opacity(0.6))
                            .multilineTextAlignment(.center)
                        Button("重试") {
                            self.errorText = nil
                            loading = true
                            reloadToken += 1
                        }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 9)
                        .background(Color.accentColor, in: Capsule())
                        .buttonStyle(.plain)
                    }
                    .padding(24)
                }
            }
        }
        .background(Color.black)
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
        }
    }
}

private struct WebPlaybackWebView: UIViewRepresentable {
    let target: WebPlaybackTarget
    let reloadToken: Int
    let onLoading: (Bool) -> Void
    let onError: (String?) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onLoading: onLoading, onError: onError)
    }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        // 与登录页同一个模块持久化库：已登录状态
        // 直接带进播放页
        configuration.websiteDataStore =
            ModuleWebDataStore.store(for: target.moduleId)
        configuration.allowsInlineMediaPlayback = true
        configuration.allowsPictureInPictureMediaPlayback = true
        // 无感自动播放：不要求用户手势才出声出画
        configuration.mediaTypesRequiringUserActionForPlayback = []
        let webView = WKWebView(
            frame: .zero, configuration: configuration)
        // UA 与登录/模块取流一致，会话指纹不分叉
        webView.customUserAgent = target.userAgent.isEmpty
            ? ModuleHostBridge.defaultUserAgent
            : target.userAgent
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        webView.isOpaque = false
        webView.backgroundColor = .black
        webView.scrollView.backgroundColor = .black
        context.coordinator.webView = webView
        context.coordinator.loadedToken = reloadToken
        webView.load(URLRequest(url: target.url))
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        context.coordinator.onLoading = onLoading
        context.coordinator.onError = onError
        if context.coordinator.loadedToken != reloadToken {
            context.coordinator.loadedToken = reloadToken
            uiView.load(URLRequest(url: target.url))
        }
    }

    static func dismantleUIView(
        _ uiView: WKWebView, coordinator: Coordinator
    ) {
        uiView.stopLoading()
        // 关页即停声：页面视频不许在后台继续播
        uiView.evaluateJavaScript(
            "document.querySelectorAll('video')"
                + ".forEach(function(v){v.pause();});",
            completionHandler: nil)
    }

    final class Coordinator: NSObject, WKNavigationDelegate,
        WKUIDelegate {
        var onLoading: (Bool) -> Void
        var onError: (String?) -> Void
        weak var webView: WKWebView?
        var loadedToken = 0
        private var autoplayInjected = false
        private var blockedSchemeLogged = false

        init(onLoading: @escaping (Bool) -> Void,
             onError: @escaping (String?) -> Void) {
            self.onLoading = onLoading
            self.onError = onError
        }

        /// 页面内导航只放行 http/https：官方页常自
        /// 动尝试拉起官方 App（自定义 scheme），一
        /// 律拦下留在内嵌页，无感播放不被踢出去；
        /// 用户想去官方 App 点顶部按钮
        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            let scheme = navigationAction.request.url?
                .scheme?.lowercased() ?? ""
            if scheme == "http" || scheme == "https"
                || scheme == "about" || scheme == "data"
                || scheme == "blob" {
                decisionHandler(.allow)
                return
            }
            if !blockedSchemeLogged {
                blockedSchemeLogged = true
                DiaryStore.shared.add(
                    "内嵌网页播放：拦下页面拉起外部 App"
                        + "（scheme=\(scheme)），留在页内播放")
            }
            decisionHandler(.cancel)
        }

        /// target=_blank 新窗在当前页打开，不丢页
        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            if let url = navigationAction.request.url,
               let scheme = url.scheme?.lowercased(),
               scheme == "http" || scheme == "https" {
                webView.load(URLRequest(url: url))
            }
            return nil
        }

        func webView(
            _ webView: WKWebView,
            didStartProvisionalNavigation navigation: WKNavigation!
        ) {
            onLoading(true)
        }

        func webView(
            _ webView: WKWebView,
            didFinish navigation: WKNavigation!
        ) {
            onLoading(false)
            onError(nil)
            DiaryStore.shared.add(
                "内嵌网页播放页加载完成："
                    + "\(webView.url?.host ?? "?")"
                    + "\(webView.url?.path ?? "")")
            // 自动播放兜底只注入一次：SPA 多次
            // didFinish 叠 interval 会把用户暂停又
            // 抢播起来
            guard !autoplayInjected else { return }
            autoplayInjected = true
            // 自动播放兜底：官方页播放器就绪后对
            // video 元素补一次 play（已在播则无害），
            // 短间隔重试几次等播放器挂载，不点页面
            // 控件、不改页面结构
            let script = """
            (function(){var n=0;var t=setInterval(function(){\
            var vs=document.querySelectorAll('video');\
            var playing=false;\
            vs.forEach(function(v){if(!v.paused&&!v.ended)\
            {playing=true;}});\
            if(playing||++n>20){clearInterval(t);return;}\
            vs.forEach(function(v){try{var p=v.play();\
            if(p&&p.catch){p.catch(function(){});}}\
            catch(e){}});},500);})();
            """
            webView.evaluateJavaScript(
                script, completionHandler: nil)
        }

        func webView(
            _ webView: WKWebView,
            didFail navigation: WKNavigation!,
            withError error: Error
        ) {
            onLoading(false)
            onError(error.localizedDescription)
            DiaryStore.shared.add(
                "内嵌网页播放页加载失败："
                    + error.localizedDescription)
        }

        func webView(
            _ webView: WKWebView,
            didFailProvisionalNavigation navigation: WKNavigation!,
            withError error: Error
        ) {
            // 被拦的深链跳转也会走到这里（cancelled），
            // 不是真失败，不摆错误页
            let nsError = error as NSError
            if nsError.domain == NSURLErrorDomain,
               nsError.code == NSURLErrorCancelled {
                return
            }
            onLoading(false)
            onError(error.localizedDescription)
            DiaryStore.shared.add(
                "内嵌网页播放页加载失败（初始）："
                    + error.localizedDescription)
        }
    }
}
