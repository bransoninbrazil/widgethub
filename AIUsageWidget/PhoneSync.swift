// 同步到 iPhone：每次刷新把用量快照写进 iCloud Drive，iPhone 上的 Scriptable 小组件读取它
//   iCloud Drive/AI用量/usage.json          —— 数据（随时可在“文件”App 里看到）
//   iCloud Drive/AI用量/AI用量.js            —— iPhone 小组件脚本（备份）
//   Scriptable 的 iCloud 文件夹（装好 Scriptable 后出现）—— 自动放入数据和脚本，无需手动导入
import Foundation

private let mobileDocs = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Library/Mobile Documents")
private let driveDir = mobileDocs.appendingPathComponent("com~apple~CloudDocs/AI用量")
private let scriptableDir = mobileDocs.appendingPathComponent("iCloud~dk~simonbs~Scriptable/Documents")

/// iPhone 上用的图标（SF Symbols）和颜色
private let phoneStyle: [String: (symbol: String, color: String)] = [
    "claude":   ("asterisk", "#D97757"),
    "codex":    ("chevron.left.forwardslash.chevron.right", "#10A37F"),
    "grok":     ("bolt.fill", "#2B2B2B"),
    "volc":     ("mountain.2.fill", "#3373FF"),
    "deepseek": ("fish.fill", "#4D6BFE"),
]

@MainActor
func writePhoneSnapshot(_ tools: [ToolUsage]) {
    let rows: [[String: Any]] = tools.map { t in
        var r: [String: Any] = ["id": t.id, "name": t.name]
        if let v = t.plan { r["plan"] = v }
        if let v = t.percent { r["percent"] = v }
        if let v = t.amount { r["amount"] = v }
        if let v = t.window { r["window"] = v }
        if let v = t.resetsAt { r["resetsAt"] = v.timeIntervalSince1970 }
        if let v = t.updatedAt { r["updatedAt"] = v.timeIntervalSince1970 }
        if let v = t.note { r["note"] = v }
        if let v = t.extra { r["extra"] = v }
        if let s = phoneStyle[t.id] { r["symbol"] = s.symbol; r["color"] = s.color }
        return r
    }
    let snap: [String: Any] = ["generatedAt": Date().timeIntervalSince1970, "tools": rows]
    guard let data = try? JSONSerialization.data(withJSONObject: snap, options: [.prettyPrinted]) else { return }

    // 云端中转（配置好时）：手机直接联网读，不用等 iCloud
    Relay.shared.upload(tools: rows, snapshot: data)

    let fm = FileManager.default
    try? fm.createDirectory(at: driveDir, withIntermediateDirectories: true)
    try? data.write(to: driveDir.appendingPathComponent("usage.json"), options: .atomic)

    // 脚本：随应用一起打包在 Resources 里
    let script = Bundle.main.url(forResource: "AI用量", withExtension: "js").flatMap { try? Data(contentsOf: $0) }
    if let script {
        syncIfChanged(script, to: driveDir.appendingPathComponent("AI用量.js"))
        Relay.shared.uploadScript(script)
    }

    // Scriptable 已安装：直接放进它的文件夹，iPhone 上打开 Scriptable 就能看到“AI用量”脚本
    if fm.fileExists(atPath: scriptableDir.path) {
        try? data.write(to: scriptableDir.appendingPathComponent("ai-usage.json"), options: .atomic)
        if let script { syncIfChanged(script, to: scriptableDir.appendingPathComponent("AI用量.js")) }
        if let cfg = Relay.shared.phoneConfig { syncIfChanged(cfg, to: scriptableDir.appendingPathComponent("ai-relay.json")) }
    }
}

private func syncIfChanged(_ data: Data, to url: URL) {
    if (try? Data(contentsOf: url)) == data { return }
    try? data.write(to: url, options: .atomic)
}

// MARK: - iPhone 上点 ↻：手机往 Scriptable 文件夹写一个请求文件，Mac 看到后立即全部刷新

@MainActor
final class PhoneRefreshWatcher {
    private var last: Date?
    private var timer: Timer?
    private let action: () -> Void

    init(action: @escaping () -> Void) {
        self.action = action
        last = requestDate()            // 启动前的旧请求不算
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        }
        // 云端中转：iPhone 点 ↻ 会写到 Worker，这里每 10 秒看一次
        Relay.shared.startPolling(onRequest: action)
    }

    func stop() {
        timer?.invalidate()
        Relay.shared.stopPolling()
    }

    private var requestURL: URL { scriptableDir.appendingPathComponent("ai-refresh-request.json") }
    private var placeholderURL: URL { scriptableDir.appendingPathComponent(".ai-refresh-request.json.icloud") }

    /// 请求文件（或它还没下载时的 iCloud 占位文件）的修改时间
    private func requestDate() -> Date? {
        let fm = FileManager.default
        if fm.fileExists(atPath: placeholderURL.path) {
            try? fm.startDownloadingUbiquitousItem(at: requestURL)
        }
        return [requestURL, placeholderURL]
            .compactMap { (try? fm.attributesOfItem(atPath: $0.path))?[.modificationDate] as? Date }
            .max()
    }

    private func check() {
        guard let d = requestDate() else { return }
        if last == nil || d > last! {
            last = d
            action()
        }
    }
}
