// 由 check.sh 编译运行：参数是图片文件夹、两份假安装包、代替「应用程序」、组件文件夹、登记文件夹的三个临时文件夹
import AppKit
import SwiftUI

@main @MainActor
struct Check {
    static func main() throws {
        let a = CommandLine.arguments
        NSApplication.shared.setActivationPolicy(.prohibited)

        let apps = URL(fileURLWithPath: a[4])
        try Companion.install(URL(fileURLWithPath: a[2]), to: apps)
        precondition(Bundle(url: apps.appendingPathComponent("CREADUCK-API.app"))?.bundleIdentifier == Companion.bundleID)
        do {
            try Companion.install(URL(fileURLWithPath: a[3]), to: apps)
            fatalError("已有同名软件时不应该覆盖")
        } catch { print("✓ 试装成功，已有时不覆盖") }

        UserDefaults.standard.removePersistentDomain(forName: "check")
        // 全新安装：桌面上只有开关，气泡框是空的
        let blank = Hub(places: .init(folder: URL(fileURLWithPath: a[4]), registry: URL(fileURLWithPath: a[4])))
        precondition(blank.enabled.subtracting(["balance"]).isEmpty && blank.opened.subtracting(["balance"]).isEmpty, "全新安装不应该自动打开组件")
        shot("气泡框-空", TrayView(hub: blank).size, TrayView(hub: blank).background(Color(nsColor: .windowBackgroundColor)), a[1], dark: false)
        print("✓ 全新安装时桌面上只有开关")
        // 后面按已经在用的人来查
        for k in ["enabled", "opened", "known"] { UserDefaults.standard.set(catalog.map(\.id), forKey: k) }
        let hub = Hub(places: .init(folder: URL(fileURLWithPath: a[5]), registry: URL(fileURLWithPath: a[6]), baseVersion: "1.2.0"))
        let companion = Companion()
        let paper = Color(nsColor: .windowBackgroundColor)
        let empty = Hub(places: .init(folder: URL(fileURLWithPath: a[4]), registry: URL(fileURLWithPath: a[4])))
        shot("设置", nil, SettingsView(hub: empty, login: LoginStart(), companion: companion, manageMenuBar: {}).background(paper), a[1], dark: false)
        wait { !hub.extras.isEmpty }
        func extra(_ id: String) -> ExtraWidget? { hub.extras.first { $0.id == id } }
        precondition(hub.extras.map(\.id).sorted() == ["test.a.widget", "test.b.widget", "test.c.widget"], "认出的组件不对：\(hub.extras)")
        precondition(extra("test.b.widget")!.fingerprint == nil, "改过的组件不应该能用")
        precondition(hub.waiting.count == 2 && hub.widgets.count == catalog.count, "没确认就启用了")
        hub.approve(extra("test.b.widget")!)
        hub.approve(extra("test.c.widget")!)
        precondition(hub.widgets.count == catalog.count + 1 && hub.waiting.map(\.id) == ["test.a.widget"])
        print("✓ 认出组件，确认后才启用，改坏的和冒充的不能用")
        print("CREADUCK-API：\(companion.installed?.path ?? "没装")")
        let blue = Color(red: 0.2, green: 0.27, blue: 0.36)
        func settings() -> some View { SettingsView(hub: hub, login: LoginStart(), companion: companion, manageMenuBar: {}).background(paper) }
        shot("设置-有新组件", nil, settings(), a[1], dark: false)
        shot("开关", NSSize(width: side, height: side), HubView(hub: hub, openTray: {}, openSettings: {}).background(blue), a[1], dark: true)
        // 气泡框：设置里打开就出现并点亮，点一下只变暗，关闭才拿走
        let clock = catalog.first { $0.id == "clock" }!
        hub.setOpened(clock, false)
        precondition(!hub.tray.contains { $0.id == "clock" } && !hub.enabled.contains("clock"))
        hub.setOpened(clock, true)
        precondition(hub.tray.contains { $0.id == "clock" } && hub.enabled.contains("clock"))
        hub.toggle(clock)
        precondition(hub.tray.contains { $0.id == "clock" } && !hub.enabled.contains("clock"))
        print("✓ 设置决定气泡框里有谁，气泡框决定显示还是隐藏")
        shot("气泡框-七个", TrayView(hub: hub).size, TrayView(hub: hub).background(paper), a[1], dark: false)
        empty.toggle(clock)
        shot("气泡框", TrayView(hub: empty).size, TrayView(hub: empty).background(paper), a[1], dark: false)
        shot("气泡框-深色", TrayView(hub: empty).size, TrayView(hub: empty).background(paper), a[1], dark: true)
        // 一键配置：登录好一个自动开下一个，跳过的不再打开
        var opened: [String] = [], closed: [String] = []
        let m = SetupModel(open: { opened.append($0) }, close: { closed.append($0) })
        m.begin([.init(id: "claude", name: "Claude", done: true), .init(id: "volc", name: "火山方舟", done: false), .init(id: "deepseek", name: "DeepSeek", done: false)])
        precondition(opened == ["volc"] && m.current == "volc", "已登录的不应该再打开")
        shot("一键配置", nil, SetupView(model: m) {}.background(paper), a[1], dark: false)
        m.update(done: ["claude", "volc"])
        wait { m.current == "deepseek" }
        precondition(opened == ["volc", "deepseek"] && closed == ["volc"])
        m.skip()
        precondition(m.finished && m.current == nil && closed == ["volc", "deepseek"])
        shot("一键配置-完成", nil, SetupView(model: m) {}.background(paper), a[1], dark: true)
        print("✓ 一键配置按顺序打开，跳过和完成都正常")
        // 世界时钟：存过的城市照旧，最多八个，一到八个都画出来
        UserDefaults.standard.removePersistentDomain(forName: "check.clock")
        let cd = UserDefaults(suiteName: "check.clock")!
        precondition((1...4).contains(ClockStore(cd).cities.count), "全新安装的城市数不对")
        cd.set(["北京", "新加坡", "迪拜", "巴黎", "伦敦", "纽约", "洛杉矶"].compactMap { n in CityList.all.first { $0.name == n }?.id }, forKey: "cities")
        let clocks = ClockStore(cd)
        precondition(clocks.cities.map(\.name) == ["北京", "新加坡", "迪拜", "巴黎", "伦敦", "纽约", "洛杉矶"], "旧城市没保留")
        clocks.query = "dongjing"
        precondition(clocks.results.first?.name == "东京")
        clocks.add(clocks.results[0])
        clocks.add(CityList.all.first { $0.name == "悉尼" }!)
        precondition(clocks.cities.count == 8 && clocks.full && ClockStore(cd).cities == clocks.cities, "上限或保存不对")
        for (q, n) in [("英格兰", "英国 / 伦敦"), ("uk", "英国 / 伦敦"), ("越南", "越南 / 河内"), ("越南", "越南 / 胡志明市"), ("胡志明", "越南 / 胡志明市"), ("hanoi", "越南 / 河内"),
                       ("美国", "美国 / 洛杉矶"), ("美国", "美国 / 檀香山"), ("deguo", "德国 / 柏林"), ("上海", "中国 / 北京"), ("新加坡", "新加坡"), ("香港", "中国香港"), ("saudi", "沙特阿拉伯 / 利雅得"), ("yn", "越南 / 河内")] {
            precondition(CityList.search(q).contains { $0.title == n }, "搜 \(q) 找不到 \(n)：\(CityList.search(q).prefix(8).map(\.title))")
        }
        precondition(CityList.search("越南").count == 2 && CityList.search("中国").filter { $0.country == "中国" }.count == 1 && CityList.search("英国").first?.name == "伦敦")
        precondition(Set(CityList.all.map(\.country)).count > 230 && CityList.search("").count > 230 && Set(CityList.all.map(\.id)).count == CityList.all.count, "国家不全或有重复")
        precondition(utcText(TimeZone(identifier: "Asia/Ho_Chi_Minh")!, Date()) == "UTC+7" && utcText(TimeZone(identifier: "Asia/Kolkata")!, Date()) == "UTC+5:30" && utcText(TimeZone(identifier: "America/Sao_Paulo")!, Date()) == "UTC-3")
        print("城市库：\(Set(CityList.all.map(\.country)).count) 个国家和地区，\(CityList.all.count) 个城市")
        clocks.query = "honolulu"
        precondition(clocks.results.contains { $0.name == "檀香山" })
        clocks.query = ""
        shot("时钟-选城市-满", nil, ClockSetupView(store: clocks) {}.background(paper), a[1], dark: false)
        for n in (1...8).reversed() {
            precondition(clocks.cities.count == n && ClockLayout.of(n).count == n)
            shot("时钟-\(n)", WidgetSize.medium, ClockView(store: clocks).background(blue), a[1], dark: true)
            if n == 4 { shot("时钟-选城市", nil, ClockSetupView(store: clocks) {}.background(paper), a[1], dark: false) }
            clocks.remove(clocks.cities.last!)
        }
        precondition(clocks.cities.count == 1, "至少要留一个城市")
        // 排第一的是主城市，突出显示；所在的城市另外框出。点排序主城市不动，其他正序倒序来回换
        let now = Date()
        func named(_ l: [String]) -> [City] { l.map { n in CityList.all.first { $0.name == n }! } }
        precondition(ClockLayout.of(6).split(named(["北京", "东京", "首尔", "新加坡", "香港", "台北"])).map { $0.map(\.name) } == [["北京", "东京", "首尔"], ["台北", "香港", "新加坡"]], "没有按顺时针走")
        Home.located = TimeZone(identifier: "America/Sao_Paulo")
        for n in 2...8 {
            let some = UserDefaults(suiteName: "check.clock.here")!
            some.set(named(Array(["北京", "圣保罗", "多哈", "硅谷", "柏林", "东京", "伦敦", "悉尼"].prefix(n))).map(\.id), forKey: "cities")
            some.set(["America/Sao_Paulo", TimeZone.current.identifier], forKey: "home")
            let store = ClockStore(some)
            precondition(ClockView.local(store.cities, now)?.name == "圣保罗", "框的不是所在的城市")
            if n == 5 {
                precondition(store.order == .manual)
                shot("时钟-选城市-没排", nil, ClockSetupView(store: store) {}.background(paper), a[1], dark: false)
                store.sort()
                precondition(store.order == .early && store.cities.map(\.name) == ["北京", "硅谷", "圣保罗", "柏林", "多哈"], "正序不对")
                store.sort()
                precondition(store.order == .late && store.cities.map(\.name) == ["北京", "多哈", "柏林", "圣保罗", "硅谷"], "倒序不对")
                store.move(store.cities[1], by: -1)
                precondition(store.cities.first?.name == "多哈" && ClockStore(some).cities == store.cities, "手动调的顺序没保存")
                let last = store.cities.last!
                store.place(last, at: 1)
                precondition(store.cities[1] == last && store.cities.count == 5, "拖动没排到位")
                store.place(last, at: 99)
                precondition(store.cities.last == last)
                store.query = "美国"
                shot("时钟-选城市-搜美国", nil, ClockSetupView(store: store) {}.background(paper), a[1], dark: false)
                store.query = ""
                store.place(store.cities.first { $0.name == "北京" }!, at: 0)
            }
            store.sort()
            if store.order != .early { store.sort() }
            shot("时钟-主城市-\(n)", WidgetSize.medium, ClockView(store: store).background(blue), a[1], dark: true)
            some.removePersistentDomain(forName: "check.clock.here")
        }
        Home.located = nil
        // 更新：时间服务器的回信、所在地、提示的话
        let sent = Date(timeIntervalSince1970: 1_800_000_000), received = sent.addingTimeInterval(0.2)
        var reply = [UInt8](repeating: 0, count: 48)
        reply[0] = 0x24; reply[1] = 1
        let server = UInt32(1_800_000_000 + 2_208_988_800 + 5)
        for i in [32, 40] { for k in 0..<4 { reply[i + k] = UInt8(truncatingIfNeeded: server >> UInt32(24 - 8 * k)) } }
        precondition(abs(NetTime.offset(Data(reply), sent: sent, received: received)! - 4.9) < 0.01, "对时算错")
        precondition(NetTime.offset(Data(reply.prefix(40)), sent: sent, received: received) == nil)
        precondition(ClockStore.timeWords(0.2) == "时间准确" && ClockStore.timeWords(5) == "已对时，电脑慢了 5 秒" && ClockStore.timeWords(-120) == "已对时，电脑快了 2 分钟")
        let trip = UserDefaults(suiteName: "check.clock.trip")!
        trip.set(named(["北京", "圣保罗"]).map(\.id), forKey: "cities")
        let t = ClockStore(trip)
        precondition(t.arrive("圣保罗", TimeZone(identifier: "America/Sao_Paulo")!) == "圣保罗时区" && t.cities.count == 2)
        precondition(offsetLabel(now, TimeZone(identifier: "America/Sao_Paulo")!) == "本地")
        precondition(t.arrive("柏林市", TimeZone(identifier: "Europe/Berlin")!) == "柏林时区，已加上" && t.cities.map(\.name) == ["北京", "圣保罗", "柏林"])
        precondition(ClockStore(trip).cities.count == 3)
        t.say("柏林时区，已加上 · 时间准确")
        shot("时钟-更新后", WidgetSize.medium, ClockView(store: t).background(blue), a[1], dark: true)
        trip.removePersistentDomain(forName: "check.clock.trip")
        Home.located = nil
        UserDefaults.standard.removePersistentDomain(forName: "check.clock")
        print("✓ 世界时钟：旧城市保留，搜索、上限和八种排版正常")

        // 自带组件的单独更新：版本更高才出现，确认后换过去，不多占一行
        let newer = URL(fileURLWithPath: a[5]).appendingPathComponent("ClockWidget.app")
        let plist = newer.appendingPathComponent("Contents/Info.plist")
        let info = NSMutableDictionary(contentsOf: plist)!
        info["CFBundleShortVersionString"] = "1.10.0"
        try info.write(to: plist)
        let sign = Process()
        sign.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        sign.arguments = ["--force", "--sign", "-", newer.path]
        try sign.run(); sign.waitUntilExit()
        wait { extra("local.clockwidget")?.fingerprint != nil }
        let count = hub.widgets.count
        precondition(hub.waiting.contains { $0.id == "local.clockwidget" } && hub.widgets.first { $0.id == "clock" }!.external == nil, "没确认就换了新版")
        hub.approve(extra("local.clockwidget")!)
        precondition(hub.widgets.count == count && hub.widgets.first { $0.id == "clock" }!.external != nil
                     && !hub.listedExtras.contains { $0.id == "local.clockwidget" }, "新版没有换上")
        print("✓ 自带组件的新版确认后才换上")

        // WidgetHub Induction：单独放着的才登记，登记了就能认出来；商城有更高版本才提示
        typealias Bond = WidgetHubInduction
        precondition(Bond.place("/Applications/WidgetHub.app/Contents/Helpers/ClockWidget.app") == .managed
                     && Bond.place(Bond.folder.path + "/AWidget.app") == .managed
                     && Bond.place("/Volumes/x/AWidget.app") == .temporary && Bond.place("/Applications/AWidget.app") == .standalone)
        precondition(Bond.newer("1.10", than: "1.9.9") && !Bond.newer("1.0", than: "1.0.0") && !Bond.newer("1.0", than: "1.1"))
        precondition(Bond.updateLink("local.clockwidget")!.absoluteString == "creaduckapi://store/app?id=local.clockwidget&action=update")
        let own = URL(fileURLWithPath: a[6]).appendingPathComponent("own"), updates = own.appendingPathComponent("updates.json")
        let far = own.appendingPathComponent("DWidget.app")
        try FileManager.default.createDirectory(at: own, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: extra("test.c.widget")!.url, to: far)
        precondition(Bond.register(id: "test.c.widget", path: far.path, version: "1.2.0", to: own))
        try Data(#"{"schema":1,"apps":{"local.clockwidget":{"version":"99.0"},"local.ipwidget":{"version":"0.0"},"local.widgethub":{"version":"99.0"}}}"#.utf8).write(to: updates)
        let nowhere = URL(fileURLWithPath: a[4])
        let bound = Hub(places: .init(folder: nowhere, registry: nowhere, own: own, updates: updates))
        wait { bound.extras.contains { $0.id == "test.c.widget" && $0.fingerprint != nil } && !bound.store.isEmpty }
        precondition(bound.update(catalog.first { $0.id == "clock" }!) == "99.0" && bound.update(catalog.first { $0.bundleID == "local.ipwidget" }!) == nil, "更新提示不对")
        // 检查时旁边没有自带组件，版本都读成 0，所以上面只能查「一样」；「更低」用已经换上的 1.10.0 时钟查
        let lower = own.appendingPathComponent("lower.json")
        try Data(#"{"schema":1,"apps":{"local.clockwidget":{"version":"1.9"}}}"#.utf8).write(to: lower)
        let kept = Hub(places: .init(folder: URL(fileURLWithPath: a[5]), registry: nowhere, baseVersion: "1.2.0", updates: lower))
        wait { kept.widgets.contains { $0.id == "clock" && $0.external != nil } && !kept.store.isEmpty }
        let keptClock = kept.widgets.first { $0.id == "clock" }!
        precondition(keptClock.version == "1.10.0" && kept.update(keptClock) == nil, "商城版本更低时不该提示")
        shot("设置-有更新", nil, SettingsView(hub: bound, login: LoginStart(), companion: companion, manageMenuBar: {}).background(paper), a[1], dark: false)
        print("✓ WidgetHub Induction：登记后能认出，更新提示正确")

        // 内容换了要重新确认，拿走就消失
        let c = extra("test.c.widget")!
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        p.arguments = ["--force", "--sign", "-", "--identifier", "changed", c.url.path]
        try p.run(); p.waitUntilExit()
        wait { hub.waiting.count == 2 }
        precondition(hub.changed(extra("test.c.widget")!) && hub.widgets.count == catalog.count)
        try FileManager.default.removeItem(at: URL(fileURLWithPath: a[5]).appendingPathComponent("AWidget.app"))
        wait { extra("test.a.widget") == nil }
        UserDefaults.standard.removePersistentDomain(forName: "check")
        print("✓ 内容变了会重新确认，拿走就停用")
    }

    static func wait(_ done: () -> Bool) {
        let end = Date().addingTimeInterval(15)
        while !done() {
            precondition(Date() < end, "等太久了")
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        }
    }

    static func shot<V: View>(_ name: String, _ size: NSSize?, _ view: V, _ folder: String, dark: Bool) {
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(origin: .zero, size: size ?? host.fittingSize)
        let win = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        win.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        win.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { fatalError("画不出 \(name)") }
        host.cacheDisplay(in: host.bounds, to: rep)
        try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: folder).appendingPathComponent("\(name).png"))
    }
}
