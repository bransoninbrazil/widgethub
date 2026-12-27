// 桌面任务监测组件 —— 看 Codex、OpenMausBot、Claude Code 的任务进度，完成时像闹钟一样提醒
//   橙点 = 已完成但还没查看，或者在等你回答；点「查看」打开对应软件
//   圆圈 = 处理没处理：点一下打勾并画线，再点一下取消；同一个对话又完成新的一轮时会重新变回未处理
//   星星 = 重点关注：完成时换一种音效，再短也提醒；标为已处理后自动取消
//   最底下「查看历史」= 近 7 天完成的任务
//   铃铛 = 闹钟声音开关；右键 = 尺寸、声音、短任务是否提醒等设置
import AppKit
import SwiftUI
import Translation

let attention = Color(red: 1.0, green: 0.62, blue: 0.25)   // 和储存组件同一个橙

// MARK: - 设置与状态

@MainActor
final class Monitor: ObservableObject {
    private let d = UserDefaults.standard
    private let scanner = Scanner()
    private let queue = DispatchQueue(label: "local.taskwidget.scan", qos: .utility)
    private var timer: Timer?
    private var scanning = false

    @Published private(set) var items: [TaskItem] = []
    @Published private(set) var now = Date()
    @Published private(set) var ready = false
    /// 每个对话最后一次查看的时间
    @Published private var seen: [String: Double] { didSet { d.set(seen, forKey: "seen") } }

    /// 每个对话最后一次标为“已处理”时，那一轮的完成时间
    @Published private var handled: [String: Double] { didSet { d.set(handled, forKey: "handled") } }

    /// 重点关注的对话，和标星的时间
    @Published private var starred: [String: Double] { didSet { d.set(starred, forKey: "starred") } }

    @Published var soundOn: Bool { didSet { d.set(soundOn, forKey: "soundOn"); if !soundOn { alarm.stopSound() } } }
    /// 「管理」里取消勾选的，默认都监控，新装的 AI 也自动算上
    @Published private(set) var sourcesOff: Set<String> = [] { didSet { if saves { d.set(Array(sourcesOff), forKey: "sourcesOff") } } }
    private var saves = false
    func setSource(_ s: Source, _ on: Bool) {
        if on { sourcesOff.remove(s.rawValue) } else { sourcesOff.insert(s.rawValue) }
        items.removeAll { sourcesOff.contains($0.source.rawValue) }
        // 重新勾选时，关着期间做完的不补响
        if on { quiet.insert(s.rawValue) }
    }
    /// 刚开始监控的来源：第一次扫描时已经做完的算看过，不提醒
    private var quiet = Set<String>()
    @Published var large: Bool { didSet { d.set(large, forKey: "large") } }
    var minSeconds: Int { didSet { d.set(minSeconds, forKey: "minSeconds"); objectWillChange.send() } }
    var soundName: String { didSet { d.set(soundName, forKey: "soundName") } }
    var starSound: String { didSet { d.set(starSound, forKey: "starSound") } }
    var showHistory: (() -> Void)?
    var showManage: (() -> Void)?
    var repeats: Bool { didSet { d.set(repeats, forKey: "repeats") } }

    let alarm = Alarm()
    let names: ChineseNames
    /// 第一次安装之前就完成的任务不算“未查看”
    private let baseline: Date
    private var rings: [String: (count: Int, last: Date)] = [:]
    private var silenced = Set<String>()

    /// demo：只用来画示例图，不扫描、不响铃、不保存
    init(demo: [TaskItem]? = nil, large demoLarge: Bool = false) {
        names = ChineseNames(save: demo == nil)
        if let demo {
            soundOn = true; large = demoLarge; minSeconds = 30; soundName = "Glass"; repeats = false; seen = [:]
            handled = ["demo:6": Date().timeIntervalSince1970]
            starred = ["demo:2": 0, "demo:3": 0]; starSound = "Hero"
            baseline = Date().addingTimeInterval(-3600)
            items = demo; ready = true
            return
        }
        soundOn = d.object(forKey: "soundOn") as? Bool ?? true
        large = d.bool(forKey: "large")
        minSeconds = d.object(forKey: "minSeconds") as? Int ?? 30
        soundName = d.string(forKey: "soundName") ?? "Glass"
        repeats = d.object(forKey: "repeats") as? Bool ?? false   // 默认响完两下就不再响
        seen = d.dictionary(forKey: "seen") as? [String: Double] ?? [:]
        handled = d.dictionary(forKey: "handled") as? [String: Double] ?? [:]
        starred = d.dictionary(forKey: "starred") as? [String: Double] ?? [:]
        starSound = d.string(forKey: "starSound") ?? "Hero"
        // 以前的版本只有这三个来源，后来加的第一次出现时不翻旧账
        let known = d.stringArray(forKey: "knownSources") ?? ["claude", "codex", "maus"]
        if let b = d.object(forKey: "baseline") as? Date { baseline = b } else {
            baseline = Date()
            d.set(baseline, forKey: "baseline")
        }
        quiet = Set(Source.allCases.map(\.rawValue)).subtracting(known)
        sourcesOff = Set(d.stringArray(forKey: "sourcesOff") ?? [])
        saves = true
        alarm.monitor = self
        poll()
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
        timer?.tolerance = 0.5
    }

    // MARK: 刷新

    private func poll() {
        guard !scanning else { return }
        scanning = true
        let scanner = self.scanner, off = sourcesOff
        queue.async {
            let found = scanner.scan(off: off)
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self.apply(found, off: off) }
            }
        }
    }

    private func apply(_ found: [TaskItem], off: Set<String>) {
        scanning = false
        now = Date()
        items = found.filter { !sourcesOff.contains($0.source.rawValue) }
        ready = true
        if !quiet.isEmpty {
            for t in items where quiet.contains(t.source.rawValue) && isFinished(t) { markSeen(t) }
            quiet.formIntersection(off)     // 这次没扫描到的，留到下次
            d.set(Source.allCases.map(\.rawValue).filter { !quiet.contains($0) }, forKey: "knownSources")
        }
        names.prepare(items)
        checkAlarms()
    }

    // MARK: 分类

    func isUnseen(_ t: TaskItem) -> Bool {
        guard t.changedAt > baseline, t.changedAt.timeIntervalSince1970 > (seen[t.id] ?? 0) + 0.001 else { return false }
        switch t.state {
        case .waiting, .failed: return true
        case .done:
            // 重点任务再短也提醒，但只算标星之后完成的
            return t.duration >= Double(minSeconds) || (starred[t.id].map { $0 <= t.changedAt.timeIntervalSince1970 } ?? false)
        case .running, .stopped: return false
        }
    }
    /// 6 小时没有任何动静的“进行中”多半是软件被关掉了，不再显示
    func isRunning(_ t: TaskItem) -> Bool {
        (t.state == .running || t.state == .waiting && !isUnseen(t)) && now.timeIntervalSince(t.lastActivity) < 6 * 3600
    }

    func isStarred(_ t: TaskItem) -> Bool { starred[t.id] != nil }
    func toggleStar(_ t: TaskItem) { starred[t.id] = isStarred(t) ? nil : Date().timeIntervalSince1970 }
    /// 重点任务排前面，其余按时间
    private func ordered(_ l: [TaskItem], _ date: KeyPath<TaskItem, Date>) -> [TaskItem] {
        l.sorted { (isStarred($0) ? 1 : 0, $0[keyPath: date]) > (isStarred($1) ? 1 : 0, $1[keyPath: date]) }
    }
    private func isToday(_ t: TaskItem) -> Bool { now.timeIntervalSince(t.lastActivity) < 24 * 3600 }

    var unseen: [TaskItem] {
        let l = items.filter(isUnseen)
        return ordered(l.filter { $0.state == .waiting }, \.changedAt) + ordered(l.filter { $0.state != .waiting }, \.changedAt)
    }
    var running: [TaskItem] { ordered(items.filter { !isUnseen($0) && isRunning($0) }, \.startedAt) }
    func isFinished(_ t: TaskItem) -> Bool { [.done, .failed, .stopped].contains(t.state) }
    func isHandled(_ t: TaskItem) -> Bool {
        isFinished(t) && t.changedAt.timeIntervalSince1970 <= (handled[t.id] ?? 0) + 0.001
    }
    /// 看过但还没处理的
    var todo: [TaskItem] {
        ordered(items.filter { !isUnseen($0) && isFinished($0) && !isHandled($0) && isToday($0) }, \.changedAt)
    }
    /// 已处理的（划掉的），排在最后，只留最近 5 条
    var finished: [TaskItem] {
        Array(items.filter { !isUnseen($0) && isHandled($0) && isToday($0) }.sorted { $0.changedAt > $1.changedAt }.prefix(5))
    }
    /// 所有完成了但还没处理的，不管看没看过
    var todoCount: Int { unseen.filter(isFinished).count + todo.count }
    /// 近 7 天完成的，按日期分组
    var history: [(day: Date, list: [TaskItem])] {
        Dictionary(grouping: items.filter(isFinished)) { Calendar.current.startOfDay(for: $0.changedAt) }
            .map { ($0.key, $0.value.sorted { $0.changedAt > $1.changedAt }) }.sorted { $0.0 > $1.0 }
    }

    // MARK: 操作

    func markSeen(_ t: TaskItem) {
        seen[t.id] = max(t.changedAt.timeIntervalSince1970, seen[t.id] ?? 0)
        alarm.drop(t.id)
    }
    func toggleHandled(_ t: TaskItem) {
        if isHandled(t) { handled[t.id] = nil } else {
            handled[t.id] = t.changedAt.timeIntervalSince1970
            markSeen(t)
            starred[t.id] = nil
        }
    }
    func handleAll() { for t in items where isFinished(t) && !isHandled(t) { toggleHandled(t) } }
    func markAllSeen() { for t in unseen { markSeen(t) } }

    func open(_ t: TaskItem) {
        markSeen(t)
        switch t.source {
        case .codex:
            if let u = URL(string: "codex://threads/\(t.threadID)") { NSWorkspace.shared.open(u) }
        case .maus, .dsh, .workbuddy:
            launch(t.source.apps[0])
        case .grok, .claude:
            if t.fromTerminal || t.source == .grok {
                let ids = ["com.googlecode.iterm2", "com.mitchellh.ghostty", "dev.warp.Warp-Stable", "com.apple.Terminal"]
                if let app = ids.lazy.compactMap({ NSRunningApplication.runningApplications(withBundleIdentifier: $0).first }).first {
                    app.activate()
                    return
                }
            }
            if t.source == .claude { launch(t.source.apps[0]) }
        }
    }
    private func launch(_ bundleID: String) {
        guard let u = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return }
        NSWorkspace.shared.openApplication(at: u, configuration: NSWorkspace.OpenConfiguration())
    }

    // MARK: 闹钟

    private func key(_ t: TaskItem) -> String { "\(t.id)@\(Int(t.changedAt.timeIntervalSince1970 * 1000))" }

    private func checkAlarms() {
        let pending = unseen
        alarm.keep(only: pending)
        var ring: [TaskItem] = []
        for t in pending {
            let k = key(t), age = now.timeIntervalSince(t.changedAt)
            if silenced.contains(k) { continue }
            if let r = rings[k] {
                // 只有在右键菜单里打开了才会：每 5 分钟再响一次，最多再响 3 次
                if repeats, r.count < 4, now.timeIntervalSince(r.last) >= 300 {
                    rings[k] = (r.count + 1, now); ring.append(t)
                }
            } else if age >= 3 {
                // 等 3 秒，确认不是马上又接着干；组件没开时完成很久的，只列出来不响
                rings[k] = (1, now)
                if age < 600 { ring.append(t) } else { silenced.insert(k) }
            }
        }
        if !ring.isEmpty { alarm.ring(ring) }
    }
    /// 知道了：不再响，但还留在“待查看”里
    func silence(_ list: [TaskItem]) { for t in list { silenced.insert(key(t)) } }
    /// 5 分钟后再响
    func snooze(_ list: [TaskItem]) {
        for t in list { silenced.remove(key(t)); snoozed(t) }
    }
    private func snoozed(_ t: TaskItem) {
        let k = key(t)
        DispatchQueue.main.asyncAfter(deadline: .now() + 300) { [weak self] in
            guard let self, let cur = self.unseen.first(where: { self.key($0) == k }) else { return }
            self.rings[k] = (self.rings[k]?.count ?? 1, Date())
            self.alarm.ring([cur])
        }
        rings[k] = (rings[k]?.count ?? 1, Date().addingTimeInterval(60))   // 避免和自动再响重叠
    }

    func test() {
        let t = TaskItem(id: "test:1", source: .codex, threadID: "test", title: "这是一次闹钟测试", owner: nil, state: .done,
                         startedAt: Date().addingTimeInterval(-754), changedAt: Date(), lastActivity: Date())
        alarm.ring([t])
    }
}

// MARK: - 闹钟弹窗

final class AlarmPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    var onCancel: (() -> Void)?
    override func cancelOperation(_ sender: Any?) { onCancel?() }
}
final class ClickHost<V: View>: NSHostingView<V> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

@MainActor
final class Alarm: ObservableObject {
    weak var monitor: Monitor?
    @Published private(set) var list: [TaskItem] = []
    private var panel: AlarmPanel?
    private var sound: NSSound?
    private var beat: Timer?

    func ring(_ new: [TaskItem]) {
        for t in new { list.removeAll { $0.id == t.id }; list.insert(t, at: 0) }
        show()
        let star = new.contains { monitor?.isStarred($0) == true }
        if monitor?.soundOn == true { startSound(star ? monitor?.starSound : monitor?.soundName) }
        alarmLog((star ? "重点响铃 " : "响铃 ") + new.map { "\($0.source.label) \($0.state.rawValue) 晚了 \(Int(Date().timeIntervalSince($0.changedAt))) 秒" }.joined(separator: "；") + (monitor?.soundOn == true ? "" : "（静音）"))
    }
    func drop(_ id: String) {
        list.removeAll { $0.id == id }
        if list.isEmpty { close() }
    }
    /// 在软件里已经继续对话的任务，从弹窗里拿掉
    func keep(only pending: [TaskItem]) {
        guard !list.isEmpty else { return }
        let ids = Set(pending.map(\.id))
        let left = list.filter { ids.contains($0.id) || $0.id.hasPrefix("test:") }
        if left.count != list.count { list = left }
        if left.isEmpty { close() }
    }

    func openFirst() {
        guard let t = list.first else { return }
        stopSound()
        if t.id.hasPrefix("test:") { drop(t.id) } else { monitor?.open(t) }
    }
    func preview(_ l: [TaskItem]) { list = l }
    func dismiss() { monitor?.silence(list); list = []; close() }
    func snooze() { monitor?.snooze(list.filter { !$0.id.hasPrefix("test:") }); list = []; close() }

    private func close() { stopSound(); panel?.orderOut(nil) }

    private func show() {
        if panel == nil {
            let p = AlarmPanel(contentRect: NSRect(origin: .zero, size: WidgetSize.medium),
                               styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = true
            p.level = .statusBar
            p.hidesOnDeactivate = false
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            p.appearance = NSAppearance(named: .darkAqua)
            let glass = NSGlassEffectView(frame: NSRect(origin: .zero, size: WidgetSize.medium))
            glass.cornerRadius = 26
            glass.style = .regular
            let host = ClickHost(rootView: AlarmView(alarm: self, names: monitor?.names ?? ChineseNames()))
            host.frame = NSRect(origin: .zero, size: WidgetSize.medium)
            glass.contentView = host
            p.contentView = glass
            panel = p
        }
        // 出现在鼠标所在的屏幕右上角
        let mouse = NSEvent.mouseLocation
        let scr = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        if let f = scr?.visibleFrame {
            panel?.setFrameOrigin(NSPoint(x: f.maxX - WidgetSize.medium.width - 16, y: f.maxY - WidgetSize.medium.height - 16))
        }
        panel?.orderFrontRegardless()
    }

    private func startSound(_ which: String?) {
        stopSound()
        let name = which ?? "Glass"
        sound = NSSound(contentsOfFile: "/System/Library/Sounds/\(name).aiff", byReference: true)
        sound?.play()
        var left = 2   // 一共响两下
        beat = Timer.scheduledTimer(withTimeInterval: 1.8, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                left -= 1
                if left <= 0 { self.stopSound(); return }
                self.sound?.stop()
                self.sound?.play()
            }
        }
    }
    func stopSound() { beat?.invalidate(); beat = nil; sound?.stop() }
}

struct AlarmView: View {
    @ObservedObject var alarm: Alarm
    @ObservedObject var names: ChineseNames
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let t = alarm.list.first {
                HStack(spacing: 10) {
                    SourceIcon(source: t.source, size: 26)
                    if alarm.monitor?.isStarred(t) == true { Image(systemName: "star.fill").font(.system(size: 11)) }
                    Text(headline(t)).font(.system(size: 12, weight: .semibold))
                    Spacer(minLength: 0)
                    if alarm.list.count > 1 {
                        Text("另有 \(alarm.list.count - 1) 个").font(.system(size: 11, weight: .medium)).foregroundStyle(.white.opacity(0.7))
                    }
                }
                Text(names.name(t))
                    .font(.system(size: 18, weight: .medium))
                    .lineLimit(names.original(t) == nil ? 2 : 1)
                    .padding(.top, 8)
                if let o = names.original(t) {
                    Text("原名：\(o)").font(.system(size: 9.5, weight: .medium)).foregroundStyle(.white.opacity(0.62)).lineLimit(1)
                }
                Spacer(minLength: 4)
                Text(note(t)).font(.system(size: 9.5, weight: .medium)).foregroundStyle(.white.opacity(0.62)).lineLimit(1)
                HStack(spacing: 8) {
                    WidgetPill(title: "查看") { alarm.openFirst() }
                    WidgetPill(title: "5 分钟后提醒") { alarm.snooze() }
                    Spacer()
                    WidgetPill(title: "知道了") { alarm.dismiss() }
                }
                .padding(.top, 8)
            }
        }
        .padding(16)
        .widgetSurface(WidgetSize.medium)
    }
    func headline(_ t: TaskItem) -> String {
        switch t.state {
        case .waiting: return "\(t.source.label) 在等你"
        case .failed: return "\(t.source.label) \(t.detail ?? "出错停止")"
        default: return "\(t.source.label) 完成了"
        }
    }
    func note(_ t: TaskItem) -> String {
        let clock = t.changedAt.formatted(date: .omitted, time: .shortened)
        let who = (t.project ?? t.owner).map { $0 == t.title ? "" : "\($0) · " } ?? ""
        return t.state == .waiting ? "\(who)\(clock) 开始等你" : "\(who)\(clock) 结束 · 用时 \(span(t.duration))"
    }
}

// MARK: - 组件视图

func span(_ s: TimeInterval) -> String {
    let n = max(Int(s), 0)
    if n < 60 { return "\(n) 秒" }
    if n < 3600 { return "\(n / 60) 分钟" }
    if n >= 48 * 3600 { return "\(n / 86400) 天" }
    return n % 3600 < 60 ? "\(n / 3600) 小时" : "\(n / 3600) 小时 \(n % 3600 / 60) 分"
}

struct SourceIcon: View {
    let source: Source
    let size: CGFloat
    @MainActor static var cache: [Source: NSImage] = [:]
    @MainActor static func image(_ s: Source) -> NSImage? {
        if let i = cache[s] { return i }
        guard let u = s.apps.lazy.compactMap({ NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }).first else { return nil }
        let i = NSWorkspace.shared.icon(forFile: u.path)
        cache[s] = i
        return i
    }
    var body: some View {
        Group {
            if let i = Self.image(source) { Image(nsImage: i).resizable() }
            else { Image(systemName: "terminal").font(.system(size: size * 0.55, weight: .semibold)) }
        }
        .frame(width: size, height: size)
    }
}

struct TaskRow: View {
    let t: TaskItem
    let unseen: Bool
    @ObservedObject var m: Monitor
    @ObservedObject var names: ChineseNames

    var body: some View {
        let done = m.isHandled(t)
        HStack(spacing: 8) {
            SourceIcon(source: t.source, size: 22)
            VStack(alignment: .leading, spacing: 0) {
                Text(names.name(t)).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                    .strikethrough(done, color: .white.opacity(0.9))
                Text(note).font(.system(size: 9, weight: .medium)).foregroundStyle(.white.opacity(0.62)).lineLimit(1)
            }
            .opacity(done ? 0.5 : 1)
            Spacer(minLength: 4)
            if unseen {
                Circle().fill(attention).frame(width: 7, height: 7)
                WidgetPill(title: t.state == .waiting ? "去回答" : "查看") { m.open(t) }
            }
            if !done {
                let star = m.isStarred(t)
                Button { withAnimation(.snappy) { m.toggleStar(t) } } label: {
                    Image(systemName: star ? "star.fill" : "star")
                        .font(.system(size: 12)).opacity(star ? 1 : 0.45)
                        .frame(width: 18, height: 27).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(star ? "重点关注中，点一下取消" : "标为重点关注，完成时换一种音效")
            }
            if m.isFinished(t) {
                Button { withAnimation(.snappy) { m.toggleHandled(t) } } label: {
                    WidgetCheck(on: done).frame(width: 22, height: 27).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(done ? "已处理，点一下取消" : "标为已处理")
            } else if !unseen {
                ProgressView().controlSize(.mini).tint(.white).frame(width: 22)
            }
        }
        .frame(height: 27)
        .contentShape(Rectangle())
        .onTapGesture { m.open(t) }
        .help(t.title)
    }

    var note: String {
        let who = (t.project ?? t.owner).flatMap { $0 == t.title ? nil : $0 } ?? t.source.label
        let idle = m.now.timeIntervalSince(t.lastActivity)
        switch t.state {
        case .running:
            let ran = span(m.now.timeIntervalSince(t.startedAt))
            return idle > 1800 ? "\(who) · \(span(idle))没有动静" : "\(who) · 已运行 \(ran)"
        case .waiting: return "\(who) · 等你回答 \(span(m.now.timeIntervalSince(t.changedAt)))"
        case .done: return "\(who) · \(span(m.now.timeIntervalSince(t.changedAt)))前完成 · 用时 \(span(t.duration))"
        case .failed: return "\(who) · \(t.detail ?? "出错停止") · \(span(m.now.timeIntervalSince(t.changedAt)))前"
        case .stopped: return "\(who) · 已手动停止"
        }
    }
}

struct TaskView: View {
    @ObservedObject var m: Monitor
    @ObservedObject var names: ChineseNames
    init(m: Monitor) { self.m = m; names = m.names }

    var body: some View {
        let unseen = m.unseen, running = m.running, todo = m.todo, finished = m.finished
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                Text("任务").font(.system(size: 12, weight: .semibold))
                Text("\(running.count) 进行中").font(.system(size: 11, weight: .medium)).foregroundStyle(.white.opacity(0.7))
                HStack(spacing: 4) {
                    if !unseen.isEmpty { Circle().fill(attention).frame(width: 7, height: 7) }
                    Text("\(unseen.count) 待查看").font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white.opacity(unseen.isEmpty ? 0.7 : 1))
                }
                Text("\(m.todoCount) 未处理").font(.system(size: 11, weight: .medium)).foregroundStyle(.white.opacity(0.7))
                Spacer(minLength: 0)
                // 不靠右键和 WidgetHub 也能找到设置
                Button { m.showManage?() } label: {
                    Image(systemName: "gearshape.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .frame(width: 28, height: 28)
                        .background(Circle().fill(.white.opacity(0.18)))
                }
                .buttonStyle(.plain)
                .help("管理要监控的 AI")
                .accessibilityLabel("管理要监控的 AI")
                Button { withAnimation(.snappy) { m.soundOn.toggle() } } label: {
                    Image(systemName: m.soundOn ? "bell.fill" : "bell.slash.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .opacity(m.soundOn ? 1 : 0.55)
                        .frame(width: 28, height: 28)
                        .background(Circle().fill(.white.opacity(0.18)))
                }
                .buttonStyle(.plain)
                .help(m.soundOn ? "闹钟声音已打开" : "闹钟已静音，仍会弹窗")
            }
            .monospacedDigit()

            if unseen.isEmpty && running.isEmpty && todo.isEmpty && finished.isEmpty {
                Text(m.ready ? "最近 24 小时没有任务" : "正在读取…")
                    .font(.system(size: 11, weight: .medium)).foregroundStyle(.white.opacity(0.7))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 1) {
                        ForEach(unseen) { TaskRow(t: $0, unseen: true, m: m, names: m.names) }
                        ForEach(running) { TaskRow(t: $0, unseen: false, m: m, names: m.names) }
                        ForEach(todo) { TaskRow(t: $0, unseen: false, m: m, names: m.names) }
                        ForEach(finished) { TaskRow(t: $0, unseen: false, m: m, names: m.names) }
                        WidgetPill(title: "查看历史") { m.showHistory?() }.padding(.vertical, 6)
                    }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .widgetSurface(m.large ? WidgetSize.large : WidgetSize.medium)
        // 右键「下载中文翻译」时，由系统弹窗确认下载
        .translationTask(names.download) { s in try? await s.prepareTranslation() }
    }
}

// MARK: - 历史清单

struct HistoryView: View {
    @ObservedObject var m: Monitor
    var close: () -> Void
    var body: some View {
        let days = m.history
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("历史").font(.system(size: 12, weight: .semibold))
                Text("近 7 天 · \(days.reduce(0) { $0 + $1.list.count }) 个").font(.system(size: 11, weight: .medium)).foregroundStyle(.white.opacity(0.7))
                Spacer()
                WidgetPill(title: "完成", action: close)
            }
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(days, id: \.day) { d in
                        Text(name(d.day)).font(.system(size: 11, weight: .medium)).foregroundStyle(.white.opacity(0.7)).padding(.top, 6)
                        ForEach(d.list) { TaskRow(t: $0, unseen: m.isUnseen($0), m: m, names: m.names) }
                    }
                }
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 13)
        .widgetSurface(WidgetSize.large)
    }
    func name(_ d: Date) -> String {
        if Calendar.current.isDateInToday(d) { return "今天" }
        if Calendar.current.isDateInYesterday(d) { return "昨天" }
        let c = Calendar.current.dateComponents([.month, .day], from: d)
        return "\(c.month ?? 0) 月 \(c.day ?? 0) 日"
    }
}

/// 浮在组件旁边；点别处、按 Esc 或再点一次就关
@MainActor
final class HistoryBox {
    private var panel: AlarmPanel?
    private var outside: Any?

    func toggle(_ m: Monitor, near f: NSRect) {
        if panel?.isVisible == true { close(); return }
        let size = WidgetSize.large
        if panel == nil {
            let p = AlarmPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = true
            p.level = .floating
            p.hidesOnDeactivate = false
            p.appearance = NSAppearance(named: .darkAqua)
            p.onCancel = { [weak self] in self?.close() }
            let host = ClickHost(rootView: HistoryView(m: m) { [weak self] in self?.close() })
            host.frame = NSRect(origin: .zero, size: size)
            let glass = NSGlassEffectView(frame: host.frame)
            glass.cornerRadius = 26
            glass.style = .regular
            glass.contentView = host
            p.contentView = glass
            panel = p
        }
        let v = (NSScreen.screens.first { $0.frame.intersects(f) } ?? NSScreen.main)?.visibleFrame ?? f
        let x = f.maxX + 16 + size.width <= v.maxX ? f.maxX + 16 : f.minX - 16 - size.width
        panel?.setFrameOrigin(NSPoint(x: max(v.minX, x), y: max(v.minY, min(f.maxY, v.maxY) - size.height)))
        panel?.makeKeyAndOrderFront(nil)
        outside = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        }
    }
    func close() {
        if let o = outside { NSEvent.removeMonitor(o); outside = nil }
        panel?.orderOut(nil)
    }
}

// MARK: - 自检

/// 闹钟记录：只记时间、软件和延迟，不记任务内容
let alarmLogURL = homeDir.appendingPathComponent("Library/Application Support/TaskWidget/闹钟记录.txt")
func alarmLog(_ s: String) {
    try? FileManager.default.createDirectory(at: alarmLogURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    let old = ((try? String(contentsOf: alarmLogURL, encoding: .utf8)) ?? "").split(separator: "\n").suffix(200)
    let line = "\(Date().formatted(date: .numeric, time: .standard)) \(s)"
    try? (old.map(String.init) + [line]).joined(separator: "\n").write(to: alarmLogURL, atomically: true, encoding: .utf8)
}

@MainActor
func diagnose(folder: String?) {
    let sc = Scanner()
    print(sc.report())
    print(sc.labelReport())
    var status: String?
    Task { status = await ChineseNames.status() }
    for _ in 0..<50 where status == nil { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
    let zh = UserDefaults.standard.dictionary(forKey: "zhNames")?.count ?? 0
    print("英译中：\(status ?? "没有回应")，已翻译名称 \(zh) 个")
    // 桌面组件的真实位置，检查有没有重叠
    for w in (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]]) ?? [] {
        let owner = w[kCGWindowOwnerName as String] as? String ?? ""
        guard owner.hasSuffix("Widget") || owner == "WidgetHub", let b = w[kCGWindowBounds as String] as? [String: CGFloat] else { continue }
        print("窗口 \(owner) x=\(Int(b["X"] ?? 0)) y=\(Int(b["Y"] ?? 0)) \(Int(b["Width"] ?? 0))×\(Int(b["Height"] ?? 0)) 层级 \(w[kCGWindowLayer as String] as? Int ?? 0)")
    }
    print("闹钟记录：\n" + ((try? String(contentsOf: alarmLogURL, encoding: .utf8))?.split(separator: "\n").suffix(8).joined(separator: "\n") ?? "还没有"))

    guard let folder else { return }
    func t(_ n: Int, _ s: Source, _ title: String, _ owner: String?, _ st: TaskState, _ start: Double, _ end: Double, _ d: String? = nil) -> TaskItem {
        TaskItem(id: "demo:\(n)", source: s, threadID: "\(n)", title: title, owner: owner, state: st,
                 startedAt: Date().addingTimeInterval(-start), changedAt: Date().addingTimeInterval(-end), lastActivity: Date(), detail: d)
    }
    let demo = [t(1, .claude, "示例：整理合同条款并输出对照表", nil, .waiting, 900, 65),
                t(2, .codex, "示例：重做设置页界面", nil, .done, 1900, 240),
                t(3, .maus, "示例：每日资料汇总", "研究助理", .running, 760, 760),
                t(4, .claude, "示例：修复安装脚本", nil, .running, 125, 125),
                t(5, .maus, "示例：翻译说明书", "翻译", .failed, 2400, 1800, "额度用完了"),
                t(6, .codex, "示例：已经处理完的任务", nil, .done, 9000, 7200),
                t(7, .codex, "示例：看过但还没处理", nil, .done, 7000, 5400)]
    let alarm = Alarm()
    alarm.preview([demo[1], demo[0]])
    let shots: [(String, NSSize, AnyView)] = [
        ("中号", WidgetSize.medium, AnyView(TaskView(m: Monitor(demo: demo)))),
        ("大号", WidgetSize.large, AnyView(TaskView(m: Monitor(demo: demo, large: true)))),
        ("历史", WidgetSize.large, AnyView(HistoryView(m: Monitor(demo: demo)) {})),
        ("闹钟", WidgetSize.medium, AnyView(AlarmView(alarm: alarm, names: ChineseNames(save: false))))]
    for (name, size, view) in shots {
        let host = NSHostingView(rootView: view.background(Color(red: 0.2, green: 0.27, blue: 0.36)).environment(\.colorScheme, .dark))
        host.frame = NSRect(origin: .zero, size: size)
        let win = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        win.appearance = NSAppearance(named: .darkAqua)
        win.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { continue }
        host.cacheDisplay(in: host.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: folder).appendingPathComponent("示例图-\(name).png"))
    }
    // 「管理」是普通窗口，浅色
    let list = AIList()
    list.reload()
    print("管理里列出：" + list.tracked.map(\.label).joined(separator: "、") + "；只能看开没开着：" + list.silent.map { $0.name + ($0.running ? "（开着）" : "") }.joined(separator: "、"))
    let host = NSHostingView(rootView: ManageView(m: Monitor(demo: demo), list: list) {}.background(.white).environment(\.colorScheme, .light))
    host.frame = NSRect(origin: .zero, size: host.fittingSize)
    let win = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
    win.appearance = NSAppearance(named: .aqua)
    win.contentView = host
    host.layoutSubtreeIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(0.3))
    if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
        host.cacheDisplay(in: host.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: folder).appendingPathComponent("示例图-管理.png"))
    }
}

// MARK: - 程序

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    var window: DesktopWindow!
    var m: Monitor!
    let historyBox = HistoryBox()
    private let aiList = AIList()
    private var manageWindow: NSWindow?

    func applicationDidFinishLaunching(_ n: Notification) {
        WidgetHubInduction.adopt()
        guard WidgetModules.start() else { return }
        m = Monitor()
        let size = m.large ? WidgetSize.large : WidgetSize.medium
        window = DesktopWindow.standard(name: "TaskWidget", size: size, view: TaskView(m: m).widgetFooter()) { f in
            NSPoint(x: f.maxX - size.width - 8, y: f.maxY - size.height - 8)
        }
        m.showHistory = { [weak self] in
            guard let self else { return }
            self.historyBox.toggle(self.m, near: self.window.frame)
        }
        m.showManage = { [weak self] in self?.manage() }
        let menu = NSMenu()
        menu.delegate = self
        // 检查脚本用：触发一次测试闹钟
        DistributedNotificationCenter.default().addObserver(forName: .init("local.taskwidget.test"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.m.test() }
        }
        // WidgetHub 设置里的「管理」
        DistributedNotificationCenter.default().addObserver(forName: .init("local.taskwidget.edit"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.manage() }
        }
        window.contentView?.menu = menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        add(menu, "管理要监控的 AI…", #selector(manage))
        menu.addItem(.separator())
        add(menu, "全部标为已看", #selector(allSeen))
        add(menu, "全部标为已处理", #selector(allHandled))
        add(menu, "测试闹钟", #selector(testAlarm))
        add(menu, "下载中文翻译", #selector(getTranslation))
        menu.addItem(.separator())
        sub(menu, "尺寸", [("中号", 0), ("大号", 1)], current: m.large ? 1 : 0, #selector(setSize))
        sub(menu, "哪些任务要提醒", [("全部", 0), ("用时超过 30 秒", 30), ("用时超过 2 分钟", 120), ("用时超过 5 分钟", 300)],
            current: m.minSeconds, #selector(setMin))
        let sounds = Self.sounds
        sub(menu, "普通任务声音", sounds.enumerated().map { ($1, $0) }, current: sounds.firstIndex(of: m.soundName) ?? 0, #selector(setSound))
        sub(menu, "重点任务声音", sounds.enumerated().map { ($1, $0) }, current: sounds.firstIndex(of: m.starSound) ?? 1, #selector(setStarSound))
        add(menu, "没理会时每 5 分钟再响", #selector(toggleRepeat)).state = m.repeats ? .on : .off
        menu.addItem(.separator())
        WidgetModules.addAbout(to: menu)
        menu.addItem(withTitle: "退出", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
    }
    static let sounds = ["Glass", "Hero", "Ping", "Sosumi", "Submarine", "Funk"]

    @discardableResult
    private func add(_ menu: NSMenu, _ title: String, _ action: Selector) -> NSMenuItem {
        let i = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
        i.target = self
        return i
    }
    private func sub(_ menu: NSMenu, _ title: String, _ options: [(String, Int)], current: Int, _ action: Selector) {
        let s = NSMenu()
        for (name, value) in options {
            let i = add(s, name, action)
            i.tag = value
            i.state = value == current ? .on : .off
        }
        let i = menu.addItem(withTitle: title, action: nil, keyEquivalent: "")
        i.submenu = s
    }

    @objc func manage() {
        if manageWindow == nil {
            let host = NSHostingController(rootView: ManageView(m: m, list: aiList) { [weak self] in self?.manageWindow?.close() })
            host.sizingOptions = [.preferredContentSize]
            let w = NSWindow(contentViewController: host)
            w.title = "AI 完成提示"
            w.styleMask = [.titled, .closable]
            w.isReleasedWhenClosed = false
            w.center()
            manageWindow = w
        }
        aiList.reload()
        manageWindow?.showOnCurrentSpace()
    }
    @objc func allSeen() { m.markAllSeen() }
    @objc func allHandled() { m.handleAll() }
    @objc func getTranslation() {
        NSApp.activate()
        if m.names.download == nil { m.names.download = .init(source: ChineseNames.from, target: ChineseNames.to) } else { m.names.download?.invalidate() }
    }
    @objc func testAlarm() { m.test() }
    @objc func setMin(_ i: NSMenuItem) { m.minSeconds = i.tag }
    @objc func setSound(_ i: NSMenuItem) {
        m.soundName = Self.sounds[i.tag]
        NSSound(contentsOfFile: "/System/Library/Sounds/\(m.soundName).aiff", byReference: true)?.play()
    }
    @objc func setStarSound(_ i: NSMenuItem) {
        m.starSound = Self.sounds[i.tag]
        NSSound(contentsOfFile: "/System/Library/Sounds/\(m.starSound).aiff", byReference: true)?.play()
    }
    @objc func toggleRepeat() { m.repeats.toggle() }
    @objc func setSize(_ i: NSMenuItem) {
        let large = i.tag == 1
        guard large != m.large else { return }
        m.large = large
        let size = large ? WidgetSize.large : WidgetSize.medium
        // 左上角不动，再吸附到空格
        window.setFrame(NSRect(x: window.frame.minX, y: window.frame.maxY - size.height, width: size.width, height: size.height), display: true)
        window.snapToGridNow()
        window.saveFrame(usingName: "TaskWidget")
    }
}

@main
struct Main {
    static func main() {
        let app = NSApplication.shared
        if CommandLine.arguments.contains("--ring") {
            DistributedNotificationCenter.default().postNotificationName(.init("local.taskwidget.test"), object: nil, deliverImmediately: true)
            RunLoop.main.run(until: Date().addingTimeInterval(0.5))
            return
        }
        // 自检：只写数量，不写任务内容；后面跟文件夹时，用示例数据画出界面
        if let i = CommandLine.arguments.firstIndex(of: "--diagnose") {
            app.setActivationPolicy(.prohibited)
            diagnose(folder: CommandLine.arguments.dropFirst(i + 1).first)
            return
        }
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}
