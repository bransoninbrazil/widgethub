// 任务监测的更多来源（只读，格式是 2026-12-26 在本机查到的）
//   DeepSeek Harness  ~/.dsh/sessions/<项目>/<会话>/session.v4.jsonl.zstd   turn/start、turn/end、approval/asked
//   Grok 命令行       ~/.grok/sessions/<路径>/<会话>/events.jsonl           turn_started、turn_ended、permission_requested
//   WorkBuddy         ~/.workbuddy/workbuddy.db 的 sessions 表              只有 active / completed，进行中靠最近有没有动静推断
import Foundation
import SQLite3

// MARK: - zstd 解压（zstd/zstd-decode.c）

@_silgen_name("ZSTD_findFrameCompressedSize") private func zstdFrameSize(_ src: UnsafeRawPointer, _ size: Int) -> Int
@_silgen_name("ZSTD_decompressBound") private func zstdBound(_ src: UnsafeRawPointer, _ size: Int) -> UInt64
@_silgen_name("ZSTD_decompress") private func zstdDecompress(_ dst: UnsafeMutableRawPointer, _ room: Int, _ src: UnsafeRawPointer, _ size: Int) -> Int
@_silgen_name("ZSTD_isError") private func zstdIsError(_ code: Int) -> UInt32

/// 解开所有写完整的段，返回内容和用掉的字节数。最后没写完的一段留到下次
func unzstd(_ data: Data) -> (out: Data, used: Int) {
    var out = Data(), used = 0
    data.withUnsafeBytes { buf in
        guard let base = buf.baseAddress else { return }
        while used < buf.count {
            let p = base + used
            let n = zstdFrameSize(p, buf.count - used)
            guard zstdIsError(n) == 0, n > 0 else { return }
            let room = zstdBound(p, n)
            guard room < 256 * 1024 * 1024 else { used += n; continue }
            var piece = Data(count: max(Int(room), 1))
            let got = piece.withUnsafeMutableBytes { zstdDecompress($0.baseAddress!, $0.count, p, n) }
            if zstdIsError(got) == 0 { out.append(piece.prefix(got)) }
            used += n
        }
    }
    return (out, used)
}

// MARK: - 时间和名称

/// 文字时间、秒、毫秒、微秒都认
func anyDate(_ v: Any?) -> Date? {
    if let s = v as? String { return parseDate(s) ?? Double(s).flatMap(anyDate) }
    guard let n = (v as? NSNumber)?.doubleValue, n > 0 else { return nil }
    return Date(timeIntervalSince1970: n > 1e14 ? n / 1e6 : n > 1e11 ? n / 1000 : n)
}

/// 软件在记录旁边另存的名称和工作目录，文件变了才重读
final class SideInfo {
    private var cache: [String: (stamp: Date, title: String?, folder: String?)] = [:]

    func read(_ source: Source, record: URL) -> (title: String?, folder: String?) {
        let session = record.deletingLastPathComponent()
        let file: URL
        switch source {
        case .dsh: file = homeDir.appendingPathComponent(".dsh/storages/session_projcache/sessions/\(session.lastPathComponent).json")
        case .grok: file = session.appendingPathComponent("summary.json")
        default: return (nil, nil)
        }
        // Grok 的上一层文件夹名就是编码后的工作目录
        let parent = source == .grok ? session.deletingLastPathComponent().lastPathComponent.removingPercentEncoding.flatMap { $0.hasPrefix("/") ? projectName($0) : nil } : nil
        guard let m = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date else { return (nil, parent) }
        if let c = cache[file.path], c.stamp == m { return (c.title, c.folder) }
        let j = (try? Data(contentsOf: file)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        // DeepSeek Harness 把每一项放在 record.rows.<名称>.val 里
        let rows = (j["record"] as? [String: Any])?["rows"] as? [String: Any]
        func value(_ k: String) -> String? { j[k] as? String ?? (rows?[k] as? [String: Any])?["val"] as? String }
        let title = value("generated_title") ?? value("title")
        let folder = value("workingDirectory").flatMap(projectName) ?? parent
        cache[file.path] = (m, title.flatMap(cleanTitle), folder)
        return (title.flatMap(cleanTitle), folder)
    }
}

// MARK: - WorkBuddy

final class WorkBuddy {
    private var stamp: [Date?] = []
    private var rows: [(id: String, title: String?, status: String, created: Date?, active: Date)] = []
    /// 看着它从进行中变成完成的，记下开始和完成时间；之后标为已读之类的改动不会再当成新完成
    private var began: [String: Date] = [:]
    private var ended: [String: Date] = [:]

    func tasks(_ now: Date, window: TimeInterval) -> [TaskItem] {
        reload()
        return rows.compactMap { r in
            let state: TaskState
            if r.status == "completed" {
                state = .done
                if ended[r.id] == nil { ended[r.id] = r.active }
            } else {
                // 旧任务会一直停在 active，十分钟没动静就不算在做
                guard r.status == "active", now.timeIntervalSince(r.active) < 600 else { return nil }
                state = .running
                if began[r.id] == nil || ended[r.id] != nil { began[r.id] = ended[r.id] == nil ? r.created ?? r.active : r.active }
                ended[r.id] = nil
            }
            let changed = state == .done ? ended[r.id]! : r.active
            guard now.timeIntervalSince(changed) < window else { return nil }
            var start = began[r.id] ?? r.created ?? changed
            if changed.timeIntervalSince(start) > 6 * 3600 { start = changed.addingTimeInterval(-60) }   // 旧对话接着聊，不知道这一轮从什么时候开始
            return TaskItem(id: "workbuddy:\(r.id)", source: .workbuddy, threadID: r.id, title: r.title ?? "WorkBuddy 任务", owner: nil,
                            state: state, startedAt: min(start, changed), changedAt: changed, lastActivity: r.active,
                            nameFrom: r.title == nil ? "没有" : "软件里的名称")
        }
    }

    private func reload() {
        let path = Source.workbuddy.root.path
        let now = ["", "-wal"].map { (try? FileManager.default.attributesOfItem(atPath: path + $0))?[.modificationDate] as? Date }
        guard now[0] != nil else { rows = []; return }
        guard now != stamp else { return }
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        // WorkBuddy 没开着时没有 -wal 文件，只读方式打不开这种数据库；这时没人在写，按不会变的文件读
        let uri = URL(fileURLWithPath: path).absoluteString + (now[1] == nil ? "?immutable=1" : "")
        guard sqlite3_open_v2(uri, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK else { return }
        sqlite3_busy_timeout(db, 200)
        var columns = Set<String>()
        query(db, "PRAGMA table_info(sessions)") { st in if let n = Self.text(st, 1) { columns.insert(n) } }
        guard let id = ["id", "session_id", "conversation_id"].first(where: columns.contains), columns.contains("status"),
              let active = ["last_activity_at", "updated_at"].first(where: columns.contains) else { return }
        let title = columns.contains("title") ? "title" : "NULL", created = columns.contains("created_at") ? "created_at" : "NULL"
        let time = columns.contains("updated_at") ? "COALESCE(\(active), updated_at)" : active
        var found: [(id: String, title: String?, status: String, created: Date?, active: Date)] = []
        let ok = query(db, "SELECT \(id), \(title), status, \(created), \(time) FROM sessions") { st in
            guard let i = Self.text(st, 0), let s = Self.text(st, 2), let a = anyDate(Self.text(st, 4)) else { return }
            found.append((i, Self.text(st, 1).flatMap(cleanTitle), s, anyDate(Self.text(st, 3)), a))
        }
        if ok { rows = found; stamp = now }
    }

    @discardableResult
    private func query(_ db: OpaquePointer?, _ sql: String, _ row: (OpaquePointer?) -> Void) -> Bool {
        var st: OpaquePointer?
        defer { sqlite3_finalize(st) }
        guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK else { return false }
        while true {
            switch sqlite3_step(st) {
            case SQLITE_ROW: row(st)
            case SQLITE_DONE: return true
            default: return false
            }
        }
    }
    private static func text(_ st: OpaquePointer?, _ i: Int32) -> String? { sqlite3_column_text(st, i).map { String(cString: $0) } }
}
