// Claude IP 地址提醒器 —— 一个组件，主 IP、Claude IP 和比对用的线路都在里面
//   主 IP：现在上网用的 IP；Claude IP：访问 Claude 时用的 IP。两个一不一致是重点
//   分流 IP、直连 IP：自己的服务器看到的，拿来比对。自己电脑上设了地址才有
//   IP 变了弹一条提醒；点一下复制 IP；右键菜单里选什么时候提醒、要哪几条
// 界面在 IPCard.swift，界面用的数据在 Card.swift
import AppKit
import SwiftUI

extension IPModel {
    /// 换成界面要的样子
    var card: IPCardData {
        let rows = lines.map { l -> IPRow in
            let failed = (states[l]?.misses ?? 0) >= 2
            var r = IPRow(id: l.rawValue, title: l.title,
                          message: !failed ? "正在查…" : l == .main ? "没有网络" : l == .claude ? "连不上 Claude" : "服务器看不到 IP")
            if let p = place(l) {
                r.ip = p.ip
                r.flag = p.flag
                r.country = p.country.isEmpty ? "" : p.countryName
            }
            r.changed = fresh.contains(l)
            r.copied = copied == l
            return r
        }
        let known = lines.contains(.claude) && states[.main]?.now != nil && states[.claude]?.now != nil
        return IPCardData(rows: rows, claudeMatch: !known ? .unknown : differs(.claude) ? .different : .same)
    }
}

/// 数据一变就重画
struct IPRoot: View {
    let style: IPStyle
    @ObservedObject var m: IPModel
    var body: some View {
        IPCard(style: style, data: m.card) { id in
            guard let l = Line(rawValue: id) else { return }
            m.click(l) { ip in
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(ip, forType: .string)
            }
        }
    }
}

extension IPModel.Change {
    var card: IPChange {
        IPChange(id: line.rawValue, title: line.title, fromIP: from.ip, fromFlag: from.flag, toIP: to.ip, toFlag: to.flag,
                 newCountry: from.country == to.country || to.country.isEmpty ? nil : to.countryName)
    }
}

@MainActor
final class Banner {
    private var panel: NSPanel?
    private var hide: DispatchWorkItem?

    func show(_ changes: [IPModel.Change]) {
        close()
        let host = NSHostingView(rootView: IPBanner(changes: changes.map(\.card)) { [weak self] in self?.close() })
        host.frame = NSRect(origin: .zero, size: host.fittingSize)
        let glass = NSGlassEffectView(frame: host.frame)
        glass.cornerRadius = 22
        glass.contentView = host
        let p = NSPanel(contentRect: host.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.level = .statusBar
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        p.appearance = NSAppearance(named: .darkAqua)
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.contentView = glass
        if let f = NSScreen.main?.visibleFrame { p.setFrameOrigin(NSPoint(x: f.maxX - host.frame.width - 16, y: f.maxY - host.frame.height - 12)) }
        p.orderFrontRegardless()
        panel = p
        let w = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.close() } }
        hide = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 8, execute: w)
    }
    func close() { hide?.cancel(); panel?.orderOut(nil); panel = nil }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var m: IPModel!
    private var window: DesktopWindow?
    private let banner = Banner()

    func applicationDidFinishLaunching(_ n: Notification) {
        WidgetHubInduction.adopt()
        guard WidgetModules.start() else { return }
        m = IPModel()
        m.onChange = { [weak self] c in
            self?.banner.show(c)
            if self?.m.sound == true { NSSound(named: "Glass")?.play() }
        }
        // 旧版是几条细条，沿用第一条的左上角
        let old = UserDefaults.standard.string(forKey: "NSWindow Frame IPWidget")?.split(separator: " ").prefix(4).compactMap { Double($0) } ?? []
        open(corner: old.count == 4 ? NSPoint(x: old[0], y: old[1] + old[3]) : nil)
    }

    private var style: IPStyle {
        get { UserDefaults.standard.string(forKey: "style").flatMap(IPStyle.init) ?? .compact }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "style") }
    }

    /// 每种款式各记各的位置，没有记录时左上角放在 corner
    private func open(corner: NSPoint?) {
        let size = style.size
        let w = DesktopWindow.standard(name: "IPWidget-" + style.rawValue, size: size, view: IPRoot(style: style, m: m).widgetFooter()) { f in
            let c = corner ?? NSPoint(x: f.minX + 8, y: f.maxY - 8)
            return NSPoint(x: c.x, y: c.y - size.height)
        }
        let menu = NSMenu()
        menu.delegate = self
        w.contentView?.menu = menu
        window = w
    }

    @objc private func pickStyle(_ i: NSMenuItem) {
        guard let s = (i.representedObject as? String).flatMap(IPStyle.init), s != style, let old = window else { return }
        let corner = NSPoint(x: old.frame.minX, y: old.frame.maxY)
        old.setFrameAutosaveName("")
        old.orderOut(nil)
        style = s
        // 换了款式还在原来的地方，放不下就吸附到最近的空位
        NSWindow.removeFrame(usingName: "IPWidget-" + s.rawValue)
        open(corner: corner)
        // 刚收起的旧窗口还会在系统的窗口列表里留一会儿，马上吸附会把它当成别的组件避开
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.window?.snapToGridNow() }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func add(_ title: String, _ sel: Selector, on: Bool = false, _ tag: String? = nil) {
            let i = menu.addItem(withTitle: title, action: sel, keyEquivalent: "")
            i.target = self
            i.state = on ? .on : .off
            i.representedObject = tag
        }
        for s in IPStyle.allCases { add(s.title, #selector(pickStyle(_:)), on: s == style, s.rawValue) }
        menu.addItem(.separator())
        for k in AlertMode.allCases { add(k.title, #selector(pickMode(_:)), on: m.mode == k, k.rawValue) }
        menu.addItem(.separator())
        add("提醒时响一声", #selector(toggleSound), on: m.sound)
        for l in Line.optional { add("显示 " + l.title, #selector(toggleLine(_:)), on: m.extra.contains(l), l.rawValue) }
        menu.addItem(.separator())
        add("马上再查一次", #selector(refresh))
        WidgetModules.addAbout(to: menu)
        menu.addItem(withTitle: "退出 IP 地址提醒器", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
    }
    @objc private func pickMode(_ i: NSMenuItem) { if let k = (i.representedObject as? String).flatMap(AlertMode.init) { m.mode = k } }
    @objc private func toggleSound() { m.sound.toggle() }
    @objc private func toggleLine(_ i: NSMenuItem) {
        guard let l = (i.representedObject as? String).flatMap(Line.init) else { return }
        m.show(l, !m.extra.contains(l))
    }
    @objc private func refresh() { m.poll() }
}

/// 检查用：核对判断规则，画出示例图；--live 再真的查一次
@MainActor
func diagnose(_ folder: String?, live: Bool) {
    func p(_ ip: String, _ c: String) -> Place { Place(trace: "fl=1\nip=\(ip)\nloc=\(c)\n")! }
    let a = p("203.0.113.8", "BR"), b = p("198.51.100.24", "US")
    precondition(Place(trace: "ip=hello\nloc=BR") == nil && Place(trace: "") == nil)
    precondition(Place(trace: "ip=203.0.113.8\n")?.country == "")
    precondition(a.flag == "🇧🇷" && a.countryName == "巴西" && p("::1", "XX").flag == "🌐")
    // 同时有 IPv4 和 IPv6
    var both = a
    both.alt = "2804:14d:5c8a:9f3e:1:2:3:4"
    let six = p("2804:14d:5c8a:9f3e:a:b:c:d", "BR"), other = p("2600:1f18::1", "US")
    precondition(both.same(six) && both.sameByAlt(six) && !both.same(other) && !a.same(other) && both.same(a))
    precondition(p("2804:14d:5c8a:9f3e::9", "BR").same(six) && !p("2804:14d:5c8a:9f3f::9", "BR").same(six), "IPv6 只比前一半")
    var s = LineState()
    precondition(s.take(a) == nil && s.settled == a, "第一次不提醒")
    precondition(s.take(b) == nil && s.unsure && s.now == b, "先显示，再确认一次")
    precondition(s.take(a) == nil && !s.unsure, "闪一下又回来不提醒")
    precondition(s.take(b) == nil)
    let c = s.take(b)
    precondition(c?.from == a && c?.to == b, "连着两次才算变了")
    precondition(s.take(nil) == nil && s.now == b, "一次查不到先不动")
    precondition(s.take(nil) == nil && s.now == nil && s.take(b) == nil, "断网再连上，IP 没变不提醒")
    print("✓ IP 变化的判断规则都对")

    // 一致不一致由这里判断，界面只管显示
    func st(_ x: Place?) -> LineState { var l = LineState(); _ = l.take(x); if x == nil { _ = l.take(nil) }; return l }
    precondition(IPModel(demo: [.main: st(a), .claude: st(a)]).card.claudeMatch == .same)
    precondition(IPModel(demo: [.main: st(a), .claude: st(b)]).card.claudeMatch == .different)
    precondition(IPModel(demo: [.main: st(both), .claude: st(six)]).card.claudeMatch == .same, "IPv4 和 IPv6 是同一条线路")
    precondition(IPModel(demo: [.main: st(a), .claude: st(nil)]).card.claudeMatch == .unknown && IPModel(demo: [.main: st(a)]).card.claudeMatch == .unknown)
    let two = IPModel(demo: [.main: st(a), .claude: st(nil), .server: st(Place(trace: "ip=203.0.113.8\n"))], fresh: [.main]).card.rows
    precondition(two.map(\.id) == ["main", "claude", "server"] && two[0].changed && !two[1].changed)
    precondition(two[1].ip == nil && two[1].message == "连不上 Claude" && two[2].country == "巴西", "同一个 IP 借用国家")
    print("✓ 交给界面的数据都对")

    if let folder {
        for s in IPStyle.allCases { for x in IPFixtures.all { draw("IP-\(s.title)-\(x.name)", IPCard(style: s, data: x.data) { _ in }.padding(8), folder) } }
        draw("IP-提醒", IPBanner(changes: IPFixtures.changes) {}, folder)
    }
    guard live else { return }
    var done = false
    Task {
        for l in Line.allCases where !l.urls.isEmpty {
            let r = await Lookup.ask(l)
            // 不写出完整 IP
            print("\(l.title)：" + (r.map { "查到了，\($0.countryName)，\($0.ip.contains(":") ? "IPv6" : "IPv4")" } ?? "查不到"))
        }
        let x = await Lookup.ask(.main), y = await Lookup.ask(.claude)
        if let x, let y { print(x.same(y) ? "两条是同一条线路" : "两条线路不一样") } else { print("没法比较") }
        done = true
    }
    while !done { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
}

@MainActor
private func draw<V: View>(_ name: String, _ view: V, _ folder: String) {
    let host = NSHostingView(rootView: view.background(Color(red: 0.2, green: 0.27, blue: 0.36)).environment(\.colorScheme, .dark))
    host.frame = NSRect(origin: .zero, size: host.fittingSize)
    let win = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
    win.appearance = NSAppearance(named: .darkAqua)
    win.contentView = host
    host.layoutSubtreeIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(0.2))
    guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
    host.cacheDisplay(in: host.bounds, to: rep)
    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: folder).appendingPathComponent(name + ".png"))
}

@main
struct Main {
    @MainActor static func main() {
        let app = NSApplication.shared
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--diagnose") {
            app.setActivationPolicy(.prohibited)
            diagnose(args.dropFirst(i + 1).first { !$0.hasPrefix("--") }, live: args.contains("--live"))
            return
        }
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}
