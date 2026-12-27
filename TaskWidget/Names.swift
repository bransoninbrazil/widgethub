// 名称统一显示中文：软件里的名称本来是中文就原样用；是英文就用 macOS 自带的本机翻译（不联网发送内容）
// 翻译还没好、或翻译语言没下载时，先用你自己写的第一句中文，再不行才显示原名
import Foundation
import Translation

func hasChinese(_ s: String) -> Bool { s.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) } }

@MainActor
final class ChineseNames: ObservableObject {
    @Published private(set) var cache: [String: String]
    @Published var download: TranslationSession.Configuration?
    private var busy = false
    private var retryAt = Date.distantPast
    private let save: Bool
    static let from = Locale.Language(identifier: "en"), to = Locale.Language(identifier: "zh-Hans")

    init(save: Bool = true) {
        self.save = save
        cache = save ? UserDefaults.standard.dictionary(forKey: "zhNames") as? [String: String] ?? [:] : [:]
    }

    /// 文件夹名和任务标签照原样显示，不翻译
    private static func keep(_ t: TaskItem) -> Bool { ["文件夹", "任务标签"].contains(t.nameFrom) }

    func name(_ t: TaskItem) -> String {
        if Self.keep(t) { return t.title }
        if hasChinese(t.title) { return t.title }
        if let z = cache[t.title] { return z }
        if let p = t.firstPrompt, hasChinese(p) { return p }
        return t.title
    }
    /// 显示的不是原名时，给出原名用来对照
    func original(_ t: TaskItem) -> String? { name(t) == t.title ? nil : t.title }

    func prepare(_ items: [TaskItem]) {
        let todo = Array(Set(items.filter { !Self.keep($0) }.map(\.title).filter { !hasChinese($0) && cache[$0] == nil && $0.contains(where: \.isLetter) }))
        guard !todo.isEmpty, !busy, Date() > retryAt else { return }
        busy = true
        Task {
            defer { busy = false }
            guard await LanguageAvailability().status(from: Self.from, to: Self.to) == .installed else {
                retryAt = Date().addingTimeInterval(60); return
            }
            let session = TranslationSession(installedSource: Self.from, target: Self.to)
            var new = cache
            for s in todo {
                if let r = try? await session.translate(s), hasChinese(r.targetText) { new[s] = r.targetText }
                else { retryAt = Date().addingTimeInterval(300) }
            }
            if new.count > 400 { new = new.filter { k, _ in items.contains { $0.title == k } } }
            cache = new
            if save { UserDefaults.standard.set(new, forKey: "zhNames") }
        }
    }

    static func status() async -> String {
        switch await LanguageAvailability().status(from: from, to: to) {
        case .installed: return "已下载"
        case .supported: return "可用，但还没下载"
        case .unsupported: return "不支持"
        @unknown default: return "未知"
        }
    }
}
