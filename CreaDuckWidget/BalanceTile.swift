// 桌面余额组件的画面：和「组件开关」「储存空间」同一套样式（透明玻璃、细边、白字、细体大数字）
import SwiftUI

/// 本次充值后还剩多少：余额创新高（充值）时记为满格
enum BalancePeak {
    static func update(_ credits: Double) {
        let d = UserDefaults.standard
        if credits > d.double(forKey: "peak") { d.set(credits, forKey: "peak") }
    }
    static func reset() { UserDefaults.standard.removeObject(forKey: "peak") }
    static func fraction(_ credits: Double) -> Double {
        let p = UserDefaults.standard.double(forKey: "peak")
        return p > 0 ? min(max(credits / p, 0), 1) : 0
    }
}

struct BalanceRing: View {
    let fraction: Double
    let warn: Bool
    var body: some View {
        ZStack {
            Circle().stroke(.white.opacity(0.22), lineWidth: 7)
            Circle()
                .trim(from: 0, to: max(fraction, fraction > 0 ? 0.02 : 0))
                .stroke(warn ? Color(red: 1, green: 0.62, blue: 0.32) : .white.opacity(0.95),
                        style: StrokeStyle(lineWidth: 7, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Art("Duck", 26)
        }
        .frame(width: 62, height: 62)
    }
}

struct BalanceTile: View {
    @EnvironmentObject private var hub: HubModel
    private var a: AccountState { hub.account }
    private let side: CGFloat = 164

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                BalanceRing(fraction: a.loggedIn ? BalancePeak.fraction(a.credits) : 0, warn: a.lowBalance)
                Spacer()
                corner
            }
            Spacer(minLength: 0)
            if a.loggedIn { amount } else { signedOut }
        }
        .foregroundStyle(.white)
        .padding(14)
        .frame(width: side, height: side)
        .background(
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .fill(Color.white.opacity(0.06))
                .overlay(
                    RoundedRectangle(cornerRadius: 26, style: .continuous)
                        .strokeBorder(LinearGradient(colors: [.white.opacity(0.35), .white.opacity(0.08)],
                                                     startPoint: .top, endPoint: .bottom), lineWidth: 1)
                )
        )
        .contentShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
        .onTapGesture { a.loggedIn ? hub.actions.openAccount() : hub.actions.login() }
        .contextMenu {
            Button("立即刷新") { hub.actions.refresh() }
            if a.loggedIn { Button("充值") { hub.actions.topup() } }
            else { Button("登录 CreaDuck") { hub.actions.login() } }
            Button("打开 CREADUCK-API") { hub.actions.openAccount() }
            Divider()
            Button("关于") { Charter.showAbout() }
            Button("隐藏组件") { hub.change { $0.showWidget = false } }
        }
        .help(a.loggedIn ? "CreaDuck 可用积分 \(a.total)" : "登录 CreaDuck")
    }

    /// 右上角圆按钮：平时刷新，余额不足时变成充值
    private var corner: some View {
        Button { a.lowBalance ? hub.actions.topup() : hub.actions.refresh() } label: {
            Image(systemName: a.lowBalance ? "plus" : "arrow.clockwise")
                .font(.system(size: 13, weight: .semibold))
                .frame(width: 28, height: 28)
                .background(Circle().fill(a.lowBalance ? Color(red: 1, green: 0.62, blue: 0.32).opacity(0.9) : .white.opacity(0.18)))
        }
        .buttonStyle(.plain)
        .help(a.lowBalance ? "余额不足，去充值" : "刷新余额")
        .opacity(a.loggedIn ? 1 : 0)
    }

    private var amount: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(a.compact)
                    .font(.system(size: 44, weight: .light))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                Text("积分")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.75))
            }
            HStack(spacing: 4) {
                if a.error != nil { Image(systemName: "wifi.slash").font(.system(size: 9, weight: .semibold)) }
                Text(footer).lineLimit(1).minimumScaleFactor(0.8)
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(a.lowBalance ? Color(red: 1, green: 0.72, blue: 0.5) : .white.opacity(0.7))
        }
    }

    private var footer: String {
        if a.error != nil { return "网络异常 · 上次 " + a.time }
        if a.lowBalance { return "余额不足 · " + a.cash }
        return a.cash + " · " + a.time
    }

    private var signedOut: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("登录")
                .font(.system(size: 30, weight: .light))
            Text(a.error ?? (CD.hubInstalled ? "点一下登录 CreaDuck" : "先安装 CREADUCK-API"))
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.white.opacity(0.7))
                .lineLimit(1).minimumScaleFactor(0.8)
        }
        .padding(.bottom, 4)
    }
}
