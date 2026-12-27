// 每个组件出厂都带的模块，从这里统一启动：章程（Charter）和广告位（Adslot）。WidgetHub 自己只用这里的 startAds()。
// 和 WidgetHub 的绑定另见 WidgetHubInduction.swift；接入写法见 组件格式.md
//   Charter：署名、许可和法律文件。单独下载的组件第一次打开时请用户同意；在 WidgetHub 里同意过的不再问
//   Adslot：出厂关着，不联网、不显示、不占位置。开关读本机的 ads.json（CREADUCK-API 写），不要在这里改
// 两个模块的源码在 Modules/，是 Charter 和 CreaDuckKit 的原件，不要在这里改
import AppKit
import SwiftUI

@MainActor
enum WidgetModules {
    /// 返回 false：用户没同意，组件正在退出
    static func start() -> Bool {
        let key = "CreaDuckCharterConsent"
        if UserDefaults(suiteName: WidgetHubInduction.hubBundleID)?.string(forKey: key) == Charter.Legal.version {
            UserDefaults.standard.set(Charter.Legal.version, forKey: key)
        }
        guard Charter.adopt() else { return false }
        startAds()
        return true
    }

    static func startAds() {
        let info = Bundle.main.infoDictionary ?? [:]
        Adslot.start(app: Bundle.main.bundleIdentifier ?? "", version: info["CFBundleShortVersionString"] as? String ?? "",
                     isSubscriber: { subscribed }, sign: { Charter.headers })
    }

    /// 订阅用户不看广告。CREADUCK-API 和余额组件会把订阅状态写在本机，这里只读
    private static var subscribed: Bool {
        let f = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/CreaDuck/balance.json")
        guard let d = try? Data(contentsOf: f), let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return false }
        return j["subscribed"] as? Bool ?? false
    }

    /// 右键菜单里的「关于」：署名、许可和法律文件
    static func addAbout(to m: NSMenu) {
        m.addItem(withTitle: "关于", action: #selector(About.show), keyEquivalent: "").target = About.shared
    }

    private final class About: NSObject {
        static let shared = About()
        @objc @MainActor func show() { Charter.showAbout() }
    }
}

extension View {
    /// 组件底部的广告位。没有广告时什么都不画
    func widgetFooter() -> some View {
        overlay(alignment: .bottom) {
            AdSlotView(id: "widget.footer", kind: .native(.compact)).padding(.horizontal, 14).padding(.bottom, 4)
        }
    }
}
