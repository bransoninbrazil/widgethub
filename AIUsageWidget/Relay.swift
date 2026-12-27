// 云端中转：把用量快照直接发到自己的 Cloudflare Worker，iPhone 小组件从网上读，不再等 iCloud 同步
//   配置：~/Library/Application Support/AIUsageWidget/relay.json  {"url": "https://xxx.workers.dev", "id": "<随机串>"}
//         id 首次运行自动生成；url 部署好 Worker 后填入。url 为空时本文件什么都不做，仍走 iCloud。
//   iPhone 端：url 和 id 会写进 Scriptable 的 iCloud 文件夹 ai-relay.json，脚本据此直接联网读取。
//   免费额度每天 1000 次写入：只在数据变化时上传，另外每 15 分钟发一次心跳（让手机知道 Mac 在线）。
import Foundation
import CryptoKit

@MainActor
final class Relay {
    static let shared = Relay()

    private let configURL = sourceCacheDir.appendingPathComponent("relay.json")
    private var url = ""
    private var id = ""
    private var lastHash = ""
    private var lastUpload = Date.distantPast
    private var lastRequest: Double = 0
    private var pollTimer: Timer?
    /// iPhone 请求刷新后，下一次快照不论是否变化都上传
    var forceNext = false

    var enabled: Bool { !url.isEmpty && id.count >= 32 }

    init() { loadConfig() }

    private func loadConfig() {
        let c = readJSON(configURL) as? [String: Any] ?? [:]
        url = ((c["url"] as? String) ?? "").trimmingCharacters(in: .whitespaces)
        while url.hasSuffix("/") { url.removeLast() }
        id = (c["id"] as? String) ?? ""
        if id.count < 32 {
            // 48 位随机 ID，相当于这条通道的密码；只保存在本机和你的手机上
            var bytes = [UInt8](repeating: 0, count: 36)
            _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
            id = Data(bytes).base64EncodedString()
                .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "=", with: "")
            let out: [String: Any] = ["url": url, "id": id]
            try? FileManager.default.createDirectory(at: sourceCacheDir, withIntermediateDirectories: true)
            if let d = try? JSONSerialization.data(withJSONObject: out, options: [.prettyPrinted]) {
                try? d.write(to: configURL, options: .atomic)
                try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: configURL.path)
            }
        }
    }

    /// 给 iPhone 的连接信息（写进 Scriptable 文件夹）；未启用时为 nil
    var phoneConfig: Data? {
        guard enabled else { return nil }
        return try? JSONSerialization.data(withJSONObject: ["url": url, "id": id])
    }

    private func endpoint(_ what: String) -> URL? { URL(string: "\(url)/v1/\(id)/\(what)") }

    /// tools 部分决定是否“有变化”；generatedAt 只随上传更新
    func upload(tools: [[String: Any]], snapshot: Data) {
        guard enabled, let ep = endpoint("snapshot") else { return }
        let stable = tools.map { $0.filter { $0.key != "updatedAt" } }
        let canon = (try? JSONSerialization.data(withJSONObject: stable, options: [.sortedKeys])) ?? Data()
        let hash = SHA256.hash(data: canon).map { String(format: "%02x", $0) }.joined()
        let due = Date().timeIntervalSince(lastUpload) > 15 * 60
        guard forceNext || hash != lastHash || due else { return }
        forceNext = false
        var req = URLRequest(url: ep, timeoutInterval: 15)
        req.httpMethod = "PUT"
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        req.httpBody = snapshot
        URLSession.shared.dataTask(with: req) { _, resp, err in
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            Task { @MainActor in
                if code == 200 { self.lastHash = hash; self.lastUpload = Date() }
                else { dlog("relay upload failed \(code) \(err?.localizedDescription ?? "")") }
            }
        }.resume()
    }

    private var lastScriptHash = ""

    /// 手机脚本放到中转上，手机自己联网更新，不再等 iCloud 下载；只在内容变化时上传
    func uploadScript(_ script: Data) {
        guard enabled, let ep = endpoint("script") else { return }
        let hash = SHA256.hash(data: script).map { String(format: "%02x", $0) }.joined()
        guard hash != lastScriptHash else { return }
        lastScriptHash = hash          // 先记下，避免同一分钟重复上传；失败时清空重试
        var req = URLRequest(url: ep, timeoutInterval: 15)
        req.httpMethod = "PUT"
        req.setValue("text/javascript", forHTTPHeaderField: "content-type")
        req.httpBody = script
        URLSession.shared.dataTask(with: req) { _, resp, err in
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            Task { @MainActor in
                if code != 200 { self.lastScriptHash = ""; dlog("relay script upload failed \(code) \(err?.localizedDescription ?? "")") }
            }
        }.resume()
    }

    func stopPolling() { pollTimer?.invalidate(); pollTimer = nil }

    /// 每 10 秒看一次 iPhone 有没有点 ↻
    func startPolling(onRequest: @escaping () -> Void) {
        stopPolling()
        guard enabled, let ep = endpoint("refresh") else { return }
        pollTimer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
            URLSession.shared.dataTask(with: URLRequest(url: ep, timeoutInterval: 8)) { data, _, _ in
                guard let data, let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let t = (j["requestedAt"] as? NSNumber)?.doubleValue else { return }
                Task { @MainActor in
                    guard let self else { return }
                    if self.lastRequest == 0 { self.lastRequest = t; return }   // 启动前的旧请求不算
                    if t > self.lastRequest {
                        self.lastRequest = t
                        self.forceNext = true
                        onRequest()
                    }
                }
            }.resume()
        }
    }
}
