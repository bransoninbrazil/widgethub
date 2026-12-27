// Claude 用量：小组件自带一个隐藏的 claude.ai 网页视图（登录状态保存在本应用自己的网页存储里）
// 每 5 分钟读取一次 claude.ai 设置页同款的用量接口，写到本地缓存，供小组件显示
import AppKit
import WebKit

let claudeUsageCache = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Library/Application Support/AIUsageWidget/claude-usage.json")

@MainActor
final class ClaudeWeb: NSObject, WKNavigationDelegate, WKUIDelegate, NSWindowDelegate {
    static let shared = ClaudeWeb()

    private let web: WKWebView
    private var window: NSWindow?
    private var timer: Timer?
    private var loginShown = false
    private var popups: [WKWebView: NSWindow] = [:]
    var onUpdate: (() -> Void)?

    override init() {
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .default()
        web = WKWebView(frame: NSRect(x: 0, y: 0, width: 480, height: 720), configuration: cfg)
        // 使用 Safari 的标识，部分登录方式不接受内嵌网页
        web.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15"
        super.init()
        web.navigationDelegate = self
        web.uiDelegate = self
    }

    func start() {
        DistributedNotificationCenter.default().addObserver(forName: .init("local.aiusagewidget.claudefetch"),
                                                            object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { Task { await self?.fetch() } }
        }
        web.load(URLRequest(url: URL(string: "https://claude.ai/settings/usage")!))
        timer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { Task { await self?.fetch() } }
        }
    }

    // MARK: 读取用量

    func fetch() async {
        guard web.url?.host?.hasSuffix("claude.ai") == true else { return }
        let js = """
        const norm = w => w ? { used_percentage: w.utilization,
                                resets_at: w.resets_at ? Date.parse(String(w.resets_at).replace(/\\.\\d+/, '')) / 1000 : null } : null;
        const o = await fetch('/api/organizations', { credentials: 'include' });
        if (!o.ok) return { status: o.status };
        const orgs = await o.json();
        if (!Array.isArray(orgs) || !orgs.length) return { status: 404 };
        const org = orgs.find(x => (x.capabilities || []).includes('chat')) || orgs[0];
        const u = await fetch(`/api/organizations/${org.uuid}/usage`, { credentials: 'include' });
        if (!u.ok) return { status: u.status };
        const d = await u.json();
        return { status: 200, json: JSON.stringify({
            five_hour: norm(d.five_hour), seven_day: norm(d.seven_day),
            seven_day_opus: norm(d.seven_day_opus), updated_at: Date.now() / 1000 }) };
        """
        let result = try? await web.callAsyncJavaScript(js, arguments: [:], in: nil, contentWorld: .page)
        guard let r = result as? [String: Any] else {
            write(#"{"needs_login":false,"status":-1,"page":"\#(web.url?.path ?? "")"}"#)
            return
        }
        let status = (r["status"] as? NSNumber)?.intValue ?? 0
        if status == 200, let json = r["json"] as? String {
            write(json)
            if loginShown { closeLogin() }
        } else {
            // 记录原因，方便排查（不含任何凭证）
            let info: [String: Any] = ["needs_login": status == 401 || status == 403, "status": status,
                                       "page": web.url?.path ?? "", "at": Date().timeIntervalSince1970]
            if let d = try? JSONSerialization.data(withJSONObject: info), let t = String(data: d, encoding: .utf8) { write(t) }
        }
        onUpdate?()
    }

    private func write(_ s: String) {
        try? FileManager.default.createDirectory(at: claudeUsageCache.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        try? s.data(using: .utf8)?.write(to: claudeUsageCache, options: .atomic)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        let path = webView.url?.path ?? ""
        if path.hasPrefix("/login") || path.hasPrefix("/magic-link") {
            write(#"{"needs_login":true}"#)
            onUpdate?()
            return
        }
        Task { await fetch() }
    }

    // MARK: 登录窗口（由你自己在 claude.ai 页面里登录）

    func showLogin() {
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 720),
                             styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
            w.title = "登录 Claude 以在小组件中显示用量"
            w.isReleasedWhenClosed = false
            w.delegate = self
            w.contentView = web
            w.center()
            window = w
        }
        loginShown = true
        if web.url == nil || web.url?.path.hasPrefix("/settings") == true {
            web.load(URLRequest(url: URL(string: "https://claude.ai/login")!))
        }
        window?.showOnCurrentSpace()
    }

    /// 一键配置里跳过时用
    func hideLogin() { if loginShown { window?.close() } }

    private func closeLogin() {
        loginShown = false
        window?.orderOut(nil)
        web.load(URLRequest(url: URL(string: "https://claude.ai/settings/usage")!))
    }

    // Google / Apple 登录会打开弹出窗口：给它一个真正的窗口，登录完成后它会自己关闭
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        let child = WKWebView(frame: NSRect(x: 0, y: 0, width: 500, height: 640), configuration: configuration)
        child.customUserAgent = web.customUserAgent
        child.uiDelegate = self
        let w = NSWindow(contentRect: child.frame, styleMask: [.titled, .closable, .resizable],
                         backing: .buffered, defer: false)
        w.title = "登录"
        w.isReleasedWhenClosed = false
        w.contentView = child
        if let parent = window { w.setFrameTopLeftPoint(NSPoint(x: parent.frame.minX + 40, y: parent.frame.maxY - 40)) } else { w.center() }
        w.makeKeyAndOrderFront(nil)
        popups[child] = w
        return child
    }

    func webViewDidClose(_ webView: WKWebView) {
        if let w = popups.removeValue(forKey: webView) { w.orderOut(nil) }
        Task { try? await Task.sleep(for: .seconds(1)); await fetch() }
    }

    func windowWillClose(_ notification: Notification) {
        loginShown = false
        Task { await fetch() }
    }
}
