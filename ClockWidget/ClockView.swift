// 世界时钟的画面：一到八个城市各有排版；选城市的窗口和 WidgetHub 设置同一套样子
import SwiftUI

/// 城市越少字越大。都在中号 344×164 里
struct ClockLayout {
    enum Hero { case none, top, left }

    /// 小格每行几个，不算大格
    let rows: [Int]
    let name: CGFloat, time: CGFloat, note: CGFloat
    /// 放得下时写出日期
    var date = false
    /// 大格放主城市，也就是排第一的：四个时在上面一整行，五个时在左边一整列
    var hero = Hero.none

    static func of(_ count: Int) -> ClockLayout {
        switch count {
        case ...1: .init(rows: [1], name: 15, time: 54, note: 12, date: true)
        case 2: .init(rows: [2], name: 13, time: 42, note: 11, date: true)
        case 3: .init(rows: [3], name: 12, time: 32, note: 9.5, date: true)
        case 4: .init(rows: [3], name: 11, time: 24, note: 9, hero: .top)
        case 5: .init(rows: [2, 2], name: 11, time: 22, note: 9, hero: .left)
        case 6: .init(rows: [3, 3], name: 11, time: 24, note: 9)
        case 7: .init(rows: [4, 3], name: 11, time: 22, note: 9)
        default: .init(rows: [4, 4], name: 11, time: 22, note: 9)
        }
    }
    /// 五个城市时左边的大格
    static let left = ClockLayout(rows: [1], name: 14, time: 48, note: 11, date: true)
    static let leftWidth: CGFloat = 156
    /// 最上面一条以外，放时间的高度
    static let height: CGFloat = 126

    var count: Int { rows.reduce(0, +) + (hero == .none ? 0 : 1) }
    var gap: CGFloat { date ? 6 : 2 }
    var cellWidth: CGFloat {
        let n = CGFloat(rows.max() ?? 1)
        return ((hero == .left ? 324 - Self.leftWidth - 6 : 324) - gap * (n - 1)) / n
    }

    /// 小格分行，按顺时针走：上面一行从左到右，下面一行从右到左
    func split(_ cities: [City]) -> [[City]] {
        var rest = cities[...]
        return rows.enumerated().map { i, n in
            defer { rest = rest.dropFirst(n) }
            return i == 0 ? Array(rest.prefix(n)) : rest.prefix(n).reversed()
        }
    }
}

/// 太阳是上班时间，半个太阳是早晚，月亮是夜里
private struct DaySign: View {
    let hour: Int
    let size: CGFloat
    var body: some View {
        let working = (9..<18).contains(hour)
        Image(systemName: working ? "sun.max.fill" : (6..<9).contains(hour) || (18..<22).contains(hour) ? "sun.horizon.fill" : "moon.fill")
            .font(.system(size: size, weight: .semibold))
            .foregroundStyle(working ? Color(red: 1.0, green: 0.85, blue: 0.45) : .white.opacity(0.6))
    }
}

private extension View {
    /// 主城市垫一块深色
    func main(_ on: Bool, radius: CGFloat) -> some View {
        background { RoundedRectangle(cornerRadius: radius, style: .continuous).fill(.black.opacity(on ? 0.24 : 0)) }
    }
    /// 框出现在所在的城市，和主城市可以不是同一个
    func boxed(_ on: Bool, radius: CGFloat) -> some View {
        background {
            let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
            shape.strokeBorder(.white.opacity(on ? 0.45 : 0), lineWidth: 1)
        }
    }
}

/// 四个城市时上面那个大的：左边城市和日期，右边时间
struct HeroCell: View {
    let city: City
    let now: Date
    let isLocal: Bool

    var body: some View {
        let h = hour(now, city.zone)
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    DaySign(hour: h, size: 12)
                    Text(city.name).font(.system(size: 15, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.7)
                }
                Text("\(dateText(now, city.zone)) · \(offsetLabel(now, city.zone))")
                    .font(.system(size: 11, weight: .medium)).foregroundStyle(.white.opacity(0.65))
                    .lineLimit(1).minimumScaleFactor(0.8)
            }
            Spacer(minLength: 0)
            Text(timeText(now, city.zone))
                .font(.system(size: 42, weight: .light)).monospacedDigit().fixedSize()
        }
        .padding(.horizontal, 14)
        .frame(width: 324, height: 62)
        .boxed(isLocal, radius: 16)
        .main(true, radius: 16)
        .help("\(city.name) · \(city.zone.identifier)")
    }
}

struct CityCell: View {
    let city: City
    let now: Date
    let layout: ClockLayout
    let isLocal: Bool, isMain: Bool
    var width: CGFloat?
    /// 只有一个城市时不用框
    var boxable = true

    var body: some View {
        let h = hour(now, city.zone)
        let working = (9..<18).contains(h)
        VStack(spacing: 1) {
            HStack(spacing: 3) {
                DaySign(hour: h, size: layout.name - 3)
                Text(city.name)
                    .font(.system(size: layout.name, weight: .semibold))
                    .lineLimit(1).minimumScaleFactor(0.7)
            }
            Text(timeText(now, city.zone))
                .font(.system(size: layout.time, weight: .light))
                .monospacedDigit()
                .opacity(working || isMain ? 1 : 0.72)
            Text("\(dayLabel(now, city.zone)) · \(offsetLabel(now, city.zone))")
                .font(.system(size: layout.note, weight: .medium))
                .foregroundStyle(.white.opacity(0.6))
                .lineLimit(1).minimumScaleFactor(0.8)
            if layout.date {
                Text(dateText(now, city.zone))
                    .font(.system(size: layout.note, weight: .medium))
                    .foregroundStyle(.white.opacity(0.6))
                    .lineLimit(1)
            }
        }
        .padding(.vertical, layout.date ? 0 : 2)
        .frame(width: width ?? layout.cellWidth, height: layout.date ? ClockLayout.height : nil)
        .boxed(isLocal && boxable, radius: layout.date ? 16 : 10)
        .main(isMain && boxable, radius: layout.date ? 16 : 10)
        .help("\(city.name) · \(city.zone.identifier)")
    }
}

struct ClockView: View {
    @ObservedObject var store: ClockStore

    /// 现在所在的城市，只框一个：先找时区相同的，没有再找时间相同的
    static func local(_ cities: [City], _ now: Date) -> City? {
        cities.first { $0.zone.identifier == Home.zone.identifier }
            ?? cities.first { $0.zone.secondsFromGMT(for: now) == Home.zone.secondsFromGMT(for: now) }
    }

    var body: some View {
        VStack(spacing: 4) {
            ClockBar(store: store)
            clocks.frame(height: ClockLayout.height)
        }
        .padding(.horizontal, 10).padding(.vertical, 9)
        .widgetSurface(WidgetSize.medium)
    }

    private var clocks: some View {
        // 按标准时间的整分钟翻页
        let minute = (Date().timeIntervalSinceReferenceDate / 60).rounded(.down) * 60
        return TimelineView(.periodic(from: Date(timeIntervalSinceReferenceDate: minute - store.shift.truncatingRemainder(dividingBy: 60) - 60), by: 60)) { ctx in
            let now = ctx.date.addingTimeInterval(store.shift + 0.001)
            let layout = ClockLayout.of(store.cities.count)
            let local = Self.local(store.cities, now)
            let cities = store.cities
            let small = VStack(spacing: 6) {
                ForEach(Array(layout.split(layout.hero == .none ? cities : Array(cities.dropFirst())).enumerated()), id: \.offset) { _, row in
                    HStack(spacing: layout.gap) {
                        ForEach(row) { CityCell(city: $0, now: now, layout: layout, isLocal: $0 == local, isMain: $0 == cities.first, boxable: cities.count > 1) }
                    }
                }
            }
            switch layout.hero {
            case .none: small
            case .top:
                VStack(spacing: 4) {
                    HeroCell(city: cities[0], now: now, isLocal: cities[0] == local)
                    small
                }
            case .left:
                HStack(spacing: 6) {
                    CityCell(city: cities[0], now: now, layout: .left, isLocal: cities[0] == local, isMain: true, width: ClockLayout.leftWidth)
                    small
                }
            }
        }
    }
}

/// 最上面一条：左边是名称或更新结果，右边是更新和设置
struct ClockBar: View {
    @ObservedObject var store: ClockStore

    var body: some View {
        HStack(spacing: 4) {
            Text(store.note ?? "世界时钟")
                .font(.system(size: 10.5, weight: .semibold)).foregroundStyle(.white.opacity(store.note == nil ? 0.55 : 0.85))
                .lineLimit(1).minimumScaleFactor(0.8)
                .padding(.leading, 6)
            Spacer(minLength: 6)
            button("arrow.clockwise", "更新定位和时间", store.onUpdate).disabled(store.updating).opacity(store.updating ? 0.35 : 1)
            button("gearshape.fill", "选择城市", store.onSetup)
        }
        .frame(height: 16)
    }

    private func button(_ symbol: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 11, weight: .semibold)).foregroundStyle(.white.opacity(0.75))
                .frame(width: 24, height: 20).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }
}

/// 选城市：上面是已选的，下面搜索添加
struct ClockSetupView: View {
    @ObservedObject var store: ClockStore
    let finish: () -> Void
    private static let green = Color(red: 0, green: 199 / 255, blue: 139 / 255)   // gitmefive 的绿 #00C78B

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("显示的城市").font(.system(size: 13, weight: .semibold))
                sortButton
                Spacer()
                Text("\(store.cities.count) / \(ClockStore.limit)").font(.system(size: 11)).foregroundStyle(.secondary).monospacedDigit()
            }
            .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 6)
            VStack(spacing: 0) { ForEach(store.cities) { chosen($0) } }
                .coordinateSpace(.named("cities"))
            Divider().padding(.horizontal, 16).padding(.top, 8)
            TextField("搜国家或城市，中文、拼音、英文都行", text: $store.query)
                .textFieldStyle(.roundedBorder)
                .controlSize(.regular)
                .padding(.horizontal, 16).padding(.vertical, 10)
                .disabled(store.full)
            list
            Divider().padding(.horizontal, 16)
            HStack {
                Text("拖到第一个就是主城市").font(.system(size: 11)).foregroundStyle(.secondary)
                Spacer()
                Button("完成", action: finish).keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
        }
        .controlSize(.small)
        .frame(width: 320)
        .fixedSize(horizontal: false, vertical: true)
    }

    /// 按时差排：点一下从早到晚，再点一下从晚到早
    private var sortButton: some View {
        let o = store.order, few = store.cities.count < 3
        let (symbol, title) = few || o == .manual ? ("arrow.up.arrow.down", "按时差") : o == .early ? ("arrow.up", "正序") : ("arrow.down", "倒序")
        return Button { withAnimation(.snappy) { store.sort() } } label: {
            HStack(spacing: 2) {
                Image(systemName: symbol).font(.system(size: 10, weight: .semibold))
                Text(title).font(.system(size: 11))
            }
            .frame(height: 20).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .opacity(few ? 0.4 : 1).disabled(few)
        .help("主城市不动，其他按时差排：从早到晚，或从晚到早")
        .accessibilityLabel("按时差排序，现在\(title)")
    }

    private var list: some View {
        let found = store.results
        return Group {
            if store.full {
                hint("已经有八个，先移掉一个才能再加")
            } else if found.isEmpty {
                hint("没找到。试试搜国家名")
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) { ForEach(found) { candidate($0) } }
                }
            }
        }
        .frame(height: 150)
    }

    private func hint(_ s: String) -> some View {
        Text(s).font(.system(size: 11)).foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func chosen(_ c: City) -> some View {
        let main = c == store.cities.first, here = ClockView.local(store.cities, Date())
        return HStack(spacing: 8) {
            handle(c)
            Text(c.title).font(.system(size: 13, weight: main ? .semibold : .regular)).lineLimit(1).minimumScaleFactor(0.8).help(c.title)
            if c != here { Text(offsetLabel(Date(), c.zone)).font(.system(size: 10)).foregroundStyle(.secondary).fixedSize() }
            if main { Text("主城市").font(.system(size: 10, weight: .semibold)).fixedSize() }
            if c == here {
                Text("所在城市").font(.system(size: 10, weight: .semibold)).foregroundStyle(Self.green).fixedSize()
            }
            Spacer()
            icon("minus.circle", "移除\(c.name)", store.cities.count > 1) { store.remove(c) }
        }
        .padding(.leading, 8).padding(.trailing, 16).frame(height: Self.row)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.primary.opacity(main ? 0.12 : store.dragging == c.id ? 0.06 : 0)).padding(.horizontal, 6))
    }

    private static let row: CGFloat = 28

    /// 按住上下拖，经过哪一行就排到哪一行
    private func handle(_ c: City) -> some View {
        Image(systemName: "line.3.horizontal").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
            .frame(width: 20, height: Self.row).contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .named("cities"))
                .onChanged { v in
                    store.dragging = c.id
                    withAnimation(.snappy) { store.place(c, at: Int((v.location.y / Self.row).rounded(.down))) }
                }
                .onEnded { _ in withAnimation(.snappy) { store.dragging = nil } })
            .help("按住上下拖，调整顺序")
            .accessibilityLabel("调整\(c.name)的顺序")
            .accessibilityAdjustableAction { store.move(c, by: $0 == .increment ? -1 : 1) }
    }

    private func candidate(_ c: City) -> some View {
        Button { withAnimation(.snappy) { store.add(c) } } label: {
            HStack(spacing: 8) {
                Text(c.title).font(.system(size: 13)).lineLimit(1)
                Text(utcText(c.zone, Date())).font(.system(size: 10)).foregroundStyle(.secondary).monospacedDigit().fixedSize()
                Spacer()
                Image(systemName: "plus.circle.fill").font(.system(size: 14)).foregroundStyle(Self.green)
            }
            .padding(.horizontal, 16).frame(height: 30)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("添加\(c.name)")
    }

    private func icon(_ symbol: String, _ label: String, _ enabled: Bool, _ action: @escaping () -> Void) -> some View {
        Button { withAnimation(.snappy) { action() } } label: {
            Image(systemName: symbol).font(.system(size: 12, weight: .medium)).frame(width: 20, height: 22).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .opacity(enabled ? 1 : 0.3)
        .disabled(!enabled)
        .help(label)
        .accessibilityLabel(label)
    }
}
