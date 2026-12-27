// 查现在上网用的 IP：问网站「你看到的我是哪个 IP」，分流和 VPN 都已经算在里面
//   主 IP      Cloudflare 的公开地址。网络同时有 IPv4 和 IPv6 时显示 IPv4，IPv6 留着和别的线路比
//   Claude IP  claude.ai 自己的同一个地址，不用登录，不带任何账号信息
//   分流 IP、直连 IP    问自己的服务器，拿来比对。地址只存在自己电脑的设置里，不写进代码；没设置就没有这两条
//     defaults write local.ipwidget url.server <网址>      海外的服务器
//     defaults write local.ipwidget url.direct <网址>      国内的服务器
//     回一行 ip=<IP> 就行；看不到真实 IP 时别回 ip=。没有域名的服务器可以用 http://IP:端口，里面只有 IP，没有别的信息
// 分流按网站分时准确；按软件分时，这里看到的是本组件走的线路
import Foundation
import Network

enum Line: String, CaseIterable {
    case main, claude, server, direct

    var title: String {
        switch self {
        case .main: return "主 IP"
        case .claude: return "Claude IP"
        case .server: return "分流 IP"
        case .direct: return "直连 IP"
        }
    }
    var urls: [URL] {
        switch self {
        case .main: return [URL(string: "https://www.cloudflare.com/cdn-cgi/trace")!]
        case .claude: return [URL(string: "https://claude.ai/cdn-cgi/trace")!]
        case .server, .direct:
            guard let u = UserDefaults.standard.string(forKey: "url." + rawValue).flatMap(URL.init(string:)),
                  u.scheme == "https" || u.scheme == "http", u.host != nil else { return [] }
            return [u]
        }
    }
    /// 可以不显示的：比对用的线路。主 IP 和 Claude IP 是重点，一直都在
    static var optional: [Line] { [.server, .direct].filter { !$0.urls.isEmpty } }
}

struct Place: Equatable, Codable {
    var ip: String
    /// 两位国家代码
    var country: String
    /// 同一条网络的另一种地址（IPv6）
    var alt: String?

    /// 一行一个「名字=值」
    init?(trace: String) {
        var v: [Substring: Substring] = [:]
        for l in trace.split(whereSeparator: \.isNewline) {
            let p = l.split(separator: "=", maxSplits: 1)
            if p.count == 2 { v[p[0]] = p[1] }
        }
        guard let ip = v["ip"], IPv4Address(String(ip)) != nil || IPv6Address(String(ip)) != nil else { return nil }
        self.ip = String(ip)
        country = v["loc"].map(String.init) ?? ""
    }

    private static func isV6(_ s: String) -> Bool { s.contains(":") }
    /// IPv6 只比前一半：后一半是电脑自己生成的，会经常换
    private static func key(_ s: String) -> Data {
        IPv6Address(s).map { $0.rawValue.prefix(8) } ?? Data(s.utf8)
    }
    private func address(v6: Bool) -> String? { [ip, alt].compactMap { $0 }.first { Self.isV6($0) == v6 } }
    /// 是不是同一条线路。同一种地址才能比，先比 IPv4；没有同一种的就看国家
    func same(_ o: Place) -> Bool {
        for v6 in [false, true] {
            if let a = address(v6: v6), let b = o.address(v6: v6) { return Self.key(a) == Self.key(b) }
        }
        return country.isEmpty || o.country.isEmpty || country == o.country
    }
    /// 号码写法不同，但能确定是同一条线路
    func sameByAlt(_ o: Place) -> Bool { ip != o.ip && Self.isV6(ip) != Self.isV6(o.ip) && address(v6: Self.isV6(o.ip)) != nil && same(o) }

    private var known: Bool { country.count == 2 && country != "XX" && country.allSatisfy { $0.isASCII && $0.isUppercase } }
    var flag: String {
        guard known else { return "🌐" }
        return String(String.UnicodeScalarView(country.unicodeScalars.compactMap { UnicodeScalar(0x1F1E6 + $0.value - 65) }))
    }
    var countryName: String {
        guard known else { return "未知地区" }
        switch country {
        case "HK": return "香港"
        case "MO": return "澳门"
        default: return Locale(identifier: "zh_CN").localizedString(forRegionCode: country) ?? country
        }
    }
}

enum Lookup {
    /// 只有 IPv4 的地址
    private static let v4 = URL(string: "https://1.1.1.1/cdn-cgi/trace")!

    static func ask(_ line: Line) async -> Place? {
        guard line == .main else { return await ask(line.urls) }
        async let short = ask([v4])
        guard let site = await ask(line.urls) else { return await short }
        // 网站看到的已经是 IPv4 就用它；是 IPv6 时显示 IPv4。两种不在一个国家，说明 VPN 只管了其中一种，不当成同一条
        guard site.ip.contains(":"), var p = await short, !p.ip.contains(":") else { return site }
        if p.country == site.country { p.alt = site.ip }
        return p
    }

    /// 每次都用新连接：换了线路后，旧连接还会走原来的 IP
    private static func ask(_ urls: [URL]) async -> Place? {
        for url in urls {
            let c = URLSessionConfiguration.ephemeral
            c.timeoutIntervalForRequest = 6
            c.timeoutIntervalForResource = 8
            c.requestCachePolicy = .reloadIgnoringLocalCacheData
            c.httpCookieStorage = nil
            c.waitsForConnectivity = false
            let s = URLSession(configuration: c)
            defer { s.finishTasksAndInvalidate() }
            var r = URLRequest(url: url)
            r.setValue("IPWidget", forHTTPHeaderField: "User-Agent")
            if let (d, res) = try? await s.data(for: r), (res as? HTTPURLResponse)?.statusCode == 200,
               let p = Place(trace: String(decoding: d.prefix(4096), as: UTF8.self)) { return p }
        }
        return nil
    }
}

enum AlertMode: String, CaseIterable {
    case ip, country, off
    var title: String {
        switch self {
        case .ip: return "IP 一变就提醒"
        case .country: return "换了国家才提醒"
        case .off: return "不提醒"
        }
    }
}

/// 一条线路现在的情况。连着两次看到同一个新 IP 才算变了，网络抖动不提醒
struct LineState: Equatable {
    var now: Place?
    /// 上次确认过的，提醒时和它比
    var settled: Place?
    private var candidate: Place?
    /// 连续几次查不到
    var misses = 0

    init(settled: Place? = nil) { self.settled = settled }

    /// 返回从哪个变成了哪个
    mutating func take(_ p: Place?) -> (from: Place, to: Place)? {
        guard let p else {
            misses += 1
            if misses >= 2 { now = nil }
            return nil
        }
        misses = 0
        now = p
        guard let old = settled else { settled = p; return nil }
        if p.same(old) { candidate = nil; settled = p; return nil }
        guard candidate?.same(p) == true else { candidate = p; return nil }
        candidate = nil
        settled = p
        return (old, p)
    }
    /// 刚看到新 IP，要尽快再查一次
    var unsure: Bool { candidate != nil }
}

@MainActor
final class IPModel: ObservableObject {
    struct Change: Identifiable {
        let line: Line, from: Place, to: Place
        var id: String { line.rawValue }
    }

    @Published private(set) var states: [Line: LineState] = [:]
    /// 变过、还没点过的
    @Published private(set) var fresh: Set<Line> = []
    @Published private(set) var copied: Line?
    @Published var mode: AlertMode { didSet { if saves { d.set(mode.rawValue, forKey: "alert") } } }
    @Published var sound: Bool { didSet { if saves { d.set(sound, forKey: "sound") } } }
    /// 比对用的线路里，用户要看的那几条
    @Published private(set) var extra: Set<Line>
    func show(_ l: Line, _ on: Bool) {
        if on { extra.insert(l) } else { extra.remove(l); fresh.remove(l) }
        d.set(on, forKey: "show." + l.rawValue)
        poll()
    }
    var lines: [Line] { Line.allCases.filter { $0 == .main || $0 == .claude || extra.contains($0) } }
    var onChange: (([Change]) -> Void)?

    private let d = UserDefaults.standard
    private let saves: Bool
    private var timer: Timer?
    private let path = NWPathMonitor()
    private var busy = false
    private var again = false

    init() {
        saves = true
        mode = d.string(forKey: "alert").flatMap(AlertMode.init) ?? .ip
        sound = d.object(forKey: "sound") as? Bool ?? true
        extra = Set(Line.optional.filter { [d] in d.object(forKey: "show." + $0.rawValue) as? Bool ?? true })
        // 记住上次的 IP，关机期间换了也会提醒
        for l in Line.allCases {
            states[l] = LineState(settled: d.data(forKey: "last." + l.rawValue).flatMap { try? JSONDecoder().decode(Place.self, from: $0) })
        }
        timer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
        timer?.tolerance = 1
        // 换网络、开关 VPN 时马上查
        path.pathUpdateHandler = { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { MainActor.assumeIsolated { self?.poll() } }
        }
        path.start(queue: .main)
        poll()
    }

    /// 只用来画示例图
    init(demo: [Line: LineState], fresh: Set<Line> = []) {
        saves = false
        mode = .ip; sound = false; extra = Set(demo.keys).subtracting([.main, .claude])
        states = demo
        self.fresh = fresh
    }

    /// 和主 IP 不一样
    func differs(_ l: Line) -> Bool {
        guard l != .main, let a = states[.main]?.now, let b = states[l]?.now else { return false }
        return !a.same(b)
    }
    /// 服务器只回 IP 不回国家，别的线路查到过同一个 IP 就借用
    func place(_ l: Line) -> Place? {
        guard var p = states[l]?.now else { return nil }
        if p.country.isEmpty { p.country = states.values.compactMap(\.now).first { $0.ip == p.ip && !$0.country.isEmpty }?.country ?? "" }
        return p
    }

    func poll() {
        guard saves else { return }
        guard !busy else { again = true; return }
        busy = true
        let lines = lines
        Task {
            // 几条同时查
            let got = await withTaskGroup(of: (Line, Place?).self) { g in
                for l in lines { g.addTask { (l, await Lookup.ask(l)) } }
                return await g.reduce(into: [Line: Place]()) { $0[$1.0] = $1.1 }
            }
            var changes: [Change] = []
            for l in lines {
                var s = states[l] ?? LineState()
                let before = s.settled
                if let x = s.take(got[l]) { changes.append(Change(line: l, from: x.from, to: x.to)) }
                if s != states[l] { states[l] = s }
                if s.settled != before, let e = try? JSONEncoder().encode(s.settled) { d.set(e, forKey: "last." + l.rawValue) }
            }
            busy = false
            announce(changes)
            if again { again = false; poll() }
            else if lines.contains(where: { states[$0]?.unsure == true }) {
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { MainActor.assumeIsolated { self.poll() } }
            }
        }
    }

    private func announce(_ all: [Change]) {
        let list = all.filter { mode == .ip || mode == .country && $0.from.country != $0.to.country }
        guard !list.isEmpty else { return }
        fresh.formUnion(list.map(\.line))
        onChange?(list)
    }

    /// 点一下：复制 IP，并当作看过了
    func click(_ l: Line, copy: (String) -> Void) {
        fresh.remove(l)
        guard let ip = states[l]?.now?.ip else { return poll() }
        copy(ip)
        copied = l
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { if self.copied == l { self.copied = nil } }
    }
}
