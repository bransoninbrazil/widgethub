// 「更新」按钮：找出现在所在的城市，和标准时间对一次
//   定位  系统的定位服务，第一次点会问能不能用。不允许或查不到，就按电脑设置的时区
//   对时  问苹果的时间服务器 time.apple.com，连不上再看 www.apple.com 回的时间。只改这个组件显示的时间，不动电脑的时钟
// 只在点「更新」时联网。平时电脑换了时区或改了时间，不用联网就会跟着变
import AppKit
import CoreLocation
import Network

enum NetTime {
    /// 1900 到 1970 年的秒数
    private static let epoch = 2_208_988_800.0

    /// 从时间服务器的回信算出标准时间比电脑快多少秒
    static func offset(_ d: Data, sent: Date, received: Date) -> Double? {
        let b = [UInt8](d)
        guard b.count >= 48, b[0] & 7 == 4, (1...15).contains(b[1]) else { return nil }
        func stamp(_ i: Int) -> Double {
            let whole = b[i..<i + 4].reduce(0.0) { $0 * 256 + Double($1) }, part = b[i + 4..<i + 8].reduce(0.0) { $0 * 256 + Double($1) }
            return whole + part / 4_294_967_296 - epoch
        }
        let got = stamp(32), back = stamp(40)
        guard got > 0, back > 0 else { return nil }
        return ((got - sent.timeIntervalSince1970) + (back - received.timeIntervalSince1970)) / 2
    }

    static func ask() async -> Double? {
        if let o = await server() { return o }
        return await website()
    }

    private static func server() async -> Double? {
        await withCheckedContinuation { done in
            let q = DispatchQueue(label: "clock.ntp")
            let c = NWConnection(host: "time.apple.com", port: 123, using: .udp)
            var finished = false
            func finish(_ r: Double?) {
                guard !finished else { return }
                finished = true
                c.cancel()
                done.resume(returning: r)
            }
            c.stateUpdateHandler = { s in
                switch s {
                case .ready:
                    let sent = Date()
                    c.send(content: Data([0x23] + [UInt8](repeating: 0, count: 47)), completion: .contentProcessed { if $0 != nil { finish(nil) } })
                    c.receiveMessage { d, _, _, _ in finish(d.flatMap { offset($0, sent: sent, received: Date()) }) }
                case .failed: finish(nil)
                default: break
                }
            }
            c.start(queue: q)
            q.asyncAfter(deadline: .now() + 4) { finish(nil) }
        }
    }

    /// 只精确到秒，差得明显才有用
    private static func website() async -> Double? {
        var r = URLRequest(url: URL(string: "https://www.apple.com/robots.txt")!, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 6)
        r.httpMethod = "HEAD"
        let sent = Date()
        guard let (_, res) = try? await URLSession(configuration: .ephemeral).data(for: r),
              let s = (res as? HTTPURLResponse)?.value(forHTTPHeaderField: "Date") else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        guard let t = f.date(from: s) else { return nil }
        let middle = sent.addingTimeInterval(Date().timeIntervalSince(sent) / 2)
        let o = t.addingTimeInterval(0.5).timeIntervalSince(middle)
        return abs(o) < 2 ? 0 : o
    }
}

/// 定位一次
@MainActor
final class Locator: NSObject, @preconcurrency CLLocationManagerDelegate {
    enum Result { case found(name: String?, zone: TimeZone), denied, failed }

    private let manager = CLLocationManager()
    private var waiting: CheckedContinuation<CLLocation?, Never>?
    private var turn = 0

    private var allowed: Bool { manager.authorizationStatus == .authorizedAlways }
    private var refused: Bool { [.denied, .restricted].contains(manager.authorizationStatus) }

    func ask() async -> Result {
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyKilometer
        if refused { return .denied }
        let place: CLLocation? = await withCheckedContinuation { c in
            waiting = c
            turn += 1
            let t = turn
            if allowed {
                manager.requestLocation()
            } else {
                NSApp.activate()      // 不在前面时系统不会弹出询问
                manager.requestWhenInUseAuthorization()
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + (allowed ? 15 : 60)) { MainActor.assumeIsolated { if self.turn == t { self.finish(nil) } } }
        }
        guard let place else { return refused ? .denied : .failed }
        guard let mark = try? await CLGeocoder().reverseGeocodeLocation(place, preferredLocale: Locale(identifier: "zh_Hans")).first,
              let zone = mark.timeZone else { return .failed }
        return .found(name: mark.locality ?? mark.administrativeArea, zone: zone)
    }

    private func finish(_ l: CLLocation?) {
        waiting?.resume(returning: l)
        waiting = nil
    }
    func locationManagerDidChangeAuthorization(_ m: CLLocationManager) {
        guard waiting != nil else { return }
        if allowed { m.requestLocation() } else if refused { finish(nil) }
    }
    func locationManager(_ m: CLLocationManager, didUpdateLocations l: [CLLocation]) { finish(l.last) }
    func locationManager(_ m: CLLocationManager, didFailWithError e: Error) { finish(nil) }
}

@MainActor
final class ClockUpdater {
    private let store: ClockStore
    private let locator = Locator()

    init(_ store: ClockStore) {
        self.store = store
        let n = NotificationCenter.default, w = NSWorkspace.shared.notificationCenter
        // 电脑换了时区、改了时间、睡醒
        for (c, name) in [(n, Notification.Name.NSSystemTimeZoneDidChange), (n, .NSSystemClockDidChange), (w, NSWorkspace.didWakeNotification)] {
            c.addObserver(forName: name, object: nil, queue: .main) { [weak store] note in
                let clock = note.name == .NSSystemClockDidChange
                MainActor.assumeIsolated { store?.systemChanged(clock: clock) }
            }
        }
    }

    func run() {
        guard !store.updating else { return }
        store.updating = true
        store.say("正在更新…", keep: true)
        Task {
            async let time = NetTime.ask()
            let place = await locator.ask()
            let offset = await time
            var words: [String] = []
            switch place {
            case .found(let name, let zone): words.append(store.arrive(name, zone))
            case .denied: words.append("定位没打开，按电脑时区")
            case .failed: words.append("没定到位，按电脑时区")
            }
            if let offset {
                store.shift = abs(offset) < 0.5 ? 0 : offset
                words.append(ClockStore.timeWords(offset))
            } else {
                words.append("没连上时间服务器")
            }
            store.updating = false
            store.say(words.joined(separator: " · "))
        }
    }
}
