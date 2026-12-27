// CREADUCK-API 主程序和桌面余额组件共用：文件位置、设置、余额读取、开机启动
import AppKit
import Foundation

enum CD {
    static let hubBundleID = "com.creaduck.api"
    static let widgetBundleID = "com.creaduck.widget"
    static let root = "https://api.creaduck.com"
    static let base = root + "/v1"

    /// ~/Library/Application Support/CreaDuck（CreaDuckKit 的登记也写在这里）
    static let dir: URL = {
        let u = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/CreaDuck", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }()
    static var keyFile: URL { dir.appendingPathComponent("hub.key") }
    static var settingsFile: URL { dir.appendingPathComponent("hub.json") }
    static var balanceFile: URL { dir.appendingPathComponent("balance.json") }
    static var appsDir: URL { dir.appendingPathComponent("apps", isDirectory: true) }
    static var remoteCatalogFile: URL { dir.appendingPathComponent("catalog-cache.json") }

    /// 主程序登录 / 退出 / 刷新后通知组件；设置变化通知各软件（收纳开关）
    static let accountChanged = Notification.Name("com.creaduck.api.account")
    static let hubChanged = Notification.Name("com.creaduck.api.hub")

    /// 有没有软件能打开 creaduckapi:// 链接，也就是 CREADUCK-API 装了没有
    static var hubInstalled: Bool { NSWorkspace.shared.urlForApplication(toOpen: URL(string: "creaduckapi://account")!) != nil }

    static func post(_ n: Notification.Name) {
        DistributedNotificationCenter.default().postNotificationName(n, object: nil, userInfo: nil, deliverImmediately: true)
    }

    static func readJSON(_ u: URL) -> [String: Any]? {
        guard let d = try? Data(contentsOf: u) else { return nil }
        return (try? JSONSerialization.jsonObject(with: d)) as? [String: Any]
    }
    static func writeJSON(_ obj: Any, to u: URL, secret: Bool = false) {
        guard let d = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]) else { return }
        try? d.write(to: u, options: .atomic)
        if secret { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: u.path) }
    }

    static func num(_ v: Any?) -> Double? {
        if let d = v as? Double { return d }
        if let i = v as? Int { return Double(i) }
        if let s = v as? String { return Double(s) }
        if let n = v as? NSNumber { return n.doubleValue }
        return nil
    }
}

// MARK: - 设置（hub.json；CreaDuckKit 只读 collectDock）

enum SettingsStore {
    static func load() -> HubSettings {
        let j = CD.readJSON(CD.settingsFile) ?? [:]
        let ind = j["induction"] as? [String: Any]
        let collect = (ind?["default"] as? String).map { $0 == "collect" } ?? (j["collectDock"] as? Bool ?? true)
        return HubSettings(showWidget: j["showWidget"] as? Bool ?? true,
                           collectDock: collect,
                           launchAtLogin: j["launchAtLogin"] as? Bool ?? false,
                           lowBalanceThreshold: CD.num(j["lowBalanceThreshold"]),
                           inductionApps: (ind?["apps"] as? [String: String] ?? [:]).filter { $0.value != "follow" })
    }
    static func save(_ s: HubSettings) {
        var j: [String: Any] = ["showWidget": s.showWidget, "collectDock": s.collectDock, "launchAtLogin": s.launchAtLogin,
                                "induction": ["default": s.collectDock ? "collect" : "release", "apps": s.inductionApps] as [String: Any]]
        if let t = s.lowBalanceThreshold { j["lowBalanceThreshold"] = t }
        CD.writeJSON(j, to: CD.settingsFile)
    }
}

// MARK: - 密钥（主程序登录后写入，组件只读）

enum KeyFile {
    static func load() -> String? {
        guard let s = try? String(contentsOf: CD.keyFile, encoding: .utf8) else { return nil }
        let k = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return k.isEmpty ? nil : k
    }
    static func save(_ key: String?) {
        guard let key, !key.isEmpty else { try? FileManager.default.removeItem(at: CD.keyFile); return }
        try? key.write(to: CD.keyFile, atomically: true, encoding: .utf8)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: CD.keyFile.path)
    }
}

// MARK: - 余额

struct BalanceSnapshot {
    var email: String
    var credits: Double
    var perCNY: Double
    var serverLow: Bool
    var topup: String?
    var at: Date
    var subscribed: Bool = false
    var subscription: String? = nil
    var subscribeURL: String? = nil
}

enum BalanceError: LocalizedError {
    case notLoggedIn, expired, server(Int, String), network(String)
    var errorDescription: String? {
        switch self {
        case .notLoggedIn: return "还没登录 CreaDuck"
        case .expired: return "登录已失效，请重新登录"
        case .server(let c, let m): return m.isEmpty ? "中转站出错（\(c)）" : m
        case .network: return "网络异常，显示的是上次余额"
        }
    }
}

enum BalanceClient {
    static func fetch() async throws -> BalanceSnapshot {
        guard let key = KeyFile.load() else { throw BalanceError.notLoggedIn }
        var r = URLRequest(url: URL(string: CD.base + "/account")!)
        r.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        r.timeoutInterval = 15
        r.cachePolicy = .reloadIgnoringLocalCacheData
        let data: Data, resp: URLResponse
        do { (data, resp) = try await URLSession.shared.data(for: r) }
        catch { throw BalanceError.network(error.localizedDescription) }
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        let j = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        if code == 401 || code == 403 { throw BalanceError.expired }
        guard code == 200 else { throw BalanceError.server(code, j["detail"] as? String ?? "") }
        let s = BalanceSnapshot(email: j["email"] as? String ?? "",
                                credits: CD.num(j["available"]) ?? CD.num(j["balance"]) ?? 0,
                                perCNY: CD.num(j["credits_per_cny"]) ?? 10,
                                serverLow: j["low_balance"] as? Bool ?? false,
                                topup: j["topup_url"] as? String,
                                at: Date(),
                                subscribed: (j["subscription"] as? [String: Any])?["active"] as? Bool ?? false,
                                subscription: Self.describe(j["subscription"] as? [String: Any]),
                                subscribeURL: j["subscribe_url"] as? String)
        save(s)
        return s
    }

    static func describe(_ s: [String: Any]?) -> String? {
        guard let s else { return nil }
        guard s["active"] as? Bool == true else { return "未订阅" }
        var parts = ["已订阅"]
        if let p = s["plan"] as? String, !p.isEmpty { parts.append(p) }
        if let e = s["expires_at"] as? String, !e.isEmpty { parts.append("到期 " + String(e.prefix(10))) }
        return parts.joined(separator: " · ")
    }

    static func cached() -> BalanceSnapshot? {
        guard let j = CD.readJSON(CD.balanceFile), let c = CD.num(j["credits"]) else { return nil }
        return BalanceSnapshot(email: j["email"] as? String ?? "", credits: c, perCNY: CD.num(j["perCNY"]) ?? 10,
                               serverLow: j["serverLow"] as? Bool ?? false, topup: j["topup"] as? String,
                               at: Date(timeIntervalSince1970: CD.num(j["at"]) ?? 0),
                               subscribed: j["subscribed"] as? Bool ?? false,
                               subscription: j["subscription"] as? String,
                               subscribeURL: j["subscribeURL"] as? String)
    }
    static func save(_ s: BalanceSnapshot?) {
        guard let s else { try? FileManager.default.removeItem(at: CD.balanceFile); return }
        var j: [String: Any] = ["email": s.email, "credits": s.credits, "perCNY": s.perCNY,
                                "serverLow": s.serverLow, "at": s.at.timeIntervalSince1970]
        if let t = s.topup { j["topup"] = t }
        j["subscribed"] = s.subscribed
        if let t = s.subscription { j["subscription"] = t }
        if let t = s.subscribeURL { j["subscribeURL"] = t }
        CD.writeJSON(j, to: CD.balanceFile, secret: true)
    }

    static var topupURL: URL { URL(string: cached()?.topup ?? (CD.root + "/topup")) ?? URL(string: CD.root)! }

    /// 把快照变成界面用的 AccountState；自定义提醒线优先，否则跟随中转站
    static func state(_ s: BalanceSnapshot?, loggedIn: Bool, error: String?, threshold: Double?) -> AccountState {
        let c = s?.credits ?? 0
        let low: Bool = {
            guard let s else { return false }
            if let t = threshold { return s.credits < t }
            return s.serverLow
        }()
        return AccountState(loggedIn: loggedIn, email: s?.email ?? "", credits: c, creditsPerCNY: s?.perCNY ?? 10,
                            lowBalance: low, updatedAt: s?.at ?? Date(), pendingCode: nil, error: error,
                            subscribed: s?.subscribed ?? false, subscription: s?.subscription)
    }
}

// MARK: - 开机启动（LaunchAgent，用 open 启动，保证和程序坞点开的是同一个进程）

enum LoginItem {
    static func plist(_ label: String) -> URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents/\(label).plist")
    }
    static func isOn(_ label: String) -> Bool { FileManager.default.fileExists(atPath: plist(label).path) }

    static func set(_ label: String, app: URL, on: Bool, args: [String] = []) {
        let p = plist(label)
        if on {
            var argv = ["/usr/bin/open", "-g", "-a", app.path]
            if !args.isEmpty { argv += ["--args"] + args }
            let obj: [String: Any] = ["Label": label, "ProgramArguments": argv, "RunAtLoad": true]
            try? FileManager.default.createDirectory(at: p.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let d = try? PropertyListSerialization.data(fromPropertyList: obj, format: .xml, options: 0) {
                try? d.write(to: p, options: .atomic)
            }
        } else {
            try? FileManager.default.removeItem(at: p)
        }
    }
}
