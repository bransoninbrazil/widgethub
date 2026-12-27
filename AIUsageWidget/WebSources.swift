// 需要登录网页才能看到用量的服务：火山方舟（Agent/Coding Plan 订阅用量）、DeepSeek（账户余额）
// 做法：小组件内置隐藏网页，你登录一次；之后每 5 分钟打开同一页面、读取页面上显示的数字
import AppKit
import SwiftUI
import WebKit

let sourceCacheDir = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Library/Application Support/AIUsageWidget")

func sourceCache(_ id: String) -> URL { sourceCacheDir.appendingPathComponent("\(id).json") }

@MainActor
final class ScrapeSource: NSObject, WKNavigationDelegate, WKUIDelegate, NSWindowDelegate {
    let id: String
    let title: String
    private let defaultURL: URL
    private let extractJS: String
    private let web: WKWebView
    private var window: NSWindow?
    private var popups: [WKWebView: NSWindow] = [:]
    private var pollTimer: Timer?
    private var refreshTimer: Timer?
    private var windowShown = false
    private var autoClose = false
    private var ticks = 0
    var onUpdate: (() -> Void)?

    var cacheURL: URL { sourceCache(id) }
    /// 你登录后实际看到数据的页面，会记住，下次直接打开
    private var dataURL: URL {
        get { UserDefaults.standard.url(forKey: "dataURL.\(id)") ?? defaultURL }
        set { UserDefaults.standard.set(newValue, forKey: "dataURL.\(id)") }
    }

    init(id: String, title: String, url: String, extractJS: String) {
        self.id = id
        self.title = title
        self.defaultURL = URL(string: url)!
        self.extractJS = extractJS
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .default()
        web = WKWebView(frame: NSRect(x: 0, y: 0, width: 1100, height: 760), configuration: cfg)
        web.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15"
        super.init()
        web.navigationDelegate = self
        web.uiDelegate = self
    }

    func start() {
        // 排查用：收到通知时记录当前页面地址和页面文字开头
        DistributedNotificationCenter.default().addObserver(forName: .init("local.aiusagewidget.dump"),
                                                            object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.dump() }
        }
        reload()
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { if self?.windowShown == false { self?.reload() } }
        }
    }

    func reload() { web.load(URLRequest(url: dataURL)) }

    /// 有些网站的登录只放在“会话 Cookie”里，应用一退出就丢；把本站的会话 Cookie 改成 30 天有效，重启后仍保持登录
    func persistSessionCookies() {
        let host = defaultURL.host ?? ""
        let site = host.split(separator: ".").suffix(2).joined(separator: ".")   // volcengine.com / deepseek.com
        let store = web.configuration.websiteDataStore.httpCookieStore
        store.getAllCookies { cookies in
            for c in cookies where c.isSessionOnly && c.domain.hasSuffix(site) {
                var p = c.properties ?? [:]
                p[.expires] = Date().addingTimeInterval(30 * 86400)
                p.removeValue(forKey: .discard)
                p.removeValue(forKey: HTTPCookiePropertyKey("Discard"))
                if let n = HTTPCookie(properties: p) { store.setCookie(n) }
            }
        }
    }

    // MARK: 读取页面

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if !isLoginPage { persistSessionCookies() }
        if isLoginPage { write(["needs_login": true]); onUpdate?() }
        startPolling(seconds: windowShown ? 3600 : 25)
    }

    private var isLoginPage: Bool {
        let u = (web.url?.absoluteString ?? "").lowercased()
        return u.contains("login") || u.contains("sign_in") || u.contains("signin") || u.contains("passport")
    }

    /// 单页应用的数据是异步加载的，隔一会儿看一次页面
    private func startPolling(seconds: TimeInterval) {
        pollTimer?.invalidate()
        let deadline = Date().addingTimeInterval(seconds)
        pollTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] t in
            MainActor.assumeIsolated {
                guard let self else { t.invalidate(); return }
                if Date() > deadline { t.invalidate(); return }
                self.ticks += 1
                if self.windowShown && self.ticks % 13 == 0 { self.persistSessionCookies() }
                Task { if await self.extract() { t.invalidate() } }
            }
        }
    }

    private func extract() async -> Bool {
        guard let s = try? await web.evaluateJavaScript(extractJS) as? String,
              let d = s.data(using: .utf8),
              var j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return false }
        j["updated_at"] = Date().timeIntervalSince1970
        write(j)
        persistSessionCookies()
        if let u = web.url { dataURL = u }
        onUpdate?()
        if windowShown && autoClose {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { self.window?.close() }
        }
        return true
    }

    func dump() {
        Task {
            let text = (try? await web.evaluateJavaScript("document.body ? document.body.innerText.slice(0, 2500) : ''") as? String) ?? "<no text>"
            let links = (try? await web.evaluateJavaScript("[...document.querySelectorAll('a[href]')].map(a => a.innerText.trim().slice(0,30) + ' => ' + a.href).filter(s => /plan|subscri|coding|订阅/i.test(s)).slice(0,30).join('\\n')") as? String) ?? ""
            let s = "URL: \(web.url?.absoluteString ?? "nil")\nwindowShown: \(windowShown)\nLINKS:\n\(links)\n----\n\(text)"
            try? s.write(to: sourceCacheDir.appendingPathComponent("\(id)-debug.txt"), atomically: true, encoding: .utf8)
        }
    }

    private func write(_ j: [String: Any]) {
        try? FileManager.default.createDirectory(at: sourceCacheDir, withIntermediateDirectories: true)
        if let d = try? JSONSerialization.data(withJSONObject: j) { try? d.write(to: cacheURL, options: .atomic) }
    }

    // MARK: 登录窗口

    func showWindow(autoClose: Bool = true) {
        dlog("showWindow \(id)")
        self.autoClose = autoClose
        if window == nil {
            let w = NSWindow(contentRect: web.frame, styleMask: [.titled, .closable, .resizable, .miniaturizable],
                             backing: .buffered, defer: false)
            w.title = "\(title)：登录并打开显示用量的页面，读取到数字后窗口会自动关闭"
            w.isReleasedWhenClosed = false
            w.delegate = self
            w.contentView = web
            w.center()
            window = w
        }
        windowShown = true
        window?.showOnCurrentSpace()
        if web.url == nil { reload() }
        startPolling(seconds: 3600)
    }

    func hideWindow() { if windowShown { window?.close() } }

    func windowWillClose(_ notification: Notification) {
        persistSessionCookies()
        windowShown = false
        pollTimer?.invalidate()
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        let child = WKWebView(frame: NSRect(x: 0, y: 0, width: 520, height: 680), configuration: configuration)
        child.customUserAgent = web.customUserAgent
        child.uiDelegate = self
        let w = NSWindow(contentRect: child.frame, styleMask: [.titled, .closable, .resizable],
                         backing: .buffered, defer: false)
        w.title = "登录"
        w.isReleasedWhenClosed = false
        w.contentView = child
        w.center()
        w.makeKeyAndOrderFront(nil)
        popups[child] = w
        return child
    }

    func webViewDidClose(_ webView: WKWebView) {
        if let w = popups.removeValue(forKey: webView) { w.orderOut(nil) }
    }
}

// MARK: - 两个服务的页面读取规则（读的是页面上显示的文字）

@MainActor
enum Sources {
    static let volc = ScrapeSource(
        id: "volc", title: "火山方舟",
        url: "https://console.volcengine.com/ark/region:cn-beijing/subscription/agent-plan",
        extractJS: #"""
        (() => {
          const t = document.body ? document.body.innerText : '';
          if (!/近\s*5\s*小时用量|近一周用量|近一月用量/.test(t)) return null;
          const plan = (t.match(/((?:Agent|Coding)\s*Plan[^\n]*?)\s*套餐/) || [])[1] || null;
          const sec = (re) => {
            const m = t.match(re); if (!m) return null;
            const s = t.slice(m.index, m.index + 200);
            const p = s.match(/已使用\s*([\d.]+)\s*%/);
            if (!p) return null;
            const r = s.match(/((?:\d+\s*天)?\s*(?:\d+\s*小时)?\s*(?:\d+\s*分(?:钟)?)?)\s*后重置/);
            const u = s.match(/([\d.,]+\s*万?)\s*\/\s*([\d.,]+\s*万?)/);
            return { pct: parseFloat(p[1]), reset: r ? r[1].replace(/\s+/g, '') : null,
                     used: u ? u[1].replace(/\s+/g, '') : null, total: u ? u[2].replace(/\s+/g, '') : null };
          };
          const out = { plan, five_hour: sec(/近\s*5\s*小时用量/), week: sec(/近一周用量/), month: sec(/近一月用量/) };
          if (!out.five_hour && !out.week && !out.month) return null;
          // 页面刚打开时先显示 0% 占位、没有“已用 / 总量”：等数字加载出来才算读到
          if (![out.five_hour, out.week, out.month].some(x => x && x.total)) return null;
          return JSON.stringify(out);
        })()
        """#)

    static let deepseek = ScrapeSource(
        id: "deepseek", title: "DeepSeek",
        url: "https://platform.deepseek.com/usage",
        extractJS: #"""
        (() => {
          const t = document.body ? document.body.innerText : '';
          const i = t.search(/充值余额|Balance/i);
          if (i < 0) return null;
          const s = t.slice(i, i + 160);
          const cny = s.match(/[¥￥]\s*([\d,]+(?:\.\d+)?)/);
          const usd = s.match(/\$\s*([\d,]+(?:\.\d+)?)/);
          if (!cny && !usd) return null;
          let spent = null;
          const j = t.search(/累计消费金额|Total spend/i);
          if (j >= 0) { const m = t.slice(j, j + 160).match(/[¥￥]\s*([\d,]+(?:\.\d+)?)/); spent = m ? m[1] : null; }
          return JSON.stringify({ cny: cny ? cny[1] : null, usd: usd ? usd[1] : null, spent_cny: spent });
        })()
        """#)

    /// 火山引擎账户余额（套餐外按量计费用的钱），读费用中心总览页
    static let volcBalance = ScrapeSource(
        id: "volcbal", title: "火山引擎余额",
        url: "https://console.volcengine.com/finance/overview",
        extractJS: #"""
        (() => {
          const t = document.body ? document.body.innerText : '';
          const m = t.match(/(可用余额|账户余额|现金余额)\s*[¥￥]\s*(-?[\d,]+\.\d{2})/);
          if (!m) return null;
          // 页面刚打开时先显示 ¥0.00 占位；等下面的消费汇总也加载出来，才算读到真实余额
          if (!/消费汇总\s*\d{4}-\d{2}/.test(t) && parseFloat(m[2].replace(/,/g, '')) === 0) return null;
          return JSON.stringify({ balance: m[2], label: m[1] });
        })()
        """#)

    static var all: [ScrapeSource] { [volc, volcBalance, deepseek] }
}

// MARK: - 读取缓存 → 行数据

/// “4天13小时18分钟” → 秒
func parseDuration(_ s: String) -> TimeInterval? {
    var total: TimeInterval = 0
    var found = false
    for (unit, sec) in [("天", 86400.0), ("小时", 3600.0), ("分", 60.0)] {   // “分”也匹配“分钟”
        if let r = s.range(of: #"(\d+)"# + unit, options: .regularExpression) {
            let n = Double(s[r].filter(\.isNumber)) ?? 0
            total += n * sec
            found = true
        }
    }
    return found ? total : nil
}

func loadVolc() -> ToolUsage {
    var u = ToolUsage(id: "volc", name: "火山方舟", symbol: "mountain.2.fill",
                      symbolColor: Color(red: 0.2, green: 0.45, blue: 1.0))
    u.webSource = "volc"
    guard let c = readJSON(sourceCache("volc")) as? [String: Any] else {
        u.note = "点按登录火山引擎，显示订阅用量"; u.needsLogin = true; return u
    }
    if c["needs_login"] as? Bool == true { u.note = "登录已失效，点按重新登录"; u.needsLogin = true; return u }
    if let p = c["plan"] as? String {
        u.plan = p.replacingOccurrences(of: "Agent Plan", with: "").replacingOccurrences(of: "Coding Plan", with: "Coding")
            .trimmingCharacters(in: .whitespaces)
        if u.plan?.isEmpty == true { u.plan = "Agent Plan" }
    }
    let updated = (c["updated_at"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) } ?? Date()
    let windows = [("five_hour", "5 小时额度"), ("week", "周额度"), ("month", "月额度")]
        .compactMap { k, label -> (key: String, pct: Double, reset: Date?, label: String, amount: String?)? in
            guard let w = c[k] as? [String: Any], let p = (w["pct"] as? NSNumber)?.doubleValue else { return nil }
            let reset = (w["reset"] as? String).flatMap(parseDuration).map { updated.addingTimeInterval($0) }
            let amount = (w["used"] as? String).flatMap { used in (w["total"] as? String).map { "\(used)/\($0)" } }
            return (k, (reset.map { $0 < Date() } ?? false) ? 0 : p, reset, label, amount)
        }
    // 第一部分：套餐配额。进度条 = 5 小时用量；周、月额度放在第二行小字
    var extras: [String] = []
    if let main = windows.first(where: { $0.key == "five_hour" }) ?? windows.first {
        u.percent = main.pct
        u.resetsAt = main.pct > 0 ? main.reset : nil
        u.window = [main.label, main.amount].compactMap { $0 }.joined(separator: " ")
        u.updatedAt = updated
        for o in windows where o.key != main.key {
            var s = "\(o.key == "week" ? "周" : "月") \(formatPct(o.pct))"
            if o.key == "month", o.pct > 0, let r = relativeReset(o.reset) { s += "（\(r.replacingOccurrences(of: " ", with: ""))）" }
            extras.append(s)
        }
    } else {
        u.note = "暂未读到用量"
    }
    // 第二部分：账户里套餐以外的余额（按量计费用）
    if let b = readJSON(sourceCache("volcbal")) as? [String: Any], let bal = b["balance"] as? String {
        extras.append("余额 ¥\(bal)")
    }
    u.extra = extras.isEmpty ? nil : extras.joined(separator: " · ")
    return u
}

/// 0.31 → “0.3%”，61.47 → “61%”
func formatPct(_ p: Double) -> String {
    p > 0 && p < 10 ? String(format: "%.1f%%", p) : String(format: "%.0f%%", p)
}

func loadDeepSeek() -> ToolUsage {
    var u = ToolUsage(id: "deepseek", name: "DeepSeek", symbol: "fish.fill",
                      symbolColor: Color(red: 0.30, green: 0.42, blue: 1.0))
    u.webSource = "deepseek"
    u.plan = "按量"
    guard let c = readJSON(sourceCache("deepseek")) as? [String: Any] else {
        u.note = "点按登录 DeepSeek，显示余额"; u.needsLogin = true; return u
    }
    if c["needs_login"] as? Bool == true { u.note = "登录已失效，点按重新登录"; u.needsLogin = true; return u }
    var parts: [String] = []
    if let cny = c["cny"] as? String { parts.append("¥\(cny)") }
    if let usd = c["usd"] as? String, (Double(usd.replacingOccurrences(of: ",", with: "")) ?? 0) > 0 { parts.append("$\(usd)") }
    u.amount = parts.isEmpty ? nil : parts.joined(separator: " + ")
    u.window = ["余额", (c["spent_cny"] as? String).map { "累计消费 ¥\($0)" }].compactMap { $0 }.joined(separator: " · ")
    u.updatedAt = (c["updated_at"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) }
    if u.amount == nil { u.note = "暂未读到余额" }
    return u
}
