// 桌面世界时钟组件 —— 中号（344×164）
// 城市自己选，最多八个；每格显示城市、当地时间、相对本机是昨天/今天/明天、时差
// 工作时间（9–18 点）亮显，其余时间变暗并显示月亮
import AppKit
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    var window: DesktopWindow!
    private var setupWindow: NSWindow?
    private var store: ClockStore!
    private var updater: ClockUpdater!

    func applicationDidFinishLaunching(_ n: Notification) {
        WidgetHubInduction.adopt()
        guard WidgetModules.start() else { return }
        store = ClockStore()
        updater = ClockUpdater(store)
        store.onSetup = { [weak self] in self?.setup() }
        store.onUpdate = { [weak self] in self?.updater.run() }
        window = .standard(name: "ClockWidget", size: WidgetSize.medium, view: ClockView(store: store).widgetFooter()) { f in
            NSPoint(x: f.minX + 400, y: f.maxY - 40 - WidgetSize.medium.height)
        }
        let m = NSMenu()
        m.addItem(withTitle: "选择城市…", action: #selector(setup), keyEquivalent: "").target = self
        m.addItem(withTitle: "更新定位和时间", action: #selector(update), keyEquivalent: "").target = self
        m.addItem(.separator())
        WidgetModules.addAbout(to: m)
        m.addItem(withTitle: "退出世界时钟", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
        window.contentView?.menu = m

        // WidgetHub 设置里的「编辑」
        DistributedNotificationCenter.default().addObserver(forName: .init("local.clockwidget.edit"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.setup() }
        }
    }

    @objc private func update() { updater.run() }

    @objc func setup() {
        if setupWindow == nil {
            let host = NSHostingController(rootView: ClockSetupView(store: store) { [weak self] in self?.setupWindow?.close() })
            host.sizingOptions = [.preferredContentSize]      // 城市增减时窗口跟着变高变矮
            let w = NSWindow(contentViewController: host)
            w.title = "世界时钟"
            w.styleMask = [.titled, .closable]
            w.isReleasedWhenClosed = false
            w.center()
            setupWindow = w
        }
        store.query = ""
        setupWindow?.showOnCurrentSpace()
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
