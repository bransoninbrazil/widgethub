// CreaDuckKit 1.13.0 设置页组件（SwiftUI，macOS 14+ / iOS 17+）
// 统一排版（所有接 CreaDuck 的软件都按这个来）：
//   ① CreaDuck 账号（最上面，先引导一键登录）
//   ② 版本（实现方式）分段选择，下面一句说明
//   ③ 这一版的每一步各一个分组，直接展开、不折叠；同一分组里依次是：
//      用哪个（CreaDuck / 其他服务商）→ 按厂商（最多 3 家，三列对齐）→ 全部模型
// 模型和 pick / rank 都以中转站 /v1/models 实时返回为准：打开设置时调用 kit.refresh()，不要写死或长期缓存。
import SwiftUI

/// 设计 token（和 EVERYAI 设计稿 1.0 一致，深浅色自适应）
public enum CDKTheme {
    static func dyn(_ light: UInt32, _ dark: UInt32) -> Color {
        #if os(macOS)
        Color(nsColor: NSColor(name: nil) { a in
            let v = a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255, blue: CGFloat(v & 0xFF) / 255, alpha: 1)
        })
        #else
        Color(uiColor: UIColor { t in
            let v = t.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255, blue: CGFloat(v & 0xFF) / 255, alpha: 1)
        })
        #endif
    }
    public static let paper = dyn(0xFFFFFF, 0x1C1C26)
    public static let ink = dyn(0x1C1C2B, 0xFCFBFF)
    public static let muted = dyn(0x68697C, 0xADB5C8)
    public static let edge = dyn(0xE5E6EF, 0x393946)
    public static let action = dyn(0x6546E9, 0x7151E4)
    /// 便宜 / 均衡 / 质量 的标签色
    public static func kind(_ k: CreaDuckKit.PickKind) -> Color {
        switch k { case .cheap: return dyn(0x007D60, 0x5ADDB6); case .balanced: return dyn(0x6546E9, 0xBAAEFF); case .quality: return dyn(0xC2620F, 0xFFC481) }
    }
    /// 厂商短名：去掉括号里的说明（「豆包（火山方舟-语音）」→「豆包」）
    public static func shortVendor(_ name: String) -> String {
        // 去掉括号里的补充和「语音」这类后缀，左侧标题列放得下
        var n = name.components(separatedBy: CharacterSet(charactersIn: "（(")).first?.trimmingCharacters(in: .whitespaces) ?? name
        for suf in [" 语音", " Speech", " Voice"] where n.hasSuffix(suf) { n = String(n.dropLast(suf.count)) }
        return n.isEmpty ? name : n
    }
}

/// 一步的完整分组（③）。宿主传入：选择的读写、其他服务商的配置界面、界面文字翻译
public struct CDKStepCard<Custom: View>: View {
    public var index: Int
    public var title: String
    public var solution: CreaDuckKit.Solution
    public var kit: CreaDuckKit
    public var connected: Bool
    public var local: String?                       // 本机完成的一步：显示这句话，不选模型
    public var vendors: [String]?                   // 这个版本限定的厂商（Plan.vendors[solution]），nil 不限
    @Binding public var selection: CreaDuckKit.Selection
    public var t: (String) -> String
    public var custom: () -> Custom

    public init(index: Int, title: String, solution: CreaDuckKit.Solution, kit: CreaDuckKit, connected: Bool, local: String? = nil,
                vendors: [String]? = nil,
                selection: Binding<CreaDuckKit.Selection>, t: @escaping (String) -> String = { $0 }, @ViewBuilder custom: @escaping () -> Custom) {
        self.index = index; self.title = title; self.solution = solution; self.kit = kit; self.connected = connected; self.local = local
        self.vendors = vendors
        self._selection = selection; self.t = t; self.custom = custom
    }

    private static var kinds: [CreaDuckKit.PickKind] { [.cheap, .balanced, .quality] }
    private var list: [CreaDuckKit.Model] { kit.catalog(for: solution, allowing: vendors) }
    private var current: String? {
        if let m = selection.model, list.contains(where: { $0.id == m }) { return m }
        return kit.model(for: solution, allowing: vendors)
    }
    /// 推荐理由：中转站的模型说明，没有就用档位说明
    private var reason: String {
        guard let id = current else { return "" }
        if let d = list.first(where: { $0.id == id })?.description, !d.isEmpty { return d }
        let kind = kit.featured(for: solution, allowing: vendors).first { $0.model.id == id }?.kind
            ?? kit.picks(for: solution, allowing: vendors).lazy.compactMap { $0.options.first { $0.model.id == id }?.kind }.first
        return kind.flatMap { CreaDuckKit.tierReason[$0] }.map(t) ?? ""
    }

    public var body: some View {
        Section {
            if let local {
                LabeledContent(t("使用"), value: local)
            } else {
                if ![.sttRealtime, .voiceChat, .image, .video].contains(solution) {
                    Picker(t("用哪个"), selection: Binding(get: { selection.source }, set: { src in
                        var v = selection; v.source = src
                        if src == .custom && v.endpoint == nil { v.endpoint = "current" }
                        selection = v
                    })) {
                        Text(t("CreaDuck（推荐）")).tag(CreaDuckKit.Selection.Source.creaduck)
                        Text(t("其他服务商")).tag(CreaDuckKit.Selection.Source.custom)
                    }
                    .pickerStyle(.segmented)
                }
                if selection.source == .custom && ![.sttRealtime, .voiceChat, .image, .video].contains(solution) {
                    if solution != .chat && solution != .translate {
                        Text(t("需要服务商支持 OpenAI 格式的接口（识别用 /audio/transcriptions，语音大模型用 input_audio）。"))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    custom()
                } else {
                    creaduck
                }
            }
        } header: {
            HStack(spacing: 6) {
                // 序号：实心小圆（①②③ 太小，像小圆点）
                Text("\(index + 1)").font(.system(size: 12, weight: .bold)).foregroundStyle(.white)
                    .frame(width: 20, height: 20).background(Circle().fill(CDKTheme.action))
                Text(title)
            }
        }
    }

    @ViewBuilder private var creaduck: some View {
        if !connected {
            Text(t("先在上面登录 CreaDuck，就能选这里的模型。")).font(.callout).foregroundStyle(.orange)
        } else if list.isEmpty {
            Text(t("中转站暂时没有这一步能用的模型。")).font(.callout).foregroundStyle(.orange)
        } else {
            let rec = Set(kit.featured(for: solution, allowing: vendors).map(\.model.id))
            ForEach(kit.picks(for: solution, allowing: vendors), id: \.vendor) { v in
                row(CDKTheme.shortVendor(v.vendorName), cells: Self.kinds.map { k in v.options.first { $0.kind == k } }, showVendor: false, recommended: rec)
            }
            Picker(t("全部模型"), selection: Binding(get: { current ?? "" }, set: { choose($0) })) {
                ForEach(groups, id: \.0) { g in
                    Section(g.1) { ForEach(g.2) { m in Text(m.id).tag(m.id) } }
                }
            }
            // 推荐理由：显示在所选模型下面
            if !reason.isEmpty {
                Text(reason).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func row(_ title: String, cells: [CreaDuckKit.Option?], showVendor: Bool, recommended: Set<String> = []) -> some View {
        // 同一行的按钮一样高；空位不撑高这一行
        HStack(alignment: .center, spacing: 6) {
            Text(title).font(.system(size: 12, weight: .medium)).foregroundStyle(CDKTheme.muted)
                .lineLimit(1).frame(width: 84, alignment: .leading)
            ForEach(0..<3, id: \.self) { i in
                if let o = cells[i] { chip(o, showVendor: showVendor, recommended: recommended.contains(o.model.id)) } else { Color.clear.frame(maxWidth: .infinity, maxHeight: 1) }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.top, recommended.isEmpty ? 0 : 4)
    }

    private func chip(_ o: CreaDuckKit.Option, showVendor: Bool, recommended: Bool = false) -> some View {
        let on = o.model.id == current
        return Button { choose(o.model.id) } label: {
            VStack(alignment: .leading, spacing: 1) {
                Text(t(o.kind.label) + (showVendor ? " · " + CDKTheme.shortVendor(o.model.vendorName) : ""))
                    .font(.system(size: 10.5, weight: .semibold)).lineLimit(1)
                    .foregroundStyle(on ? Color.white.opacity(0.9) : CDKTheme.kind(o.kind))
                // 模型名最多三行，不再截掉一半
                Text(o.model.id).font(.system(size: 11.5, weight: .medium)).lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .foregroundStyle(on ? Color.white : CDKTheme.ink)
            }
            .frame(maxWidth: .infinity, minHeight: 34, maxHeight: .infinity, alignment: .leading)
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 8).fill(on ? CDKTheme.action : CDKTheme.paper))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(on ? Color.clear : CDKTheme.edge))
            .overlay(alignment: .topTrailing) {
                // 中转站推荐的模型：「★ 推荐」骑在上边框右侧，不占文字的位置
                if recommended {
                    HStack(spacing: 2) {
                        Image(systemName: "star.fill").font(.system(size: 7, weight: .bold))
                        Text(recommendText).font(.system(size: 9.5, weight: .semibold)).lineLimit(1).fixedSize()
                    }
                    .foregroundStyle(on ? CDKTheme.action : Color.white)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Capsule().fill(on ? Color.white : CDKTheme.action))
                    .offset(x: -6, y: -8)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(o.model.description.isEmpty ? o.model.id : o.model.description)
    }

    /// 「推荐」：先用宿主的翻译，没有就按系统语言取内置写法
    private var recommendText: String {
        let s = t("推荐")
        if s != "推荐" { return s }
        let lang = Locale.preferredLanguages.first ?? "zh-Hans"
        let key = lang.hasPrefix("zh-Hant") || lang.hasPrefix("zh-TW") || lang.hasPrefix("zh-HK") ? "zh-Hant" : String(lang.prefix(2)) == "zh" ? "zh-Hans" : String(lang.prefix(2))
        return CreaDuckKit.recommendLabel[key] ?? "推荐"
    }

    private var groups: [(String, String, [CreaDuckKit.Model])] {
        var out: [(String, String, [CreaDuckKit.Model])] = []
        for m in list {
            if let i = out.firstIndex(where: { $0.0 == m.vendor }) { out[i].2.append(m) } else { out.append((m.vendor, CDKTheme.shortVendor(m.vendorName), [m])) }
        }
        return out
    }

    private func choose(_ id: String) { selection = CreaDuckKit.Selection(model: id) }
}

/// ① 账号分组：未登录时是一键登录卡片，登录后是邮箱、积分、充值 / 刷新 / 断开
public struct CDKAccountSection<Extra: View>: View {
    public var email: String?
    public var credits: Double?
    public var lowBalance: Bool
    public var waiting: Bool
    public var userCode: String
    public var error: String?
    public var t: (String) -> String
    public var connect: () -> Void, cancel: () -> Void, topup: () -> Void, refresh: () -> Void, disconnect: () -> Void
    public var extra: () -> Extra
    /// 装了 CREADUCK-API 时传 kit.hub：登录由它管理，按钮换成「由 CREADUCK-API 管理 / 打开 CREADUCK-API」
    public var hub: CreaDuckKit.HubState?
    public var openHub: (Bool) -> Void
    /// 传 kit.account?.subscription：订阅中时在邮箱下面显示「订阅中：方案，到期 日期」（1.13.0）
    public var subscription: CreaDuckKit.Subscription?

    public init(email: String?, credits: Double?, lowBalance: Bool, waiting: Bool, userCode: String, error: String?,
                t: @escaping (String) -> String = { $0 }, connect: @escaping () -> Void, cancel: @escaping () -> Void,
                topup: @escaping () -> Void, refresh: @escaping () -> Void, disconnect: @escaping () -> Void,
                hub: CreaDuckKit.HubState? = nil, openHub: @escaping (Bool) -> Void = { _ in },
                subscription: CreaDuckKit.Subscription? = nil,
                @ViewBuilder extra: @escaping () -> Extra) {
        self.subscription = subscription
        self.email = email; self.credits = credits; self.lowBalance = lowBalance; self.waiting = waiting; self.userCode = userCode
        self.error = error; self.t = t; self.connect = connect; self.cancel = cancel; self.topup = topup; self.refresh = refresh
        self.disconnect = disconnect; self.extra = extra
        self.hub = hub == .standalone ? nil : hub; self.openHub = openHub
    }

    public var body: some View {
        Section(t("CreaDuck 账号")) {
            if let email {
                HStack {
                    Image(systemName: "person.crop.circle.fill").foregroundStyle(CDKTheme.action)
                    Text(email.isEmpty ? t("已连接 CreaDuck") : email)
                    Spacer()
                    if let credits {
                        Text(t("可用积分") + " " + String(format: "%.2f", credits)).monospacedDigit()
                            .foregroundStyle(lowBalance ? .orange : .primary)
                    }
                }
                if let s = subscription, s.active {
                    Text(t("订阅中") + (s.plan.isEmpty ? "" : "：" + s.plan) + (s.expiresAt.map { "，" + t("到期") + " " + String($0.prefix(10)) } ?? ""))
                        .font(.caption).foregroundStyle(.secondary)
                }
                HStack {
                    Button(t("充值"), action: topup)
                    Button(t("刷新"), action: refresh)
                    Spacer()
                    if let hub {
                        if hub == .managed { Text(t("由 CREADUCK-API 管理")).font(.caption).foregroundStyle(.secondary) }
                        Button(t("打开 CREADUCK-API")) { openHub(false) }
                    } else {
                        Button(t("断开"), role: .destructive, action: disconnect)
                    }
                }
                if hub == .needLogin {
                    Text(t("请在 CREADUCK-API 登录，登录后这里会自动同步")).font(.caption).foregroundStyle(.orange)
                }
            } else if let hub {
                VStack(alignment: .leading, spacing: 10) {
                    Text(t(hub == .managed ? "正在同步 CREADUCK-API 的账号…" : "登录由 CREADUCK-API 管理：在 CREADUCK-API 登录后，这里会自动同步，不用再登录一次。"))
                        .font(.callout).foregroundStyle(.secondary)
                    Button { openHub(true) } label: {
                        Label(t("打开 CREADUCK-API"), systemImage: "arrow.up.forward.app").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent).controlSize(.large).tint(CDKTheme.action)
                    if let error { Text(error).font(.caption).foregroundStyle(.orange) }
                }
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    Text(t("登录一次 CreaDuck，所有厂商的模型都能用，积分统一充值，不用自己找 Key。"))
                        .font(.callout).foregroundStyle(.secondary)
                    if waiting {
                        HStack(spacing: 10) {
                            ProgressView().controlSize(.small)
                            Text(t("请在浏览器里登录或注册，然后点「授权」…"))
                            if !userCode.isEmpty { Text(userCode).font(.system(.body, design: .monospaced).weight(.bold)) }
                            Spacer()
                            Button(t("取消"), action: cancel)
                        }
                    } else {
                        Button(action: connect) {
                            Label(t("一键登录 CreaDuck"), systemImage: "bolt.fill").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent).controlSize(.large).tint(CDKTheme.action)
                        if let error { Text(error).font(.caption).foregroundStyle(.orange) }
                    }
                }
            }
            extra()
        }
    }
}

/// ② 版本分组
public struct CDKPlanSection: View {
    public var plans: [CreaDuckKit.Plan]
    @Binding public var plan: String
    public var note: String
    public var t: (String) -> String
    public init(plans: [CreaDuckKit.Plan], plan: Binding<String>, note: String, t: @escaping (String) -> String = { $0 }) {
        self.plans = plans; self._plan = plan; self.note = note; self.t = t
    }
    public var body: some View {
        Section(t("版本")) {
            Picker(t("版本"), selection: $plan) { ForEach(plans, id: \.id) { Text($0.name).tag($0.id) } }
                .pickerStyle(.segmented).labelsHidden()
            if !note.isEmpty { Text(note).font(.caption).foregroundStyle(.secondary) }
        }
    }
}

// MARK: - 积分提醒（macOS）：程序坞角标 + 图标上方的蓝色气泡 + 系统通知

#if os(macOS)
import AppKit
@preconcurrency import UserNotifications
import ApplicationServices

/// 用法（主线程）：
///   kit.onLowBalance = { a in Task { @MainActor in CDKBalanceAlert.show(a, topup: kit.topupURL) } }
///   kit.onBalanceRestored = { Task { @MainActor in CDKBalanceAlert.clear() } }
/// 气泡贴在本 App 的程序坞图标上方（用辅助功能读程序坞里图标的位置；没有权限、程序坞隐藏或在侧边时放在屏幕底部中间），8 秒后自己收起。
@MainActor
public enum CDKBalanceAlert {
    /// 同时发系统通知（点通知打开充值页）。宿主已有通知代理时可以关掉，自己处理
    public static var notify = true
    /// 气泡停留秒数
    public static var duration: TimeInterval = 8
    private static var panel: NSPanel?
    private static var hideTask: Task<Void, Never>?
    private static let notifyDelegate = NotifyDelegate()

    /// lang 不给就按系统语言；t 是宿主的翻译函数（给了且有译文就优先用）
    public static func show(_ a: CreaDuckKit.BalanceAlert, topup: URL?, lang: String? = nil) {
        let key = CreaDuckKit.langKey(lang)
        let s = CreaDuckKit.balanceText[key] ?? CreaDuckKit.balanceText["en"]!
        let f = NumberFormatter(); f.locale = Locale(identifier: key); f.maximumFractionDigits = 1; f.minimumFractionDigits = 0
        let n = f.string(from: NSNumber(value: a.available)) ?? String(format: "%.1f", a.available)
        let title = a.kind == .empty ? s[2] : s[0]
        let body = a.kind == .empty ? s[3] : s[1].replacingOccurrences(of: "{0}", with: n)
        // ① 程序坞：角标 + 跳一下
        NSApp.dockTile.badgeLabel = a.kind == .empty ? "0" : n
        NSApp.requestUserAttention(.informationalRequest)
        // ② 气泡
        bubble(title: title, body: body, topupLabel: s[4], laterLabel: s[5], rtl: key == "ar", topup: topup)
        // ③ 系统通知
        if notify { post(title: title, body: body, topup: topup) }
    }

    /// 充值后收起角标和气泡
    public static func clear() {
        NSApp.dockTile.badgeLabel = nil
        close()
    }

    public static func close() {
        hideTask?.cancel(); hideTask = nil
        guard let p = panel else { return }
        panel = nil
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.2; p.animator().alphaValue = 0 }, completionHandler: { p.orderOut(nil) })
    }

    private static func bubble(title: String, body: String, topupLabel: String, laterLabel: String, rtl: Bool, topup: URL?) {
        close()
        let view = CDKBalanceBubble(title: title, message: body, topupLabel: topupLabel, laterLabel: laterLabel,
                                    onTopup: { if let topup { NSWorkspace.shared.open(topup) }; close() },
                                    onLater: { close() })
            .environment(\.layoutDirection, rtl ? .rightToLeft : .leftToRight)
        let host = NSHostingView(rootView: view)
        let size = host.fittingSize
        let p = NSPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = false
        p.level = .statusBar; p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.contentView = host
        // 位置：图标正上方，尾巴对准图标中间
        let anchor = dockIconFrame()
        let screen = NSScreen.main?.visibleFrame ?? .zero
        var x = (anchor?.midX ?? screen.midX) - size.width / 2
        let y = (anchor.map { $0.maxY + 6 } ?? (screen.minY + 16))
        x = min(max(x, screen.minX + 8), screen.maxX - size.width - 8)
        p.setFrameOrigin(NSPoint(x: x, y: y))
        p.alphaValue = 0
        p.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { $0.duration = 0.25; p.animator().alphaValue = 1 }
        panel = p
        hideTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(duration * 1_000_000_000))
            if !Task.isCancelled { close() }
        }
    }

    /// 本 App 在程序坞里的图标位置（屏幕坐标，左下原点）；拿不到返回 nil
    static func dockIconFrame() -> NSRect? {
        guard AXIsProcessTrusted(),
              let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first else { return nil }
        let name = (Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
            ?? (Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String) ?? ProcessInfo.processInfo.processName
        func children(_ e: AXUIElement) -> [AXUIElement] {
            var v: CFTypeRef?
            guard AXUIElementCopyAttributeValue(e, kAXChildrenAttribute as CFString, &v) == .success else { return [] }
            return v as? [AXUIElement] ?? []
        }
        func attr(_ e: AXUIElement, _ k: String) -> CFTypeRef? {
            var v: CFTypeRef?
            return AXUIElementCopyAttributeValue(e, k as CFString, &v) == .success ? v : nil
        }
        for list in children(AXUIElementCreateApplication(dock.processIdentifier)) {
            for item in children(list) where (attr(item, kAXTitleAttribute) as? String) == name {
                var pos = CGPoint.zero, size = CGSize.zero
                guard let pv = attr(item, kAXPositionAttribute), let sv = attr(item, kAXSizeAttribute) else { continue }
                AXValueGetValue(pv as! AXValue, .cgPoint, &pos); AXValueGetValue(sv as! AXValue, .cgSize, &size)
                let top = NSScreen.screens.first?.frame.maxY ?? 0   // AX 用左上原点，换成 AppKit 的左下原点
                let r = NSRect(x: pos.x, y: top - pos.y - size.height, width: size.width, height: size.height)
                // 程序坞在左右两侧时不贴（气泡会盖住屏幕），交给底部中间
                if let s = NSScreen.screens.first(where: { $0.frame.contains(NSPoint(x: r.midX, y: r.midY)) }), r.minY > s.frame.minY + 200 { return nil }
                return r
            }
        }
        return nil
    }

    private static func post(title: String, body: String, topup: URL?) {
        guard Bundle.main.bundleIdentifier != nil else { return }
        let c = UNUserNotificationCenter.current()
        if c.delegate == nil { c.delegate = notifyDelegate }
        notifyDelegate.topup = topup
        c.requestAuthorization(options: [.alert, .sound]) { ok, _ in
            guard ok else { return }
            let n = UNMutableNotificationContent()
            n.title = title; n.body = body; n.sound = .default
            n.userInfo = ["cdk": "balance"]
            c.add(UNNotificationRequest(identifier: "cdk.balance", content: n, trigger: nil))
        }
    }

    final class NotifyDelegate: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
        var topup: URL?
        func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse, withCompletionHandler done: @escaping () -> Void) {
            if response.notification.request.content.userInfo["cdk"] as? String == "balance", let u = topup { NSWorkspace.shared.open(u) }
            done()
        }
        func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification, withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
            done([.banner, .sound])
        }
    }
}

/// 蓝色圆润气泡：两点眼睛的小脸 + 绿色四角星 + 去充值 / 稍后，底下小尾巴对准程序坞图标
public struct CDKBalanceBubble: View {
    var title: String, message: String, topupLabel: String, laterLabel: String
    var onTopup: () -> Void, onLater: () -> Void
    // 不用 @State（命令行 swiftc 没有 SwiftUI 宏插件），用一个小的可观察对象驱动动画
    final class Anim: ObservableObject { @Published var shown = false; @Published var twinkle = false }
    @ObservedObject private var anim = Anim()
    static let blue = Color(red: 0x2f / 255, green: 0x7b / 255, blue: 0xf5 / 255)
    static let green = Color(red: 0x2b / 255, green: 0xd4 / 255, blue: 0x7e / 255)

    /// animated: false 时直接显示（截图、预览用）
    public init(title: String, message: String, topupLabel: String, laterLabel: String, animated: Bool = true, onTopup: @escaping () -> Void, onLater: @escaping () -> Void) {
        self.title = title; self.message = message; self.topupLabel = topupLabel; self.laterLabel = laterLabel
        self.onTopup = onTopup; self.onLater = onLater
        if !animated { anim.shown = true }
    }

    public var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    ZStack {
                        Circle().fill(.white)
                        HStack(spacing: 7) { ForEach(0..<2, id: \.self) { _ in Capsule().fill(Self.blue).frame(width: 6, height: 13) } }
                    }.frame(width: 46, height: 46)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title).font(.system(size: 17, weight: .heavy, design: .rounded)).foregroundStyle(.white)
                        Text(message).font(.system(size: 13, weight: .medium, design: .rounded)).foregroundStyle(Color.white.opacity(0.88))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                HStack(spacing: 8) {
                    Spacer()
                    Button(laterLabel, action: onLater).buttonStyle(.plain)
                        .font(.system(size: 13, weight: .bold, design: .rounded)).foregroundStyle(Color.white.opacity(0.88))
                        .padding(.horizontal, 12).frame(height: 32)
                    Button(action: onTopup) {
                        Text(topupLabel).font(.system(size: 13, weight: .heavy, design: .rounded)).foregroundStyle(Self.blue)
                            .padding(.horizontal, 16).frame(height: 32).background(Capsule().fill(.white))
                    }.buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 18).padding(.top, 16).padding(.bottom, 14)
            .frame(width: 320)
            .background(RoundedRectangle(cornerRadius: 24, style: .continuous).fill(Self.blue))
            .overlay(alignment: .topTrailing) {
                Sparkle().fill(Self.green).frame(width: 26, height: 26).offset(x: 9, y: -11)
                    .scaleEffect(anim.twinkle ? 1.2 : 1).rotationEffect(.degrees(anim.twinkle ? 18 : 0))
            }
            Tail().fill(Self.blue).frame(width: 24, height: 13)
        }
        .padding(.top, 14).padding(.horizontal, 14).padding(.bottom, 4)
        .shadow(color: Self.blue.opacity(0.35), radius: 14, y: 8)
        .scaleEffect(anim.shown ? 1 : 0.4, anchor: .bottom).opacity(anim.shown ? 1 : 0)
        .onAppear {
            withAnimation(.spring(response: 0.45, dampingFraction: 0.55)) { anim.shown = true }
            withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) { anim.twinkle = true }
        }
    }

    struct Sparkle: Shape {
        func path(in r: CGRect) -> Path {
            var p = Path(); let c = CGPoint(x: r.midX, y: r.midY), w = r.width / 2, k = w * 0.16
            p.move(to: CGPoint(x: c.x, y: c.y - w))
            p.addQuadCurve(to: CGPoint(x: c.x + w, y: c.y), control: CGPoint(x: c.x + k, y: c.y - k))
            p.addQuadCurve(to: CGPoint(x: c.x, y: c.y + w), control: CGPoint(x: c.x + k, y: c.y + k))
            p.addQuadCurve(to: CGPoint(x: c.x - w, y: c.y), control: CGPoint(x: c.x - k, y: c.y + k))
            p.addQuadCurve(to: CGPoint(x: c.x, y: c.y - w), control: CGPoint(x: c.x - k, y: c.y - k))
            return p
        }
    }
    struct Tail: Shape {
        func path(in r: CGRect) -> Path {
            var p = Path()
            p.move(to: CGPoint(x: r.minX, y: r.minY)); p.addLine(to: CGPoint(x: r.maxX, y: r.minY))
            p.addQuadCurve(to: CGPoint(x: r.midX, y: r.maxY), control: CGPoint(x: r.midX + 3, y: r.maxY - 2))
            p.addQuadCurve(to: CGPoint(x: r.minX, y: r.minY), control: CGPoint(x: r.midX - 3, y: r.maxY - 2))
            return p
        }
    }
}

// MARK: - CreaDuckHub：出现在 CREADUCK-API 里，并跟随它的归纳（1.8.0 起交给 Induction 模块）
//
// 1.8.0 起程序坞 / ⌘Tab 归纳由同目录的 Induction.swift（Induction 模块，1.8.1 起为 1.0.1）负责，新接入直接用：
//   Induction.adopt(summary: "…", category: "效率", capabilities: ["对话"], fallback: { 软件自己的设置 ? .regular : .accessory })
// CreaDuckHub.adopt 保留为兼容包装：登记 + 归纳都转调 Induction.adopt；本来不在程序坞的软件（菜单栏软件）仍只登记、不受归纳影响。
// 另在 Info.plist 加 <key>CreaDuckKit</key><string>1.13.0</string>、<key>CreaDuckInduction</key><string>1.1.1</string>
// 和 <key>LSUIElement</key><true/>（以后台身份启动，由 Induction 按档位放出；否则归纳状态下再次 open 会被提回程序坞）。
// 约定：登记文件 ~/Library/Application Support/CreaDuck/apps/<bundle id>.json；hub.json 的 induction.default / induction.apps
// （旧字段 collectDock 兼容），变化时 CREADUCK-API 发分布式通知 com.creaduck.api.hub。CREADUCK-API 的 bundle id 是 com.creaduck.api。
// macOS 把程序坞和 ⌘Tab 绑在一起：归纳后两处都不出现。
@MainActor
public enum CreaDuckHub {
    public static let hubBundleID = "com.creaduck.api"
    public static let changed = Notification.Name("com.creaduck.api.hub")
    /// 共享目录；测试时可改到临时目录（只影响 register / collectDock / 账号跟随，Induction 固定用真实目录）
    public static var dir: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/CreaDuck", isDirectory: true)
    /// CREADUCK-API 是否已安装；测试时可替换
    public static var hubInstalled: () -> Bool = { NSWorkspace.shared.urlForApplication(withBundleIdentifier: hubBundleID) != nil }

    /// 兼容包装：登记到本机 + 按 CREADUCK-API 的归纳档位决定是否在程序坞 / ⌘Tab 显示（转调 Induction.adopt）
    public static func adopt(name: String? = nil, summary: String = "", category: String = "效率", capabilities: [String] = []) {
        let original = NSApp.activationPolicy()
        guard original == .regular else {
            // 本来不在程序坞的软件只登记
            register(name: name, summary: summary, category: category, capabilities: capabilities)
            return
        }
        Induction.adopt(name: name, summary: summary, category: category, capabilities: capabilities, fallback: { .regular })
    }

    /// CREADUCK-API 已安装且打开了旧的「统一收纳」（兼容旧字段；新代码看 Induction.level）
    public static var collectDock: Bool {
        guard hubInstalled(),
              let d = try? Data(contentsOf: dir.appendingPathComponent("hub.json")),
              let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return false }
        return j["collectDock"] as? Bool ?? false
    }

    /// 本来在程序坞的软件：收纳时 .accessory，否则 .regular；本来不在程序坞的不动
    public static func wantedPolicy(original: NSApplication.ActivationPolicy, collect: Bool) -> NSApplication.ActivationPolicy? {
        guard original == .regular else { return nil }
        return collect ? .accessory : .regular
    }

    /// 写登记文件（名字、位置、介绍、版本），返回写入的内容。adopt 已改由 Induction 登记，这里保留给菜单栏软件和测试
    @discardableResult
    public static func register(name: String? = nil, summary: String, category: String, capabilities: [String], bundle: Bundle = .main) -> [String: Any]? {
        guard let id = bundle.bundleIdentifier else { return nil }
        let info = bundle.infoDictionary ?? [:]
        let appsDir = dir.appendingPathComponent("apps", isDirectory: true)
        try? FileManager.default.createDirectory(at: appsDir, withIntermediateDirectories: true)
        let obj: [String: Any] = [
            "bundleID": id,
            "name": name ?? (info["CFBundleDisplayName"] ?? info["CFBundleName"]) as? String ?? id,
            "path": bundle.bundlePath,
            "summary": summary, "category": category, "capabilities": capabilities,
            "version": info["CFBundleShortVersionString"] as? String ?? "",
            "kit": CreaDuckKit.version, "induction": Induction.version, "updatedAt": ISO8601DateFormatter().string(from: Date()),
        ]
        if let d = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]) {
            try? d.write(to: appsDir.appendingPathComponent(id + ".json"), options: .atomic)
        }
        return obj
    }

    // MARK: 登录跟着 CREADUCK-API 走（1.7.0）
    //
    // 启动时调一次 CreaDuckHub.followAccount(kit: kit) { state in … }，之后它自己收 com.creaduck.api.account 通知、
    // 并在 kit.connect() 前再跟一次。装了 CREADUCK-API 且已登录 → 自动换成同一账号的密钥（不开浏览器），原来别的账号的密钥作废；
    // CREADUCK-API 退出登录 → 它发的密钥一并断开；没装 → 照旧自己登录。
    // 设置页：CDKAccountSection 传 hub: kit.hub 和 openHub: { CreaDuckHub.openCreaDuckAPI(login: $0) }。

    public static let accountChanged = Notification.Name("com.creaduck.api.account")
    public static let accountURL = URL(string: "creaduckapi://account")!
    public static let loginURL = URL(string: "creaduckapi://account?login=1")!
    public struct AccountState: Equatable, Sendable {
        public var state: CreaDuckKit.HubState
        public var email: String?
        public var changed: Bool
        /// 跟随失败的原因（此时 state 为 .standalone，退回普通登录）
        public var error: String? = nil
    }
    // 跟随状态会被主线程、通知和 connect() 前的跟随同时读写，统一经这把锁（1.13.0）
    private static let followLock = NSRecursiveLock()
    private static func followLocked<T>(_ f: () throws -> T) rethrows -> T { followLock.lock(); defer { followLock.unlock() }; return try f() }
    private static var _following = Set<ObjectIdentifier>()
    private static var _running: [ObjectIdentifier: Task<AccountState, Never>] = [:]
    private static var _stateHandlers: [ObjectIdentifier: (AccountState) -> Void] = [:]

    /// 打开 CREADUCK-API 的账号页；login: true 直接发起登录
    public static func openCreaDuckAPI(login: Bool = false) { NSWorkspace.shared.open(login ? loginURL : accountURL) }

    /// CREADUCK-API 的登录状态：hub.key 的内容，没登录（文件不存在）返回 nil
    public static func readHubKey() -> String? {
        guard let s = try? String(contentsOf: dir.appendingPathComponent("hub.key"), encoding: .utf8) else { return nil }
        let k = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return k.isEmpty ? nil : k
    }

    static func fingerprint(_ s: String) -> String {
        // 只存密钥的指纹，用来判断当前密钥是不是 CREADUCK-API 发的
        var h: UInt64 = 0xcbf29ce484222325
        for b in s.utf8 { h = (h ^ UInt64(b)) &* 0x100000001b3 }
        var h2: UInt64 = 0x84222325cbf29ce4
        for b in s.utf8.reversed() { h2 = (h2 ^ UInt64(b)) &* 0x100000001b3 }
        return String(format: "%016llx%016llx", h, h2)
    }
    static func markFile(_ client: String) -> URL {
        dir.appendingPathComponent("managed", isDirectory: true).appendingPathComponent(fingerprint("client:" + client) + ".key")
    }
    /// 用户在软件里自己退出的记号：有它时启动不跟随、不自动登录，直到用户再调 connect()（1.13.0）
    static func optOutFile(_ client: String) -> URL {
        dir.appendingPathComponent("managed", isDirectory: true).appendingPathComponent(fingerprint("optout:" + client) + ".off")
    }

    /// 跟随 CREADUCK-API 的账号，结果也写到 kit.hub 和 onState。第一次调用会顺便收通知、设好 kit.beforeConnect。
    @discardableResult
    public static func followAccount(kit: CreaDuckKit, onState: ((AccountState) -> Void)? = nil) async -> AccountState {
        let id = ObjectIdentifier(kit)
        if let onState { followLocked { _stateHandlers[id] = onState } }
        if followLocked({ _following.insert(id).inserted }) {
            kit.beforeConnect = { [weak kit] in
                guard let kit else { return .standalone }
                return await MainActor.run { Task { await followAccount(kit: kit) } }.value.state
            }
            let client = kit.config.client
            kit.onUserSignOut = {
                let f = optOutFile(client)
                try? FileManager.default.createDirectory(at: f.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? Data(String(Date().timeIntervalSince1970).utf8).write(to: f, options: .atomic)
                try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: f.path)
                try? FileManager.default.removeItem(at: markFile(client))
            }
            kit.onUserSignIn = { try? FileManager.default.removeItem(at: optOutFile(client)) }
            DistributedNotificationCenter.default().addObserver(forName: accountChanged, object: nil, queue: .main) { [weak kit] _ in
                guard let kit else { return }
                MainActor.assumeIsolated { _ = Task { await followAccount(kit: kit) } }
            }
        }
        // 同一时间只跑一次，避免连续通知时换发两把密钥
        // 查有没有在跑、没有就登记新的，在锁里一次做完
        let (t, isNew): (Task<AccountState, Never>, Bool) = followLocked {
            if let t = _running[id] { return (t, false) }
            let t = Task { @MainActor () -> AccountState in
            defer { followLocked { _running[id] = nil } }
            guard hubInstalled() else {
                kit.hub = nil
                return report(id, AccountState(state: .standalone, email: nil, changed: false))
            }
            // 用户自己退出过：不领密钥，按普通登录处理（standalone），等用户点登录
            if FileManager.default.fileExists(atPath: optOutFile(kit.config.client).path) {
                kit.hub = nil
                return report(id, AccountState(state: .standalone, email: nil, changed: false))
            }
            let mark = markFile(kit.config.client)
            let managed = kit.key.map { k in (try? String(contentsOf: mark, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) == fingerprint(k) } ?? false
            let hubKey = readHubKey()
            let r = await kit.followHub(hubKey: hubKey, managed: managed)
            if r.result != .error {
                if r.managed, let k = kit.key {
                    try? FileManager.default.createDirectory(at: mark.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try? Data(fingerprint(k).utf8).write(to: mark, options: .atomic)
                    try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: mark.path)
                } else { try? FileManager.default.removeItem(at: mark) }
            }
            // 跟随失败（如中转站 app-key 出错、网络不通）时不能报 managed：软件手里还是原来的密钥，
            // 退回普通登录（standalone），界面照常显示自己的账号和「登录 / 断开」，connect() 也走浏览器授权
            if r.result == .error {
                kit.hub = nil
                return report(id, AccountState(state: .standalone, email: nil, changed: false, error: r.error))
            }
            let state: CreaDuckKit.HubState = r.email != nil ? .managed : .needLogin
            kit.hub = (state, r.email)
            return report(id, AccountState(state: state, email: r.email, changed: r.result == .switched || r.result == .loggedOut))
        }
            _running[id] = t
            return (t, true)
        }
        _ = isNew
        return await t.value
    }
    private static func report(_ id: ObjectIdentifier, _ s: AccountState) -> AccountState { let h = followLocked { _stateHandlers[id] }; h?(s); return s }
}
#endif
