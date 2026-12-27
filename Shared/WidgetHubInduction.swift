// WidgetHub Induction 1.0.0（组件和 WidgetHub 的绑定）—— 每个组件出厂都带
// 负责：见到 WidgetHub 就登记进去，由它统一开关和更新。软件和 CREADUCK-API 的绑定是另一个模块 Induction，组件不用带。
// 只依赖 AppKit，不联网。完整说明见 WidgetHubInduction.md
//
// 接入（两件事）：
//   1. Info.plist：<key>WidgetHubInduction</key><string>1.0.0</string>，其余键见 组件格式.md
//      在本仓库里用 build.sh 编译的会自动写好
//   2. applicationDidFinishLaunching 第一行：WidgetHubInduction.adopt()
// 组件自己不做：开机启动、检查更新、下载新版。这些都归 WidgetHub 和 gitmefive 商城
//
// 登记：~/Library/Application Support/WidgetHub/apps/<标识>.json，写 bundleID、path、version、induction。
//   还没装 WidgetHub 也照样登记，以后装上就能看到。第一次使用仍要用户在 WidgetHub 里确认。
// 更新：CREADUCK-API 把商城里的版本写进 ~/Library/Application Support/CreaDuck/updates.json，
//   WidgetHub 只读它，有更高版本就在设置里显示「更新」，点了去 CREADUCK-API 商城下载。
import AppKit

@MainActor
enum WidgetHubInduction {
    nonisolated static let version = "1.0.0"
    nonisolated static let key = "WidgetHubInduction"
    nonisolated static let hubBundleID = "local.widgethub"
    /// 组件单独打开时告诉 WidgetHub 一声，object 是标识
    nonisolated static let arrived = Notification.Name("local.widgethub.arrived")

    nonisolated private static var support: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
    }
    nonisolated static var registry: URL { support.appendingPathComponent("WidgetHub/apps", isDirectory: true) }
    nonisolated static var folder: URL { support.appendingPathComponent("WidgetHub/Widgets", isDirectory: true) }
    nonisolated static var updatesFile: URL { support.appendingPathComponent("CreaDuck/updates.json") }

    /// 组件放在哪里
    enum Place: Equatable {
        case managed        // WidgetHub 自带的、组件文件夹里的，或别的软件自带的：不用登记
        case temporary      // 还在安装包里，或被系统隔离：位置会消失，不登记
        case standalone     // 单独放着：要登记
    }
    nonisolated static func place(_ path: String, folder: URL = folder) -> Place {
        if path.hasPrefix("/Volumes/") || path.contains("/AppTranslocation/") { return .temporary }
        let inside = path.split(separator: "/").dropLast().contains { $0.hasSuffix(".app") }
        return inside || path.hasPrefix(folder.path + "/") ? .managed : .standalone
    }

    /// 组件启动时调一次。hub：只有测试时才换成别的标识
    static func adopt(bundle: Bundle = .main, hub: String = hubBundleID) {
        for p in selfCheck(bundle.infoDictionary ?? [:]) { NSLog("[WidgetHubInduction] %@", p) }
        guard watching == nil, place(bundle.bundlePath) == .standalone, let id = bundle.bundleIdentifier else { return }
        register(id: id, path: bundle.bundlePath, version: bundle.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")
        announce(id)
        // WidgetHub 比组件晚打开，或者刚装上：再说一次。后台软件启动不发 didLaunch 通知，只能盯 runningApplications
        watching = NSWorkspace.shared.observe(\.runningApplications, options: [.new]) { _, change in
            guard (change.newValue ?? []).contains(where: { $0.bundleIdentifier == hub }) else { return }
            // 等它读完清单、把自己的组件打开
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { MainActor.assumeIsolated { announce(id) } }
        }
    }
    private static var watching: NSKeyValueObservation?

    /// 告诉 WidgetHub 我开着；它已经开着同一个组件时，单独打开的这份让位，桌面上不会有两个
    private static func announce(_ id: String) {
        DistributedNotificationCenter.default().postNotificationName(arrived, object: id, deliverImmediately: true)
        // 等一会儿再看，免得更新时碰上正在退出的旧版
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
            let me = ProcessInfo.processInfo.processIdentifier
            let other = NSRunningApplication.runningApplications(withBundleIdentifier: id).contains {
                $0.processIdentifier != me && !$0.isTerminated && place($0.bundleURL?.path ?? "") == .managed
            }
            if other { NSApp.terminate(nil) }
        }
    }

    @discardableResult
    nonisolated static func register(id: String, path: String, version: String, to dir: URL = registry) -> Bool {
        let row = ["bundleID": id, "path": path, "version": version, "induction": Self.version]
        guard let d = try? JSONSerialization.data(withJSONObject: row, options: [.prettyPrinted, .sortedKeys]),
              (try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)) != nil else { return false }
        return (try? d.write(to: dir.appendingPathComponent(id + ".json"), options: .atomic)) != nil
    }

    /// 接入自检：Info.plist 缺什么
    nonisolated static func selfCheck(_ info: [String: Any]) -> [String] {
        var out: [String] = []
        if info["WidgetHubWidget"] as? String != "1" { out.append("Info.plist 缺 WidgetHubWidget=1，WidgetHub 认不出来") }
        if info[key] as? String != version { out.append("Info.plist 的 \(key) 应为 \(version)") }
        let program = info["CFBundleExecutable"] as? String ?? ""
        if !program.hasSuffix("Widget") { out.append("程序名要以 Widget 结尾") }
        return out
    }

    // MARK: 更新（WidgetHub 用）

    /// 商城里的版本：标识 → 版本
    nonisolated static func storeVersions(_ file: URL = updatesFile) -> [String: String] {
        guard let d = try? Data(contentsOf: file), let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              (j["schema"] as? Int ?? 1) == 1, let apps = j["apps"] as? [String: Any] else { return [:] }
        return apps.compactMapValues { ($0 as? [String: Any])?["version"] as? String }
    }

    /// a 比 b 新。逐段比数字，1.0 和 1.0.0 算一样
    nonisolated static func newer(_ a: String, than b: String) -> Bool {
        func parts(_ s: String) -> [Int] { s.split(separator: ".").map { Int($0.prefix { $0.isNumber }) ?? 0 } }
        let x = parts(a), y = parts(b)
        for i in 0..<max(x.count, y.count) {
            let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0
            if p != q { return p > q }
        }
        return false
    }

    /// CREADUCK-API 商城里这个组件的更新页
    nonisolated static func updateLink(_ id: String) -> URL? {
        id.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(.init(charactersIn: ".-_")))
            .flatMap { URL(string: "creaduckapi://store/app?id=\($0)&action=update") }
    }
}
