// 桌面储存空间小组件 —— 玻璃风格，贴在桌面层，实时刷新
import AppKit
import SwiftUI
import Darwin

// MARK: - 数据

@MainActor
final class Stats: ObservableObject {
    @Published var total: Double = 0      // 字节
    @Published var available: Double = 0
    @Published var apps: Double? = nil
    @Published var ramUsed: Double = 0
    let ramTotal = Double(ProcessInfo.processInfo.physicalMemory)

    var used: Double { max(total - available, 0) }

    private var timers: [Timer] = []

    init() {
        refreshDisk(); refreshRAM(); refreshApps()
        timers.append(Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshDisk() }
        })
        timers.append(Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshRAM() }
        })
        timers.append(Timer.scheduledTimer(withTimeInterval: 1800, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshApps() }
        })
    }

    func refreshDisk() {
        let url = URL(fileURLWithPath: "/")
        guard let v = try? url.resourceValues(forKeys: [.volumeTotalCapacityKey,
                                                       .volumeAvailableCapacityForImportantUsageKey]) else { return }
        total = Double(v.volumeTotalCapacity ?? 0)
        available = Double(v.volumeAvailableCapacityForImportantUsage ?? 0)
    }

    func refreshRAM() {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return }
        let page = Double(vm_kernel_page_size)
        // 与“活动监视器”一致：App 内存 + 联动内存 + 已压缩
        let appMem = Double(stats.internal_page_count) - Double(stats.purgeable_count)
        ramUsed = (appMem + Double(stats.wire_count) + Double(stats.compressor_page_count)) * page
    }

    func refreshApps() {
        Task.detached(priority: .background) {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/du")
            p.arguments = ["-sk", "/Applications", "/System/Applications"]
            let pipe = Pipe()
            p.standardOutput = pipe
            p.standardError = FileHandle.nullDevice
            try? p.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            let kb = String(decoding: data, as: UTF8.self)
                .split(separator: "\n")
                .compactMap { Double($0.split(separator: "\t").first ?? "") }
                .reduce(0, +)
            await MainActor.run { [weak self] in
                if kb > 0 { self?.apps = kb * 1024 }
            }
        }
    }
}

// MARK: - 格式化

func gb(_ bytes: Double, digits: Int = 2) -> String {
    String(format: "%.\(digits)f GB", bytes / 1_000_000_000)   // 与系统设置一致（十进制）
}
func gib(_ bytes: Double) -> String {
    String(format: "%.1f GB", bytes / 1_073_741_824)          // 与活动监视器一致
}

// MARK: - 视图

struct Dot: View {
    let color: Color; let label: String
    var body: some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(label)
        }
    }
}

struct WidgetView: View {
    @ObservedObject var s: Stats

    let appsColor = Color(red: 1.0, green: 0.62, blue: 0.25)
    let otherColor = Color.white.opacity(0.62)
    let freeColor = Color.white.opacity(0.18)

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // 标题行
            HStack(alignment: .firstTextBaseline) {
                Text("Macintosh HD")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                Text("已使用 \(gb(s.used))/\(gb(s.total))")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.7))
                    .monospacedDigit()
            }

            // 分段条
            GeometryReader { geo in
                let w = geo.size.width
                let t = max(s.total, 1)
                let appsW = w * CGFloat(min(s.apps ?? 0, s.used) / t)
                let usedW = w * CGFloat(s.used / t)
                ZStack(alignment: .leading) {
                    freeColor
                    otherColor.frame(width: usedW)
                    appsColor.frame(width: appsW)
                    Text(gb(s.available))
                        .font(.system(size: 11, weight: .semibold))
                        .monospacedDigit()
                        .frame(width: max(w - usedW, 0))
                        .offset(x: usedW)
                }
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .animation(.easeInOut(duration: 0.6), value: s.used)
            }
            .frame(height: 22)
            .padding(.top, 10)

            // 图例
            HStack(spacing: 12) {
                Dot(color: appsColor, label: "应用程序")
                Dot(color: otherColor, label: "文稿与系统")
                Dot(color: freeColor.opacity(3), label: "可用")
            }
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(.white.opacity(0.7))
            .padding(.top, 8)

            Spacer(minLength: 10)

            // 内存（RAM）
            HStack(spacing: 8) {
                Image(systemName: "memorychip")
                    .font(.system(size: 11, weight: .semibold))
                Text("内存")
                    .font(.system(size: 11, weight: .semibold))
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.18))
                        Capsule().fill(Color.white.opacity(0.85))
                            .frame(width: geo.size.width * CGFloat(min(s.ramUsed / s.ramTotal, 1)))
                    }
                    .animation(.easeInOut(duration: 0.6), value: s.ramUsed)
                }
                .frame(height: 5)
                Text("\(gib(s.ramUsed)) / \(gib(s.ramTotal))")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.7))
                    .monospacedDigit()
                    .fixedSize()
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 18)
        .padding(.vertical, 16)
        .frame(width: 344, height: 164)
        .background(
            // 轻微提亮 + 顶部亮边，模仿系统小组件的玻璃边缘
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .fill(Color.white.opacity(0.06))
                .overlay(
                    RoundedRectangle(cornerRadius: 26, style: .continuous)
                        .strokeBorder(LinearGradient(colors: [.white.opacity(0.35), .white.opacity(0.08)],
                                                     startPoint: .top, endPoint: .bottom), lineWidth: 1)
                )
        )
    }
}

// MARK: - 窗口


@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    var window: DesktopWindow!
    let stats = Stats()

    func applicationDidFinishLaunching(_ n: Notification) {
        WidgetHubInduction.adopt()
        guard WidgetModules.start() else { return }
        let size = NSSize(width: 344, height: 164)
        window = DesktopWindow(contentRect: NSRect(origin: .zero, size: size),
                               styleMask: [.borderless], backing: .buffered, defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenNone]
        window.isMovableByWindowBackground = false

        let hosting = NSHostingView(rootView: WidgetView(s: stats).widgetFooter())
        hosting.frame = NSRect(origin: .zero, size: size)

        let glass = NSGlassEffectView(frame: NSRect(origin: .zero, size: size))
        glass.cornerRadius = 26
        glass.style = .clear          // 透出壁纸颜色，和系统桌面小组件一致
        glass.contentView = hosting
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = glass

        window.contentView?.menu = makeMenu()

        if !window.setFrameUsingName("StorageWidget") {
            if let screen = NSScreen.main {
                let f = screen.visibleFrame
                window.setFrameOrigin(NSPoint(x: f.minX + 760, y: f.maxY - 40 - size.height - 540))
            }
        }
        window.setFrameAutosaveName("StorageWidget")
        window.orderFront(nil)
        // 稍等系统小组件就位后，吸附到网格
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.window.snapToGridNow() }
    }

    func makeMenu() -> NSMenu {
        let m = NSMenu()
        m.addItem(withTitle: "立即刷新", action: #selector(refresh), keyEquivalent: "")
        m.addItem(withTitle: "打开储存空间设置…", action: #selector(openSettings), keyEquivalent: "")
        m.addItem(.separator())
        WidgetModules.addAbout(to: m)
        m.addItem(withTitle: "退出", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
        for item in m.items where item.target == nil && item.action != #selector(NSApplication.terminate(_:)) { item.target = self }
        return m
    }

    @objc func refresh() { stats.refreshDisk(); stats.refreshRAM(); stats.refreshApps() }
    @objc func openSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.settings.Storage")!)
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
