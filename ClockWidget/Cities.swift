// 世界时钟的城市：清单、保存、搜索
import Foundation
import SwiftUI

struct City: Identifiable, Equatable {
    let name: String
    let zone: TimeZone
    var country = ""
    /// 搜索词，都是小写、不带空格：前面是城市的，后面是国家的
    var words: [String] = []
    var countryWords: [String] = []
    /// 同一个时区可以有几个城市（洛杉矶、硅谷），所以带上名称
    var id: String { name + "|" + zone.identifier }

    /// 只比城市和时区：从设置里读回来的不带国家和搜索词
    static func == (a: City, b: City) -> Bool { a.id == b.id }

    init?(_ name: String, _ zone: String) {
        guard let z = TimeZone(identifier: zone) else { return nil }
        self.name = name
        self.zone = z
    }

    init?(saved: String) {
        let p = saved.split(separator: "|", maxSplits: 1).map(String.init)
        guard p.count == 2 else { return nil }
        self.init(p[0], p[1])
    }

    /// 「越南 / 河内」。国家和城市同名时只写一个
    var title: String {
        let land = country.isEmpty ? CityList.country[id] ?? "" : country
        return land.isEmpty ? name : land.hasSuffix(name) ? land : land + " / " + name
    }
}

/// 国家和地区的城市库，内容在 CityData.swift。跟着系统的时区库走，夏令时自动算
enum CityList {
    static let all: [City] = {
        var out: [City] = [], land = "", landWords: [String] = []
        for line in cityData.split(separator: "\n") {
            let p = line.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            if line.hasPrefix(" ") {
                guard p.count == 3, var c = City(String(p[0].dropFirst()), p[1]) else { continue }
                c.country = land
                c.words = [c.name] + p[2].split(separator: " ").map(String.init)
                c.countryWords = landWords
                out.append(c)
            } else if p.count == 2 {
                land = p[0]
                landWords = [land] + p[1].split(separator: " ").map(String.init)
            }
        }
        return out
    }()

    static let country = Dictionary(all.map { ($0.id, $0.country) }, uniquingKeysWith: { a, _ in a })

    /// 还没搜索时：每个国家和地区列一个
    private static let firsts: [City] = {
        var seen = Set<String>()
        return all.filter { seen.insert($0.country).inserted }
    }()

    /// 搜城市或国家都行。开头对得上的排前面，搜国家会列出它的各个城市
    static func search(_ q: String) -> [City] {
        let q = q.lowercased().filter { !$0.isWhitespace && $0 != "/" }
        guard !q.isEmpty else { return firsts }
        func rank(_ c: City) -> Int? {
            if c.words.contains(q) || c.countryWords.contains(q) { return 0 }
            if (c.words + c.countryWords).contains(where: { $0.hasPrefix(q) }) { return 1 }
            if (c.country + c.name).contains(q) || (q.count > 2 && (c.words + c.countryWords).contains { $0.contains(q) }) { return 2 }
            return nil
        }
        return all.enumerated().compactMap { i, c in rank(c).map { ($0, i, c) } }.sorted { ($0.0, $0.1) < ($1.0, $1.1) }.map(\.2)
    }

    /// 本机所在的时区
    static var local: City? { of(.current) }

    /// 这个时区用哪个城市的名字显示。库里没有的用系统的中文名
    static func of(_ z: TimeZone) -> City? {
        if let c = all.first(where: { $0.zone.identifier == z.identifier }) { return c }
        guard z.identifier.contains("/"), !z.identifier.hasPrefix("Etc/") else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_Hans")
        f.dateFormat = "VVV"
        f.timeZone = z
        return City(f.string(from: Date()), z.identifier)
    }
}

@MainActor
final class ClockStore: ObservableObject {
    static let limit = 8
    @Published private(set) var cities: [City] { didSet { save() } }
    @Published var query = ""
    private let d: UserDefaults

    init(_ d: UserDefaults = .standard) {
        self.d = d
        let saved = (d.stringArray(forKey: "cities") ?? []).compactMap(City.init(saved:))
        if !saved.isEmpty {
            cities = Array(saved.prefix(Self.limit))
        } else {
            // 第一次用：本地排第一，再配三个常用的
            var list = [CityList.local].compactMap { $0 }
            for n in ["北京", "伦敦", "纽约", "东京"] where list.count < 4 {
                if let c = CityList.all.first(where: { $0.name == n }), !list.contains(where: { $0.zone == c.zone }) { list.append(c) }
            }
            cities = list
        }
        save()      // init 里赋值不会触发 didSet
        recallHome()
    }

    private func save() { d.set(cities.map(\.id), forKey: "cities") }

    var full: Bool { cities.count >= Self.limit }
    var results: [City] { CityList.search(query).filter { r in !cities.contains { $0.id == r.id } } }

    func add(_ c: City) {
        guard !full, !cities.contains(where: { $0.id == c.id }) else { return }
        cities.append(c)
        query = ""
    }

    /// 至少留一个
    func remove(_ c: City) { if cities.count > 1 { cities.removeAll { $0.id == c.id } } }

    /// 正在拖的城市
    @Published var dragging: String?

    func place(_ c: City, at i: Int) {
        guard let from = cities.firstIndex(of: c) else { return }
        let to = min(max(i, 0), cities.count - 1)
        guard from != to else { return }
        var l = cities
        l.insert(l.remove(at: from), at: to)
        cities = l
    }
    func move(_ c: City, by step: Int) {
        if let i = cities.firstIndex(of: c) { place(c, at: i + step) }
    }

    /// 排第一的是主城市，最突出。点排序时它不动，其他城市按时差排：正序从早到晚，倒序从晚到早
    enum Order { case early, late, manual }
    var order: Order {
        let now = Date(), s = cities.dropFirst().map { $0.zone.secondsFromGMT(for: now) }
        return s == s.sorted() ? .early : s == s.sorted(by: >) ? .late : .manual
    }
    func sort() {
        let rest = byTime(Array(cities.dropFirst()), Date())
        cities = Array(cities.prefix(1)) + (order == .early ? rest.reversed() : rest)
    }

    // MARK: 更新

    /// 标准时间比电脑快多少秒，显示时加上
    @Published var shift = 0.0
    @Published var updating = false
    /// 左上角的一句话，几秒后收起
    @Published private(set) var note: String?
    private var said = 0
    var onSetup: () -> Void = {}
    var onUpdate: () -> Void = {}

    func say(_ s: String, keep: Bool = false) {
        note = s
        said += 1
        let n = said
        if !keep { DispatchQueue.main.asyncAfter(deadline: .now() + 8) { if self.said == n { self.note = nil } } }
    }

    /// 定位到了：记住所在地；清单里没有这个时区的城市就加上。返回要说的话
    func arrive(_ name: String?, _ zone: TimeZone) -> String {
        Home.located = zone
        d.set([zone.identifier, TimeZone.current.identifier], forKey: "home")
        objectWillChange.send()
        if let c = cities.first(where: { $0.zone.identifier == zone.identifier }) { return c.name + "时区" }
        // 城市名只用清单里有的，不另外造
        let n = name.map { $0.count > 2 && $0.hasSuffix("市") ? String($0.dropLast()) : $0 }
        guard let city = CityList.all.first(where: { $0.name == n && $0.zone.identifier == zone.identifier }) ?? CityList.of(zone) else { return "已定位" }
        guard !full else { return "\(city.name)时区，已满八个没加上" }
        cities.append(city)
        return "\(city.name)时区，已加上"
    }

    /// 上次定位的结果。之后电脑换过时区，说明人已经走了，不再用
    private func recallHome() {
        let h = d.stringArray(forKey: "home") ?? []
        Home.located = h.count == 2 && h[1] == TimeZone.current.identifier ? TimeZone(identifier: h[0]) : nil
    }

    func systemChanged(clock: Bool) {
        NSTimeZone.resetSystemTimeZone()
        if clock { shift = 0 }      // 电脑的时间改过了，以前算的差不能再用
        recallHome()
        objectWillChange.send()
    }

    static func timeWords(_ offset: Double) -> String {
        if abs(offset) < 0.5 { return "时间准确" }
        let s = abs(offset)
        let t = s < 60 ? "\(max(1, Int(s.rounded()))) 秒" : s < 3600 ? "\(Int((s / 60).rounded())) 分钟" : "\(Int((s / 3600).rounded())) 小时"
        return "已对时，电脑\(offset > 0 ? "慢" : "快")了 \(t)"
    }
}

// MARK: - 计算

func calendar(_ tz: TimeZone) -> Calendar {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = tz
    return c
}

/// 所在地的时区：定位到的，没有就是电脑设置的。时差和「本地」都和它比
enum Home {
    nonisolated(unsafe) static var located: TimeZone?
    static var zone: TimeZone { located ?? .current }
}

/// 相对所在地的日期：昨天 / 今天 / 明天
func dayLabel(_ now: Date, _ tz: TimeZone) -> String {
    let local = calendar(Home.zone).dateComponents([.year, .month, .day], from: now)
    let there = calendar(tz).dateComponents([.year, .month, .day], from: now)
    guard let a = calendar(Home.zone).date(from: local), let b = calendar(Home.zone).date(from: there) else { return "今天" }
    switch calendar(Home.zone).dateComponents([.day], from: a, to: b).day ?? 0 {
    case ..<0: return "昨天"
    case 1...: return "明天"
    default: return "今天"
    }
}

/// 与所在地的时差：“+11”“−3”“+5.5”
func offsetLabel(_ now: Date, _ tz: TimeZone) -> String {
    let diff = Double(tz.secondsFromGMT(for: now) - Home.zone.secondsFromGMT(for: now)) / 3600
    if diff == 0 { return "本地" }
    let n = diff == diff.rounded() ? String(Int(abs(diff))) : String(format: "%.1f", abs(diff))
    return (diff > 0 ? "+" : "−") + n + "小时"
}

/// 按当地时间从早到晚；时间一样的照添加的顺序
func byTime(_ cities: [City], _ now: Date) -> [City] {
    cities.enumerated().sorted {
        let a = $0.element.zone.secondsFromGMT(for: now), b = $1.element.zone.secondsFromGMT(for: now)
        return a == b ? $0.offset < $1.offset : a < b
    }.map(\.element)
}

/// UTC+7、UTC-3、UTC+5:30
func utcText(_ tz: TimeZone, _ now: Date) -> String {
    let m = tz.secondsFromGMT(for: now) / 60, a = abs(m)
    return "UTC" + (m < 0 ? "-" : "+") + "\(a / 60)" + (a % 60 == 0 ? "" : String(format: ":%02d", a % 60))
}

func hour(_ now: Date, _ tz: TimeZone) -> Int { calendar(tz).component(.hour, from: now) }

func timeText(_ now: Date, _ tz: TimeZone) -> String {
    let c = calendar(tz).dateComponents([.hour, .minute], from: now)
    return String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0)
}

func dateText(_ now: Date, _ tz: TimeZone) -> String {
    let f = DateFormatter()
    f.locale = Locale(identifier: "zh_Hans")
    f.timeZone = tz
    f.dateFormat = "M月d日 EEE"
    return f.string(from: now)
}
