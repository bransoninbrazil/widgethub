// 桌面 AI 用量小组件 —— 与储存空间小组件同尺寸、同玻璃风格
// 数据全部来自本机各应用自己写下的缓存，不联网：
//   Codex    ~/.codex/sessions/**/rollout-*.jsonl 里最新的 rate_limits
//   Grok Bot ~/Library/Application Support/Grok Bot/sand-client-persistence 里的 weekly-usage 缓存
//   Claude   ~/.claude.json 里的套餐；用量由内置 claude.ai 网页视图读取（见 ClaudeWeb.swift）
import AppKit
import SwiftUI
import Combine

// MARK: - 数据模型

struct ToolUsage: Identifiable {
    let id: String
    var name: String
    var plan: String?
    var percent: Double?          // 0...100
    var window: String?           // “周额度”“5 小时”
    var resetsAt: Date?
    var updatedAt: Date?
    var note: String?             // 无数据时的提示
    var needsLogin = false
    /// 已经读到数字
    var ready: Bool { !needsLogin && (percent != nil || amount != nil) }
    var appPath: String?
    var link: URL?
    var symbol: String? = nil       // 没有本机应用时用的图标
    var symbolColor: Color? = nil
    var amount: String? = nil       // 金额类（余额），代替百分比显示
    var webSource: String? = nil    // 由内置网页读取的服务
    var extra: String? = nil        // 第二行补充信息（如火山方舟：5 小时用量 · 账户余额）
}

let home = FileManager.default.homeDirectoryForCurrentUser

/// 排查用日志：~/Library/Application Support/AIUsageWidget/debug.log
func dlog(_ msg: String) {
    let url = home.appendingPathComponent("Library/Application Support/AIUsageWidget/debug.log")
    let line = "\(Date().formatted(date: .omitted, time: .standard)) \(msg)\n"
    if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close() }
    else { try? line.write(to: url, atomically: true, encoding: .utf8) }
}

func readJSON(_ url: URL) -> Any? {
    guard let d = try? Data(contentsOf: url) else { return nil }
    return try? JSONSerialization.jsonObject(with: d)
}

func windowLabel(minutes: Double?) -> String? {
    guard let m = minutes else { return nil }
    if m >= 10000 { return "周额度" }
    if m >= 1440 { return "\(Int(m / 1440)) 天额度" }
    return "\(Int(m / 60)) 小时额度"
}

func planName(_ raw: String?) -> String? {
    guard let r = raw, !r.isEmpty else { return nil }
    let map = ["claude_pro": "Pro", "claude_max": "Max", "pro": "Pro", "plus": "Plus",
               "team": "Team", "business": "Business", "enterprise": "Enterprise", "free": "Free"]
    return map[r.lowercased()] ?? r.prefix(1).uppercased() + r.dropFirst()
}

// MARK: Codex

func loadCodex() -> ToolUsage {
    var u = ToolUsage(id: "codex", name: "Codex", appPath: "/Applications/ChatGPT.app",
                      link: URL(string: "https://chatgpt.com/codex/settings/usage"))
    let root = home.appendingPathComponent(".codex/sessions")
    let fm = FileManager.default
    var files: [(URL, Date)] = []
    if let e = fm.enumerator(at: root, includingPropertiesForKeys: [.contentModificationDateKey]) {
        for case let f as URL in e where f.pathExtension == "jsonl" {
            let d = (try? f.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            files.append((f, d))
        }
    }
    files.sort { $0.1 > $1.1 }

    var best: (rl: [String: Any], ts: Date)? = nil
    for (f, _) in files.prefix(6) {
        guard let text = tail(of: f, bytes: 256 * 1024) else { continue }
        for line in text.split(separator: "\n").reversed() where line.contains("\"rate_limits\"") {
            guard let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  let p = obj["payload"] as? [String: Any],
                  let rl = p["rate_limits"] as? [String: Any] else { continue }
            let ts = (obj["timestamp"] as? String).flatMap { ISO8601DateFormatter.withFractional.date(from: $0) } ?? .distantPast
            if best == nil || ts > best!.ts { best = (rl, ts) }
            break
        }
    }

    // 套餐兜底：auth.json 里 id_token 的声明
    if let a = readJSON(home.appendingPathComponent(".codex/auth.json")) as? [String: Any],
       let tok = (a["tokens"] as? [String: Any])?["id_token"] as? String {
        let parts = tok.split(separator: ".")
        if parts.count > 1 {
            var s = String(parts[1]).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
            s += String(repeating: "=", count: (4 - s.count % 4) % 4)
            if let d = Data(base64Encoded: s),
               let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
               let auth = j["https://api.openai.com/auth"] as? [String: Any] {
                u.plan = planName(auth["chatgpt_plan_type"] as? String)
            }
        }
    }

    guard let b = best else { u.note = "暂无记录，用一次 Codex 后出现"; return u }
    if let p = b.rl["plan_type"] as? String { u.plan = planName(p) }
    // 取已用比例更高的那个窗口（主窗口 / 次窗口）
    let windows = ["primary", "secondary"].compactMap { b.rl[$0] as? [String: Any] }
    if let w = windows.max(by: { ($0["used_percent"] as? Double ?? 0) < ($1["used_percent"] as? Double ?? 0) }) {
        let reset = (w["resets_at"] as? Double).map { Date(timeIntervalSince1970: $0) }
        u.resetsAt = reset
        u.window = windowLabel(minutes: w["window_minutes"] as? Double)
        u.percent = (reset.map { $0 < Date() } ?? false) ? 0 : (w["used_percent"] as? Double ?? 0)
    }
    u.updatedAt = b.ts
    return u
}

/// 只读文件末尾一段，避免每分钟整读几十 MB 的会话日志
func tail(of url: URL, bytes: UInt64) -> String? {
    guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
    defer { try? h.close() }
    let size = (try? h.seekToEnd()) ?? 0
    try? h.seek(toOffset: size > bytes ? size - bytes : 0)
    guard let d = try? h.readToEnd() else { return nil }
    return String(decoding: d, as: UTF8.self)
}

extension ISO8601DateFormatter {
    static let withFractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
}

// MARK: Grok Bot

func loadGrok() -> ToolUsage {
    var u = ToolUsage(id: "grok", name: "Grok Bot", appPath: "/Applications/Grok Bot.app")
    let dir = home.appendingPathComponent("Library/Application Support/Grok Bot/sand-client-persistence")
    let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey])) ?? []
    for f in files where f.pathExtension == "blob" {
        let size = (try? f.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        guard size < 8192,
              let j = readJSON(f) as? [String: Any],
              let reading = (j["value"] as? [String: Any])?["reading"] as? [String: Any],
              let usage = reading["usage"] as? [String: Any],
              let pct = usage["percentUsed"] as? Double else { continue }
        u.plan = (usage["unifiedPlanName"] as? String) ?? (usage["grokPlanLabel"] as? String)
        let reset = (usage["nextResetMs"] as? Double).map { Date(timeIntervalSince1970: $0 / 1000) }
        u.resetsAt = reset
        u.percent = (reset.map { $0 < Date() } ?? false) ? 0 : pct
        u.window = "周额度"
        u.updatedAt = (reading["readAtMs"] as? Double).map { Date(timeIntervalSince1970: $0 / 1000) }
        return u
    }
    u.note = "打开 Grok Bot 后出现"
    return u
}

// MARK: Claude

func loadClaude() -> ToolUsage {
    var u = ToolUsage(id: "claude", name: "Claude", appPath: "/Applications/Claude.app",
                      link: URL(string: "https://claude.ai/settings/usage"))
    if let j = readJSON(home.appendingPathComponent(".claude.json")) as? [String: Any],
       let oa = j["oauthAccount"] as? [String: Any] {
        u.plan = planName(oa["organizationType"] as? String)
    }
    // 用量来自小组件内置的 claude.ai 网页视图（ClaudeWeb.swift）写下的缓存；
    // 也兼容 Claude Code 状态栏脚本写的 ~/.claude/usage-cache.json
    var needsLogin = false
    for cache in [claudeUsageCache, home.appendingPathComponent(".claude/usage-cache.json")] {
        guard let c = readJSON(cache) as? [String: Any] else { continue }
        if c["needs_login"] as? Bool == true { needsLogin = true; continue }
        let now = Date()
        let windows = [("five_hour", "5 小时额度"), ("seven_day", "周额度"), ("seven_day_opus", "Opus 周额度")]
            .compactMap { k, label -> (key: String, pct: Double, reset: Date?, label: String)? in
                guard let w = c[k] as? [String: Any], let p = (w["used_percentage"] as? NSNumber)?.doubleValue else { return nil }
                let reset = (w["resets_at"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) }
                return (k, (reset.map { $0 < now } ?? false) ? 0 : p, reset, label)   // 已过重置时间按 0 算
            }
        // 进度条 = 5 小时用量；周额度（和 Opus 周额度）放在第二行小字
        if let main = windows.first(where: { $0.key == "five_hour" }) ?? windows.first {
            u.percent = main.pct
            u.resetsAt = main.pct > 0 ? main.reset : nil
            u.window = main.label
            u.updatedAt = (c["updated_at"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) }
            let extras = windows.filter { $0.key != main.key }.map { w -> String in
                var s = "\(w.label) \(formatPct(w.pct))"
                if w.pct > 0, let r = relativeReset(w.reset) { s += " · \(r)" }
                return s
            }
            u.extra = extras.isEmpty ? nil : extras.joined(separator: " ｜ ")
            return u
        }
    }
    u.needsLogin = needsLogin
    u.note = needsLogin ? "点按登录 Claude，显示用量" : "正在读取用量…"
    return u
}

// MARK: - 状态

@MainActor
final class Usage: ObservableObject {
    @Published var tools: [ToolUsage] = []
    @Published var editing = false
    var showConfig: (() -> Void)?
    // 顺序与隐藏项保存在偏好设置里
    @Published var order: [String] = UserDefaults.standard.stringArray(forKey: "order") ?? ["claude", "codex", "grok"] {
        didSet { UserDefaults.standard.set(order, forKey: "order") }
    }
    @Published var hidden: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "hidden") ?? []) {
        didSet { UserDefaults.standard.set(Array(hidden), forKey: "hidden") }
    }
    /// 第一次安装时先不显示的：读到数据（用过或登录好）就自动出现；用户自己隐藏的不算
    private var pending = Set(UserDefaults.standard.stringArray(forKey: "pending") ?? []) {
        didSet { UserDefaults.standard.set(Array(pending), forKey: "pending") }
    }
    /// 同步到 iPhone：写进 iCloud 云盘，所以要用户自己打开
    @Published var phoneSync = UserDefaults.standard.bool(forKey: "phoneSync") {
        didSet { UserDefaults.standard.set(phoneSync, forKey: "phoneSync"); if phoneSync { refresh() } }
    }
    private var timer: Timer?

    /// 按用户顺序排列；新出现的工具排在最后
    var ordered: [ToolUsage] {
        tools.sorted { (order.firstIndex(of: $0.id) ?? 99) < (order.firstIndex(of: $1.id) ?? 99) }
    }
    var visible: [ToolUsage] { ordered.filter { !hidden.contains($0.id) } }
    /// 系统中号 344×164；超过 3 行时变成大号 344×344
    var preferredHeight: CGFloat { (editing ? tools.count : visible.count) > 3 ? 344 : 164 }

    func move(_ id: String, by delta: Int) {
        var ids = ordered.map(\.id)
        guard let i = ids.firstIndex(of: id) else { return }
        let j = i + delta
        guard ids.indices.contains(j) else { return }
        ids.swapAt(i, j)
        order = ids
    }

    /// 一键配置要问的：显示着的，加上还没用过的
    var setupTools: [ToolUsage] { ordered.filter { ["claude", "volc", "deepseek"].contains($0.id) && (!hidden.contains($0.id) || pending.contains($0.id)) } }

    func toggleHidden(_ id: String) {
        pending.remove(id)
        if hidden.contains(id) { hidden.remove(id) } else { hidden.insert(id) }
    }

    init() {
        let d = UserDefaults.standard
        if d.object(forKey: "phoneSync") == nil {
            // 有窗口位置说明是旧版升级上来的，一切照旧
            let fresh = d.object(forKey: "NSWindow Frame AIUsageWidget") == nil
            phoneSync = !fresh
            if fresh {
                hidden = ["codex", "grok", "volc", "deepseek"]
                pending = hidden
            }
            // init 里赋值不会触发 didSet
            d.set(phoneSync, forKey: "phoneSync")
            d.set(Array(hidden), forKey: "hidden")
            d.set(Array(pending), forKey: "pending")
        }
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    @Published var refreshing = false
    @Published var spin = 0.0

    /// 立即全部刷新：本机记录 + Claude + 火山方舟 / DeepSeek 页面
    func refreshAll() {
        refreshing = true
        refresh()
        Task { await ClaudeWeb.shared.fetch() }
        for s in Sources.all { s.reload() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
            self?.refresh()
            self?.refreshing = false
        }
    }

    func refresh() {
        Task.detached(priority: .utility) {
            let list = [loadClaude(), loadCodex(), loadGrok(), loadVolc(), loadDeepSeek()]
            await MainActor.run { [weak self] in
                guard let self else { return }
                let found = self.pending.intersection(list.filter(\.ready).map(\.id))
                if !found.isEmpty {
                    self.pending.subtract(found)
                    self.hidden.subtract(found)
                }
                self.tools = list
                if self.phoneSync { writePhoneSnapshot(self.visible) }   // 同步给 iPhone 小组件
            }
        }
    }
}

// MARK: - 格式化

func relativeReset(_ d: Date?) -> String? {
    guard let d else { return nil }
    let s = d.timeIntervalSinceNow
    if s <= 0 { return "已重置" }
    let h = Int(s / 3600)
    if h >= 24 { return "\(h / 24) 天 \(h % 24) 小时后重置" }
    if h >= 1 { return "\(h) 小时后重置" }
    return "\(max(Int(s / 60), 1)) 分钟后重置"
}

// MARK: - 视图

struct AppIcon: View {
    let path: String?
    var symbol: String? = nil
    var color: Color? = nil
    var body: some View {
        if let p = path, FileManager.default.fileExists(atPath: p) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: p))
                .resizable().interpolation(.high)
                .frame(width: 26, height: 26)
        } else {
            // 仿应用图标：圆角方块 + 符号
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(LinearGradient(colors: [(color ?? .gray).opacity(0.95), (color ?? .gray).opacity(0.7)],
                                     startPoint: .top, endPoint: .bottom))
                .overlay(Image(systemName: symbol ?? "sparkles")
                    .font(.system(size: 12, weight: .semibold)).foregroundStyle(.white))
                .frame(width: 22, height: 22)
                .frame(width: 26, height: 26)
        }
    }
}

struct Row: View {
    let t: ToolUsage

    var barColor: Color {
        guard let p = t.percent else { return .white.opacity(0.5) }
        if p >= 90 { return Color(red: 1.0, green: 0.42, blue: 0.40) }
        if p >= 70 { return Color(red: 1.0, green: 0.72, blue: 0.30) }
        return .white.opacity(0.9)
    }

    var body: some View {
        HStack(spacing: 10) {
            AppIcon(path: t.appPath, symbol: t.symbol, color: t.symbolColor)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(t.name).font(.system(size: 12, weight: .semibold))
                    if let plan = t.plan {
                        Text(plan)
                            .font(.system(size: 9, weight: .bold))
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .background(Capsule().fill(.white.opacity(0.2)))
                    }
                    Spacer(minLength: 4)
                    if let p = t.percent {
                        Text(String(format: "%.0f%%", p))
                            .font(.system(size: 12, weight: .semibold))
                            .monospacedDigit()
                    } else if let a = t.amount {
                        Text(a)
                            .font(.system(size: 12, weight: .semibold))
                            .monospacedDigit()
                    }
                }
                if t.percent != nil {
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(.white.opacity(0.18))
                            Capsule().fill(barColor)
                                .frame(width: max(geo.size.width * CGFloat(min(t.percent! / 100, 1)), 4))
                        }
                    }
                    .frame(height: 4)
                    Text([t.window, relativeReset(t.resetsAt)].compactMap { $0 }.joined(separator: " · "))
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.62))
                } else if t.amount != nil {
                    Text(t.window ?? "")
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.62))
                } else {
                    Text(t.note ?? "")
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.62))
                }
                if let e = t.extra {
                    Text(e)
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.62))
                        .lineLimit(1)
                }
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            dlog("tap row \(t.id) needsLogin=\(t.needsLogin) webSource=\(t.webSource ?? "-")")
            if let w = t.webSource, let src = Sources.all.first(where: { $0.id == w }) { src.showWindow(autoClose: t.needsLogin) }
            else if t.needsLogin { ClaudeWeb.shared.showLogin() }
            else if let l = t.link { NSWorkspace.shared.open(l) }
            else if let p = t.appPath { NSWorkspace.shared.open(URL(fileURLWithPath: p)) }
        }
    }
}

/// 右下角的 ↻：点一下立即刷新所有数据（同时也会同步给 iPhone）
struct RefreshButton: View {
    @ObservedObject var u: Usage
    var body: some View {
        Button {
            withAnimation(.linear(duration: 0.8)) { u.spin += 360 }
            u.refreshAll()
        } label: {
            Image(systemName: "arrow.clockwise")
                .font(.system(size: 9, weight: .bold))
                .rotationEffect(.degrees(u.spin))
                .frame(width: 18, height: 18)
                .background(Circle().fill(.white.opacity(u.refreshing ? 0.32 : 0.18)))
        }
        .buttonStyle(.plain)
        .help("立即刷新")
    }
}

/// 组件上的配置按钮：点开有「一键配置」和「编辑小组件」，不靠右键和 WidgetHub 也能配置
struct ConfigButton: View {
    @ObservedObject var u: Usage
    var body: some View {
        Button { u.showConfig?() } label: {
            Image(systemName: "gearshape.fill")
                .font(.system(size: 9, weight: .bold))
                .frame(width: 18, height: 18)
                .background(Circle().fill(.white.opacity(0.18)))
        }
        .buttonStyle(.plain)
        .help("配置")
        .accessibilityLabel("配置")
    }
}

/// 编辑模式下的一行：⊖/⊕ 隐藏或恢复，↑↓ 调整顺序
struct EditRow: View {
    @ObservedObject var u: Usage
    let t: ToolUsage
    let index: Int
    let count: Int

    var body: some View {
        let isHidden = u.hidden.contains(t.id)
        HStack(spacing: 8) {
            Button { withAnimation(.snappy) { u.toggleHidden(t.id) } } label: {
                Image(systemName: isHidden ? "plus.circle.fill" : "minus.circle.fill")
                    .font(.system(size: 15))
                    .foregroundStyle(.white, isHidden ? Color.green : Color.red)
            }
            .buttonStyle(.plain)
            .help(isHidden ? "重新显示" : "从小组件中移除")

            HStack(spacing: 8) {
                AppIcon(path: t.appPath, symbol: t.symbol, color: t.symbolColor).scaleEffect(0.85)
                Text(t.name).font(.system(size: 12, weight: .semibold))
                if let plan = t.plan {
                    Text(plan)
                        .font(.system(size: 9, weight: .bold))
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background(Capsule().fill(.white.opacity(0.2)))
                }
                if isHidden {
                    Text("已隐藏").font(.system(size: 9.5, weight: .medium)).foregroundStyle(.white.opacity(0.6))
                }
            }
            .opacity(isHidden ? 0.45 : 1)

            Spacer(minLength: 4)

            ForEach([(-1, "chevron.up"), (1, "chevron.down")], id: \.0) { delta, icon in
                let enabled = index + delta >= 0 && index + delta < count
                Button { withAnimation(.snappy) { u.move(t.id, by: delta) } } label: {
                    Image(systemName: icon)
                        .font(.system(size: 10, weight: .bold))
                        .frame(width: 22, height: 20)
                        .background(Circle().fill(.white.opacity(enabled ? 0.18 : 0.06)))
                }
                .buttonStyle(.plain)
                .disabled(!enabled)
                .opacity(enabled ? 1 : 0.35)
            }
        }
    }
}

struct WidgetView: View {
    @ObservedObject var u: Usage
    var body: some View {
        Group {
            if u.editing { editBody } else { normalBody }
        }
        .overlay(alignment: .bottomTrailing) {
            if !u.editing {
                HStack(spacing: 5) { ConfigButton(u: u); RefreshButton(u: u) }.offset(x: 9, y: 8)
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
        .frame(width: 344, height: u.preferredHeight)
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

    var normalBody: some View {
        VStack(alignment: .leading, spacing: 0) {
            let list = u.visible
            if list.isEmpty {
                Spacer()
                Text("已移除所有工具\n点右下角的齿轮 → 编辑小组件 可恢复")
                    .font(.system(size: 11, weight: .medium))
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.white.opacity(0.7))
                    .frame(maxWidth: .infinity)
                Spacer()
            } else {
                ForEach(Array(list.enumerated()), id: \.element.id) { i, t in
                    if i > 0 {
                        if list.count >= 3 { Spacer(minLength: 6) } else { Color.clear.frame(height: 14) }
                    }
                    Row(t: t)
                }
                if list.count < 3 { Spacer(minLength: 0) }
            }
        }
    }

    var editBody: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("编辑小组件").font(.system(size: 12, weight: .semibold))
                Spacer()
                Button { withAnimation(.snappy) { u.editing = false } } label: {
                    Text("完成")
                        .font(.system(size: 11, weight: .semibold))
                        .padding(.horizontal, 10).padding(.vertical, 3)
                        .background(Capsule().fill(.white.opacity(0.25)))
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
            }
            let list = u.ordered
            ForEach(Array(list.enumerated()), id: \.element.id) { i, t in
                Spacer(minLength: 4)
                EditRow(u: u, t: t, index: i, count: list.count)
            }
        }
    }
}

// MARK: - 窗口


@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var phoneItem: NSMenuItem?
    var window: DesktopWindow!
    let usage = Usage()
    var bag = Set<AnyCancellable>()
    var hosting: NSView?
    var phoneWatcher: PhoneRefreshWatcher?
    lazy var setupWindow = SetupWindow(model: SetupModel(
        open: { id in
            if id == "claude" { ClaudeWeb.shared.showLogin() } else { Sources.all.first { $0.id == id }?.showWindow() }
        },
        close: { id in
            if id == "claude" { ClaudeWeb.shared.hideLogin() } else { Sources.all.first { $0.id == id }?.hideWindow() }
        }))

    /// 窗口尺寸变化后，让玻璃层和内容层跟着变大（否则下面几行点不到）
    func fitContent() {
        guard let window, let glass = window.contentView else { return }
        let r = NSRect(origin: .zero, size: window.frame.size)
        glass.frame = r
        hosting?.frame = r
    }

    func resizeIfNeeded() {
        guard let window else { return }
        let h = usage.preferredHeight
        guard abs(window.frame.height - h) > 1 else { return }
        let f = window.frame
        window.setFrame(NSRect(x: f.minX, y: f.maxY - h, width: f.width, height: h), display: true, animate: true)
        fitContent()
        NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp]) { e in
            dlog("\(e.type == .leftMouseDown ? "down" : "up") at \(e.locationInWindow) win=\(e.window?.frame.size ?? .zero)")
            return e
        }
        // 排查用：记录窗口 / 内容层尺寸
        DistributedNotificationCenter.default().addObserver(forName: .init("local.aiusagewidget.geom"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let w = self.window else { return }
                let s = "window \(w.frame.size) glass \(w.contentView?.frame.size ?? .zero) hosting \(self.hosting?.frame ?? .zero)"
                try? s.write(to: sourceCacheDir.appendingPathComponent("geom.txt"), atomically: true, encoding: .utf8)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.window.snapToGridNow() }
    }

    func applicationDidFinishLaunching(_ n: Notification) {
        WidgetHubInduction.adopt()
        guard WidgetModules.start() else { return }
        ClaudeWeb.shared.onUpdate = { [weak self] in self?.usage.refresh() }
        ClaudeWeb.shared.start()
        usage.$phoneSync.sink { [weak self] on in
            self?.phoneWatcher?.stop()
            self?.phoneWatcher = !on ? nil : PhoneRefreshWatcher {
                dlog("phone refresh request")
                self?.usage.refreshAll()
            }
        }.store(in: &bag)
        for src in Sources.all {
            src.onUpdate = { [weak self] in self?.usage.refresh() }
            src.start()
        }
        let size = NSSize(width: 344, height: 164)
        window = DesktopWindow(contentRect: NSRect(origin: .zero, size: size),
                               styleMask: [.borderless], backing: .buffered, defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenNone]
        window.isMovableByWindowBackground = false
        window.appearance = NSAppearance(named: .darkAqua)

        let hosting = NSHostingView(rootView: WidgetView(u: usage).widgetFooter())
        hosting.frame = NSRect(origin: .zero, size: size)
        hosting.autoresizingMask = [.width, .height]
        self.hosting = hosting

        let glass = NSGlassEffectView(frame: NSRect(origin: .zero, size: size))
        glass.cornerRadius = 26
        glass.style = .clear
        glass.contentView = hosting
        window.contentView = glass
        window.contentView?.menu = makeMenu()

        if !window.setFrameUsingName("AIUsageWidget") {
            if let screen = NSScreen.main {
                let f = screen.visibleFrame
                window.setFrameOrigin(NSPoint(x: f.minX + 760, y: f.maxY - 40 - size.height - 540 - size.height - 20))
            }
        }
        window.setFrameAutosaveName("AIUsageWidget")
        fitContent()

        // 行数变化时在中号 / 大号之间切换（保持顶边不动，再吸附网格）
        Publishers.Merge3(usage.$tools.map { _ in () }, usage.$editing.map { _ in () }, usage.$hidden.map { _ in () })
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.resizeIfNeeded() }
            .store(in: &bag)
        window.orderFront(nil)
        // 稍等系统小组件就位后，吸附到网格
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.window.snapToGridNow() }

        usage.showConfig = { [weak self] in self?.showConfigMenu() }
        // 组件开关里的 ✎ 按钮会发这个通知，打开编辑模式
        DistributedNotificationCenter.default().addObserver(forName: .init("local.aiusagewidget.edit"),
                                                            object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.edit() }
        }
        // WidgetHub 设置里的「一键配置」
        DistributedNotificationCenter.default().addObserver(forName: .init("local.aiusagewidget.setup"),
                                                            object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.setup() }
        }
        usage.$tools.receive(on: DispatchQueue.main).sink { [weak self] list in
            self?.setupWindow.model.update(done: Set(list.filter(\.ready).map(\.id)))
        }.store(in: &bag)
    }

    /// 配置按钮点开的小菜单
    func showConfigMenu() {
        let m = NSMenu()
        m.addItem(withTitle: "一键配置", action: #selector(setup), keyEquivalent: "").target = self
        m.addItem(withTitle: "编辑小组件", action: #selector(edit), keyEquivalent: "").target = self
        m.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    func makeMenu() -> NSMenu {
        let m = NSMenu()
        m.delegate = self
        let e = m.addItem(withTitle: "编辑小组件", action: #selector(edit), keyEquivalent: "")
        e.target = self
        let s = m.addItem(withTitle: "一键配置", action: #selector(setup), keyEquivalent: "")
        s.target = self
        let r = m.addItem(withTitle: "立即刷新", action: #selector(refresh), keyEquivalent: "")
        r.target = self
        let p = m.addItem(withTitle: "同步到 iPhone（通过 iCloud 云盘）", action: #selector(togglePhone), keyEquivalent: "")
        p.target = self
        phoneItem = p
        m.addItem(.separator())
        WidgetModules.addAbout(to: m)
        m.addItem(withTitle: "退出", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
        return m
    }

    func menuNeedsUpdate(_ menu: NSMenu) { phoneItem?.state = usage.phoneSync ? .on : .off }
    @objc func togglePhone() { usage.phoneSync.toggle() }
    @objc func refresh() { usage.refreshAll() }
    /// 只配置要登录网页的，被用户移除的不管
    @objc func setup() {
        guard !usage.tools.isEmpty else {     // 刚启动，还没读完
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.setup() }
            return
        }
        setupWindow.show()
        setupWindow.model.begin(usage.setupTools
            .map { .init(id: $0.id, name: $0.name, done: $0.ready) })
    }
    @objc func edit() {
        NSApp.activate()
        window.makeKey()
        withAnimation(.snappy) { usage.editing = true }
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
