// Induction 模块 1.1.2（归纳 + 绑定 CREADUCK-API）—— 每个 CreaDuck Mac 软件出厂都装
// 负责本软件和 CREADUCK-API 客户端的绑定：登记到启动栏、程序坞 / ⌘Tab 归纳、Dock 右键菜单、更新提示（只走商城）。
// 中转站相关（登录、密钥、模型、余额、账号跟随 hub.key）归 CreaDuckKit，不在这里。
// 只依赖 AppKit / Foundation，可单独使用，也可被 CreaDuckKit 引用。
//
// 接入清单（四件事）：
//   1. Info.plist：<key>CreaDuckInduction</key><string>1.1.2</string> 和 <key>LSUIElement</key><true/>
//      （LSUIElement：以后台身份启动，由 Induction 按档位放出；不加的话归纳状态下再次 open 会被 LaunchServices 提回程序坞。
//       adopt 时会自检，缺了打日志警告）
//   2. applicationDidFinishLaunching 里一行：
//      Induction.adopt(summary: "输入框里随叫随到的 AI 助手", category: "效率", capabilities: ["对话", "翻译"],
//                      fallback: { Prefs.showInDock ? .regular : .accessory })   // 没装 CREADUCK-API 时软件自己的设置
//   3. 程序坞右键菜单（AppDelegate）一行：
//      func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
//          let m = NSMenu(); Induction.dockMenuItems().forEach(m.addItem); return m
//      }
//   4. 设置页让位：Induction.managed 为 true 时，软件自己的「在程序坞显示」开关禁用并显示「由 CREADUCK-API 管理」；
//      用 Induction.onChange 刷新界面。软件自己的设置变了调 Induction.refresh()。
// 更新：只读 CREADUCK-API 写的 ~/Library/Application Support/CreaDuck/updates.json，有更高版本就提示去 CREADUCK-API 更新
//   （creaduckapi://store/app?id=<bundle id>&action=update）；软件自己不联网查、不下载安装包。软件原有的自更新要关掉。
#if canImport(AppKit)
import AppKit

@MainActor
public enum Induction {
    public static let version = "1.1.2"

    /// 档位。follow 只出现在设置里，解析后的档位不会是 follow。旧的 active（用时显示）已删除，读到按 release 处理。
    public enum Level: String, CaseIterable, Sendable {
        case follow, release, collect
        public static func parse(_ raw: String?) -> Level? {
            guard let raw else { return nil }
            return raw == "active" ? .release : Level(rawValue: raw)
        }
    }

    /// 右键菜单里提供哪些档位
    public static var offeredLevels: [Level] = [.release, .collect]

    /// 档位变化时回调（设置页刷新用）。可以多处订阅：addOnChange
    public static var onChange: ((Level) -> Void)?
    private static var changeHandlers: [(Level) -> Void] = []
    public static func addOnChange(_ f: @escaping (Level) -> Void) { changeHandlers.append(f) }

    /// 发现新版本 / 新版本消失时回调（关于页、菜单刷新用），参数是新版本号或 nil
    public static var onUpdate: ((String?) -> Void)?
    /// 发现新版本时是否自动弹提示（同一版本被关掉后不再弹）
    public static var promptForUpdates = true
    /// 没装 CREADUCK-API 时，提示里「打开 gitmefive 商城」的地址；nil 就只显示文字
    public static var gitmefiveURL: URL?

    static let hubBundleID = "com.creaduck.api"
    static let hubChanged = Notification.Name("com.creaduck.api.hub")
    static var dir: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/CreaDuck", isDirectory: true)
    }
    static var updatesFile: URL { dir.appendingPathComponent("updates.json") }

    private static var fallback: () -> NSApplication.ActivationPolicy = { .regular }
    private static var adopted = false
    private static var lastLevel: Level?
    private static var forced = false
    private static var dirWatch: DispatchSourceFileSystemObject?
    private static let ignoredKey = "CreaDuckInduction.ignoredUpdate"

    public static func adopt(name: String? = nil, summary: String = "", category: String = "效率",
                             capabilities: [String] = [],
                             fallback: @escaping () -> NSApplication.ActivationPolicy = { .regular }) {
        self.fallback = fallback
        for p in selfCheck() { NSLog("[Induction] %@", p) }
        register(name: name, summary: summary, category: category, capabilities: capabilities)
        apply()
        guard !adopted else { return }
        adopted = true
        DistributedNotificationCenter.default().addObserver(forName: hubChanged, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { apply() }
        }
        // LaunchServices 重新打开软件时会把它提回程序坞：每次激活按档位强制重新应用，顺便看一眼有没有新版本
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { apply(force: true); checkForUpdate() }
        }
        watchDir()
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { checkForUpdate() }
    }

    /// 软件自己的设置变了（没装 CREADUCK-API 时生效），调一下
    public static func refresh() { apply() }

    /// 本机装了 CREADUCK-API：软件的程序坞设置让位给 Induction
    public static var managed: Bool {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: hubBundleID) != nil
    }

    /// 本软件解析后的档位（没装 CREADUCK-API 时按软件自己的设置）
    public static var level: Level {
        guard managed else { return fallback() == .regular ? .release : .collect }
        return resolve(hub: readJSON(dir.appendingPathComponent("hub.json")), id: Bundle.main.bundleIdentifier ?? "")
    }

    /// hub.json → 档位（纯函数，测试用）
    public static func resolve(hub: [String: Any], id: String) -> Level {
        let induction = hub["induction"] as? [String: Any]
        var global = Level.parse(induction?["default"] as? String)
        if global == nil || global == .follow {
            global = (hub["collectDock"] as? Bool ?? false) ? .collect : .release
        }
        let mine = Level.parse((induction?["apps"] as? [String: Any])?[id] as? String) ?? .follow
        return mine == .follow ? global! : mine
    }

    /// 接入自检：缺 LSUIElement、Info.plist 版本标记不对时返回提示（adopt 时打到日志）
    public static func selfCheck(bundle: Bundle = .main) -> [String] {
        let info = bundle.infoDictionary ?? [:]
        var out: [String] = []
        let ui = info["LSUIElement"]
        if !((ui as? Bool) == true || (ui as? String) == "1" || (ui as? String)?.lowercased() == "true" || (ui as? NSNumber)?.boolValue == true) {
            out.append("Info.plist 缺 LSUIElement=true：归纳状态下再次打开软件会被 LaunchServices 提回程序坞")
        }
        if info["CreaDuckInduction"] as? String != version {
            out.append("Info.plist 的 CreaDuckInduction 应为 \(version)（现在是 \(info["CreaDuckInduction"] as? String ?? "空")）")
        }
        return out
    }

    /// 程序坞右键菜单：归纳选项 + 有新版本时的更新入口（只在装了 CREADUCK-API 时有归纳项）
    public static func dockMenuItems() -> [NSMenuItem] {
        var items: [NSMenuItem] = []
        if let v = availableUpdate() {
            let item = NSMenuItem(title: "有新版本 \(v)（\(managed ? "去 CREADUCK-API 更新" : "从 gitmefive 商城获取")）",
                                  action: #selector(MenuTarget.update(_:)), keyEquivalent: "")
            item.target = MenuTarget.shared
            items.append(item)
        }
        if managed {
            let cur = level
            for l in offeredLevels where l != cur {
                let title: String = switch l {
                case .collect: "归纳到 CREADUCK-API（程序坞和 ⌘Tab 一起）"
                case .release: "放出到程序坞和 ⌘Tab"
                case .follow: "跟随 CREADUCK-API 全局设置"
                }
                let item = NSMenuItem(title: title, action: #selector(MenuTarget.pick(_:)), keyEquivalent: "")
                item.target = MenuTarget.shared
                item.representedObject = l.rawValue
                items.append(item)
            }
        }
        if !items.isEmpty { items.append(.separator()) }
        return items
    }

    /// 请 CREADUCK-API 改本软件的档位（hub.json 只由 CREADUCK-API 写）
    public static func request(_ level: Level) {
        guard let id = Bundle.main.bundleIdentifier,
              let url = URL(string: "creaduckapi://induction?app=\(id)&level=\(level.rawValue)") else { return }
        NSWorkspace.shared.open(url)
    }

    /// 打开 CREADUCK-API 商城：带 action 时打开本软件的详情页（action=update 即更新）
    public static func openStore(action: String? = nil) {
        guard managed else { if let u = gitmefiveURL { NSWorkspace.shared.open(u) }; return }
        var s = "creaduckapi://store"
        if let action, let id = Bundle.main.bundleIdentifier {
            s += "/app?id=\(id.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(.init(charactersIn: ".-_"))) ?? id)&action=\(action)"
        }
        if let u = URL(string: s) { NSWorkspace.shared.open(u) }
    }

    final class MenuTarget: NSObject {
        static let shared = MenuTarget()
        @MainActor @objc func pick(_ sender: NSMenuItem) {
            if let raw = sender.representedObject as? String, let l = Level(rawValue: raw) { Induction.request(l) }
        }
        @MainActor @objc func update(_ sender: NSMenuItem) { Induction.openUpdate() }
    }

    // MARK: 更新（只走商城）

    /// 按数字逐段比较版本号：a > b 返回 1，相等 0，小于 -1
    public static func compareVersions(_ a: String, _ b: String) -> Int {
        let x = a.split(separator: ".").map { Int($0.prefix { $0.isNumber }) ?? 0 }
        let y = b.split(separator: ".").map { Int($0.prefix { $0.isNumber }) ?? 0 }
        for i in 0..<max(x.count, y.count) {
            let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0
            if p != q { return p > q ? 1 : -1 }
        }
        return 0
    }

    /// updates.json（CREADUCK-API 写）里本软件比当前更高的版本；没有文件 / 解析失败 / 没有条目 / 不更高都返回 nil
    public static func availableUpdate(bundle: Bundle = .main, updates: [String: Any]? = nil) -> String? {
        guard let id = bundle.bundleIdentifier,
              let cur = bundle.infoDictionary?["CFBundleShortVersionString"] as? String else { return nil }
        let j = updates ?? readJSON(updatesFile)
        guard (j["schema"] as? Int ?? 1) == 1,
              let v = ((j["apps"] as? [String: Any])?[id] as? [String: Any])?["version"] as? String,
              compareVersions(v, cur) > 0 else { return nil }
        return v
    }

    private static var lastUpdate: String??
    /// 读一次 updates.json；有新版本且没被忽略就提示（启动、激活、文件变化时自动调用）
    public static func checkForUpdate() {
        let v = availableUpdate()
        if lastUpdate == nil || lastUpdate! != v { lastUpdate = v; onUpdate?(v) }
        guard let v, promptForUpdates, UserDefaults.standard.string(forKey: ignoredKey) != v, !prompting else { return }
        promptUpdate(v)
    }

    private static var prompting = false
    static func promptUpdate(_ v: String) {
        prompting = true
        defer { prompting = false }
        let name = (Bundle.main.infoDictionary?["CFBundleDisplayName"] ?? Bundle.main.infoDictionary?["CFBundleName"]) as? String ?? "本软件"
        let a = NSAlert()
        a.messageText = "\(name) 有新版本 \(v)"
        if managed {
            a.informativeText = "请在 CREADUCK-API 商城里更新。"
            a.addButton(withTitle: "去 CREADUCK-API 更新")
        } else {
            a.informativeText = "请从 gitmefive 商城下载 CREADUCK-API 获取更新。"
            a.addButton(withTitle: gitmefiveURL == nil ? "好" : "打开 gitmefive 商城")
        }
        a.addButton(withTitle: "以后再说")
        NSApp.activate()
        let r = a.runModal()
        // 不管点哪个，这个版本都不再自动弹；Dock 菜单里保留「有新版本」入口
        UserDefaults.standard.set(v, forKey: ignoredKey)
        if r == .alertFirstButtonReturn { openUpdate() }
    }

    /// 去更新：装了 CREADUCK-API 打开本软件的商城详情页，否则打开 gitmefive 商城（设了 gitmefiveURL 时）
    public static func openUpdate() { openStore(action: "update") }

    static func watchDir() {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let fd = open(dir.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: .main)
        src.setEventHandler { MainActor.assumeIsolated { checkForUpdate() } }
        src.setCancelHandler { close(fd) }
        src.resume()
        dirWatch = src
    }

    // MARK: 档位

    static func apply(force: Bool = false) {
        if force { forced = true }
        defer { forced = false }
        let l = level
        setPolicy(l == .collect ? .accessory : .regular)
        if l != lastLevel { lastLevel = l; onChange?(l); changeHandlers.forEach { $0(l) } }
    }

    static func setPolicy(_ want: NSApplication.ActivationPolicy) {
        // 激活时强制重设只针对归纳（LaunchServices 会把软件提回程序坞）；放出且已经是 .regular 就不重设，
        // 免得 setActivationPolicy / activate 再触发激活，形成循环（JS 版 1.1.1 在 Olá 上出过这个问题）
        guard (forced && want == .accessory) || NSApp.activationPolicy() != want else { return }
        NSApp.setActivationPolicy(want)
        if want == .regular, NSApp.isActive { NSApp.activate() }
    }

    static func readJSON(_ url: URL) -> [String: Any] {
        guard let d = try? Data(contentsOf: url),
              let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return [:] }
        return j
    }

    // MARK: 登记（CREADUCK-API 启动栏据此列出软件）

    static func register(name: String?, summary: String, category: String, capabilities: [String]) {
        guard let id = Bundle.main.bundleIdentifier else { return }
        let info = Bundle.main.infoDictionary ?? [:]
        let appsDir = dir.appendingPathComponent("apps", isDirectory: true)
        try? FileManager.default.createDirectory(at: appsDir, withIntermediateDirectories: true)
        let now = ISO8601DateFormatter().string(from: Date())
        let obj: [String: Any] = [
            "bundleID": id,
            "name": name ?? (info["CFBundleDisplayName"] ?? info["CFBundleName"]) as? String ?? id,
            "path": Bundle.main.bundlePath,
            "summary": summary, "category": category, "capabilities": capabilities,
            "version": info["CFBundleShortVersionString"] as? String ?? "",
            "induction": version, "kit": info["CreaDuckKit"] as? String ?? "",
            "updatedAt": now, "lastLaunch": now,
        ]
        if let d = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]) {
            try? d.write(to: appsDir.appendingPathComponent(id + ".json"), options: .atomic)
        }
    }
}
#endif
