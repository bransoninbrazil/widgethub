// 配套软件 CREADUCK-API：电脑上有就直接打开，没有才下载并安装到「应用程序」
import AppKit
import CryptoKit

@MainActor
final class Companion: ObservableObject {
    static let bundleID = "com.creaduck.api"
    /// 不需要登录的发布信息：{"version", "url", "sha256"}，url 是 DMG，最外层放 CREADUCK-API.app
    static let feed = URL(string: "https://api.creaduck.com/downloads/creaduck-api/latest.json")!

    enum State: Equatable { case idle, working(String), failed(String) }
    @Published private(set) var installed: URL?
    @Published private(set) var state = State.idle

    init() { reload() }

    func reload() {
        installed = NSWorkspace.shared.urlsForApplications(withBundleIdentifier: Self.bundleID)
            .first { !$0.path.hasPrefix("/Volumes/") && FileManager.default.fileExists(atPath: $0.path) }
    }

    func open() {
        reload()
        guard let installed else { return }
        NSWorkspace.shared.openApplication(at: installed, configuration: .init(), completionHandler: nil)
    }

    /// gitmefive 商城里的组件。目录、登录和下载都在 CREADUCK-API 里，这里不另存一份
    func openStore() {
        reload()
        guard let installed, let u = URL(string: "creaduckapi://store?kind=widget") else { return }
        NSWorkspace.shared.open([u], withApplicationAt: installed, configuration: .init(), completionHandler: nil)
    }

    /// 去商城更新：下载、核对和替换都在 CREADUCK-API 里
    func openUpdate(_ id: String) {
        reload()
        guard let installed, let u = WidgetHubInduction.updateLink(id) else { return }
        NSWorkspace.shared.open([u], withApplicationAt: installed, configuration: .init(), completionHandler: nil)
    }

    func install() {
        reload()
        if installed != nil { open(); return }
        if case .working = state { return }
        state = .working("正在下载…")
        Task {
            do {
                let dmg = try await Self.download()
                state = .working("正在安装…")
                try await Task.detached { try Self.install(dmg) }.value
                state = .idle
                open()
            } catch {
                state = .failed((error as? Problem)?.text ?? error.localizedDescription)
            }
        }
    }

    // MARK: 下载和安装

    private struct Problem: Error { let text: String }
    private struct Release: Decodable { let version: String; let url: URL; let sha256: String }

    nonisolated private static func download() async throws -> URL {
        var r = URLRequest(url: feed)
        r.cachePolicy = .reloadIgnoringLocalCacheData
        r.timeoutInterval = 15
        let (data, resp) = try await URLSession.shared.data(for: r)
        guard (resp as? HTTPURLResponse)?.statusCode == 200,
              let release = try? JSONDecoder().decode(Release.self, from: data) else {
            throw Problem(text: "安装包还没有上线")
        }
        guard release.url.scheme == "https", release.url.host() == feed.host() else {
            throw Problem(text: "下载地址不对，没有下载")
        }
        let (file, r2) = try await URLSession.shared.download(from: release.url)
        defer { try? FileManager.default.removeItem(at: file) }
        guard (r2 as? HTTPURLResponse)?.statusCode == 200 else { throw Problem(text: "下载失败，请稍后再试") }
        let hash = SHA256.hash(data: try Data(contentsOf: file, options: .mappedIfSafe)).map { String(format: "%02x", $0) }.joined()
        guard hash == release.sha256.lowercased() else { throw Problem(text: "安装包校验不通过，没有安装") }
        let dmg = FileManager.default.temporaryDirectory.appendingPathComponent("CREADUCK-API-\(UUID().uuidString).dmg")
        try FileManager.default.moveItem(at: file, to: dmg)
        return dmg
    }

    nonisolated static func install(_ dmg: URL, to folder: URL = URL(fileURLWithPath: "/Applications")) throws {
        let fm = FileManager.default
        let mount = fm.temporaryDirectory.appendingPathComponent("creaduck-\(UUID().uuidString)")
        try fm.createDirectory(at: mount, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dmg); try? fm.removeItem(at: mount) }
        try run("/usr/bin/hdiutil", ["attach", dmg.path, "-nobrowse", "-readonly", "-mountpoint", mount.path], "打不开安装包")
        defer { try? run("/usr/bin/hdiutil", ["detach", mount.path, "-force"], "") }

        let source = mount.appendingPathComponent("CREADUCK-API.app")
        guard Bundle(url: source)?.bundleIdentifier == bundleID else { throw Problem(text: "安装包里不是 CREADUCK-API") }
        try run("/usr/bin/codesign", ["--verify", "--deep", "--strict", source.path], "安装包已损坏，没有安装")

        let dest = folder.appendingPathComponent("CREADUCK-API.app")
        guard !fm.fileExists(atPath: dest.path) else { throw Problem(text: "「应用程序」里已经有同名软件，没有覆盖") }
        do { try run("/usr/bin/ditto", [source.path, dest.path], "没能放进「应用程序」") } catch {
            try? fm.removeItem(at: dest)     // 只会是刚才没复制完的
            throw error
        }
    }

    nonisolated private static func run(_ tool: String, _ args: [String], _ message: String) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw Problem(text: message) }
    }
}
