// CreaDuck 桌面余额组件：和储存空间 / AI 用量 / 世界时钟组件同一种桌面窗口，每 60 秒刷新积分
import AppKit
import SwiftUI

@MainActor
final class WidgetHost: NSObject, NSApplicationDelegate, HubActions {
    var window: DesktopWindow!
    private(set) var model: HubModel!
    private var snapshot: BalanceSnapshot?
    private var timer: Timer?
    private var busy = false
    private let low = LowBalance()

    func applicationDidFinishLaunching(_ n: Notification) {
        WidgetHubInduction.adopt()
        guard WidgetModules.start() else { return }
        let s = SettingsStore.load()
        snapshot = BalanceClient.cached()
        model = HubModel(apps: [], account: BalanceClient.state(snapshot, loggedIn: KeyFile.load() != nil, error: nil,
                                                               threshold: s.lowBalanceThreshold),
                         settings: s, actions: self)

        let side: CGFloat = 164
        let size = NSSize(width: side, height: side)
        window = DesktopWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless],
                               backing: .buffered, defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenNone]
        window.isMovableByWindowBackground = false
        window.appearance = NSAppearance(named: .darkAqua)
        // 和「组件开关」一样：透明玻璃做底，界面放在玻璃里
        let hosting = NSHostingView(rootView: BalanceTile().environmentObject(model).widgetFooter())
        hosting.frame = NSRect(origin: .zero, size: size)
        let glass = NSGlassEffectView(frame: NSRect(origin: .zero, size: size))
        glass.cornerRadius = 26
        glass.style = .clear
        glass.contentView = hosting
        window.contentView = glass

        if !window.setFrameUsingName("CreaDuckWidget"), let f = NSScreen.main?.visibleFrame {
            window.setFrameOrigin(NSPoint(x: f.maxX - size.width - 24, y: f.maxY - size.height - 24))
        }
        window.setFrameAutosaveName("CreaDuckWidget")
        window.orderFront(nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.window.snapToGridNow() }

        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        DistributedNotificationCenter.default().addObserver(forName: CD.accountChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        DistributedNotificationCenter.default().addObserver(forName: CD.hubChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.settingsChanged() }
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                DispatchQueue.main.asyncAfter(deadline: .now() + 5) { self?.refresh() }
            }
        }
    }

    private func settingsChanged() {
        let s = SettingsStore.load()
        model.settings = s
        model.account = BalanceClient.state(snapshot, loggedIn: model.account.loggedIn, error: model.account.error,
                                            threshold: s.lowBalanceThreshold)
    }

    // MARK: HubActions（组件只用到其中几个）

    func refresh() {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            let threshold = SettingsStore.load().lowBalanceThreshold
            do {
                let s = try await BalanceClient.fetch()
                snapshot = s
                BalancePeak.update(s.credits)
                low.check(s.credits, threshold: threshold)
                model.account = BalanceClient.state(snapshot, loggedIn: true, error: nil, threshold: threshold)
            } catch BalanceError.notLoggedIn {
                snapshot = nil
                BalancePeak.reset()
                model.account = BalanceClient.state(nil, loggedIn: false, error: nil, threshold: threshold)
            } catch BalanceError.expired {
                model.account = BalanceClient.state(nil, loggedIn: false, error: BalanceError.expired.localizedDescription, threshold: threshold)
            } catch {
                snapshot = snapshot ?? BalanceClient.cached()
                model.account = BalanceClient.state(snapshot, loggedIn: true,
                                                    error: (error as? LocalizedError)?.errorDescription, threshold: threshold)
            }
        }
    }

    private func openHub(_ path: String) {
        guard CD.hubInstalled, let u = URL(string: "creaduckapi://" + path) else {
            // 没装 CREADUCK-API：打开 WidgetHub 设置，那里可以下载安装
            CD.post(.init("local.widgethub.settings"))
            return
        }
        NSWorkspace.shared.open(u)
    }

    func login() { openHub("account?login=1") }
    func openAccount() { openHub("account") }
    func openStore() { openHub("account") }
    func topup() { NSWorkspace.shared.open(BalanceClient.topupURL) }
    func open(_ app: LinkedApp) {}
    func get(_ app: LinkedApp) {}
    func logout() {}

    /// 右键「隐藏组件」：记到设置里，通知主程序，然后退出
    func update(_ s: HubSettings) {
        guard !s.showWidget else { return }
        var saved = SettingsStore.load()
        saved.showWidget = false
        SettingsStore.save(saved)
        LoginItem.set("com.creaduck.widget", app: Bundle.main.bundleURL, on: false)
        CD.post(CD.hubChanged)
        NSApp.terminate(nil)
    }
}

@main @MainActor
struct WidgetMain {
    static func main() {
        let app = NSApplication.shared
        let host = WidgetHost()
        app.delegate = host
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(host) { app.run() }
    }
}
