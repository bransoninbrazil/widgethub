// 界面由 Codex 设计：桌面上的组件（两种款式）和 IP 变化时的提醒。只用 Card.swift 里的数据
import SwiftUI

/// 款式由宿主决定，地址、匹配结果和行反馈都来自传入的数据。
struct IPCard: View {
    let style: IPStyle
    let data: IPCardData
    let tap: (IPRow.ID) -> Void

    init(style: IPStyle = .compact, data: IPCardData, tap: @escaping (IPRow.ID) -> Void) {
        self.style = style
        self.data = data
        self.tap = tap
    }

    private var wide: Bool { style == .wide }
    private var mainRows: [IPRow] { data.rows.filter { $0.id == "main" || $0.id == "claude" } }
    private var references: [IPRow] { data.rows.filter { $0.id != "main" && $0.id != "claude" } }

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 0) {
                let layout = wide ? AnyLayout(HStackLayout(spacing: 20)) : AnyLayout(VStackLayout(spacing: 0))
                layout {
                    ForEach(mainRows) { row in
                        IPHitArea(row: row, tap: tap) {
                            IPPrimary(row: row, wide: wide, single: data.rows.count == 1,
                                      referenceCount: references.count)
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay {
                    if mainRows.count == 2 {
                        if wide {
                            Rectangle().fill(.white.opacity(0.22))
                                .frame(width: 0.75, height: references.isEmpty ? 54 : 38)
                        } else if references.isEmpty {
                            Rectangle().fill(.white.opacity(0.18)).frame(height: 0.75)
                        }
                    }
                }
                if !references.isEmpty {
                    Rectangle().fill(.white.opacity(0.22)).frame(height: 0.75)
                    layout {
                        ForEach(references) { row in
                            IPHitArea(row: row, tap: tap) {
                                IPReference(row: row, wide: wide, alone: references.count == 1)
                            }
                        }
                    }
                    .frame(height: wide ? 37 : (references.count == 1 ? 21 : 33))
                    .padding(.top, wide ? 0 : 3)
                }
            }
            .padding(.horizontal, wide ? 16 : 14)
            .padding(.top, 9)
            .padding(.bottom, wide ? 4 : 7)
            IPVerdict(match: data.claudeMatch, wide: wide)
        }
        .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
        .widgetSurface(style.size)
    }
}

/// 用同一个点击区域覆盖标题与号码。拖动、菜单和剪贴板都交给宿主。
private struct IPHitArea<Content: View>: View {
    let row: IPRow
    let tap: (IPRow.ID) -> Void
    @ViewBuilder let content: () -> Content

    var body: some View {
        Button { tap(row.id) } label: {
            content()
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(row.title)
        .accessibilityValue([row.ip ?? row.message, row.country, row.changed ? "刚变过" : "",
                             row.copied ? "已复制" : ""].filter { !$0.isEmpty }.joined(separator: "，"))
        .help([row.title, row.ip ?? row.message, row.country].filter { !$0.isEmpty }.joined(separator: "  "))
    }
}

/// IPv6 交给系统按实际可用宽度从中间省略，保留两端；只对 IPv4 做有限缩放。
private struct IPNumber: View {
    let address: String
    let size: CGFloat
    var weight: Font.Weight = .medium

    var body: some View {
        Text(verbatim: address)
            .font(.system(size: size, weight: weight, design: .rounded))
            .monospacedDigit()
            .lineLimit(1)
            .truncationMode(.middle)
            .minimumScaleFactor(address.contains(":") ? 1 : 0.76)
            .accessibilityLabel(address)
    }
}

private struct IPReading: View {
    let row: IPRow
    let size: CGFloat

    var body: some View {
        if let ip = row.ip {
            IPNumber(address: ip, size: size)
        } else {
            Text(row.message)
                .font(.system(size: min(size, 14), weight: .medium))
                .lineLimit(1).minimumScaleFactor(0.85)
                .foregroundStyle(.white.opacity(0.83))
        }
    }
}

private struct IPRegion: View {
    let row: IPRow
    var body: some View {
        let long = row.country.count > 6
        HStack(spacing: long ? 2 : 3) {
            Text(row.flag).font(.system(size: long ? 11 : 13)).fixedSize()
            if !row.country.isEmpty {
                Text(row.country).font(.system(size: long ? 9.5 : 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.84)).lineLimit(1)
                    .minimumScaleFactor(0.79).allowsTightening(true)
            }
        }
    }
}

private let ipMint = Color(red: 0.39, green: 1, blue: 0.78)
private let ipAmber = Color(red: 1, green: 0.76, blue: 0.39)

/// 标题的原始占位始终保留。反馈绘制在同一位置，不推开号码或国家。
private struct IPLabel: View {
    let row: IPRow
    let size: CGFloat
    var primary = true

    var body: some View {
        Text(row.title)
            .font(.system(size: size, weight: primary ? .semibold : .medium))
            .lineLimit(1).fixedSize()
            .foregroundStyle(row.changed ? ipAmber : Color.white.opacity(primary ? 1 : 0.76))
            .opacity(row.copied ? 0 : 1)
            .frame(minWidth: 30, alignment: .leading)
            .overlay(alignment: .leading) {
                if row.copied {
                    Text("已复制").font(.system(size: 10, weight: .bold))
                        .foregroundStyle(ipMint).fixedSize()
                } else if row.changed {
                    Circle().fill(ipAmber).frame(width: 4, height: 4).offset(x: -7)
                }
            }
    }
}

private struct IPPrimary: View {
    let row: IPRow
    let wide: Bool
    let single: Bool
    let referenceCount: Int

    private var spacious: Bool { referenceCount == 0 }
    private var size: CGFloat {
        if single { return wide ? 31 : 18.5 }
        if wide { return spacious ? 20.5 : 18.5 }
        switch referenceCount {
        case 0: return 18
        case 1: return 16.5
        default: return 15.5
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: spacious ? (wide ? 10 : 4) : (wide ? 5 : 1)) {
            HStack(spacing: 2) {
                IPLabel(row: row, size: row.country.count > 6 ? (wide ? 11 : 10) : (wide || spacious ? 12 : 11))
                Spacer(minLength: 0)
                IPRegion(row: row)
            }
            IPReading(row: row, size: size)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct IPReference: View {
    let row: IPRow
    let wide: Bool
    let alone: Bool

    var body: some View {
        HStack(spacing: 3) {
            IPLabel(row: row, size: wide ? 11 : 10.5, primary: false)
            Spacer(minLength: 0)
            if wide && alone {
                IPRegion(row: row).padding(.trailing, 7)
            }
            IPReading(row: row, size: wide ? 12 : 11)
                .foregroundStyle(.white.opacity(wide ? 0.84 : 0.77))
        }
    }
}

/// 两种样式始终在下沿显示同一个结论。未知时不从地址、地区或错误原因推断。
private struct IPVerdict: View {
    let match: IPMatch
    let wide: Bool
    private var state: (color: Color, symbol: String, title: String) {
        switch match {
        case .same: return (ipMint, "checkmark.circle.fill", "一致")
        case .different: return (ipAmber, "exclamationmark.triangle.fill", "不一致")
        case .unknown: return (.white.opacity(0.88), "questionmark.circle", "待确认")
        }
    }

    var body: some View {
        let tint = state.color
        HStack(spacing: 6) {
            Image(systemName: state.symbol)
                .font(.system(size: wide ? 22 : 18, weight: .semibold))
                .foregroundStyle(tint)
                .padding(.trailing, wide ? 3 : 0)
            if wide {
                Text("Claude 与主 IP").font(.system(size: 14, weight: .medium))
                Text(state.title).font(.system(size: 17, weight: .bold)).foregroundStyle(tint)
            } else {
                Text("IP " + state.title).font(.system(size: 15, weight: .bold, design: .rounded))
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: wide ? 41 : 36)
        .background {
            if wide {
                let shape = RoundedRectangle(cornerRadius: 15, style: .continuous)
                shape.fill(tint.opacity(match == .unknown ? 0.08 : 0.14))
                    .overlay(shape.strokeBorder(tint.opacity(0.28), lineWidth: 0.8))
            } else {
                tint.opacity(match == .unknown ? 0.09 : 0.21)
                    .overlay(alignment: .top) { Rectangle().fill(tint.opacity(0.33)).frame(height: 0.75) }
            }
        }
        .padding(.horizontal, wide ? 16 : 0)
        .padding(.bottom, wide ? 12 : 0)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Claude 与主 IP " + state.title)
    }
}

/// 宿主控制显示时长。整幅提醒可点按关闭，变化前后分别保留自己的地址首尾。
struct IPBanner: View {
    let changes: [IPChange]
    let close: () -> Void

    var body: some View {
        Button(action: close) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 7) {
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .font(.system(size: 13, weight: .bold)).foregroundStyle(ipAmber)
                    Text("IP 地址已变化").font(.system(size: 14, weight: .semibold))
                    Spacer()
                    Image(systemName: "xmark").font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.7))
                }
                .padding(.bottom, 11)
                ForEach(changes) { change in
                    if change.id != changes.first?.id {
                        Rectangle().fill(.white.opacity(0.18)).frame(height: 0.75).padding(.vertical, 10)
                    }
                    IPChangeLine(change: change)
                }
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 16).padding(.vertical, 14)
            .frame(width: 320, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("IP 地址已变化")
        .accessibilityValue(changes.map {
            "\($0.title)，从 \($0.fromIP) 变为 \($0.toIP)" + ($0.newCountry.map { "，\($0)" } ?? "")
        }.joined(separator: "。"))
        .accessibilityHint("点按关闭")
    }
}

private struct IPChangeLine: View {
    let change: IPChange
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(change.title).font(.system(size: 12, weight: .semibold))
                Spacer(minLength: 6)
                if let country = change.newCountry, !country.isEmpty {
                    Text("新地区 · " + country).font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white.opacity(0.8))
                }
            }
            HStack(spacing: 0) {
                endpoint(change.fromFlag, change.fromIP)
                    .foregroundStyle(.white.opacity(0.72))
                Image(systemName: "arrow.right").font(.system(size: 12, weight: .semibold))
                    .frame(width: 28).foregroundStyle(.white.opacity(0.7))
                endpoint(change.toFlag, change.toIP, new: true)
            }
        }
    }

    private func endpoint(_ flag: String, _ ip: String, new: Bool = false) -> some View {
        HStack(spacing: 4) {
            Text(flag).font(.system(size: 14)).fixedSize()
            IPNumber(address: ip, size: 12.5, weight: new ? .semibold : .regular)
        }
        .frame(width: 130, alignment: new ? .trailing : .leading)
    }
}
