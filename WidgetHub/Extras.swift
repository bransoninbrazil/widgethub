// 另外安装的组件：认出组件文件夹里的，以及登记过、装在别处的。格式见 Shared/组件格式.md
// 组件是会运行的程序，每个都要用户点头才打开；内容变了要重新确认
import AppKit
import Security

struct ExtraWidget: Identifiable, Equatable, Sendable {
    enum Status: Equatable, Sendable { case ready(fingerprint: String), broken(String) }
    let id: String          // 组件自己的 bundle id
    let name: String
    let version: String
    let summary: String
    let editNotification: String?
    var editTitle: String? = nil
    let url: URL
    let status: Status

    var fingerprint: String? { if case .ready(let f) = status { f } else { nil } }
}

enum Extras {
    struct Places: Sendable {
        /// 组件文件夹：放进来就能认出来
        var folder: URL
        /// CreaDuckKit 的登记文件夹，和 CREADUCK-API 共用。WidgetHub 只读，只取其中的位置
        var registry: URL
        /// 检查时用：假设自带组件是这个版本
        var baseVersion: String? = nil
        /// 组件里的 WidgetHub Induction 登记在这里
        var own: URL? = nil
        /// CREADUCK-API 写的商城版本
        var updates: URL? = nil

        static let standard: Places = {
            let support = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
            return Places(folder: support.appendingPathComponent("WidgetHub/Widgets"),
                          registry: support.appendingPathComponent("CreaDuck/apps"),
                          own: WidgetHubInduction.registry, updates: WidgetHubInduction.updatesFile)
        }()
    }

    /// Info.plist 里的组件标记，值是格式版本
    static let marker = "WidgetHubWidget"

    /// 可能是组件的软件。文件夹里的排在前面，同一个组件以它为准
    static func candidates(_ p: Places) -> [URL] {
        let fm = FileManager.default
        func list(_ dir: URL, _ ext: String) -> [URL] {
            ((try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [])
                .filter { $0.pathExtension == ext && !$0.lastPathComponent.hasPrefix(".") }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
        }
        let registered = ((p.own.map { list($0, "json") } ?? []) + list(p.registry, "json")).compactMap { f -> URL? in
            guard let d = try? Data(contentsOf: f),
                  let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                  let path = j["path"] as? String, path.hasPrefix("/"), path.hasSuffix(".app") else { return nil }
            return URL(fileURLWithPath: path)
        }
        var seen = Set<String>()
        return (list(p.folder, "app") + registered).map { $0.resolvingSymlinksInPath() }.filter {
            !$0.path.hasPrefix("/Volumes/") && !$0.path.contains("/AppTranslocation/")
                && info($0)?[marker] != nil && seen.insert($0.path).inserted
        }
    }

    /// 很便宜的变化记号：没变就不用重新验签名
    static func stamp(_ p: Places) -> [String] {
        candidates(p).map { u in
            let times = ["Contents/Info.plist", "Contents/_CodeSignature/CodeResources", "Contents/MacOS"].map { sub -> String in
                let a = try? FileManager.default.attributesOfItem(atPath: u.appendingPathComponent(sub).path)
                return "\((a?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)"
            }
            return ([u.path] + times).joined(separator: "|")
        }
    }

    /// reserved：WidgetHub 和 CREADUCK-API 的标识，不能被顶替
    /// base：自带组件的标识和版本。单独下载的同一个组件，版本更高才算更新，否则不理会
    static func scan(_ p: Places, reserved: Set<String>, base: [String: String]) -> [ExtraWidget] {
        var seen = reserved
        return candidates(p).compactMap { u in
            guard let i = info(u), let id = i["CFBundleIdentifier"] as? String, id.contains("."),
                  seen.insert(id).inserted else { return nil }
            if let have = base[id],
               (i["CFBundleShortVersionString"] as? String ?? "").compare(have, options: .numeric) != .orderedDescending { return nil }
            func text(_ k: String) -> String? { (i[k] as? String).flatMap { $0.isEmpty ? nil : $0 } }
            let program = text("CFBundleExecutable") ?? ""
            let edit = text("WidgetHubEditNotification").flatMap { $0.hasPrefix(id + ".") ? $0 : nil }
            let status: ExtraWidget.Status
            if text(marker) != "1" { status = .broken("需要更新 WidgetHub 才能用") }
            // 网格靠程序名认出其他组件，名字不对会互相压住
            else if !program.hasSuffix("Widget") || (text("CFBundleName") ?? program) != program { status = .broken("不符合组件格式：程序名要以 Widget 结尾") }
            else if let f = fingerprint(u) { status = .ready(fingerprint: f) }
            else { status = .broken("没有签名或文件已损坏，不能使用") }
            return ExtraWidget(id: id, name: text("WidgetHubName") ?? text("CFBundleDisplayName") ?? program,
                               version: text("CFBundleShortVersionString") ?? "—", summary: text("CreaDuckSummary") ?? "",
                               editNotification: edit, editTitle: text("WidgetHubEditTitle").map { String($0.prefix(4)) }, url: u, status: status)
        }
    }

    /// 签名完好才有，软件里任何内容变了它就会变
    static func fingerprint(_ u: URL) -> String? {
        var code: SecStaticCode?
        let strict = SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckNestedCode | kSecCSCheckAllArchitectures)
        guard SecStaticCodeCreateWithPath(u as CFURL, [], &code) == errSecSuccess, let code,
              SecStaticCodeCheckValidity(code, strict, nil) == errSecSuccess else { return nil }
        var i: CFDictionary?
        guard SecCodeCopySigningInformation(code, [], &i) == errSecSuccess,
              let hash = (i as? [String: Any])?[kSecCodeInfoUnique as String] as? Data else { return nil }
        return hash.map { String(format: "%02x", $0) }.joined()
    }

    /// 直接读文件：Bundle 会缓存旧内容
    private static func info(_ u: URL) -> [String: Any]? {
        (try? Data(contentsOf: u.appendingPathComponent("Contents/Info.plist")))
            .flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any] }
    }
}
