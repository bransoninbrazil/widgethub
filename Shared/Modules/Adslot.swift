// Adslot 广告模块 1.2.2（Mac 原生，SwiftUI）—— 每个 CreaDuck 联网软件和桌面组件出厂都装
// 规范见 creaduck-api/广告模块-规范.md；与 JS 版 adslot.js 行为一致。
//
// 总开关是本机文件 ~/Library/Application Support/CreaDuck/ads.json（CREADUCK-API 从 /v1/apps 的 ads 字段原样写入，做法同 updates.json）。
// 没有文件、读不出、或 enabled 不是 true：AdSlotView 什么都不画（EmptyView，高度 0），不拉配置、不请求广告、不上报，一个请求都不发。
// 打开后才访问 ads.gitmefive.com，并且只有「全平台 + 本软件 + 本广告位」三层都开、用户不是订阅用户时才显示。
// 模块自己盯这个文件（文件变化 + 每 2 秒 + 软件激活时读），软件开着也生效：改成关时正在显示的广告立刻收起，停止请求和上报。
//
// 接入（applicationDidFinishLaunching 里）：
//   Adslot.start(app: Bundle.main.bundleIdentifier!, version: "1.0.3",
//                isSubscriber: { CreaDuckKit.account?.subscription?.active == true },   // 订阅用户完全免广告
//                isBusy: { Recorder.shared.isRecording })                              // 录音 / 打字 / 演示时不出弹窗
// 放广告位（SwiftUI）：
//   AdSlotView(id: "settings.banner", kind: .banner(.small))
//   AdSlotView(id: "widget.footer", kind: .native(.compact))       // 桌面组件底部的一行小条
// 界面是 WKWebView 里的网页（用 JS 版）：见 README「WKWebView」一节，Swift 只负责把 Adslot.switchJSON 转给页面。
// Info.plist：<key>CreaDuckAdslot</key><string>1.2.2</string>
#if canImport(SwiftUI) && canImport(AppKit)
import AppKit
import SwiftUI

// MARK: - 广告位类型和尺寸（pt），提交物料是 @2x 像素

public enum AdKind: Hashable, Sendable {
    public enum Banner: String, Sendable { case large, small, rect }
    public enum Popup: String, Sendable { case landscape, portrait }
    public enum Native: String, Sendable { case std, compact }

    case banner(Banner)
    case bottomBar
    case popup(Popup)
    case native(Native)
    case splash                     // 预留，暂不做：后台必须单独 allowReserved 才会出现

    public var code: String {
        switch self {
        case .banner: "banner"; case .bottomBar: "bottom_bar"; case .popup: "popup"
        case .native: "native"; case .splash: "splash"
        }
    }
    public var sizeCode: String {
        switch self {
        case .banner(let b): b.rawValue; case .popup(let p): p.rawValue
        case .native(let n): n.rawValue; case .bottomBar, .splash: "std"
        }
    }
    public var size: CGSize {
        switch self {
        case .banner(.large): CGSize(width: 728, height: 90)
        case .banner(.small): CGSize(width: 468, height: 60)
        case .banner(.rect): CGSize(width: 300, height: 250)
        case .bottomBar: CGSize(width: 640, height: 56)
        case .popup(.landscape): CGSize(width: 480, height: 320)
        case .popup(.portrait): CGSize(width: 360, height: 480)
        case .native(.std): CGSize(width: 0, height: 52)   // 图标 40 + 上下内边距各 6
        case .native(.compact): CGSize(width: 0, height: 22)
        case .splash: CGSize(width: 1440, height: 900)
        }
    }
    public var closable: Bool { switch self { case .bottomBar, .popup, .splash: true; default: false } }
    var reserved: Bool { if case .splash = self { true } else { false } }
    var defaultDailyCap: Int { switch self { case .bottomBar: 3; case .popup, .splash: 1; default: 0 } }
}

// MARK: - 写死的规则（后台改不了）

public enum AdRules {
    public static let popupStartupGuard: TimeInterval = 60
    public static let loadTimeout: TimeInterval = 2
    public static let viewableRatio: Double = 0.5
    public static let viewableDuration: TimeInterval = 1
    public static let minClick: TimeInterval = 0.3
    public static let flushInterval: TimeInterval = 30
    public static let queueMaxAge: TimeInterval = 7 * 86400
    public static let queueMax = 500
    public static let configTTL: TimeInterval = 6 * 3600
}

// MARK: - 配置和广告

public struct AdConfig: Codable, Sendable {
    public struct Slot: Codable, Sendable { public var enabled: Bool?; public var cap: Int?; public var allowReserved: Bool? }
    public struct App: Codable, Sendable { public var enabled: Bool?; public var slots: [String: Slot]? }
    public var enabled: Bool?
    public var endpoint: String?
    public var app: App?
    public var apps: [String: App]?
    public init(enabled: Bool? = false, endpoint: String? = nil, app: App? = nil, apps: [String: App]? = nil) {
        self.enabled = enabled; self.endpoint = endpoint; self.app = app; self.apps = apps
    }
}

public struct Ad: Codable, Sendable, Equatable {
    public var token: String
    public var image: String?
    public var video: String?
    public var title: String?
    public var desc: String?
    public var url: String?
}

struct AdEvent: Codable, Sendable {
    var token: String, event: String, ts: Double, app: String, app_version: String, device_id: String
    var slot: String?, kind: String?, dwell_ms: Int?, visible_ratio: Double?, close_reason: String?, progress: String?
}

// MARK: - 模块本体

@MainActor
public enum Adslot {
    public static let version = "1.2.2"
    public static var endpoint = "https://ads.gitmefive.com"

    static var app = ""
    static var appVersion = ""
    static var isSubscriber: () -> Bool = { false }
    static var isBusy: () -> Bool = { false }
    static var sign: () -> [String: String] = { [:] }
    static var openURL: (URL) -> Void = { NSWorkspace.shared.open($0) }
    static var now: () -> Date = Date.init
    static var startedAt = Date.distantPast
    static var started = false
    static var config: AdConfig?
    static var configAt = Date.distantPast
    static var queue: [AdEvent] = []
    static var dismissed: Set<String> = []
    static var timer: Timer?
    /// 存储：默认用本软件自己的 UserDefaults（设备 ID、频次、队列都只属于这个软件）。测试时可以换成别的。
    public static var defaults: UserDefaults = .standard
    static var session: URLSession = .shared
    /// 每记一条事件回调一次（测试用）
    static var onEvent: ((AdEvent) -> Void)?

    /// 总开关文件。测试时可以换路径（在 start 之前设）
    public static var switchFile = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/CreaDuck/ads.json")
    /// 当前总开关（ads.json 的内容）；nil = 没有文件或读不出 = 关
    public private(set) static var switchConfig: AdConfig?
    /// ads.json 的内容，已校验是 JSON 对象，可直接拼进 JS（WKWebView 转给页面用）；没有文件为 "null"
    public private(set) static var switchJSON = "null"
    static var switchRaw: Data?
    static var switchTimer: Timer?
    static var configTask: Task<AdConfig?, Never>?
    static var gen = 0

    /// 宿主自己给开关（测试用，或宿主已经读了文件）。设了以后不再读 ads.json；设回 nil 恢复读文件。
    public static var hostConfig: AdConfig? { didSet { if started { applyCurrentSwitch() } } }
    /// 已不用：开关只看 ads.json。保留是为了旧代码还能编译
    @available(*, deprecated, message: "开关改为读 ads.json，remote 不再起作用")
    public static var remote: Bool { get { isOn } set {} }
    /// 广告位要重新判断（开关、配置、订阅变了）
    public static let changed = Notification.Name("com.creaduck.adslot.changed")
    /// 总开关文件变了（WKWebView 宿主收到后把 switchJSON 转给页面）
    public static let switchChanged = Notification.Name("com.creaduck.adslot.switchChanged")

    public static func start(app: String, version: String,
                             isSubscriber: @escaping () -> Bool = { false },
                             isBusy: @escaping () -> Bool = { false },
                             sign: @escaping () -> [String: String] = { [:] },
                             remote: Bool = false,                       // 已不用，保留兼容
                             defaults customDefaults: UserDefaults? = nil) {
        self.app = app; self.appVersion = version
        if let customDefaults { self.defaults = customDefaults }
        self.isSubscriber = isSubscriber; self.isBusy = isBusy; self.sign = sign
        startedAt = now()
        queue = (try? JSONDecoder().decode([AdEvent].self, from: self.defaults.data(forKey: k("queue")) ?? Data())) ?? []
        config = nil; configAt = .distantPast
        guard !started else { applyCurrentSwitch(); return }
        started = true
        timer = Timer.scheduledTimer(withTimeInterval: AdRules.flushInterval, repeats: true) { _ in
            MainActor.assumeIsolated { periodic() }
        }
        switchTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { _ in
            MainActor.assumeIsolated { loadSwitch() }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { loadSwitch() }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            // 退出时来不及等网络：只把队列存好，下次启动（开关开着时）在 loadSwitch 里补发
            MainActor.assumeIsolated { NotificationCenter.default.post(name: quitting, object: nil); saveQueue() }
        }
        applyCurrentSwitch()
    }
    static func applyCurrentSwitch() { if let h = hostConfig { applySwitch(h, raw: nil) } else { loadSwitch(force: true) } }

    /// 每 30 秒：开着时上报；长期开着的软件每 6 小时更新一次广告位配置
    static func periodic() {
        guard isOn else { return }
        if !queue.isEmpty { Task { await flush() } }
        if switchConfig?.app == nil, switchConfig?.apps == nil, now().timeIntervalSince(configAt) >= AdRules.configTTL {
            Task { await refreshConfig(force: true); refresh() }
        }
    }

    // MARK: 总开关（ads.json）

    static var isOn: Bool { switchConfig?.enabled == true }

    /// 读一次 ads.json，内容变了就生效。启动、每 2 秒、软件激活时自动调用。
    public static func loadSwitch(force: Bool = false) {
        guard hostConfig == nil else { return }
        let d = try? Data(contentsOf: switchFile)
        guard force || d != switchRaw else { return }
        var cfg: AdConfig?
        if let d, (try? JSONSerialization.jsonObject(with: d)) is [String: Any] { cfg = try? JSONDecoder().decode(AdConfig.self, from: d) }
        applySwitch(cfg, raw: cfg == nil ? nil : d)
        switchRaw = d
    }

    static func applySwitch(_ cfg: AdConfig?, raw: Data?) {
        switchConfig = cfg
        if let raw, let obj = try? JSONSerialization.jsonObject(with: raw), let js = try? JSONSerialization.data(withJSONObject: obj),
           let str = String(data: js, encoding: .utf8) { switchJSON = str }
        else if let cfg, let js = try? JSONEncoder().encode(cfg), let str = String(data: js, encoding: .utf8) { switchJSON = str }
        else { switchJSON = "null" }
        gen += 1; configTask = nil; config = nil; configAt = .distantPast
        if isOn, let c = cfg, c.app != nil || c.apps != nil { config = c; configAt = now() }   // 开关里直接带了广告位配置：立即生效
        NotificationCenter.default.post(name: switchChanged, object: nil)
        NotificationCenter.default.post(name: changed, object: nil)     // 关：各广告位立刻收起；开：重新判断
        if isOn, !queue.isEmpty { Task { await flush() } }               // 打开时补发积压的事件（含上次退出前存下的）
    }

    /// 只接受 https 的 gitmefive.com 及其子域名，返回 "https://host"；其他一律 nil
    public static func validEndpoint(_ s: String?) -> String? {
        guard let s, let u = URLComponents(string: s), u.scheme?.lowercased() == "https", u.user == nil, u.password == nil, u.port == nil,
              let h = u.host?.lowercased(), !h.isEmpty, h == "gitmefive.com" || h.hasSuffix(".gitmefive.com") else { return nil }
        return "https://" + h
    }
    static let quitting = Notification.Name("com.creaduck.adslot.quitting")

    // MARK: 存储

    struct CachedConfig: Codable { var at: Date; var cfg: AdConfig? }
    static func k(_ s: String) -> String { "\(app):\(s)" }
    static var today: String { let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; f.timeZone = TimeZone(identifier: "UTC"); return f.string(from: now()) }
    static func saveQueue() { defaults.set(try? JSONEncoder().encode(queue), forKey: k("queue")) }

    /// 匿名设备 ID：第一次运行随机生成，不用硬件序列号；可在 CREADUCK-API 设置里重置
    public static var deviceID: String {
        // 每个软件各用各的 ID（键带 bundle id，存在本软件自己的 defaults 里），不能跨软件认出同一台设备
        if let id = defaults.string(forKey: k("device")) { return id }
        let id = UUID().uuidString.lowercased(); defaults.set(id, forKey: k("device")); return id
    }
    @discardableResult public static func resetDeviceID() -> String { defaults.removeObject(forKey: k("device")); return deviceID }

    // MARK: 开关

    static func appConfig(_ c: AdConfig?) -> AdConfig.App? { c?.app ?? c?.apps?[app] }

    /// 这个广告位此刻能不能出广告。nil = 可以；否则是原因。
    public static func blockReason(slot: String, kind: AdKind) -> String? {
        guard started else { return "not_started" }
        guard isOn, config?.enabled == true else { return "global_off" }
        guard let a = appConfig(config), a.enabled == true else { return "app_off" }
        guard let s = a.slots?[slot], s.enabled == true else { return "slot_off" }
        if kind.reserved && s.allowReserved != true { return "reserved" }
        if isSubscriber() { return "subscriber" }
        if dismissed.contains(slot) { return "dismissed_this_run" }
        if case .popup = kind, now().timeIntervalSince(startedAt) < AdRules.popupStartupGuard { return "startup_guard" }
        if kind.closable && kind != .bottomBar {
            if isBusy() { return "busy" }
            if defaults.string(forKey: k("closed:\(slot)")) == today { return "closed_today" }
        }
        let cap = s.cap ?? kind.defaultDailyCap
        if cap > 0, defaults.string(forKey: k("capd:\(slot)")) == today, defaults.integer(forKey: k("capn:\(slot)")) >= cap { return "cap" }
        return nil
    }
    public static func canShow(slot: String, kind: AdKind) -> Bool { blockReason(slot: slot, kind: kind) == nil }

    /// 订阅状态、登录状态变了时调一下：订阅用户正在显示的广告会立刻收起，其余广告位重新判断
    public static func refresh() { NotificationCenter.default.post(name: changed, object: nil) }

    static func countShow(_ slot: String) {
        if defaults.string(forKey: k("capd:\(slot)")) == today { defaults.set(defaults.integer(forKey: k("capn:\(slot)")) + 1, forKey: k("capn:\(slot)")) }
        else { defaults.set(today, forKey: k("capd:\(slot)")); defaults.set(1, forKey: k("capn:\(slot)")) }
    }
    static func markClosedToday(_ slot: String) { defaults.set(today, forKey: k("closed:\(slot)")) }

    // MARK: 网络

    static var base: String { validEndpoint(switchConfig?.endpoint) ?? validEndpoint(endpoint) ?? "https://ads.gitmefive.com" }
    /// 图片、视频必须来自广告平台本身（和 endpoint 同源），这样软件只要放行这一个域名
    static func fromPlatform(_ s: String?) -> Bool {
        guard let s else { return true }
        guard let u = URLComponents(string: s), u.scheme?.lowercased() == "https", u.port == nil, u.user == nil, let h = u.host?.lowercased() else { return false }
        return "https://" + h == base
    }

    @discardableResult
    public static func refreshConfig(force: Bool = false) async -> AdConfig? {
        guard started, isOn else { config = nil; return nil }              // 关着：一个请求都不发
        if let s = switchConfig, s.app != nil || s.apps != nil { config = s; configAt = now(); return s }   // 开关文件里直接带了广告位配置
        // 6 小时内拉过就用上次的结果；拉失败（config 为 nil）也一样等 6 小时，不反复重试。开关变化会重置 configAt
        if !force, now().timeIntervalSince(configAt) < AdRules.configTTL { return config }
        if let t = configTask { return await t.value }                     // 多个广告位同时要配置时只拉一次
        let g = gen
        var c = URLComponents(string: base + "/v1/config")
        c?.queryItems = [.init(name: "app", value: app), .init(name: "v", value: appVersion), .init(name: "sdk", value: version)]
        let url = c?.url, s = session
        let t = Task<AdConfig?, Never> { @MainActor in
            var got: AdConfig?
            if let url, let (d, r) = try? await s.data(from: url), (r as? HTTPURLResponse)?.statusCode == 200 {
                got = try? JSONDecoder().decode(AdConfig.self, from: d)     // 拉不到 → 当作关
            }
            if g == gen, isOn { config = got; configAt = now() }            // 拉的过程中开关变了：结果作废
            if g == gen { configTask = nil }
            return config
        }
        configTask = t
        return await t.value
    }

    static func request(slot: String, kind: AdKind) async -> Ad? {
        guard isOn, let url = URL(string: base + "/v1/ad/request") else { return nil }
        var req = URLRequest(url: url, timeoutInterval: AdRules.loadTimeout)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        sign().forEach { req.setValue($1, forHTTPHeaderField: $0) }
        let body: [String: String] = ["app": app, "app_version": appVersion, "sdk": version, "slot": slot, "kind": kind.code,
                                      "size": kind.sizeCode, "device_id": deviceID, "lang": Locale.preferredLanguages.first ?? "",
                                      "os": "macOS \(ProcessInfo.processInfo.operatingSystemVersionString)"]
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        guard let (d, r) = try? await session.data(for: req), (r as? HTTPURLResponse)?.statusCode == 200,
              let ad = try? JSONDecoder().decode(Ad.self, from: d), !ad.token.isEmpty,
              ad.image != nil || ad.video != nil || ad.title != nil,
              fromPlatform(ad.image), fromPlatform(ad.video), isOn else { return nil }      // 素材不是平台给的：不显示
        return ad
    }

    // MARK: 监测

    @discardableResult
    static func track(_ token: String, _ event: String, slot: String, kind: AdKind, dwell: TimeInterval? = nil,
                      ratio: Double? = nil, reason: String? = nil, progress: String? = nil) -> AdEvent {
        let e = AdEvent(token: token, event: event, ts: now().timeIntervalSince1970 * 1000, app: app, app_version: appVersion,
                        device_id: deviceID, slot: slot, kind: kind.code, dwell_ms: dwell.map { Int($0 * 1000) },
                        visible_ratio: ratio, close_reason: reason, progress: progress)
        queue.append(e)
        onEvent?(e)
        if queue.count > AdRules.queueMax { queue.removeFirst(queue.count - AdRules.queueMax) }
        saveQueue()
        return e
    }

    @discardableResult
    public static func flush() async -> Bool {
        let cutoff = (now().timeIntervalSince1970 - AdRules.queueMaxAge) * 1000
        queue.removeAll { $0.ts < cutoff }
        guard !queue.isEmpty else { return true }
        guard isOn, let url = URL(string: base + "/v1/ad/events") else { return false }   // 关着不上报，事件留在本机，再打开后补发
        let batch = queue
        var req = URLRequest(url: url, timeoutInterval: 10)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        sign().forEach { req.setValue($1, forHTTPHeaderField: $0) }
        req.httpBody = try? JSONEncoder().encode(["events": batch])
        guard let (_, r) = try? await session.data(for: req), (r as? HTTPURLResponse)?.statusCode == 200 else { return false }
        let sent = Set(batch.map { "\($0.token)|\($0.event)|\($0.ts)" })
        queue.removeAll { sent.contains("\($0.token)|\($0.event)|\($0.ts)") }
        saveQueue()
        return true
    }

    static func open(_ s: String?) {
        guard let s, let u = URL(string: s), u.scheme?.lowercased() == "https" else { return }   // 落地页必须 https，默认浏览器打开
        openURL(u)
    }
}

// MARK: - 一次展示的计时器（与 JS 版 Impression 一致）

@MainActor
final class AdImpression {
    let slot: String, kind: AdKind, ad: Ad
    let shownAt: Date
    private(set) var viewable = false
    private var viewStart: Date?
    private var closed = false, clicked = false
    private var maxRatio = 0.0

    init(slot: String, kind: AdKind, ad: Ad) {
        self.slot = slot; self.kind = kind; self.ad = ad; shownAt = Adslot.now()
        Adslot.track(ad.token, "impression", slot: slot, kind: kind)
    }
    private func fire() {
        guard !closed, !viewable else { return }
        viewable = true
        Adslot.track(ad.token, "viewable", slot: slot, kind: kind, ratio: maxRatio)
    }
    /// 可见比例或前台状态变化时调用；也可以定时调用
    func visible(_ ratio: Double, foreground: Bool) {
        guard !closed, !viewable else { return }
        maxRatio = max(maxRatio, ratio)
        let ok = ratio >= AdRules.viewableRatio && foreground
        if ok {
            if let s = viewStart { if Adslot.now().timeIntervalSince(s) >= AdRules.viewableDuration { fire() } }
            else { viewStart = Adslot.now() }
        } else {
            if let s = viewStart, Adslot.now().timeIntervalSince(s) >= AdRules.viewableDuration { fire() }
            viewStart = nil
        }
    }
    func click() -> Bool {
        guard !closed, !clicked, Adslot.now().timeIntervalSince(shownAt) >= AdRules.minClick else { return false }
        clicked = true
        Adslot.track(ad.token, "click", slot: slot, kind: kind, dwell: Adslot.now().timeIntervalSince(shownAt))
        return true
    }
    func close(_ reason: String) {
        guard !closed else { return }
        if let s = viewStart, Adslot.now().timeIntervalSince(s) >= AdRules.viewableDuration { fire() }
        closed = true
        Adslot.track(ad.token, "close", slot: slot, kind: kind, dwell: Adslot.now().timeIntervalSince(shownAt), ratio: maxRatio, reason: reason)
    }
}

// MARK: - 界面

@MainActor
final class AdSlotModel: ObservableObject {
    @Published var ad: Ad?
    @Published var image: NSImage?
    var imp: AdImpression?
    let id: String, kind: AdKind
    private var tick: Timer?
    nonisolated(unsafe) private var obs: [NSObjectProtocol] = []

    init(id: String, kind: AdKind) {
        self.id = id; self.kind = kind
        obs.append(NotificationCenter.default.addObserver(forName: Adslot.changed, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reload() }
        })
        obs.append(NotificationCenter.default.addObserver(forName: Adslot.quitting, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.end("app_quit") }
        })
        // 窗口关掉：记 page_leave（窗口关闭时 SwiftUI 不一定调用 onDisappear）
        obs.append(NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { [weak self] n in
            let w = n.object as AnyObject?
            MainActor.assumeIsolated { if let self, self.imp != nil, let pw = self.probe?.window, pw === w { self.end("page_leave") } }
        })
        // 没有广告时视图是 EmptyView（不占高度、不影响宿主间距），SwiftUI 不会对它调用 onAppear。
        // 模型是 @StateObject，视图第一次进入界面时才创建，所以在这里自己触发一次（新打开的窗口、页面都能出广告）
        DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.reload() } }
    }
    deinit { obs.forEach(NotificationCenter.default.removeObserver) }

    private var loading = false
    /// 广告位在窗口里的那块视图（用来每 0.25 秒重算露出比例，滚动、遮挡都能算到）
    weak var probe: VisibilityProbe.Probe?

    func reload() {
        guard ad == nil else { if !Adslot.canShow(slot: id, kind: kind) { end("disabled") }; return }
        // 刚打开开关时还没有配置，canShow 过不了：先去拉配置，拉到后再判断
        guard !loading, Adslot.isOn, Adslot.config == nil || Adslot.canShow(slot: id, kind: kind) else { return }
        loading = true                                            // 防止 onAppear 和配置变化同时触发，出两次广告
        Task {
            defer { loading = false }
            await Adslot.refreshConfig()
            guard Adslot.canShow(slot: id, kind: kind), let ad = await Adslot.request(slot: id, kind: kind) else { return }
            var img: NSImage?
            if let s = ad.image, let u = URL(string: s) {
                var r = URLRequest(url: u, timeoutInterval: AdRules.loadTimeout); r.cachePolicy = .returnCacheDataElseLoad
                if let (d, _) = try? await Adslot.session.data(for: r) { img = NSImage(data: d) }
            }
            // 除原生文字链外都必须有图（视频广告用封面图）；加载失败或超时：不显示，不留黑块
            if img == nil, !isNative { return }
            if ad.image != nil, img == nil { return }
            guard Adslot.canShow(slot: id, kind: kind), self.ad == nil else { return }
            self.image = img; self.ad = ad
            self.imp = AdImpression(slot: id, kind: kind, ad: ad)
            Adslot.countShow(id)
            startTicking()
        }
    }
    private var isNative: Bool { if case .native = kind { true } else { false } }

    private var probeSeen = false
    private func startTicking() {
        tick?.invalidate()
        guard let imp else { return }
        probeSeen = false
        // 每 0.25 秒量一次露出比例。顺便兜底记 page_leave：窗口关掉或视图被拿掉时 onDisappear 不一定来，
        // 这里发现广告位已经离开窗口（或模型已释放）就收尾
        tick = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] tm in
            MainActor.assumeIsolated {
                guard let self, self.imp === imp else { imp.close("page_leave"); tm.invalidate(); return }
                if self.probe?.window != nil { self.probeSeen = true }
                else if self.probeSeen { self.end("page_leave"); return }
                self.measure()
            }
        }
    }
    func measure() {
        guard let imp else { return }
        let (ratio, window) = probe?.visibleRatio() ?? (0, nil)
        let fg = NSApp.isActive && (window?.occlusionState.contains(.visible) ?? false) && (window?.isVisible ?? false)
        imp.visible(ratio, foreground: fg)
    }
    func tap() { if imp?.click() == true { Adslot.open(ad?.url) } }
    func closeTapped() {
        if case .bottomBar = kind { Adslot.dismissed.insert(id) } else { Adslot.markClosedToday(id) }
        end("close_button")
    }
    func end(_ reason: String) { imp?.close(reason); imp = nil; ad = nil; image = nil; tick?.invalidate(); tick = nil }
}

/// 广告位。开关关着 / 订阅用户 / 没拿到广告时是 EmptyView，不占任何空间。
public struct AdSlotView: View {
    @StateObject private var m: AdSlotModel
    public init(id: String, kind: AdKind) { _m = StateObject(wrappedValue: AdSlotModel(id: id, kind: kind)) }

    public var body: some View {
        Group {
            if let ad = m.ad { AdContent(model: m, ad: ad) } else { EmptyView() }
        }
        .onAppear { m.reload() }
        .onDisappear { m.end("page_leave") }
    }
}

struct AdContent: View {
    @ObservedObject var model: AdSlotModel
    let ad: Ad
    var kind: AdKind { model.kind }

    var body: some View {
        ZStack(alignment: .topLeading) {
            if case .native(let n) = kind { nativeBody(n) } else { media }
            if !isNative { AdLabel().padding(4) }
            if kind.closable {
                HStack { Spacer(); Button(action: model.closeTapped) {
                    Image(systemName: "xmark").font(.system(size: 11, weight: .bold)).foregroundStyle(.white)
                        .frame(width: 24, height: 24).background(Circle().fill(.black.opacity(0.45)))
                }.buttonStyle(.plain).help("关闭广告").padding(4) }
            }
        }
        .background(VisibilityProbe { p in model.probe = p; model.measure() })
    }
    var isNative: Bool { if case .native = kind { true } else { false } }

    @ViewBuilder var media: some View {
        let s = kind.size
        Group {
            if let img = model.image { Image(nsImage: img).resizable().aspectRatio(contentMode: .fill) }
            else { Color.black }
        }
        .frame(maxWidth: s.width, minHeight: s.height, maxHeight: s.height)
        .clipped()
        .clipShape(RoundedRectangle(cornerRadius: kind == .popup(.landscape) || kind == .popup(.portrait) ? 12 : 6))
        .contentShape(Rectangle())
        .onTapGesture(perform: model.tap)
    }

    @ViewBuilder func nativeBody(_ n: AdKind.Native) -> some View {
        let icon: CGFloat = n == .compact ? 18 : 40
        HStack(spacing: n == .compact ? 6 : 10) {
            if let img = model.image { Image(nsImage: img).resizable().frame(width: icon, height: icon).clipShape(RoundedRectangle(cornerRadius: icon * 0.22)) }
            VStack(alignment: .leading, spacing: 1) {
                Text(String((ad.title ?? "").prefix(32))).font(.system(size: n == .compact ? 11 : 13, weight: .semibold)).lineLimit(1)
                if n == .std { Text(String((ad.desc ?? "").prefix(60))).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1) }
            }
            Spacer(minLength: 4)
            AdLabel(plain: true)
        }
        .padding(.horizontal, n == .compact ? 6 : 8).padding(.vertical, n == .compact ? 2 : 6)
        .contentShape(Rectangle()).onTapGesture(perform: model.tap)
    }
}

/// 「广告」标（法律要求，强制显示）
struct AdLabel: View {
    var plain = false
    var body: some View {
        Text("广告").font(.system(size: 10)).padding(.horizontal, 5).padding(.vertical, 1)
            .foregroundStyle(plain ? Color.primary : .white)
            .background(RoundedRectangle(cornerRadius: 4).fill(plain ? Color.gray.opacity(0.25) : Color.black.opacity(0.45)))
            .allowsHitTesting(false)
    }
}

/// 算广告在窗口里露出多少（0~1）
struct VisibilityProbe: NSViewRepresentable {
    let attach: (Probe) -> Void
    func makeNSView(context: Context) -> Probe { let p = Probe(); attach(p); return p }
    func updateNSView(_ v: Probe, context: Context) { attach(v) }
    final class Probe: NSView {
        func visibleRatio() -> (Double, NSWindow?) {
            guard let w = window, let content = w.contentView, !isHiddenOrHasHiddenAncestor,
                  bounds.width > 0, bounds.height > 0 else { return (0, window) }
            let r = convert(visibleRect, to: content).intersection(content.bounds)
            let ratio = r.isNull ? 0 : Double(r.width * r.height / (bounds.width * bounds.height))
            return (min(max(ratio, 0), 1), w)
        }
    }
}

// MARK: - 底部横幅、弹窗（挂在窗口根视图上）

public extension View {
    /// 底部可关横幅：贴窗口底部居中，640×56
    func adBottomBar(id: String) -> some View {
        overlay(alignment: .bottom) { AdSlotView(id: id, kind: .bottomBar).shadow(color: .black.opacity(0.12), radius: 6, y: -2) }
    }
    /// 弹窗：窗口中央 + 半透明遮罩
    func adPopup(id: String, size: AdKind.Popup = .landscape) -> some View {
        overlay { AdPopupHost(id: id, kind: .popup(size)) }
    }
}

struct AdPopupHost: View {
    @StateObject private var m: AdSlotModel
    init(id: String, kind: AdKind) { _m = StateObject(wrappedValue: AdSlotModel(id: id, kind: kind)) }
    var body: some View {
        ZStack {
            if let ad = m.ad {
                Color.black.opacity(0.35).ignoresSafeArea()
                AdContent(model: m, ad: ad).shadow(color: .black.opacity(0.3), radius: 20, y: 8)
            }
        }
        .onAppear {
            // 启动 60 秒保护期过后再试一次
            m.reload()
            DispatchQueue.main.asyncAfter(deadline: .now() + AdRules.popupStartupGuard + 1) { m.reload() }
        }
    }
}
#endif
