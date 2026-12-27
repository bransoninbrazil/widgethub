// 设置窗口、开机启动、从旧版本接手。点开关右上角的齿轮、右键开关或再次打开软件时出现
import AppKit
import ServiceManagement
import SwiftUI

// MARK: - 开机启动

@MainActor
final class LoginStart: ObservableObject {
    @Published private(set) var on = false
    @Published private(set) var note: String?

    init() { reload() }

    func reload() {
        let s = SMAppService.mainApp.status
        on = s == .enabled || s == .requiresApproval
        note = s == .requiresApproval ? "还需要在系统设置的「登录项」里允许" : nil
    }

    func set(_ want: Bool) {
        var failed: String?
        do {
            if want { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch { failed = error.localizedDescription }
        reload()
        if on != want, let failed { note = "没有设置成功：" + failed }
    }

    /// 第一次运行时默认打开，之后以用户的选择为准
    func enableOnFirstRun() {
        let d = UserDefaults.standard
        guard !d.bool(forKey: "loginStartAsked") else { return }
        d.set(true, forKey: "loginStartAsked")
        set(true)
    }
}

// MARK: - 从旧版本接手

@MainActor
enum Handover {
    /// 直接从安装包里运行时，组件和开机启动都会指向一个会消失的位置
    static var runningFromInstaller: Bool {
        let p = Bundle.main.bundlePath
        return p.hasPrefix("/Volumes/") || p.contains("/AppTranslocation/")
    }

    /// 停掉旧版的开关和组件，并停用旧版的开机启动。返回是否真的接手了什么
    static func run() -> Bool {
        var found = false
        let mine = Bundle.main.bundlePath + "/"
        let ids = ["local.widgethub"] + catalog.map(\.bundleID)
        for app in ids.flatMap({ NSRunningApplication.runningApplications(withBundleIdentifier: $0) }) {
            guard app.processIdentifier != ProcessInfo.processInfo.processIdentifier,
                  let path = app.bundleURL?.path, path.contains("/WidgetHub.app"),
                  !(path + "/").hasPrefix(mine) else { continue }
            app.terminate()
            found = true
        }
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        let agent = home.appendingPathComponent("Library/LaunchAgents/local.widgethub.plist")
        if fm.fileExists(atPath: agent.path) {
            let dir = home.appendingPathComponent("Library/Application Support/WidgetHub/旧版本")
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            try? fm.moveItem(at: agent, to: dir.appendingPathComponent("local.widgethub-\(Int(Date().timeIntervalSince1970)).plist"))
        }
        return found
    }
}

// MARK: - 设置窗口

struct SettingsView: View {
    @ObservedObject var hub: Hub
    @ObservedObject var login: LoginStart
    @ObservedObject var companion: Companion
    let manageMenuBar: () -> Void

    private var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—" }

    private var companionStatus: String {
        if companion.installed != nil { return "已安装" }
        switch companion.state {
        case .idle: return "还没安装"
        case .working(let s), .failed(let s): return s
        }
    }

    private static let row: CGFloat = 42

    /// 等确认的放最前面，然后是自带的，最后是另外安装的
    private var rowCount: Int { catalog.count + hub.waiting.count + hub.listedExtras.count }
    /// 最多露出六个，再多就往下滑；第七个渐隐，看得出下面还有
    private var listHeight: CGFloat { Self.row * (rowCount > 6 ? 6.6 : CGFloat(rowCount)) }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(hub.waiting) { extraRow($0) }
                    ForEach(catalog) { baseRow($0) }
                    ForEach(hub.listedExtras) { extraRow($0) }
                }
                .padding(.bottom, rowCount > 6 ? 16 : 0)     // 滑到底时，最后一行不被渐隐盖住
            }
            .frame(height: listHeight)
            .mask {
                VStack(spacing: 0) {
                    Rectangle()
                    LinearGradient(colors: [.black, .black.opacity(rowCount > 6 ? 0 : 1)], startPoint: .top, endPoint: .bottom)
                        .frame(height: 22)
                }
            }
            .padding(.vertical, 6)
            Divider().padding(.horizontal, 16)
            VStack(spacing: 0) {
                row(WidgetBadge(symbol: "power", on: login.on, size: 26), "开机自动打开", note: login.note) {
                    if login.note != nil { Button("去允许") { SMAppService.openSystemSettingsLoginItems() } }
                    toggle("开机自动打开", login.on) { login.set($0) }
                }
                row(WidgetBadge(symbol: "shippingbox", on: companion.installed != nil, size: 26), "CREADUCK-API", note: companionStatus) {
                    if companion.installed != nil {
                        Button("打开") { companion.open() }
                    } else if case .working = companion.state {
                        ProgressView().controlSize(.small)
                    } else {
                        Button("下载并安装") { companion.install() }
                    }
                }
            }
            .padding(.vertical, 6)
            HStack {
                Button("组件文件夹") { hub.openFolder() }
                    .buttonStyle(.link)
                    .help("另外下载的组件放进这里就能用，拿走就停用")
                if companion.installed != nil {
                    Button("更多组件") { companion.openStore() }
                        .buttonStyle(.link)
                        .help("在 CREADUCK-API 的 gitmefive 商城里下载组件")
                }
                Spacer()
                if let v = hub.store["local.widgethub"], WidgetHubInduction.newer(v, than: version), companion.installed != nil {
                    Button("更新到 \(v)") { companion.openUpdate("local.widgethub") }.buttonStyle(.link)
                } else {
                    Text("版本 \(version)").foregroundStyle(.secondary)
                }
            }
            .font(.system(size: 11))
            .padding(.horizontal, 16).padding(.bottom, 12)
            // 广告位：出厂关着，没有广告时不占位置
            AdSlotView(id: "settings.footer", kind: .native(.std)).padding(.horizontal, 8)
        }
        .controlSize(.small)
        .frame(width: 320)
        .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: 每一行

    private func row<Icon: View, Trailing: View>(_ icon: Icon, _ name: String, note: String?, @ViewBuilder _ trailing: () -> Trailing) -> some View {
        HStack(spacing: 10) {
            icon
            VStack(alignment: .leading, spacing: 0) {
                Text(name).font(.system(size: 13)).lineLimit(1).truncationMode(.tail).help(name)
                if let note { Text(note).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1).help(note) }
            }
            Spacer(minLength: 4)
            HStack(spacing: 8) { trailing() }.fixedSize()
        }
        .padding(.horizontal, 16)
        .frame(height: Self.row)
    }

    private func toggle(_ name: String, _ on: Bool, _ set: @escaping (Bool) -> Void) -> some View {
        Toggle(name, isOn: Binding(get: { on }, set: { value in if value != on { withAnimation(.snappy) { set(value) } } }))
            .labelsHidden().toggleStyle(.switch).controlSize(.mini).tint(WidgetBadge.green)
    }

    /// 打开 = 放进气泡框；显示还是隐藏在气泡框里点
    private func openButton(_ w: WidgetApp) -> some View {
        let on = hub.opened.contains(w.id)
        return Button { withAnimation(.snappy) { hub.setOpened(w, !on) } } label: {
            HStack(spacing: 3) {
                if on { Image(systemName: "checkmark").font(.system(size: 9, weight: .semibold)) }
                Text(on ? "已打开" : "打开")
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(on ? Color.secondary : Color.primary)
            .frame(width: 48)
        }
        .help(on ? "已放进气泡框，再点一下关闭" : "放进气泡框，并显示在桌面上")
        .accessibilityLabel(on ? "关闭\(w.name)" : "打开\(w.name)")
    }

    /// 商城里有新版才出现。没装 CREADUCK-API 就没有商城，不显示
    @ViewBuilder private func updateButton(_ w: WidgetApp) -> some View {
        if let v = hub.update(w), companion.installed != nil {
            Button("更新") { companion.openUpdate(w.bundleID) }.buttonStyle(.link).help("去 gitmefive 商城更新到 \(v)")
        }
    }

    private func baseRow(_ w: WidgetApp) -> some View {
        row(WidgetBadge(symbol: w.symbol, on: hub.opened.contains(w.id), size: 26, app: w.app), w.name, note: hub.launchProblem[w.id]) {
            updateButton(w)
            if w.setupNotification != nil { Button("一键配置") { hub.setup(w) }.buttonStyle(.link) }
            if w.editNotification != nil { Button(w.editTitle ?? "编辑") { hub.edit(w) }.buttonStyle(.link) }
            if w.id == "menubar" { Button("管理", action: manageMenuBar).buttonStyle(.link) }
            openButton(w)
        }
        .help(w.summary)
    }

    private func extraRow(_ x: ExtraWidget) -> some View {
        let note: String? = if case .broken(let why) = x.status { "不能使用 · " + why }
            else if hub.isBase(x) && !hub.isApproved(x) { "有新版 \(x.version) · 需要确认" }
            else if hub.changed(x) { "需要重新确认 · 内容有变化" }
            else if !hub.isApproved(x) { "需要确认 · 新组件" }
            else { hub.launchProblem[x.id] }
        return row(WidgetBadge(symbol: "puzzlepiece.extension", file: x.url, on: hub.isApproved(x) && hub.opened.contains(x.id), size: 26), x.name, note: note) {
            if hub.isApproved(x) {
                let w = WidgetApp(x)
                updateButton(w)
                if w.editNotification != nil { Button(w.editTitle ?? "编辑") { hub.edit(w) }.buttonStyle(.link) }
                openButton(w)
            } else if x.fingerprint != nil {
                Button("使用…") { confirm(x) }
            }
        }
        .help("版本 \(x.version)" + (x.summary.isEmpty ? "" : " · " + x.summary))
    }

    private func confirm(_ x: ExtraWidget) {
        let a = NSAlert()
        a.messageText = hub.isBase(x) ? "把「\(x.name)」换成 \(x.version) 吗？" : hub.changed(x) ? "「\(x.name)」的内容变了，继续使用吗？" : "要使用「\(x.name)」吗？"
        a.informativeText = "组件是会在你的 Mac 上运行的程序，请只使用你知道来源的。\n\n标识：\(x.id)\n位置：\(x.url.path)"
        a.addButton(withTitle: "使用")
        a.addButton(withTitle: "取消")
        if a.runModal() == .alertFirstButtonReturn { hub.approve(x) }
    }
}
