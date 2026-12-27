// Charter 模块 1.2.2（出厂章程）—— 每个 CreaDuck / gitmefive Mac 软件出厂都装
// 负责：许可、署名、开源可修改程度，以及每款软件出厂要带的法律文件和首次打开的同意。
// 规则和设置与 JS 版 charter.js 一致（tests/charter-test.js 会对照两边）。规范见 creaduck-api/出厂前模块-规范.md
//
// 接入（applicationDidFinishLaunching 里，放在 Induction.adopt 之前）：
//   guard Charter.adopt() else { return }      // 读章程、自检、核对指纹、登记、首次打开请用户同意
// 「关于」菜单项的 action：@objc func about(_ s: Any?) { Charter.showAbout() }
// 给 Adslot / CDK 的请求头：Adslot.start(..., sign: { Charter.headers })
// 打包前：node charter.js check Resources/charter.json . --legal <法律文件网页版目录>
//        node charter.js notice Resources/charter.json > NOTICE
//        node charter.js legal  Resources/charter.json <法律文件网页版目录> Resources/legal
// Info.plist：CreaDuckCharter = 1.2.2；CreaDuckCharterSHA256 = node charter.js sha Resources/charter.json 的输出
#if canImport(AppKit)
import AppKit
import CryptoKit
import Security

@MainActor
public enum Charter {
    public static let version = "1.2.2"

    // MARK: 设置：署名和法律文件只改这一处（和 charter.js 的 SIGNATURE / LEGAL 一致）

    public enum Signature {
        public static let owner = "gitmefive"
        public static let site = "gitmefive.com"
        public static let url = "https://gitmefive.com"
        public static let original = "Original work by {owner} · {site}"
        public static let port = "Based on {project} by {author} · CD edition by {owner} · {site}"
    }
    public enum Legal {
        public static let version = "内测版 0.1"
        public static let base = "https://gitmefive.com/legal/"
        public static let required = ["terms", "privacy", "software", "license"]
        public static let docs: [String: String] = [
            "terms": "用户服务协议", "privacy": "隐私政策", "software": "软件权限与数据说明", "ai-policy": "AI 使用规范",
            "refund": "付费与退款规则", "content": "内容与评价规则", "creachat": "CreaChat 专项条款", "license": "许可与署名说明",
        ]
        public static let firstRun = "需要 AI 处理的内容会发送给你选择的模型厂商。其他设置和记录只存在这台电脑上。"
        public static let recording = "请先告诉在场的人正在录音和转写。"
    }
    static func fill(_ t: String, _ v: [String: String]) -> String {
        var s = t
        let all = v.merging(["owner": Signature.owner, "site": Signature.site]) { a, _ in a }
        for (k, x) in all { s = s.replacingOccurrences(of: "{\(k)}", with: x) }
        return s
    }

    // MARK: 写死的规则

    public enum Openness: String, CaseIterable, Sendable {
        case closed, sourceVisible = "source-visible", modifyPrivate = "modify-private", open
        public var title: String {
            switch self {
            case .closed: "不公开源码：只能使用，不能看、改、转发"
            case .sourceVisible: "源码可看：可以阅读学习，不能修改、不能转发"
            case .modifyPrivate: "可改自用：可以修改给自己用，不能转发原版或改版"
            case .open: "彻底开源：按开源协议修改和转发，改版须改名、保留署名"
            }
        }
    }
    public enum LicenseKind: Sendable { case permissive, weak, copyleft }
    public static let licenses: [String: (kind: LicenseKind, name: String)] = [
        "MIT": (.permissive, "MIT 许可证"), "Apache-2.0": (.permissive, "Apache 2.0"),
        "BSD-2-Clause": (.permissive, "BSD 2 条款"), "BSD-3-Clause": (.permissive, "BSD 3 条款"),
        "ISC": (.permissive, "ISC 许可证"), "Zlib": (.permissive, "zlib 许可证"),
        "MPL-2.0": (.weak, "Mozilla 2.0"), "LGPL-3.0": (.weak, "LGPL 3.0"),
        "GPL-3.0": (.copyleft, "GPL 3.0"), "AGPL-3.0": (.copyleft, "AGPL 3.0"),
    ]
    public static let defaultOpenLicense = "MIT"
    public static let houseLicense = "AGPL-3.0"
    public static let eula = "LicenseRef-CreaDuck-EULA-1.0"
    public static let commercialPattern = #"^GM-CL-\d{4}-\d{3,}$"#
    public static let noncommercial = ["CC-BY-NC-4.0", "CC-BY-NC-SA-4.0", "PolyForm-Noncommercial-1.0.0", "LicenseRef-Commons-Clause"]
    public static let trademarks = ["CreaDuck", "Creaduck-API", "CREADUCK-API", "gitmefive"]
    /// 平台自己的客户端可以用平台的名字（和 charter.js 的 PLATFORM_APP 一致）
    public static let platformApp = (id: "com.creaduck.api", name: "CREADUCK-API")
    public static let protectedModules = ["CDK", "Induction", "Charter", "Adslot"]
    public static let distributor = "gitmefive"

    /// 服务器比对（和 charter.js 的 VERIFY 一致）：不联网，读 CREADUCK-API 写的 updates.json
    public enum Verify {
        public static let schema = 1
        public static let file = "updates.json"
        public static let recheckHours: Double = 6
    }
    /// 最近一次读到的商城记录（没有为 nil）
    public private(set) static var verdict: [String: Any]?
    static var platformWarned = false
    public static let termTitles: [String: String] = [
        "attribution": "改版必须原样保留「原作者」「CD 版开发者」署名和项目链接，只能追加「修改者」",
        "mark_changes": "改版必须标明是改过的版本，不得冒充原版",
        "trademark": "不授权使用 gitmefive / CreaDuck 名字和图标，改版转发须换名字和图标",
        "store_only": "官方安装包只从 gitmefive 商城和 CREADUCK-API 下载和更新",
        "no_redistribute": "不得转发安装包",
        "launch_guard": "删改章程或出厂模块后软件不能启动",
    ]

    // MARK: 状态

    public private(set) static var raw: [String: Any] = [:]
    public private(set) static var problems: [(code: String, message: String)] = []
    public private(set) static var sha256 = ""
    /// 章程合规、指纹和打包时一致、签名完好
    public private(set) static var intact = false

    static var dir: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/CreaDuck", isDirectory: true)
    }

    // MARK: 接入

    /// 返回 false 表示用户不同意或副本被改动，软件会自行退出
    @discardableResult
    public static func adopt(file: URL? = Bundle.main.url(forResource: "charter", withExtension: "json")) -> Bool {
        if let f = file, let d = try? Data(contentsOf: f),
           let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
            raw = j
            problems = validate(j)
            sha256 = fingerprint(j)
        } else {
            problems = [("format", "charter.json 缺失或损坏")]
        }
        let expected = Bundle.main.object(forInfoDictionaryKey: "CreaDuckCharterSHA256") as? String
        intact = !raw.isEmpty && problems.isEmpty && (expected == nil || expected == sha256) && signatureValid()
        if !intact { NSLog("[Charter] 章程不合规或被改动：%@", problems.map(\.message).joined(separator: "；")) }
        register()
        if !intact && (raw.isEmpty || terms(raw).contains("launch_guard")) {
            let a = NSAlert()
            a.alertStyle = .critical
            a.messageText = "这个副本被改动过，无法使用"
            a.informativeText = "请从 gitmefive 商城或 CREADUCK-API 重新下载安装。\n\(Signature.url)"
            a.addButton(withTitle: "退出")
            NSApp.activate(); a.runModal(); NSApp.terminate(nil)
            return false
        }
        if raw.isEmpty { return true }
        guard firstRunConsent() else { return false }
        return !verifyLater()          // 读本机 updates.json 里商城登记的指纹（不联网）；判定被改动并退出时返回 false
    }

    // MARK: 服务器比对

    /// 读 updates.json 里 apps[软件标识].charter = { version, sha256, action, message? }；读不到返回 nil
    static func verifyRecord() -> [String: Any]? {
        guard let d = try? Data(contentsOf: dir.appendingPathComponent(Verify.file)),
              let j = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any],
              let sc = j["schema"] as? NSNumber, CFGetTypeID(sc) != CFBooleanGetTypeID(), sc.intValue == Verify.schema, sc.doubleValue == Double(Verify.schema),
              let apps = j["apps"] as? [String: Any], let a = apps[str("app", "id")] as? [String: Any] else { return nil }
        return a["charter"] as? [String: Any]
    }

    /// 只有记录的版本和本机相同、指纹格式对、和本机不同、action 是 block 才算被改动；其余照常用
    @discardableResult
    static func applyVerdict(_ r: [String: Any]?) -> Bool {
        verdict = r
        guard let r, let rv = r["version"] as? String, !rv.isEmpty, rv == str("app", "version"),
              let sha = r["sha256"] as? String, isFingerprint(sha),
              sha != sha256, r["action"] as? String == "block" else { return false }
        intact = false
        NSLog("[Charter] 和商城登记的章程指纹不一致")
        register()
        if isPlatformApp(raw) {
            // 平台客户端是重新下载软件的唯一入口：服务器比对只提示，不退出（本机指纹不符照旧退出）
            if !platformWarned {
                platformWarned = true
                let a = NSAlert()
                a.messageText = "这个副本和商城登记的不一致"
                a.informativeText = "建议从 \(Signature.url) 重新下载安装 \(appName)。"
                a.addButton(withTitle: "好")
                NSApp.activate(); a.runModal()
            }
            return true
        }
        if terms(raw).contains("launch_guard") {
            let msg = (r["message"] as? String).flatMap { $0.count <= 300 && !$0.isEmpty ? $0 : nil }
            let a = NSAlert()
            a.alertStyle = .critical
            a.messageText = "这个副本被改动过，无法使用"
            a.informativeText = (msg ?? "请从 gitmefive 商城或 CREADUCK-API 重新下载安装。") + "\n\(Signature.url)"
            a.addButton(withTitle: "退出")
            NSApp.activate(); a.runModal(); NSApp.terminate(nil)
        }
        return true
    }

    /// 启动时读一次，软件开着每 6 小时再读一次。返回 true = 这一次判定被改动、软件正在退出
    @discardableResult
    static func verifyLater() -> Bool {
        if applyVerdict(verifyRecord()) && terms(raw).contains("launch_guard") && !isPlatformApp(raw) { return true }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(Verify.recheckHours * 3600 * 1_000_000_000))
            verifyLater()
        }
        return false
    }

    /// 给 CDK / Adslot 请求带上的章程信息；服务端比对 /v1/apps 的 charter_sha256
    public static var headers: [String: String] {
        raw.isEmpty ? [:] : ["X-Charter-Version": version, "X-Charter-App": str("app", "id"), "X-Charter-SHA256": sha256]
    }

    // MARK: 读取

    static func str(_ path: String..., in c: [String: Any]? = nil) -> String {
        var cur: Any? = c ?? raw
        for k in path { cur = (cur as? [String: Any])?[k] }
        return cur as? String ?? ""
    }
    public static var appName: String { str("app", "name") }
    public static var license: String { str("license", "spdx") }
    public static var openness: Openness? { Openness(rawValue: str("openness")) }

    static func spdxBase(_ id: String) -> String {
        var s = id
        for suf in ["-only", "-or-later", "+"] where s.hasSuffix(suf) { s.removeLast(suf.count) }
        return s
    }
    static func lic(_ id: String?) -> (kind: LicenseKind, name: String)? { id.flatMap { licenses[spdxBase($0)] } }
    static func isCommercial(_ c: [String: Any]) -> Bool {
        (c["commercial_license"] as? String)?.range(of: commercialPattern, options: .regularExpression) != nil
    }
    static func channel(_ c: [String: Any]) -> String { c["channel"] as? String == "creator" ? "creator" : "gitmefive" }

    struct Roles { var original = "", cd = "", modified: [[String: Any]] = [] }
    /// 平台自己的客户端：软件标识、名字都对上，原作者和 CD 版开发者都是 gitmefive（和 charter.js isPlatformApp 一致）
    public static func isPlatformApp(_ c: [String: Any]) -> Bool {
        let R = roles(c)
        return str("app", "id", in: c) == platformApp.id && str("app", "name", in: c) == platformApp.name
            && R.original == Signature.owner && R.cd == Signature.owner
    }

    static func roles(_ c: [String: Any]) -> Roles {
        let r = c["roles"] as? [String: Any] ?? [:]
        return Roles(original: str("original_author", "name", in: r), cd: str("cd_developer", "name", in: r),
                     modified: r["modified_by"] as? [[String: Any]] ?? [])
    }

    /// 这份章程下哪些平台附加要求生效（和 charter.js terms 相同）
    public static func terms(_ c: [String: Any]) -> [String] {
        let up = c["upstream"] as? [String: Any]
        let kind: String = isCommercial(c) ? "licensed" : up == nil ? "own"
            : lic(up?["license"] as? String).map { "\($0.kind)" } ?? "unknown"
        var t = ["attribution", "mark_changes", "trademark"]
        if kind == "copyleft" { return t }
        if c["openness"] as? String != "open" { t += ["store_only", "no_redistribute", "launch_guard"] }
        else if kind != "weak" { t.append("store_only") }
        return t
    }

    public static func signatureLine(_ c: [String: Any]? = nil) -> String {
        let c = c ?? raw
        if let up = c["upstream"] as? [String: Any] {
            return fill(Signature.port, ["project": up["name"] as? String ?? up["url"] as? String ?? "", "author": up["author"] as? String ?? ""])
        }
        let o = roles(c).original
        return fill(Signature.original, ["owner": o.isEmpty ? Signature.owner : o])
    }

    public static func legalDocs(_ c: [String: Any]? = nil) -> [String] {
        let c = c ?? raw
        let legal = c["legal"] as? [String: Any] ?? [:]
        var extra = (legal["docs"] as? [String] ?? []).filter { Legal.docs[$0] != nil }
        if legal["ai"] as? Bool == true, !extra.contains("ai-policy") { extra.append("ai-policy") }
        var out: [String] = []
        for d in Legal.required + extra where !out.contains(d) { out.append(d) }
        return out
    }

    // MARK: 检查（与 charter.js validate 同一套规则，文件检查只在 JS 出厂命令里做）

    public static func validate(_ c: [String: Any]) -> [(code: String, message: String)] {
        if let p = rawProblem(c) { return [("format", p)] }
        var errs: [(String, String)] = []
        func bad(_ code: String, _ m: String) { errs.append((code, m)) }
        func s(_ v: Any?) -> String { v as? String ?? "" }
        func https(_ v: Any?) -> Bool { s(v).hasPrefix("https://") }
        let app = c["app"] as? [String: Any] ?? [:]
        let up = c["upstream"] as? [String: Any]
        let ul = lic(up?["license"] as? String)
        let R = roles(c)
        let open = Openness(rawValue: s(c["openness"]))
        let L = str("license", "spdx", in: c)
        let licensed = isCommercial(c)
        if c["commercial_license"] is String, !licensed { bad("commercial_license", "commercial_license 编号格式应为 GM-CL-2026-001") }

        // 1. 基本信息
        if s(app["id"]).isEmpty || s(app["name"]).isEmpty { bad("app", "缺少 app.id 或 app.name（要写成文字）") }
        if app["version"] != nil && s(app["version"]).isEmpty { bad("app", "app.version 要写成文字，例如 \"0.5.16\"") }
        if s(c["distributor"]) != distributor { bad("distributor", "distributor 必须是 \(distributor)") }
        let isPlatform = isPlatformApp(c)
        if !isPlatform && trademarks.contains(where: { $0.lowercased() == s(app["name"]).lowercased() }) { bad("trademark", "软件名不能直接用平台商标") }
        if s(c["copyright"]).range(of: #"^(©|Copyright \(c\)) \d{4}"#, options: .regularExpression) == nil { bad("copyright", "copyright 要写成「© 2026 署名」") }

        // 2. 角色
        if R.cd != Signature.owner { bad("roles", "CD 版开发者必须是 \(Signature.owner)") }
        if let up {
            if R.original != s(up["author"]) { bad("roles", "搬运软件的原作者必须和 upstream.author 一致") }
        } else if channel(c) == "gitmefive" {
            if R.original != Signature.owner { bad("roles", "gitmefive 原创软件的原作者必须是 \(Signature.owner)") }
        } else if R.original.trimmingCharacters(in: .whitespaces).isEmpty { bad("roles", "缺少原作者 roles.original_author.name") }
        for m in R.modified where s(m["name"]).trimmingCharacters(in: .whitespaces).isEmpty { bad("roles", "修改者 modified_by 每项都要有 name") }

        // 3. 售卖方式 × 开放程度 × 协议
        if !["subscription", "free"].contains(s(c["access"])) { bad("access", "access 只能是 subscription 或 free") }
        if open == nil { bad("openness", "openness 只能是 closed / source-visible / modify-private / open") }
        if open == .open {
            if lic(L) == nil { bad("license", "彻底开源必须用平台认可的开源协议") }
            if !https(c["source_url"]) { bad("source_url", "彻底开源必须填 https 源码地址 source_url") }
        } else if let open {
            if L != eula { bad("license", "不是彻底开源时 license.spdx 必须是 \(eula)") }
            if open != .closed && !https(c["source_url"]) { bad("source_url", "源码可看 / 可改自用 需要填源码地址 source_url") }
        }
        if c["open_source"] as? Bool == true, open != .open { bad("open_source", "商城标了「开源」，openness 必须是 open") }
        // 平台自己的客户端（CREADUCK-API）可以不开源
        if up == nil, channel(c) == "gitmefive", !licensed, !(isPlatform && open == .closed), open != .open || spdxBase(L) != houseLicense {
            bad("house", "gitmefive 原创软件用 \(houseLicense) 彻底开源（另售商业授权）")
        }

        // 4. 搬运：原作者优先
        if let up {
            let u = s(up["license"])
            if s(up["author"]).isEmpty || !https(up["url"]) { bad("upstream", "搬运必须写上游作者 upstream.author 和地址 upstream.url") }
            if !(c["modifications"] is [Any]) { bad("modifications", "搬运必须列出改动 modifications（没改写空数组）") }
            if let n = up["notices"], !(n is NSNull), !(n is [String]) { bad("upstream.notices", "upstream.notices 是上游附加条款原文的字符串数组") }
            if u.isEmpty { if !licensed { bad("upstream.license", "上游没有开源协议 = 版权保留，不能搬运（除非有登记的商业授权）") } }
            else if noncommercial.contains(u) { if !licensed { bad("noncommercial", "上游是 \(u)，禁止商用，需要三方商业授权") } }
            else if ul == nil { if !licensed { bad("upstream.license", "上游协议 \(u) 不在认可名单里，先人工审核") } }
            if open != .open && !licensed { bad("port-open", "搬运软件默认彻底开源；要不公开源码，须登记三方商业授权 commercial_license") }
            if let ul, open == .open, !licensed, ul.kind != .weak, spdxBase(L) != spdxBase(u) { bad("port-license", "上游是 \(u)，CD 版沿用同一协议") }
            if ul?.kind == .weak, !https(c["source_url"]) { bad("weak-copyleft", "上游是 \(u)，改动过的上游文件必须公开，填 source_url") }
        }

        // 5. 第三方组件
        for t in c["third_party"] as? [[String: Any]] ?? [] {
            if s(t["name"]).isEmpty || s(t["license"]).isEmpty { bad("third_party", "第三方组件要写 name 和 license") }
            else if lic(s(t["license"]))?.kind == .copyleft, open != .open, !licensed { bad("third_party", "\(s(t["name"])) 是 \(s(t["license"]))，整个软件必须彻底开源") }
        }

        // 6. 法律文件
        for d in (c["legal"] as? [String: Any])?["docs"] as? [String] ?? [] where Legal.docs[d] == nil { bad("legal", "不认识的法律文件 \(d)") }
        return errs
    }

    // MARK: 署名

    static func licenseName() -> String { license == eula ? "《\(Legal.docs["terms"]!)》" : (lic(license)?.name ?? license) }

    /// 「关于」窗口里的署名文字。上游条款排最前，原样显示。各软件不得删减，可加内容
    public static var attribution: String {
        let R = roles(raw)
        var lines = ["\(appName) \(str("app", "version"))".trimmingCharacters(in: .whitespaces), signatureLine(), ""]
        if let up = raw["upstream"] as? [String: Any] {
            let l = (up["license"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "见商业授权"
            lines.append("原作者：\(R.original)（\(l)）  \(up["url"] as? String ?? "")")
            lines += up["notices"] as? [String] ?? []
        } else { lines.append("原作者：\(R.original)") }
        lines.append("CD 版开发者：\(R.cd)")
        for m in R.modified {
            let note = (m["note"] as? String).map { "（\($0)）" } ?? ""
            lines.append("修改者：\(m["name"] as? String ?? "")\(note)")
        }
        lines += [str("copyright"), "", "许可：\(licenseName())"]
        if let cl = raw["commercial_license"] as? String { lines.append("商业授权：\(cl)") }
        if let o = openness { lines.append("开放程度：\(o.title)") }
        if !str("source_url").isEmpty { lines.append("源码：\(str("source_url"))") }
        lines.append("法律文件（\(Legal.version)）：" + legalDocs().map { "《\(Legal.docs[$0]!)》" }.joined())
        lines.append("由 \(distributor) 商城分发 · \(Signature.url)")
        return lines.joined(separator: "\n")
    }

    public static func showAbout() {
        let text = NSMutableAttributedString(string: attribution + "\n\n", attributes: [.font: NSFont.systemFont(ofSize: 11)])
        for d in legalDocs() {
            text.append(NSAttributedString(string: "《\(Legal.docs[d]!)》 ", attributes: [.link: legalURL(d), .font: NSFont.systemFont(ofSize: 11)]))
        }
        NSApp.activate()
        NSApp.orderFrontStandardAboutPanel(options: [.credits: text])
    }

    /// 规范化后的指纹（键排序、紧凑 JSON），与 charter.js fingerprint 相同
    /// 规则和 charter.js 的 fingerprint 逐字相同：键按 UTF-16 排序、紧凑 JSON（转义同 JSON.stringify）、SHA-256。
    /// 不用 JSONSerialization 的 .sortedKeys：它的排序和数字写法跟 JS 不同。两边共用 tests/fingerprint-vectors.json 对照。
    public static func fingerprint(_ c: [String: Any]) -> String {
        SHA256.hash(data: Data(canonJSON(c).utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func canonJSON(_ v: Any) -> String {
        if v is NSNull { return "null" }
        if let n = v as? NSNumber {
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return n.boolValue ? "true" : "false" }
            let d = n.doubleValue
            if d == d.rounded(), abs(d) <= 9_007_199_254_740_991 { return String(Int64(d)) }
            return n.stringValue        // 非整数在 validate 里已经拦下，这里只求不崩
        }
        if let s = v as? String { return quoteJSON(s) }
        if let a = v as? [Any] { return "[" + a.map(canonJSON).joined(separator: ",") + "]" }
        if let o = v as? [String: Any] {
            let keys = o.keys.sorted { $0.utf16.lexicographicallyPrecedes($1.utf16) }
            return "{" + keys.map { quoteJSON($0) + ":" + canonJSON(o[$0]!) }.joined(separator: ",") + "}"
        }
        return "null"
    }

    static func quoteJSON(_ s: String) -> String {
        var out = "\""
        for u in s.unicodeScalars {
            switch u {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\u{08}": out += "\\b"
            case "\u{0C}": out += "\\f"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            default:
                if u.value < 0x20 { out += String(format: "\\u%04x", u.value) } else { out.unicodeScalars.append(u) }
            }
        }
        return out + "\""
    }

    /// 和 charter.js 的 rawProblem 一致：键名只用英文字母、数字和 . _ -；数字只用安全范围内的整数
    static func rawProblem(_ v: Any, _ at: String = "charter") -> String? {
        if let a = v as? [Any] {
            for (i, x) in a.enumerated() { if let p = rawProblem(x, "\(at)[\(i)]") { return p } }
            return nil
        }
        if let o = v as? [String: Any] {
            for k in o.keys.sorted() {
                if k.isEmpty || !k.unicodeScalars.allSatisfy({ ("a"..."z").contains($0) || ("A"..."Z").contains($0) || ("0"..."9").contains($0) || "._-".unicodeScalars.contains($0) }) {
                    return "\(at) 里的键名「\(k)」只能用英文字母、数字和 . _ -"
                }
                if let p = rawProblem(o[k]!, "\(at).\(k)") { return p }
            }
            return nil
        }
        if let n = v as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() {
            let d = n.doubleValue
            if d != d.rounded() || abs(d) > 9_007_199_254_740_991 || (d == 0 && d.sign == .minus) { return "\(at) 的数字 \(n) 只能写普通整数" }
        }
        return nil
    }

    /// 64 位小写十六进制，整个字符串都要是（不接受末尾换行）
    static func isFingerprint(_ s: String) -> Bool {
        s.utf8.count == 64 && s.utf8.allSatisfy { (0x30...0x39).contains($0) || (0x61...0x66).contains($0) }
    }

    // MARK: 法律文件与同意

    /// 软件包里带了本地副本（Resources/legal）就用本地，否则用网页版
    public static func legalURL(_ id: String) -> URL {
        if let local = Bundle.main.url(forResource: id, withExtension: "html", subdirectory: "legal") { return local }
        return URL(string: Legal.base + id + ".html")!
    }

    /// 首次打开（或法律文件版本更新后）请用户同意。返回 true = 已同意
    static func firstRunConsent() -> Bool {
        let key = "CreaDuckCharterConsent"
        if UserDefaults.standard.string(forKey: key) == Legal.version { return true }
        let a = NSAlert()
        a.messageText = "使用 \(appName) 前请确认"
        let recording = (raw["legal"] as? [String: Any])?["recording"] as? Bool == true ? "\n\n" + Legal.recording : ""
        a.informativeText = Legal.firstRun + recording + "\n\n" + signatureLine()
        let links = NSMutableAttributedString(string: "继续使用即表示你同意", attributes: [.font: NSFont.systemFont(ofSize: 12)])
        for d in legalDocs() {
            links.append(NSAttributedString(string: "《\(Legal.docs[d]!)》", attributes: [.link: legalURL(d), .font: NSFont.systemFont(ofSize: 12)]))
        }
        links.append(NSAttributedString(string: "。", attributes: [.font: NSFont.systemFont(ofSize: 12)]))
        let field = NSTextField(labelWithAttributedString: links)
        field.isSelectable = true
        field.allowsEditingTextAttributes = true      // 让链接能点开
        field.preferredMaxLayoutWidth = 300
        field.frame = NSRect(x: 0, y: 0, width: 300, height: 44)
        field.cell?.wraps = true
        a.accessoryView = field
        a.addButton(withTitle: "同意并开始")
        a.addButton(withTitle: "退出")
        NSApp.activate()
        guard a.runModal() == .alertFirstButtonReturn else { NSApp.terminate(nil); return false }
        UserDefaults.standard.set(Legal.version, forKey: key)
        return true
    }

    // MARK: 内部

    /// 软件包的代码签名是否完好（改过安装包内容签名会失效；没签名的开发版视为完好）
    static func signatureValid() -> Bool {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(Bundle.main.bundleURL as CFURL, [], &code) == errSecSuccess, let code else { return true }
        let status = SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSCheckAllArchitectures), nil)
        return status == errSecSuccess || status == errSecCSUnsigned
    }

    static func register() {
        guard let id = Bundle.main.bundleIdentifier, !raw.isEmpty else { return }
        let appsDir = dir.appendingPathComponent("apps", isDirectory: true)
        try? FileManager.default.createDirectory(at: appsDir, withIntermediateDirectories: true)
        var obj = raw
        obj["charter"] = version
        obj["sha256"] = sha256
        obj["valid"] = intact
        obj["signature"] = signatureLine()
        obj["terms"] = terms(raw)
        obj["legal_version"] = Legal.version
        obj["legal_docs"] = legalDocs()
        if let d = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]) {
            try? d.write(to: appsDir.appendingPathComponent(id + ".charter.json"), options: .atomic)
        }
    }
}
#endif
