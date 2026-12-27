// 余额组件在 WidgetHub 里单独编译所需的最小界面类型。
// 只保留组件用到的部分
import AppKit
import SwiftUI

struct LinkedApp: Identifiable { var id: String }

struct AccountState {
    var loggedIn: Bool
    var email: String
    var credits: Double
    var creditsPerCNY: Double
    var lowBalance: Bool
    var updatedAt: Date
    var pendingCode: String?
    var error: String?
    var subscribed: Bool = false
    var subscription: String? = nil

    private func number(_ n: Double, digits: Int) -> String {
        guard n.isFinite else { return "—" }
        let f = NumberFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.numberStyle = .decimal
        f.maximumFractionDigits = digits
        f.usesGroupingSeparator = true
        return f.string(from: NSNumber(value: n)) ?? "—"
    }
    var total: String { number(credits, digits: 2) }
    var compact: String {
        if credits >= 100_000_000 { return number(credits / 100_000_000, digits: 1) + "亿" }
        if credits > 100_000 { return number(credits / 10_000, digits: 1) + "万" }
        return total
    }
    var cash: String {
        guard creditsPerCNY.isFinite, creditsPerCNY > 0 else { return "折算金额暂不可用" }
        return "≈ ¥" + number(credits / creditsPerCNY, digits: 2)
    }
    var time: String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f.string(from: updatedAt)
    }
}

struct HubSettings {
    var showWidget: Bool
    var collectDock: Bool
    var launchAtLogin: Bool
    var lowBalanceThreshold: Double?
    var inductionApps: [String: String] = [:]
}

@MainActor protocol HubActions {
    func open(_ app: LinkedApp)
    func get(_ app: LinkedApp)
    func login()
    func logout()
    func refresh()
    func topup()
    func openStore()
    func openAccount()
    func update(_ s: HubSettings)
}

@MainActor final class HubModel: ObservableObject {
    @Published var account: AccountState
    @Published var settings: HubSettings
    let actions: any HubActions

    init(apps: [LinkedApp], account: AccountState, settings: HubSettings, actions: any HubActions) {
        self.account = account
        self.settings = settings
        self.actions = actions
    }
    func change(_ apply: (inout HubSettings) -> Void) {
        var s = settings
        apply(&s)
        settings = s
        actions.update(s)
    }
}

struct Art: View {
    private let image: NSImage?
    private let side: CGFloat
    init(_ name: String, _ side: CGFloat) {
        image = Bundle.main.url(forResource: name, withExtension: "png", subdirectory: "Assets").flatMap { NSImage(contentsOf: $0) }
        self.side = side
    }
    var body: some View {
        Group {
            if let image { Image(nsImage: image).resizable().scaledToFit() }
            else { Image(systemName: "square.grid.2x2.fill").resizable().scaledToFit() }
        }
        .frame(width: side, height: side)
        .accessibilityHidden(true)
    }
}
