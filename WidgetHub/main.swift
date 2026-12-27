// 桌面组件开关 —— 与系统“电池”小组件同尺寸，统一启动 / 关闭 Claude 做的桌面组件
//   ⏻ 总开关：只管收起全部组件（开关本身保留），再点一次按设置重新显示
//   右上角两个图标：气泡框（一个个显示或隐藏组件）、设置（决定哪些组件放进气泡框）
//   设置与开关状态会记住，下次开机按上次的样子显示
import AppKit
import SwiftUI

// MARK: - 组件清单（BasePack.json，和编译脚本用同一份）

struct WidgetApp: Identifiable, Decodable {
    let id: String
    let name: String
    let symbol: String
    let summary: String
    let bundleID: String
    let app: String
    let editNotification: String?
    /// 设置里那个按钮叫什么，没写就叫「编辑」
    var editTitle: String?
    /// 有「一键配置」的组件才有
    var setupNotification: String?
    /// 另外安装的组件才有；自带的都装在 WidgetHub 内部，对外只有一个软件
    var external: URL?
    /// 自带那份的版本。沿用旧编译的组件，版本可能比 WidgetHub 低
    var version: String {
        let plist = url.appendingPathComponent("Contents/Info.plist")
        return (NSDictionary(contentsOf: plist)?["CFBundleShortVersionString"] as? String) ?? "0"
    }
    var url: URL { external ?? Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/\(app).app") }

    /// 正在运行的这个组件。另外安装的还要核对位置，免得按标识误关了别的软件
    var instances: [NSRunningApplication] {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .filter { external == nil || $0.bundleURL?.resolvingSymlinksInPath().path == external?.path }
    }
}

extension WidgetApp {
    init(_ x: ExtraWidget) {
        self.init(id: x.id, name: x.name, symbol: "puzzlepiece.extension", summary: x.summary, bundleID: x.id,
                  app: x.url.deletingPathExtension().lastPathComponent, editNotification: x.editNotification, editTitle: x.editTitle, external: x.url)
    }
}

struct WidgetPack: Decodable {
    let name: String
    let widgets: [WidgetApp]
}

let pack: WidgetPack = {
    guard let url = Bundle.main.url(forResource: "BasePack", withExtension: "json"),
          let data = try? Data(contentsOf: url),
          let p = try? JSONDecoder().decode(WidgetPack.self, from: data) else {
        fatalError("WidgetHub 安装不完整：读不到组件清单")
    }
    return p
}()
var catalog: [WidgetApp] { pack.widgets }

/// 余额组件和 CREADUCK-API 共用「是否显示」这个设置（hub.json 的 showWidget），两边改哪边都算
enum BalanceSetting {
    private static let file = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/CreaDuck/hub.json")
    private static func read() -> [String: Any] {
        (try? Data(contentsOf: file)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
    }
    /// nil = 没装过 CREADUCK-API，也没改过
    static var show: Bool? { read()["showWidget"] as? Bool }
    static func set(_ on: Bool) {
        var j = read()
        // 文件在但读不懂时不覆盖，免得弄丢 CREADUCK-API 的其他设置
        if j.isEmpty && FileManager.default.fileExists(atPath: file.path) { return }
        j["showWidget"] = on
        guard let d = try? JSONSerialization.data(withJSONObject: j, options: [.prettyPrinted, .sortedKeys]) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? d.write(to: file, options: .atomic)
        DistributedNotificationCenter.default().postNotificationName(.init("com.creaduck.api.hub"), object: nil, deliverImmediately: true)
    }
}

// MARK: - 状态

@MainActor
final class Hub: ObservableObject {
    private let d = UserDefaults.standard

    @Published var masterOn: Bool { didSet { d.set(masterOn, forKey: "masterOn") } }
    /// 在气泡框里点亮的，也就是要显示在桌面上的。一定都在 opened 里
    @Published var enabled: Set<String> { didSet { d.set(Array(enabled), forKey: "enabled") } }
    /// 在设置里打开的，会出现在气泡框里
    @Published private(set) var opened: Set<String> { didSet { d.set(Array(opened), forKey: "opened") } }
    @Published var running: Set<String> = []
    @Published private(set) var extras: [ExtraWidget] = []
    /// 用户同意使用的另装组件：标识 → 同意时的内容指纹
    @Published private var approved: [String: String] { didSet { d.set(approved, forKey: "approvedWidgets") } }
    @Published private(set) var launchProblem: [String: String] = [:]
    /// 商城里的版本
    @Published private(set) var store: [String: String] = [:]

    let places: Extras.Places
    private var timer: Timer?
    private var ready = false
    private var scanning = false
    private var lastStamp: [String]?
    private var retries = 0

    /// 自带的，加上已经同意使用的。自带组件有单独下载的新版时用新版
    var widgets: [WidgetApp] {
        let ok = extras.filter(isApproved)
        return catalog.map { w in
            guard let x = ok.first(where: { $0.id == w.bundleID }) else { return w }
            var new = w
            new.external = x.url
            return new
        } + ok.filter { !isBase($0) }.map(WidgetApp.init)
    }
    func isBase(_ x: ExtraWidget) -> Bool { catalog.contains { $0.bundleID == x.id } }
    /// 设置里另外占一行的：等确认的在最前面单列，已经换成新版的自带组件不重复列
    var listedExtras: [ExtraWidget] { extras.filter { !waiting.contains($0) && !(isBase($0) && isApproved($0)) } }
    var tray: [WidgetApp] { widgets.filter { opened.contains($0.id) } }
    /// 商城里有更高的版本。已经下载好、只等确认的不算
    func update(_ w: WidgetApp) -> String? {
        guard let v = store[w.bundleID], !waiting.contains(where: { $0.id == w.bundleID }),
              WidgetHubInduction.newer(v, than: w.version) else { return nil }
        return v
    }
    var waiting: [ExtraWidget] { extras.filter { $0.fingerprint != nil && !isApproved($0) } }

    init(places: Extras.Places = .standard) {
        self.places = places
        approved = d.dictionary(forKey: "approvedWidgets") as? [String: String] ?? [:]
        masterOn = d.object(forKey: "masterOn") as? Bool ?? true
        // 全新安装：桌面上只有开关，组件由用户在设置里一个个打开
        let fresh = d.object(forKey: "known") == nil && d.object(forKey: "enabled") == nil
        if fresh {
            for k in ["enabled", "opened"] { d.set([String](), forKey: k) }
            d.set(catalog.map(\.id), forKey: "known")
            d.set(true, forKey: "tasksFirstOn")
        }
        var on = Set(d.stringArray(forKey: "enabled") ?? catalog.map(\.id))
        // 新加入清单的组件默认打开（之前见过、被你关掉的保持关闭）
        let known = Set(d.stringArray(forKey: "known") ?? ["storage", "aiusage"])
        // 第一次用这个版本时全部放进气泡框，之前关掉的只是不点亮
        var open = Set(d.stringArray(forKey: "opened") ?? catalog.map(\.id))
        for w in catalog where !known.contains(w.id) { on.insert(w.id); open.insert(w.id) }
        d.set(catalog.map(\.id), forKey: "known")
        // 任务监测第一次安装时没存下“已打开”，补一次；之后以你的勾选为准
        if !d.bool(forKey: "tasksFirstOn") { on.insert("tasks"); d.set(true, forKey: "tasksFirstOn") }
        // init 里赋值不会触发 didSet，要自己存，否则新组件下次启动会被当成关闭
        on.formIntersection(open)
        d.set(Array(on), forKey: "enabled")
        d.set(Array(open), forKey: "opened")
        enabled = on
        opened = open
        syncBalance()
        // 旧版的组件要先退干净，再打开新版的
        if Handover.run() {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { self.begin() }
        } else {
            begin()
        }
        pollRunning()
        DistributedNotificationCenter.default().addObserver(forName: WidgetHubInduction.arrived, object: nil, queue: .main) { [weak self] n in
            let id = n.object as? String
            MainActor.assumeIsolated { if let id { self?.welcome(id) } }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.pollRunning() }
        }
    }

    private func begin() {
        ready = true
        try? FileManager.default.createDirectory(at: places.folder, withIntermediateDirectories: true)
        applyAll()
    }

    // MARK: 另外安装的组件

    func isApproved(_ x: ExtraWidget) -> Bool { x.fingerprint != nil && approved[x.id] == x.fingerprint }
    /// 同意过，但内容变了
    func changed(_ x: ExtraWidget) -> Bool { approved[x.id] != nil && !isApproved(x) }

    /// 有组件单独打开了：用过的直接收进来；新的打开设置，让用户确认
    var askToConfirm: () -> Void = {}
    private var launchedAt: [String: Date] = [:]
    private func welcome(_ id: String, tries: Int = 5) {
        rescan()
        if let w = widgets.first(where: { $0.bundleID == id }) {
            // WidgetHub 自己刚打开的也会来说一声，不能因此把用户随后关掉的又打开
            let mine = launchedAt[w.id].map { Date().timeIntervalSince($0) < 5 } ?? false
            if !mine && !enabled.contains(w.id) { setOpened(w, true) }
        } else if waiting.contains(where: { $0.id == id }) {
            askToConfirm()
        } else if tries > 0 {     // 还在验签名
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.welcome(id, tries: tries - 1) }
        }
    }

    /// 用户点头之后才调用
    func approve(_ x: ExtraWidget) {
        guard let f = x.fingerprint else { return }
        let before = widgets
        approved[x.id] = f
        // 自带组件换新版：开着还是关着保持原样
        if isBase(x) { replace(before) } else { setOpened(WidgetApp(x), true) }
    }

    /// 被拿走、内容变了或换了版本的先退出，等它退干净再开新的
    private func replace(_ before: [WidgetApp]) {
        let now = widgets
        let gone = before.filter { w in now.first { $0.id == w.id }?.url != w.url }
        gone.forEach(quit)
        if gone.isEmpty { applyAll() } else { DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { self.applyAll() } }
    }

    /// 设置里的「打开」：放进气泡框，并且默认就显示；关掉则从气泡框和桌面上都拿走
    func setOpened(_ w: WidgetApp, _ on: Bool) {
        if on { opened.insert(w.id); enabled.insert(w.id) } else { opened.remove(w.id); enabled.remove(w.id) }
        if w.id == "balance" { BalanceSetting.set(on) }
        if on && !masterOn { masterOn = true }
        applyAll()
    }

    /// 文件夹或登记有变化才重新检查。验签名较慢，放到后台
    func rescan() {
        guard !scanning else { return }
        let stamp = Extras.stamp(places)
        if stamp != lastStamp {
            lastStamp = stamp
            retries = 15
        } else {
            // 可能还没复制完，再看 30 秒
            guard retries > 0, extras.contains(where: { $0.fingerprint == nil }) else { return }
            retries -= 1
        }
        scanning = true
        let places = places, reserved: Set = ["local.widgethub", Companion.bundleID]
        let base = Dictionary(uniqueKeysWithValues: catalog.map { ($0.bundleID, places.baseVersion ?? $0.version) })
        Task {
            let found = await Task.detached(priority: .utility) { Extras.scan(places, reserved: reserved, base: base) }.value
            scanning = false
            guard found != extras else { return }
            let before = widgets
            extras = found
            replace(before)
        }
    }

    func openFolder() {
        try? FileManager.default.createDirectory(at: places.folder, withIntermediateDirectories: true)
        NSWorkspace.shared.open(places.folder)
    }

    /// 跟随 hub.json 里的开关（可能在 CREADUCK-API 或组件右键菜单里改过）
    private func syncBalance() {
        guard let show = BalanceSetting.show, show != enabled.contains("balance") else { return }
        if show { opened.insert("balance"); enabled.insert("balance") } else { enabled.remove("balance") }
    }

    func pollRunning() {
        syncBalance()
        rescan()
        if let f = places.updates {
            let new = WidgetHubInduction.storeVersions(f)
            if new != store { store = new }
        }
        // CREADUCK-API 也带着同一个余额组件，开机时可能两边各开一个，留它那个
        let balance = NSRunningApplication.runningApplications(withBundleIdentifier: "com.creaduck.widget")
        if balance.count > 1, let own = balance.first(where: { b in [Bundle.main.bundlePath, places.folder.path].contains { b.bundleURL?.path.hasPrefix($0 + "/") == true } }) {
            own.terminate()
        }
        running = Set(widgets.filter { !$0.instances.isEmpty }.map(\.id))
    }

    func launch(_ w: WidgetApp) {
        guard FileManager.default.fileExists(atPath: w.url.path) else { return }
        launchProblem[w.id] = nil
        launchedAt[w.id] = Date()
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.activates = false
        cfg.addsToRecentItems = false
        NSWorkspace.shared.openApplication(at: w.url, configuration: cfg) { _, error in
            let problem = error?.localizedDescription
            Task { @MainActor in
                if let problem { self.launchProblem[w.id] = "没能打开：" + problem }
                self.pollRunning()
            }
        }
    }

    func quit(_ w: WidgetApp) {
        for app in w.instances { app.terminate() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.pollRunning() }
    }

    /// 让实际运行状态与“总开关 + 勾选”一致
    func applyAll() {
        guard ready else { return }
        var wait = 0.0
        for w in widgets {
            let want = masterOn && enabled.contains(w.id)
            let isRunning = !w.instances.isEmpty
            if want && !isRunning {
                // 错开启动，各组件依次吸附到空格，不会抢同一个位置
                DispatchQueue.main.asyncAfter(deadline: .now() + wait) {
                    guard self.masterOn, self.enabled.contains(w.id), w.instances.isEmpty,
                          self.widgets.contains(where: { $0.id == w.id }) else { return }
                    self.launch(w)
                }
                wait += 0.4
            }
            // 状态栏程序可能只是开着设置框，通知它把桌面组件也显示出来
            if want && isRunning && w.id == "menubar" { post("local.menubarwidget.show") }
            if !want && isRunning { quit(w) }
        }
    }

    func toggleMaster() {
        masterOn.toggle()
        applyAll()
    }

    /// 气泡框里点一下。全部收起时只记下来，等点开关再一起显示
    func toggle(_ w: WidgetApp) {
        if enabled.contains(w.id) { enabled.remove(w.id) } else { enabled.insert(w.id) }
        if w.id == "balance" { BalanceSetting.set(enabled.contains(w.id)) }
        applyAll()
    }

    func edit(_ w: WidgetApp) { send(w.editNotification, to: w) }
    func setup(_ w: WidgetApp) { send(w.setupNotification, to: w) }

    /// 没开着的先打开，等它启动好再通知
    private func send(_ name: String?, to w: WidgetApp) {
        guard let n = name else { return }
        guard !running.contains(w.id) else { return post(n) }
        opened.insert(w.id); enabled.insert(w.id); masterOn = true; applyAll()
        notify(n, w, tries: 20)
    }

    private func notify(_ name: String, _ w: WidgetApp, tries: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            guard let self, tries > 0 else { return }
            if w.instances.contains(where: \.isFinishedLaunching) {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { self.post(name) }
            } else { self.notify(name, w, tries: tries - 1) }
        }
    }

    func quitAllWidgets() { widgets.forEach(quit) }

    /// 只开着设置框的状态栏程序不算桌面上的组件
    var activeCount: Int { masterOn ? widgets.filter { running.contains($0.id) && enabled.contains($0.id) }.count : 0 }

    private func post(_ name: String, object: String? = nil) {
        DistributedNotificationCenter.default().postNotificationName(.init(name), object: object, deliverImmediately: true)
    }

    /// 点「状态栏」：在开关旁边打开设置框，再点一次关掉
    func openMenuBarSettings(near frame: NSRect) {
        guard let w = catalog.first(where: { $0.id == "menubar" }) else { return }
        let place = NSStringFromRect(frame)
        if NSRunningApplication.runningApplications(withBundleIdentifier: w.bundleID).isEmpty {
            let cfg = NSWorkspace.OpenConfiguration()
            cfg.activates = false
            cfg.addsToRecentItems = false
            cfg.arguments = ["--popup", place]
            NSWorkspace.shared.openApplication(at: w.url, configuration: cfg, completionHandler: nil)
        } else {
            post("local.menubarwidget.popup", object: place)
        }
    }
}

// MARK: - 视图

let side: CGFloat = 164

struct PowerRing: View {
    let on: Bool
    let fraction: Double
    var body: some View {
        ZStack {
            Circle().strokeBorder(.white.opacity(0.22), lineWidth: 7)
            Circle().inset(by: 3.5)
                .trim(from: 0, to: on ? max(fraction, 0.02) : 0)
                .stroke(.white.opacity(0.95), style: StrokeStyle(lineWidth: 7, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Image(systemName: "power")
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(.white.opacity(on ? 0.95 : 0.5))
        }
        .frame(width: 62, height: 62)
    }
}

struct HubView: View {
    @ObservedObject var hub: Hub
    let openTray: () -> Void
    let openSettings: () -> Void

    var body: some View {
        mainBody
        .foregroundStyle(.white)
        .padding(14)
        .frame(width: side, height: side)
        .background(
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .fill(Color.white.opacity(0.06))
                .overlay(
                    RoundedRectangle(cornerRadius: 26, style: .continuous)
                        .strokeBorder(LinearGradient(colors: [.white.opacity(0.35), .white.opacity(0.08)],
                                                     startPoint: .top, endPoint: .bottom), lineWidth: 1)
                )
        )
    }

    var mainBody: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                Button { withAnimation(.snappy) { hub.toggleMaster() } } label: {
                    PowerRing(on: hub.masterOn,
                              fraction: Double(hub.activeCount) / Double(max(hub.tray.count, 1)))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(hub.masterOn ? "收起全部组件" : "显示组件")
                .help(hub.masterOn ? "收起全部组件" : "显示组件")

                Spacer()

                HStack(spacing: 7) {
                    iconButton("gearshape.fill", hub.waiting.isEmpty ? "设置" : "设置：有新组件", openSettings)
                        .overlay(alignment: .topTrailing) {
                            // 有新组件等你确认
                            if !hub.waiting.isEmpty { Circle().fill(.white).frame(width: 8, height: 8) }
                        }
                    iconButton("square.grid.2x2.fill", "选择显示哪些组件", openTray)
                }
            }
            Spacer(minLength: 0)
            HStack(alignment: .bottom, spacing: 0) {
                if hub.masterOn {
                    HStack(alignment: .firstTextBaseline, spacing: 3) {
                        Text("\(hub.activeCount)")
                            .font(.system(size: 44, weight: .light))
                            .monospacedDigit()
                            .lineLimit(1)
                        Text(hub.activeCount > 9 ? "个" : "个组件")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.75))
                            .lineLimit(1)
                    }
                } else {
                    Text("已关闭")
                        .font(.system(size: 30, weight: .light))
                        .foregroundStyle(.white.opacity(0.8))
                        .padding(.bottom, 4)
                }
                Spacer(minLength: 2)
                menuBarButton
            }
        }
    }

    private func iconButton(_ symbol: String, _ help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .frame(width: 28, height: 28)
                .background(Circle().fill(.white.opacity(0.18)))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(help)
        .help(help)
    }

    /// 右下角：打开状态栏设置框。「已关闭」字比较宽，只放得下图标
    var menuBarButton: some View {
        Button {
            if let f = (NSApp.delegate as? AppDelegate)?.window.frame { hub.openMenuBarSettings(near: f) }
        } label: {
            if hub.masterOn {
                Text("状态栏")
                    .font(.system(size: 11, weight: .semibold))
                    .fixedSize()
                    .padding(.horizontal, 9).padding(.vertical, 5)
                    .background(Capsule().fill(.white.opacity(0.18)))
            } else {
                Image(systemName: "menubar.rectangle")
                    .font(.system(size: 13, weight: .semibold))
                    .frame(width: 28, height: 28)
                    .background(Circle().fill(.white.opacity(0.18)))
            }
        }
        .buttonStyle(.plain)
        .padding(.bottom, 7)
        .help("管理状态栏图标")
    }
}

// MARK: - 窗口


@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    var window: DesktopWindow!
    var hub: Hub!
    let login = LoginStart()
    let companion = Companion()
    private let tray = TrayWindow()
    private var settingsWindow: NSWindow?

    func applicationDidFinishLaunching(_ n: Notification) {
        if Handover.runningFromInstaller {
            let a = NSAlert()
            a.messageText = "请先把 WidgetHub 拖进「应用程序」"
            a.informativeText = "拖进去以后，从「应用程序」里打开。"
            a.addButton(withTitle: "好")
            NSApp.activate()
            a.runModal()
            NSApp.terminate(nil)
            return
        }
        // 第一次打开请用户同意法律文件。组件在这之后才打开，不会再逐个问
        guard Charter.adopt() else { return }
        // WidgetHub 是软件，不是组件：登记到 CREADUCK-API，由它决定收起来还是放在程序坞。没装时照旧不占程序坞
        Induction.adopt(summary: "桌面组件的开关和管理", category: "效率", capabilities: ["桌面组件"], fallback: { .accessory })
        WidgetModules.startAds()
        login.enableOnFirstRun()
        NSApp.mainMenu = makeMainMenu()
        hub = Hub()
        hub.askToConfirm = { [weak self] in self?.showSettings() }
        let size = NSSize(width: side, height: side)
        window = DesktopWindow(contentRect: NSRect(origin: .zero, size: size),
                               styleMask: [.borderless], backing: .buffered, defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenNone]
        window.isMovableByWindowBackground = false
        window.appearance = NSAppearance(named: .darkAqua)

        let hosting = NSHostingView(rootView: HubView(hub: hub, openTray: { [weak self] in
            guard let self else { return }
            self.tray.toggle(self.hub, near: self.window.frame)
        }, openSettings: { [weak self] in self?.toggleSettings() }))
        hosting.frame = NSRect(origin: .zero, size: size)
        let glass = NSGlassEffectView(frame: NSRect(origin: .zero, size: size))
        glass.cornerRadius = 26
        glass.style = .clear
        glass.contentView = hosting
        window.contentView = glass

        let m = NSMenu()
        m.addItem(withTitle: "设置…", action: #selector(showSettings), keyEquivalent: "").target = self
        m.addItem(withTitle: "关于", action: #selector(about), keyEquivalent: "").target = self
        m.addItem(.separator())
        m.addItem(withTitle: "退出开关（组件保持现状）", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
        m.addItem(withTitle: "退出 WidgetHub 和全部组件", action: #selector(quitAll), keyEquivalent: "").target = self
        glass.menu = m

        if !window.setFrameUsingName("WidgetHub") {
            if let f = NSScreen.main?.visibleFrame {
                window.setFrameOrigin(NSPoint(x: f.minX + 1110, y: f.maxY - 40 - size.height - 540))
            }
        }
        window.setFrameAutosaveName("WidgetHub")
        // 余额组件要登录，但还没装 CREADUCK-API：到设置里来安装
        DistributedNotificationCenter.default().addObserver(forName: .init("local.widgethub.settings"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.showSettings() }
        }
        window.orderFront(nil)
        // 稍等系统小组件就位后，吸附到网格
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.window.snapToGridNow() }
    }

    /// 放在程序坞时的右键菜单
    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let m = NSMenu()
        Induction.dockMenuItems().forEach(m.addItem)
        m.addItem(withTitle: "设置…", action: #selector(showSettings), keyEquivalent: "").target = self
        return m
    }

    /// 软件已经开着时再打开一次（应用程序、聚焦搜索）：显示设置窗口
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showSettings()
        return false
    }

    /// 齿轮：点一次打开，再点一次关掉。开在别的桌面，或被别的窗口完全盖住时，先拿到眼前
    private func toggleSettings() {
        if let w = settingsWindow, w.isVisible, w.isOnActiveSpace, w.occlusionState.contains(.visible) { w.close() } else { showSettings() }
    }

    @objc func showSettings() {
        tray.close()
        login.reload()
        companion.reload()
        if settingsWindow == nil {
            let host = NSHostingController(rootView: SettingsView(hub: hub, login: login, companion: companion, manageMenuBar: { [weak self] in
                guard let self else { return }
                self.hub.openMenuBarSettings(near: self.window.frame)
            }))
            let w = NSWindow(contentViewController: host)
            w.title = "WidgetHub 设置"
            w.styleMask = [.titled, .closable, .miniaturizable]
            w.isReleasedWhenClosed = false
            w.center()
            settingsWindow = w
        }
        settingsWindow?.showOnCurrentSpace()
        Adslot.refresh()     // 窗口关掉后页面还留着，重新打开时让广告位再判断一次
    }

    @objc func about() { Charter.showAbout() }

    @objc func quitAll() {
        hub.quitAllWidgets()
        NSApp.terminate(nil)
    }

    /// 平时看不到，只为了设置窗口里能用 ⌘W、⌘Q
    private func makeMainMenu() -> NSMenu {
        let bar = NSMenu(), app = NSMenu()
        app.addItem(withTitle: "关于 WidgetHub", action: #selector(about), keyEquivalent: "").target = self
        app.addItem(withTitle: "关闭窗口", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        app.addItem(.separator())
        app.addItem(withTitle: "退出 WidgetHub 和全部组件", action: #selector(quitAll), keyEquivalent: "q").target = self
        let item = NSMenuItem()
        item.submenu = app
        bar.addItem(item)
        return bar
    }
}

@main
struct Main {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}
