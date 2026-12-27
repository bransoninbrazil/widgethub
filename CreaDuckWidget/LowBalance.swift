// 积分不够时提醒，用 CreaDuckKit 自带的气泡。只用这一部分：登录和密钥归 CREADUCK-API，组件只读
import AppKit

@MainActor
final class LowBalance {
    private final class HubKey: CreaDuckKit.KeyStore {
        func load() -> String? { KeyFile.load() }
        func save(_ key: String?) {}
    }

    private let kit = CreaDuckKit(config: .init(client: "CREADUCK-API 余额", scene: "桌面余额组件"), store: HubKey())

    init() {
        CDKBalanceAlert.notify = false      // 只出气泡，不为它多要一个通知权限
        kit.onLowBalance = { a in Task { @MainActor in CDKBalanceAlert.show(a, topup: BalanceClient.topupURL, lang: "zh") } }
        kit.onBalanceRestored = { Task { @MainActor in CDKBalanceAlert.clear() } }
    }

    /// 每次查到积分后调用：跌破提醒线提醒一次，用完再提醒一次，充值后重新计
    func check(_ credits: Double, threshold: Double?) {
        kit.lowBalanceThreshold = threshold ?? 5
        kit.checkBalance(credits)
    }
}
