// 桌面状态栏组件 —— 大号（344×344），统一管理哪些软件的图标显示在状态栏
// 原理：切换「系统设置 › 菜单栏 › 允许在菜单栏中显示」的同一个开关（控制中心 trackedApplications 里的 isAllowed）
// 名单读写与授权方式改编自 Barback（MIT，见 LICENSE-Barback.txt）；窗口与样式用 ../Shared 的统一标准
import AppKit
import SwiftUI

// MARK: - 系统名单

enum MenuBarList {
    static let domain = "group.com.apple.controlcenter" as CFString
    static let containerPath = NSHomeDirectory() + "/Library/Group Containers/group.com.apple.controlcenter"
    static let fileURL = URL(fileURLWithPath: containerPath + "/Library/Preferences/group.com.apple.controlcenter.plist")
    static let key = "trackedApplications" as CFString

    private typealias CopyFn = @convention(c) (CFString, CFString, CFString, CFString, CFString) -> Unmanaged<CFPropertyList>?
    private typealias SetFn = @convention(c) (CFString, CFPropertyList?, CFString, CFString, CFString, CFString) -> Void
    private typealias SyncFn = @convention(c) (CFString, CFString, CFString, CFString) -> DarwinBoolean
    private static let lib = dlopen(nil, RTLD_NOW)
    private static let copyFn = dlsym(lib, "_CFPreferencesCopyValueWithContainer").map { unsafeBitCast($0, to: CopyFn.self) }
    private static let setFn = dlsym(lib, "_CFPreferencesSetValueWithContainer").map { unsafeBitCast($0, to: SetFn.self) }
    private static let syncFn = dlsym(lib, "_CFPreferencesSynchronizeWithContainer").map { unsafeBitCast($0, to: SyncFn.self) }

    static func rawData() -> Data? {
        guard let copyFn else { return nil }
        // 先同步，才能看到用户刚在系统设置里做的改动。
        if let syncFn { _ = syncFn(domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost, containerPath as CFString) }
        return copyFn(key, domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost, containerPath as CFString)?
            .takeRetainedValue() as? Data
    }

    /// 名单是 [键, 值, 键, 值, …] 交替排列；没有权限时返回 nil。
    private static func read() -> [Any]? {
        guard let raw = rawData() else { return nil }
        return try? PropertyListSerialization.propertyList(from: raw, options: [], format: nil) as? [Any]
    }

    private static func bundleID(ofKey key: Any) -> String? {
        ((key as? [String: Any])?["bundle"] as? [String: Any])?["_0"] as? String
    }

    /// bundle ID → 是否允许显示
    static func states() -> [String: Bool]? {
        guard let list = read() else { return nil }
        var result: [String: Bool] = [:]
        for i in stride(from: 0, to: list.count - 1, by: 2) {
            guard let id = bundleID(ofKey: list[i]),
                  let value = list[i + 1] as? [String: Any],
                  let allowed = value["isAllowed"] as? Bool else { continue }
            result[id] = allowed
        }
        return result
    }

    /// 只改传入的 App，其余内容原样写回；写完重新读取，确认真的生效。
    /// locations：软件当前实际在用的图标来源。系统登记的来源可能已经过期（软件换过位置或换了主程序），
    /// 那样开关关了图标也不会消失，所以把缺的来源补登记进它自己那一项。
    static func set(_ wanted: [String: Bool], locations: [String: [[String: Any]]] = [:]) -> Bool {
        guard var list = read(), let setFn, let syncFn else { return false }
        // 已经登记在某个软件名下的来源，不重复登记到别人那里
        var owners: [String: String] = [:]
        for i in stride(from: 0, to: list.count - 1, by: 2) {
            guard let id = bundleID(ofKey: list[i]) else { continue }
            owners[token(list[i])] = id
            for place in ((list[i + 1] as? [String: Any])?["menuItemLocations"] as? [Any]) ?? [] {
                if owners[token(place)] == nil { owners[token(place)] = id }
            }
        }
        var touched: [String: Bool] = [:]
        var changed = false
        for i in stride(from: 0, to: list.count - 1, by: 2) {
            guard let id = bundleID(ofKey: list[i]), let target = wanted[id],
                  var value = list[i + 1] as? [String: Any],
                  let current = value["isAllowed"] as? Bool else { continue }
            touched[id] = target
            if var places = value["menuItemLocations"] as? [Any] {
                var known = Set(places.map { token($0) })
                for place in locations[id] ?? [] {
                    let t = token(place)
                    guard !known.contains(t), owners[t] == nil || owners[t] == id else { continue }
                    known.insert(t)
                    places.append(place)
                    changed = true
                }
                value["menuItemLocations"] = places
            }
            if current != target { changed = true }
            value["isAllowed"] = target
            list[i + 1] = value
        }
        guard changed else { return true }
        guard let data = try? PropertyListSerialization.data(fromPropertyList: list, format: .binary, options: 0) else { return false }
        setFn(key, data as CFData, domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost, containerPath as CFString)
        guard syncFn(domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost, containerPath as CFString).boolValue,
              let now = states() else { return false }
        return touched.allSatisfy { now[$0.key] == $0.value }
    }

    /// 图标来源的唯一写法，用来比较是不是同一个
    private static func token(_ place: Any) -> String {
        guard let d = place as? [String: Any] else { return "" }
        if let id = (d["bundle"] as? [String: Any])?["_0"] as? String { return "bundle:" + id }
        if let file = (d["adhocBinary"] as? [String: Any])?["_0"] as? [String: Any],
           let path = file["relative"] as? String { return "binary:" + path }
        return String(describing: d)
    }
}

// MARK: - 数据

struct BarApp: Identifiable {
    let id: String
    let name: String
    let icon: NSImage
    var visible: Bool
}

@MainActor
final class Store: NSObject, ObservableObject {
    @Published var apps: [BarApp] = []
    @Published var granted = false
    @Published var message: String?
    @Published var favorites: Set<String>

    private let defaults = UserDefaults.standard
    private var timer: Timer?
    private var repaired = false
    private var info: [String: (name: String, icon: NSImage)] = [:]

    override init() {
        favorites = Set(UserDefaults.standard.stringArray(forKey: "favorites") ?? [])
        super.init()
        restoreAccess()
        refresh()
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(self, selector: #selector(refresh), name: NSWorkspace.didLaunchApplicationNotification, object: nil)
        center.addObserver(self, selector: #selector(refresh), name: NSWorkspace.didTerminateApplicationNotification, object: nil)
        // 后台型 App 启动时不一定发通知，所以再定时补一次。
        timer = Timer.scheduledTimer(timeInterval: 5, target: self, selector: #selector(refresh), userInfo: nil, repeats: true)
    }

    var visibleCount: Int { apps.filter { $0.visible }.count }

    @objc func refresh() {
        guard let states = MenuBarList.states() else {
            granted = false
            apps = []
            return
        }
        granted = true
        backupOnce(states)
        if !repaired {
            // 启动后补一次：已经设成隐藏、但图标来源登记过期的软件
            repaired = true
            let hidden = states.filter { !$0.value }
            if !hidden.isEmpty { _ = MenuBarList.set(hidden, locations: currentLocations(in: states)) }
            snapshot()
        }
        var found: [String: BarApp] = [:]
        for app in NSWorkspace.shared.runningApplications {
            guard let (id, url) = listed(app, in: states), found[id] == nil else { continue }
            let item: (name: String, icon: NSImage)
            if let cached = info[id] {
                item = cached
            } else {
                var name = FileManager.default.displayName(atPath: url.path)
                if name.hasSuffix(".app") { name = String(name.dropLast(4)) }
                item = (name, NSWorkspace.shared.icon(forFile: url.path))
                info[id] = item
            }
            found[id] = BarApp(id: id, name: item.name, icon: item.icon, visible: states[id] ?? true)
        }
        apps = found.values.sorted {
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
    }

    /// 图标可能来自嵌在主程序里的辅助 App，所以由内向外查找名单里登记的那一个。
    private func listed(_ app: NSRunningApplication, in states: [String: Bool]) -> (String, URL)? {
        guard var url = app.bundleURL else { return nil }
        while url.path != "/" && !url.path.isEmpty {
            if url.pathExtension == "app", let id = Bundle(url: url)?.bundleIdentifier, states[id] != nil {
                return (id, url)
            }
            url = url.deletingLastPathComponent()
        }
        return nil
    }

    /// 每个软件现在实际运行的程序，按系统登记用的两种写法列出（软件标识、程序路径）
    private func currentLocations(in states: [String: Bool]) -> [String: [[String: Any]]] {
        var result: [String: [[String: Any]]] = [:]
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy != .prohibited {
            guard let (id, _) = listed(app, in: states) else { continue }
            if let own = app.bundleIdentifier { result[id, default: []].append(["bundle": ["_0": own]]) }
            if let file = app.executableURL { result[id, default: []].append(["adhocBinary": ["_0": ["relative": file.absoluteString]]]) }
        }
        return result
    }

    // MARK: 操作

    func toggle(_ app: BarApp) { apply([app.id: !app.visible]) }

    func showAll() { apply(Dictionary(uniqueKeysWithValues: apps.map { ($0.id, true) })) }

    func onlyFavorites() {
        guard apps.contains(where: { favorites.contains($0.id) }) else {
            message = "先右键软件，设为常用"
            return
        }
        apply(Dictionary(uniqueKeysWithValues: apps.map { ($0.id, favorites.contains($0.id)) }))
    }

    func restoreOriginal() {
        guard let original = defaults.dictionary(forKey: "original") as? [String: Bool] else { return }
        apply(original)
    }

    private func apply(_ wanted: [String: Bool]) {
        let states = MenuBarList.states() ?? [:]
        message = MenuBarList.set(wanted, locations: currentLocations(in: states)) ? nil : "没有写入成功，请到系统设置里切换"
        snapshot()
        refresh()
    }

    func toggleFavorite(_ app: BarApp) {
        if favorites.contains(app.id) { favorites.remove(app.id) } else { favorites.insert(app.id) }
        defaults.set(favorites.sorted(), forKey: "favorites")
        message = nil
    }

    func openSystemSettings() {
        NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/System Settings.app"))
    }

    // MARK: 备份与授权

    /// 第一次读到名单时记下原始状态，并另存一份原始数据。
    private func backupOnce(_ states: [String: Bool]) {
        guard defaults.object(forKey: "original") == nil else { return }
        defaults.set(states, forKey: "original")
        saveList("trackedApplications-original.plist")
    }

    /// 留一份最新名单，方便排查图标藏不掉的问题
    private func snapshot() { saveList("trackedApplications-current.plist") }

    private func saveList(_ name: String) {
        guard let raw = MenuBarList.rawData(),
              let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return }
        let folder = base.appendingPathComponent("MenuBarWidget")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? raw.write(to: folder.appendingPathComponent(name))
    }

    private func restoreAccess() {
        guard let data = defaults.data(forKey: "listBookmark") else { return }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: data, options: .withSecurityScope, relativeTo: nil, bookmarkDataIsStale: &stale) else { return }
        _ = url.startAccessingSecurityScopedResource()
        if stale, let fresh = try? url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil) {
            defaults.set(fresh, forKey: "listBookmark")
        }
    }

    func requestAccess() {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.message = "已选中系统的状态栏名单 group.com.apple.controlcenter.plist，直接点「授权」即可。"
        panel.prompt = "授权"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        panel.directoryURL = MenuBarList.fileURL
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if let data = try? url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil) {
            defaults.set(data, forKey: "listBookmark")
        }
        refresh()
        message = granted ? nil : "还是读不到名单，请确认选的是默认选中的文件"
    }
}

// MARK: - 视图

struct AppCell: View {
    let app: BarApp
    @ObservedObject var store: Store

    var body: some View {
        let favorite = store.favorites.contains(app.id)
        Button { withAnimation(.snappy) { store.toggle(app) } } label: {
            HStack(spacing: 7) {
                WidgetCheck(on: app.visible)
                HStack(spacing: 6) {
                    Image(nsImage: app.icon)
                        .resizable().interpolation(.high)
                        .frame(width: 26, height: 26)
                    Text(app.name)
                        .font(.system(size: 11.5, weight: .medium))
                        .lineLimit(1)
                    if favorite {
                        Image(systemName: "star.fill")
                            .font(.system(size: 8, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.7))
                    }
                }
                .opacity(app.visible ? 1 : 0.55)
                Spacer(minLength: 0)
            }
            .frame(height: 34)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(app.name)
        .accessibilityValue(app.visible ? "显示" : "隐藏")
        .contextMenu {
            Button(favorite ? "取消常用" : "设为常用") { store.toggleFavorite(app) }
            Button(app.visible ? "从状态栏隐藏" : "显示在状态栏") { store.toggle(app) }
            Divider()
            WidgetMenu(store: store)
        }
    }
}

struct WidgetMenu: View {
    @ObservedObject var store: Store
    var body: some View {
        Button("恢复到最初状态") { store.restoreOriginal() }
        Button("打开系统设置…") { store.openSystemSettings() }
        Divider()
        Button("关于") { Charter.showAbout() }
        Button("退出") { NSApp.terminate(nil) }
    }
}

struct MenuBarView: View {
    @ObservedObject var store: Store
    private let columns = [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            if store.granted { list } else { permission }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .widgetSurface(WidgetSize.large)
        .contentShape(Rectangle())
        .contextMenu { WidgetMenu(store: store) }
    }

    var header: some View {
        HStack(spacing: 6) {
            Text("状态栏").font(.system(size: 12, weight: .semibold))
            if store.granted {
                Text(store.message ?? "显示 \(store.visibleCount)/\(store.apps.count)")
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(.white.opacity(0.62))
                    .monospacedDigit()
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if store.granted {
                WidgetPill(title: "只留常用") { store.onlyFavorites() }
                WidgetPill(title: "全部显示") { store.showAll() }
            }
        }
        .frame(height: 20)
    }

    var list: some View {
        // 14 个以内一屏放下，更多时才需要滚动
        ScrollView(.vertical, showsIndicators: false) {
            LazyVGrid(columns: columns, spacing: 6) {
                ForEach(store.apps) { AppCell(app: $0, store: store) }
            }
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    var permission: some View {
        VStack(spacing: 10) {
            Text(store.message ?? "授权一次后，就能管理状态栏图标")
                .font(.system(size: 11, weight: .medium))
                .multilineTextAlignment(.center)
                .foregroundStyle(.white.opacity(0.7))
            WidgetPill(title: "授权") { store.requestAccess() }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - 窗口

/// 从 WidgetHub 点开的设置框：浮在最前面，点别处或按 Esc 就关
final class PopupPanel: NSPanel {
    var onCancel: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { onCancel?() }
}

/// 同一个程序有两种样子：桌面组件（由 WidgetHub 设置决定出不出现）和设置框（点 WidgetHub 上的「状态栏」）
/// 放在一个程序里，系统授权只需要一次
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    var window: DesktopWindow?
    var popup: PopupPanel?
    var store: Store!
    private var hubFrame = NSRect.zero
    private var monitors: [Any] = []

    func applicationDidFinishLaunching(_ n: Notification) {
        WidgetHubInduction.adopt()
        guard WidgetModules.start() else { return }
        store = Store()
        let center = DistributedNotificationCenter.default()
        center.addObserver(forName: .init("local.menubarwidget.popup"), object: nil, queue: .main) { [weak self] note in
            let text = note.object as? String ?? ""
            MainActor.assumeIsolated { self?.togglePopup(NSRectFromString(text)) }
        }
        center.addObserver(forName: .init("local.menubarwidget.show"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.showDesktop() }
        }
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "--popup") {
            showPopup(NSRectFromString(i + 1 < args.count ? args[i + 1] : ""))
        } else {
            showDesktop()
        }
    }

    func showDesktop() {
        guard window == nil else { return }
        window = DesktopWindow.standard(name: "MenuBarWidget", size: WidgetSize.large, view: MenuBarView(store: store).widgetFooter()) { f in
            NSPoint(x: f.minX + 1110, y: f.maxY - 40 - WidgetSize.large.height - 540)
        }
    }

    func togglePopup(_ hub: NSRect) {
        if popup == nil { showPopup(hub) } else { closePopup() }
    }

    func showPopup(_ hub: NSRect) {
        hubFrame = hub
        store.refresh()
        let size = WidgetSize.large
        let panel = PopupPanel(contentRect: NSRect(origin: .zero, size: size),
                               styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .ignoresCycle]
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.onCancel = { [weak self] in self?.closePopup() }

        let hosting = NSHostingView(rootView: MenuBarView(store: store))
        hosting.frame = NSRect(origin: .zero, size: size)
        let glass = NSGlassEffectView(frame: NSRect(origin: .zero, size: size))
        glass.cornerRadius = 26
        glass.style = .regular      // 会盖在别的组件上面，用不那么透的玻璃才看得清
        glass.contentView = hosting
        panel.contentView = glass

        // 贴着开关右边、顶端对齐；右边放不下就放左边
        let screen = NSScreen.screens.first { $0.frame.intersects(hub) } ?? NSScreen.main
        let area = screen?.visibleFrame ?? .zero
        var x = hub.maxX + 16
        if x + size.width > area.maxX { x = hub.minX - 16 - size.width }
        x = min(max(x, area.minX + 8), area.maxX - size.width - 8)
        let y = min(max(hub.maxY - size.height, area.minY + 8), area.maxY - size.height - 8)
        panel.setFrameOrigin(NSPoint(x: x, y: y))
        panel.makeKeyAndOrderFront(nil)
        popup = panel

        if let m = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.clickedOutside() }
        }) { monitors.append(m) }
        if let m = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown], handler: { [weak self] e in
            MainActor.assumeIsolated {
                if let self, let window = self.window, e.window === window { self.closePopup() }
            }
            return e
        }) { monitors.append(m) }
    }

    private func clickedOutside() {
        // 正在选授权文件时不关；点在开关上时由开关来决定开或关
        guard NSApp.modalWindow == nil, !hubFrame.contains(NSEvent.mouseLocation) else { return }
        closePopup()
    }

    func closePopup() {
        for m in monitors { NSEvent.removeMonitor(m) }
        monitors = []
        popup?.orderOut(nil)
        popup = nil
        // 桌面组件没打开时，设置框关掉就不用留在后台
        if window == nil { DispatchQueue.main.async { NSApp.terminate(nil) } }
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
