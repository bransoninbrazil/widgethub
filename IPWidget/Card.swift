// 界面要显示的数据。界面只认这里的内容，不知道 IP 是怎么查来的；名字和字段两边约好，不要改
import Foundation

/// 两种款式，用户在右键菜单里选
enum IPStyle: String, CaseIterable {
    /// 紧凑方块，一格
    case compact
    /// 并排对照，两格宽
    case wide

    var title: String { self == .compact ? "紧凑方块" : "并排对照" }
    var size: NSSize { self == .compact ? WidgetSize.small : WidgetSize.medium }
}

struct IPRow: Identifiable, Equatable {
    /// main、claude、server、direct
    let id: String
    /// 主 IP、Claude IP、分流 IP、直连 IP
    var title: String
    /// 没查到时是 nil，这时看 message
    var ip: String?
    /// 国旗，不知道时是 🌐
    var flag = "🌐"
    /// 国家或地区的中文名，不知道时是空的
    var country = ""
    /// 没有 IP 时显示：正在查…、没有网络、连不上 Claude、服务器看不到 IP
    var message = ""
    /// 刚变过，用户还没点过
    var changed = false
    /// 刚点过，已复制。1.5 秒后变回 false
    var copied = false
}

enum IPMatch: Equatable { case same, different, unknown }

struct IPCardData: Equatable {
    /// 一到四条。第一条总是主 IP；别人下载后只有主 IP 和 Claude IP 两条
    var rows: [IPRow]
    /// Claude 和主 IP 是不是同一条线路。号码写法不同也可能是同一条，以这里为准，不要自己比
    var claudeMatch: IPMatch
}

/// 提醒里的一条变化
struct IPChange: Identifiable, Equatable {
    let id: String
    var title: String
    var fromIP: String, fromFlag: String
    var toIP: String, toFlag: String
    /// 换了国家才有
    var newCountry: String?
}

/// 示例数据，只用来画图。IP 都是文档专用的假地址
enum IPFixtures {
    private static let br = "203.0.113.108", us = "198.51.100.24"
    private static let v6 = "2804:14d:5c8a:9f3e:a1b2:c3d4:e5f6:7890"
    private static func row(_ id: String, _ ip: String?, _ flag: String = "🌐", _ country: String = "", _ message: String = "") -> IPRow {
        IPRow(id: id, title: ["main": "主 IP", "claude": "Claude IP", "server": "分流 IP", "direct": "直连 IP"][id]!,
              ip: ip, flag: flag, country: country, message: message)
    }
    private static let main = row("main", br, "🇧🇷", "巴西")
    private static let server = row("server", us, "🇺🇸", "美国"), direct = row("direct", br, "🇧🇷", "巴西")

    static var all: [(name: String, data: IPCardData)] {
        let sameClaude = row("claude", br, "🇧🇷", "巴西"), other = row("claude", us, "🇺🇸", "美国")
        var changedMain = row("main", us, "🇺🇸", "美国"), changedClaude = other, copied = main
        changedMain.changed = true
        changedClaude.changed = true
        copied.copied = true
        return [
            ("四条-一致", .init(rows: [main, sameClaude, server, direct], claudeMatch: .same)),
            ("四条-不一致", .init(rows: [main, other, server, direct], claudeMatch: .different)),
            ("两条-一致", .init(rows: [main, sameClaude], claudeMatch: .same)),
            ("两条-不一致", .init(rows: [main, other], claudeMatch: .different)),
            ("三条", .init(rows: [main, sameClaude, server], claudeMatch: .same)),
            ("只有主IP", .init(rows: [main], claudeMatch: .unknown)),
            ("Claude是IPv6", .init(rows: [main, row("claude", v6, "🇧🇷", "巴西"), server, direct], claudeMatch: .same)),
            ("都是IPv6", .init(rows: [row("main", v6, "🇧🇷", "巴西"), row("claude", v6, "🇧🇷", "巴西")], claudeMatch: .same)),
            ("最长的号码", .init(rows: ["main", "claude", "server", "direct"].map { row($0, "255.255.255.255", "🇦🇪", "阿拉伯联合酋长国") }, claudeMatch: .same)),
            ("刚变过", .init(rows: [changedMain, changedClaude, server, direct], claudeMatch: .same)),
            ("已复制", .init(rows: [copied, sameClaude, server, direct], claudeMatch: .same)),
            ("正在查", .init(rows: ["main", "claude", "server", "direct"].map { row($0, nil, "🌐", "", "正在查…") }, claudeMatch: .unknown)),
            ("断网", .init(rows: [row("main", nil, "🌐", "", "没有网络"), row("claude", nil, "🌐", "", "连不上 Claude"),
                                row("server", nil, "🌐", "", "服务器看不到 IP"), row("direct", nil, "🌐", "", "服务器看不到 IP")], claudeMatch: .unknown)),
            ("不知道国家", .init(rows: [main, sameClaude, row("server", us), row("direct", br)], claudeMatch: .same)),
        ]
    }
    static let changes = [
        IPChange(id: "main", title: "主 IP", fromIP: br, fromFlag: "🇧🇷", toIP: us, toFlag: "🇺🇸", newCountry: "美国"),
        IPChange(id: "claude", title: "Claude IP", fromIP: us, fromFlag: "🇺🇸", toIP: "198.51.100.77", toFlag: "🇺🇸", newCountry: nil),
    ]
}
