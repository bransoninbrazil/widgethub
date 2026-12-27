// 任务监测：只读本机的任务记录，判断每个对话是进行中、已完成还是在等你
//   Codex        ~/.codex/sessions/**/rollout-*.jsonl   task_started / task_complete / turn_aborted
//   OpenMausBot  ~/.openmausbot/events/*.ndjson         turn.started / turn.completed / request.opened
//   Claude 云端  TaskWidget/云端任务/项目｜对话.txt      云端对话用 task-label skill 自己写的状态
//   DeepSeek Harness、Grok 命令行、WorkBuddy 见 MoreSources.swift
//   Claude Code  ~/.claude/projects/*/*.jsonl           本机运行的 Claude Code 会话
// 不联网、不修改这些文件，也不读取任何密钥
import Foundation
import SQLite3

let homeDir = FileManager.default.homeDirectoryForCurrentUser

enum Source: String, CaseIterable {
    case claude, codex, maus, dsh, grok, workbuddy
    var label: String {
        switch self {
        case .claude: return "Claude"
        case .codex: return "Codex"
        case .maus: return "OpenMausBot"
        case .dsh: return "DeepSeek Harness"
        case .grok: return "Grok 命令行"
        case .workbuddy: return "WorkBuddy"
        }
    }
    /// 对应的软件，用来取图标和打开；命令行工具没有
    var apps: [String] {
        switch self {
        case .claude: return ["com.anthropic.claudefordesktop"]
        case .codex: return ["com.openai.codex", "com.openai.chat"]
        case .maus: return ["com.openmausbot.app"]
        case .dsh: return ["com.deepseek.dsh"]
        case .grok: return []
        case .workbuddy: return ["com.tencent.workbuddy.mac"]
        }
    }
    /// 监控不全的要说清楚
    var note: String? { self == .workbuddy ? "做完会提醒，等你回答时不会" : nil }
    var root: URL {
        switch self {
        case .claude: return homeDir.appendingPathComponent(".claude/projects")
        case .codex: return homeDir.appendingPathComponent(".codex/sessions")
        case .maus: return homeDir.appendingPathComponent(".openmausbot/events")
        case .dsh: return homeDir.appendingPathComponent(".dsh/sessions")
        case .grok: return homeDir.appendingPathComponent(".grok/sessions")
        case .workbuddy: return homeDir.appendingPathComponent(".workbuddy/workbuddy.db")
        }
    }
}

enum TaskState: String { case running, waiting, done, failed, stopped }

struct TaskItem: Identifiable, Equatable {
    let id: String
    let source: Source
    let threadID: String
    var title: String
    var owner: String?        // OpenMausBot 的机器人名称
    var state: TaskState
    var startedAt: Date
    var changedAt: Date       // 完成 / 出错 / 开始等你的时间
    var lastActivity: Date
    var detail: String?
    var fromTerminal = false
    var entry: String?        // 从哪里运行的 Claude，只用于自检
    var project: String?      // 所在的项目（文件夹）名
    var firstPrompt: String?  // 你写的第一句话
    var nameFrom = ""         // 标题来自哪里，只用于自检

    var duration: TimeInterval { max(changedAt.timeIntervalSince(startedAt), 0) }
}

func parseDate(_ s: Any?) -> Date? {
    guard let s = s as? String else { return nil }
    return isoFractional.date(from: s) ?? isoPlain.date(from: s)
}
private let isoFractional: ISO8601DateFormatter = {
    let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f
}()
private let isoPlain = ISO8601DateFormatter()

func cleanTitle(_ s: String) -> String? {
    let line = s.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty }
    guard let line, !line.hasPrefix("<"), !line.hasPrefix("# AGENTS") else { return nil }
    return String(line.prefix(60))
}

/// 用户说的第一句话：去掉软件自动夹带的 <标签>…</标签> 内容，有中文的那行优先
private func promptTitle(_ s: String) -> String? {
    var t = String(s.prefix(200_000))
    t = t.replacingOccurrences(of: "<([A-Za-z][A-Za-z0-9_-]*)[^>]*>[\\s\\S]*?</\\1>", with: "\n", options: .regularExpression)
    t = t.replacingOccurrences(of: "</?[A-Za-z][^>\\n]*>", with: " ", options: .regularExpression)
    let lines = t.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    return (lines.first(where: hasChinese) ?? lines.first).flatMap(cleanTitle)
}

/// Claude 用「任务标签」skill 写下的标签：任务标签：项目名｜对话名
/// 只认工具调用里的，不认正文，免得聊到这件事时误判
private func taskLabel(_ tool: [String: Any]) -> (project: String?, name: String)? {
    guard let input = tool["input"] as? [String: Any], let name = tool["name"] as? String else { return nil }
    let raw: String?
    if name == "Skill", (input["skill"] as? String)?.hasSuffix("task-label") == true { raw = input["args"] as? String }
    else if name == "Bash" || name.hasSuffix("device_bash") {
        raw = (input["command"] as? String).flatMap { $0.hasPrefix(": 任务标签") ? String($0.dropFirst(2)) : nil }
    } else { raw = nil }
    guard var s = raw?.split(whereSeparator: \.isNewline).first.map(String.init) else { return nil }
    s = s.replacingOccurrences(of: "^\\s*任务标签\\s*[:：]\\s*", with: "", options: .regularExpression)
    let parts = s.split(whereSeparator: { $0 == "｜" || $0 == "|" }).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    guard let title = parts.last.flatMap(cleanTitle) else { return nil }
    return (parts.count > 1 ? parts[0] : nil, title)
}

/// 第一句话是不是 Claude 派活给子任务的交代（“协调员开了这个线程…”），不是用户自己说的
private func isDispatched(_ s: String) -> Bool {
    let head = String(s.prefix(6000))
    return ["(coordinator|orchestrator)[^.\\n]{0,80}(spawn|creat|start|launch|generat)[^.\\n]{0,60}(thread|session|task)",
            "(spawned|launched|created|generated) (this|you)[^.\\n]{0,40}(thread|session|subagent)",
            "you are (a|an|the) (sub-?agent|worker (thread|agent|session))",
            "协调员[^。\\n]{0,40}(线程|任务|对话)"]
        .contains { head.range(of: $0, options: [.regularExpression, .caseInsensitive]) != nil }
}

/// 工作目录 → 项目名。工作树取它所属的项目；主目录和临时目录不算项目
func projectName(_ cwd: String) -> String? {
    var parts = cwd.split(separator: "/").map(String.init)
    if let i = parts.firstIndex(of: ".claude"), i > 0 { parts = Array(parts[..<i]) }
    guard cwd != homeDir.path, !cwd.hasPrefix("/tmp"), !cwd.hasPrefix("/private/"), let last = parts.last, !last.hasPrefix(".") else { return nil }
    return last
}

/// 一个记录文件：每次只读新增的部分
final class Track {
    let url: URL
    let source: Source
    let threadID: String
    private var offset: UInt64 = 0
    private var started = false
    private var carry = Data()            // 压缩记录解开后，还没凑满一行的部分

    var skip = false
    var state: TaskState?
    var startedAt = Date.distantPast
    var changedAt = Date.distantPast
    var mtime = Date.distantPast
    var detail: String?
    var savedTitle: String?      // 软件自己起的标题
    var firstPrompt: String?     // 没有标题时用第一句话
    var folder: String?
    var dispatched = false       // Claude 自己派出去的子任务，不列出也不提醒
    private var heardUser = false
    var label: (project: String?, name: String)?   // 任务标签，最新的一个为准
    var fromTerminal = false
    var entry: String?
    private var pending = Set<String>()   // 正在等你回答的请求
    private var quietText = false         // Claude：最后一条是纯文字，但没写明已结束

    /// 首次读取时，太大的文件只看最后这么多
    private let firstReadLimit: UInt64 = 64 * 1024 * 1024

    init(url: URL, source: Source) {
        self.url = url
        self.source = source
        let base = url.deletingPathExtension().lastPathComponent
        // rollout-2026-12-26T01-01-42-<36 位编号>
        switch source {
        case .codex: threadID = String(base.suffix(36))
        case .dsh, .grok: threadID = url.deletingLastPathComponent().lastPathComponent   // 每个会话一个文件夹
        default: threadID = base
        }
    }

    func update(size: UInt64, modified: Date) {
        mtime = modified
        if skip { return }
        if size < offset { offset = 0; pending = []; carry = Data() }   // 文件被软件裁剪过，重新读
        guard size > offset, let h = try? FileHandle(forReadingFrom: url) else { return }
        defer { try? h.close() }
        if url.pathExtension == "zstd" { readCompressed(h, size); return }
        if !started {
            started = true
            if source == .codex { readCodexHead(h); if skip { return } }
            if size > firstReadLimit { offset = size - firstReadLimit }
        }
        guard (try? h.seek(toOffset: offset)) != nil,
              let data = try? h.read(upToCount: Int(min(size - offset, 64 * 1024 * 1024))), !data.isEmpty,
              let lastBreak = data.lastIndex(of: 10) else { return }
        // 最后半行留到下次
        offset += UInt64(lastBreak - data.startIndex + 1)
        for line in data[data.startIndex...lastBreak].split(separator: 10) {
            autoreleasepool { consume(line) }
        }
    }

    private func readCompressed(_ h: FileHandle, _ size: UInt64) {
        guard (try? h.seek(toOffset: offset)) != nil,
              let data = try? h.read(upToCount: Int(min(size - offset, 64 * 1024 * 1024))), !data.isEmpty else { return }
        let (text, used) = unzstd(data)
        offset += UInt64(used)
        carry.append(text)
        guard let lastBreak = carry.lastIndex(of: 10) else { return }
        for line in carry[carry.startIndex...lastBreak].split(separator: 10) { autoreleasepool { consume(line) } }
        carry = Data(carry[carry.index(after: lastBreak)...])
    }

    private func has(_ line: Data, _ s: StaticString, prefix: Int? = nil) -> Bool {
        line.withUnsafeBytes { buf in
            memmem(buf.baseAddress!, min(prefix ?? buf.count, buf.count), s.utf8Start, s.utf8CodeUnitCount) != nil
        }
    }
    private func json(_ line: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: line)) as? [String: Any]
    }
    private func consume(_ line: Data) {
        switch source {
        case .codex: codex(line)
        case .maus: maus(line)
        case .claude: claude(line)
        case .dsh: dsh(line)
        case .grok: grok(line)
        case .workbuddy: break      // 在数据库里，见 WorkBuddy
        }
    }

    private func begin(_ at: Date) {
        state = .running; startedAt = at; changedAt = at; detail = nil; pending = []; quietText = false
    }
    private func end(_ s: TaskState, _ at: Date, _ why: String? = nil) {
        state = s; changedAt = at; detail = why; pending = []; quietText = false
        if startedAt == .distantPast { startedAt = at }
    }
    private func ask(_ id: String, _ at: Date) {
        pending.insert(id)
        if state != .waiting { state = .waiting; changedAt = at }
    }
    private func answered(_ id: String, _ at: Date) {
        guard pending.remove(id) != nil else { return }
        if pending.isEmpty, state == .waiting { state = .running; changedAt = at }
    }

    // MARK: Codex

    private func readCodexHead(_ h: FileHandle) {
        var head = Data()
        while head.firstIndex(of: 10) == nil, head.count < 4 * 1024 * 1024,
              let more = try? h.read(upToCount: 256 * 1024), !more.isEmpty { head.append(more) }
        guard let nl = head.firstIndex(of: 10), let d = json(head[head.startIndex..<nl]),
              let p = d["payload"] as? [String: Any] else { return }
        // 子任务和自动审查是 Codex 自己开的，不单独提醒
        let kind = p["thread_source"] as? String ?? ""
        let cwd = p["cwd"] as? String ?? ""
        if !(p["source"] is String) || kind == "guardian_review" || kind == "subagent" || cwd.contains("/.openmausbot") { skip = true }
        folder = projectName(cwd)
    }

    private func codex(_ line: Data) {
        if has(line, "\"task_started\"", prefix: 400) || has(line, "\"task_complete\"", prefix: 400) || has(line, "\"turn_aborted\"", prefix: 400) {
            guard let d = json(line), d["type"] as? String == "event_msg",
                  let p = d["payload"] as? [String: Any], let at = parseDate(d["timestamp"]) else { return }
            switch p["type"] as? String {
            case "task_started": begin(at)
            case "task_complete": end(.done, at)
            case "turn_aborted": end(.stopped, at)
            default: break
            }
        } else if has(line, "\"request_user_input\"") {
            guard let d = json(line), let p = d["payload"] as? [String: Any], p["type"] as? String == "function_call",
                  p["name"] as? String == "request_user_input", let id = p["call_id"] as? String,
                  let at = parseDate(d["timestamp"]) else { return }
            ask(id, at)
        } else if !pending.isEmpty, has(line, "\"function_call_output\"", prefix: 400) {
            guard let d = json(line), let p = d["payload"] as? [String: Any], let id = p["call_id"] as? String else { return }
            answered(id, parseDate(d["timestamp"]) ?? mtime)
        } else if firstPrompt == nil, has(line, "\"role\":\"user\"") {
            guard let d = json(line), let p = d["payload"] as? [String: Any], p["role"] as? String == "user" else { return }
            for c in p["content"] as? [[String: Any]] ?? [] {
                if let t = c["text"] as? String, !t.hasPrefix("# AGENTS"), let title = promptTitle(t) { firstPrompt = title; break }
            }
        }
    }

    // MARK: OpenMausBot

    private func maus(_ line: Data) {
        guard has(line, "\"turn.started\"") || has(line, "\"turn.completed\"") || has(line, "\"request.")
                || has(line, "\"cap.exhausted\"") || has(line, "\"session.exited\""),
              let d = json(line), let at = parseDate(d["createdAt"]) else { return }
        switch d["type"] as? String {
        case "turn.started": begin(at)
        case "request.opened": if let id = d["requestId"] as? String { ask(id, at) }
        case "request.resolved": if let id = d["requestId"] as? String { answered(id, at) }
        case "turn.completed":
            let why = d["stopReason"] as? String
            if why == "cancelled" || why == "interrupted" { end(.stopped, at) }
            else if d["ok"] as? Bool == false { end(.failed, at, why == "quota" ? "额度用完了" : "出错停止") }
            else { end(.done, at) }
        case "cap.exhausted": end(.failed, at, "额度用完了")
        case "session.exited": if state == .running || state == .waiting { end(.failed, at, "意外退出") }
        default: break
        }
    }

    // MARK: DeepSeek Harness

    private func dsh(_ line: Data) {
        guard has(line, "turn/") || has(line, "approval/"), let d = json(line), let at = anyDate(d["time"]) else { return }
        let data = d["data"] as? [String: Any] ?? [:]
        switch d["type"] as? String {
        case "turn/start": begin(at)
        case "turn/end":
            switch (data["reason"] as? [String: Any])?["kind"] as? String {
            case "completed": end(.done, at)
            case "aborted": end(.stopped, at)
            default: end(.failed, at, "出错停止")
            }
        case "approval/asked": ask("approval", at)
        case "approval/decided": answered("approval", at)
        default: break
        }
    }

    // MARK: Grok 命令行

    private func grok(_ line: Data) {
        guard has(line, "turn_") || has(line, "permission_"), let d = json(line), let at = anyDate(d["ts"]) else { return }
        switch d["type"] as? String {
        case "turn_started": begin(at)
        case "turn_ended":
            let how = (d["outcome"] as? String ?? "").lowercased()
            if how.contains("cancel") || how.contains("interrupt") || how.contains("abort") { end(.stopped, at) }
            else if how.contains("error") || how.contains("fail") { end(.failed, at, "出错停止") }
            else { end(.done, at) }
        case "permission_requested": ask("permission", at)
        case "permission_resolved": answered("permission", at)
        default: break
        }
    }

    // MARK: Claude Code

    private func claude(_ line: Data) {
        guard let d = json(line), d["isSidechain"] as? Bool != true else { return }
        if let e = d["entrypoint"] as? String { fromTerminal = e == "cli"; entry = e }
        if folder == nil, let c = d["cwd"] as? String { folder = projectName(c) }
        let at = parseDate(d["timestamp"]) ?? mtime
        let msg = d["message"] as? [String: Any]
        let blocks = msg?["content"] as? [[String: Any]] ?? []

        switch d["type"] as? String {
        case "custom-title": savedTitle = d["customTitle"] as? String ?? savedTitle
        case "ai-title": savedTitle = d["aiTitle"] as? String ?? savedTitle
        case "system": if d["subtype"] as? String == "turn_duration", state == .running { end(.done, at) }
        case "user":
            if d["isMeta"] as? Bool == true { return }
            let results = blocks.filter { $0["type"] as? String == "tool_result" }
            if !results.isEmpty {
                for r in results { if let id = r["tool_use_id"] as? String { answered(id, at) } }
                quietText = false
                return
            }
            let text = msg?["content"] as? String ?? blocks.compactMap { $0["text"] as? String }.joined(separator: "\n")
            if text.hasPrefix("[Request interrupted") { end(.stopped, at); return }
            if text.hasPrefix("<command-") || text.hasPrefix("<local-command") { return }
            if !heardUser { heardUser = true; dispatched = isDispatched(text) }
            // 第一句不是中文时，后面遇到中文的就换掉
            if firstPrompt.map({ !hasChinese($0) }) ?? true, let p = promptTitle(text), firstPrompt == nil || hasChinese(p) { firstPrompt = p }
            begin(at)
        case "assistant":
            if d["isApiErrorMessage"] as? Bool == true { end(.failed, at, "出错停止"); return }
            let calls = blocks.filter { $0["type"] as? String == "tool_use" }
            for c in calls { if let l = taskLabel(c) { label = l } }
            let reason = msg?["stop_reason"] as? String
            if calls.isEmpty, let reason, reason != "tool_use", reason != "pause_turn" { end(.done, at); return }
            if state != .waiting { state = .running; detail = nil }
            if startedAt == .distantPast { startedAt = at }
            quietText = calls.isEmpty && blocks.contains { $0["type"] as? String == "text" }
            for c in calls where ["AskUserQuestion", "ExitPlanMode"].contains(c["name"] as? String ?? "") {
                if let id = c["id"] as? String { ask(id, at) }
            }
        default: break
        }
    }

    /// 有些版本不写结束标记：最后是一段文字、并且 20 秒没有新内容，就当作完成
    func settle(_ now: Date) {
        if quietText, state == .running, now.timeIntervalSince(mtime) > 20 { end(.done, mtime) }
    }
}

/// OpenMausBot 的机器人和对话名称
final class MausNames {
    private let dir = homeDir.appendingPathComponent(".openmausbot")
    private var loaded = Date.distantPast
    private(set) var title: [String: String] = [:]
    private(set) var owner: [String: String] = [:]

    func reload(_ now: Date) {
        guard now.timeIntervalSince(loaded) > 30 else { return }
        loaded = now
        var ownerName: [String: String] = [:]
        for file in ["bots.json", "groups.json"] {
            guard let data = try? Data(contentsOf: dir.appendingPathComponent(file)),
                  let j = try? JSONSerialization.jsonObject(with: data) else { continue }
            let list = j as? [[String: Any]] ?? (j as? [String: Any])?.values.compactMap { $0 as? [[String: Any]] }.first ?? []
            for o in list {
                guard let name = o["name"] as? String else { continue }
                if let id = o["id"] as? String { ownerName[id] = name }
                for k in ["threadId", "mainThreadId"] { if let t = o[k] as? String { owner[t] = name } }
                for t in o["tasks"] as? [[String: Any]] ?? [] { add(t, name) }
            }
        }
        readDatabase(ownerName)
    }

    private func add(_ t: [String: Any], _ name: String?) {
        guard let id = t["threadId"] as? String else { return }
        if let name { owner[id] = name }
        if let s = t["title"] as? String, let c = cleanTitle(s) { title[id] = c }
    }

    /// 新版本把对话名称放在 registry.db，只读打开
    private func readDatabase(_ names: [String: String]) {
        let path = dir.appendingPathComponent("registry.db").path
        guard FileManager.default.fileExists(atPath: path) else { return }
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { return }
        sqlite3_busy_timeout(db, 200)
        var st: OpaquePointer?
        defer { sqlite3_finalize(st) }
        guard sqlite3_prepare_v2(db, "SELECT thread_id, owner_id, json_extract(record,'$.title') FROM threads", -1, &st, nil) == SQLITE_OK else { return }
        while sqlite3_step(st) == SQLITE_ROW {
            guard let a = sqlite3_column_text(st, 0), let b = sqlite3_column_text(st, 1) else { continue }
            var t: [String: Any] = ["threadId": String(cString: a)]
            if let c = sqlite3_column_text(st, 2) { t["title"] = String(cString: c) }
            add(t, names[String(cString: b)])
        }
    }
}

/// 扫描三处记录，返回最近的任务。只在后台队列里使用
final class Scanner: @unchecked Sendable {
    private var tracks: [String: Track] = [:]
    private let names = MausNames()
    private let side = SideInfo()
    private let workBuddy = WorkBuddy()
    private var codexTitles: [String: String] = [:]
    private var codexIndexStamp = Date.distantPast
    /// 只看最近这么久有动静的记录（历史清单用；主列表另外只显示 24 小时）
    private let window: TimeInterval = 7 * 24 * 3600

    private func files(_ s: Source) -> [URL] {
        let fm = FileManager.default
        switch s {
        case .maus, .claude:
            let dirs = s == .maus ? [s.root]
                : ((try? fm.contentsOfDirectory(at: s.root, includingPropertiesForKeys: nil)) ?? [])
                    // OpenMausBot 自己调用的 Claude 已经在它那边算过了
                    .filter { !$0.lastPathComponent.contains("-openmausbot") }
            return dirs.flatMap { (try? fm.contentsOfDirectory(at: $0, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey])) ?? [] }
                .filter { ["jsonl", "ndjson"].contains($0.pathExtension) && !$0.lastPathComponent.hasPrefix("agent-") }
        case .codex:
            guard let e = fm.enumerator(at: s.root, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey]) else { return [] }
            return e.compactMap { $0 as? URL }.filter { $0.pathExtension == "jsonl" }
        case .dsh, .grok:
            // 项目 / 会话 / 记录
            func inside(_ u: URL) -> [URL] { (try? fm.contentsOfDirectory(at: u, includingPropertiesForKeys: nil)) ?? [] }
            return inside(s.root).flatMap(inside).compactMap { session in
                if s == .grok { return fm.fileExists(atPath: session.path + "/events.jsonl") ? session.appendingPathComponent("events.jsonl") : nil }
                // 换过格式的会话可能留着旧版记录，取最新一版
                return inside(session).filter { $0.lastPathComponent.hasPrefix("session.v") && $0.lastPathComponent.contains(".jsonl") }
                    .max { $0.lastPathComponent.compare($1.lastPathComponent, options: .numeric) == .orderedAscending }
            }
        case .workbuddy: return []
        }
    }

    private func loadCodexTitles() {
        let url = homeDir.appendingPathComponent(".codex/session_index.jsonl")
        guard let m = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date,
              m != codexIndexStamp, let data = try? Data(contentsOf: url) else { return }
        codexIndexStamp = m
        for line in data.split(separator: 10) {
            if let d = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
               let id = d["id"] as? String, let n = d["thread_name"] as? String, let t = cleanTitle(n) { codexTitles[id] = t }
        }
    }

    private(set) var hiddenSubtasks = 0

    /// Claude 自己派出去的子任务：交代里写明了；或者从头到尾没有一句中文（用户只用中文下任务，
    /// 英文交代基本是 Claude 写给子任务的）；或者既没名称也读不到用户说的话。有中文名称或打过标签的不按后两条藏
    private func isSubtask(_ t: Track) -> Bool {
        guard t.source == .claude else { return false }
        if t.dispatched || [t.savedTitle, t.firstPrompt].compactMap({ $0 }).contains(where: isDispatched) { return true }
        // 别的软件在后台自动调用 Claude（如 AI访达 每次附带的界面说明），不是用户交代的任务
        if t.label == nil, t.entry == "sdk-cli" || t.firstPrompt?.hasPrefix("【界面上的情况】") == true { return true }
        return t.label == nil && !hasChinese(t.firstPrompt ?? "") && !hasChinese(t.savedTitle ?? "")
          && (t.firstPrompt != nil || t.savedTitle == nil)
    }

    /// off：用户在「管理」里取消勾选的
    func scan(off: Set<String> = []) -> [TaskItem] {
        hiddenSubtasks = 0
        let now = Date()
        names.reload(now)
        loadCodexTitles()
        var out: [TaskItem] = off.contains(Source.claude.rawValue) ? [] : cloudTasks(now)
        if !off.contains(Source.workbuddy.rawValue) { out += workBuddy.tasks(now, window: window) }
        for s in Source.allCases where !off.contains(s.rawValue) {
            for url in files(s) {
                // 每次都重新取大小和时间，不用缓存
                guard let a = try? FileManager.default.attributesOfItem(atPath: url.path),
                      let m = a[.modificationDate] as? Date, now.timeIntervalSince(m) < window else { continue }
                let size = (a[.size] as? NSNumber)?.uint64Value ?? 0
                let t = tracks[url.path] ?? Track(url: url, source: s)
                tracks[url.path] = t
                t.update(size: size, modified: m)
                t.settle(now)
                guard !t.skip, let state = t.state else { continue }
                if isSubtask(t) { hiddenSubtasks += 1; continue }
                // 软件里显示的名称优先；软件没起名时才用第一句话
                let own: String?
                switch s {
                case .codex: own = codexTitles[t.threadID]
                case .claude: own = t.label?.name ?? t.savedTitle.flatMap(cleanTitle)
                case .maus: own = names.title[t.threadID] ?? names.owner[t.threadID]
                case .dsh, .grok, .workbuddy:
                    let i = side.read(s, record: url)
                    own = i.title
                    t.folder = i.folder ?? t.folder
                }
                let title = own ?? t.firstPrompt ?? t.folder ?? "\(s.label) 任务"
                let nameFrom = t.label != nil ? "任务标签" : own != nil ? "软件里的名称" : t.firstPrompt != nil ? "第一句话" : t.folder != nil ? "文件夹" : "没有"
                out.append(TaskItem(id: "\(s.rawValue):\(t.threadID)", source: s, threadID: t.threadID, title: title,
                                    owner: s == .maus ? names.owner[t.threadID] : nil, state: state,
                                    startedAt: t.startedAt, changedAt: t.changedAt, lastActivity: m,
                                    detail: t.detail, fromTerminal: t.fromTerminal, entry: t.entry,
                                    project: s == .maus ? nil : t.label?.project ?? t.folder, firstPrompt: t.firstPrompt, nameFrom: nameFrom))
            }
        }
        return out
    }

    /// 云端对话在 Mac 上没有记录，由它们自己把状态追加到这里：每行「running 时间」「waiting 时间」「done 时间」
    /// 位置：defaults write local.taskwidget cloudTasksFolder <文件夹>。没设置就不读
    static let cloudDir = UserDefaults.standard.string(forKey: "cloudTasksFolder").map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }

    private func cloudTasks(_ now: Date) -> [TaskItem] {
        guard let dir = Self.cloudDir else { return [] }
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "txt" }.compactMap { url in
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
            let lines = text.split(whereSeparator: \.isNewline).compactMap { l -> (TaskState, Date)? in
                let p = l.split(separator: " ")
                guard p.count >= 2, let st = TaskState(rawValue: String(p[0])), let t = TimeInterval(p[1]) else { return nil }
                return (st, Date(timeIntervalSince1970: t))
            }
            guard let last = lines.last, now.timeIntervalSince(last.1) < window else { return nil }
            // 从最近一次完成之后的第一个 running 算起
            var start = last.1
            for l in lines.dropLast(last.0 == .done ? 1 : 0).reversed() {
                if l.0 == .done || l.0 == .failed || l.0 == .stopped { break }
                start = l.1
            }
            let name = url.deletingPathExtension().lastPathComponent
            let parts = name.split(separator: "｜", maxSplits: 1).map(String.init)
            return TaskItem(id: "cloud:\(name)", source: .claude, threadID: name, title: parts.last ?? name, owner: nil,
                            state: last.0, startedAt: start, changedAt: last.1, lastActivity: last.1,
                            project: parts.count > 1 ? parts[0] : nil, nameFrom: "任务标签")
        }
    }

    /// 自检：标签能不能认出来；最近一小时的 Claude 记录各是什么情况（不含内容）
    func labelReport() -> String {
        let ok = taskLabel(["name": "Skill", "input": ["skill": "anthropic-skills:task-label", "args": "任务标签：项目｜对话"]])
        let ok2 = taskLabel(["name": "Bash", "input": ["command": ": 任务标签：项目｜对话"]])
        let now = Date(), f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        let rows = tracks.values.filter { $0.source == .claude && now.timeIntervalSince($0.mtime) < 3600 }.sorted { $0.mtime < $1.mtime }.map { t in
            "  \(f.string(from: t.startedAt)) 开始，\(f.string(from: t.mtime)) 最后动静，\(t.state?.rawValue ?? "无状态")，入口 \(t.entry ?? "?")，项目 \(t.label?.project ?? t.folder ?? "无")，提到 creaduck \("\(t.savedTitle ?? "") \(t.firstPrompt ?? "")".lowercased().contains("creaduck") ? "是" : "否")，标签 \(t.label != nil ? "有" : "无")，软件名称 \(t.savedTitle != nil ? "有" : "无")，中文话 \(hasChinese(t.firstPrompt ?? "") ? "有" : "无")，\(isSubtask(t) ? "藏起" : "显示")"
        }
        let cloud = cloudTasks(now)
        let readable = Self.cloudDir.flatMap { try? FileManager.default.contentsOfDirectory(atPath: $0.path) } != nil
        return "云端任务：\(readable ? "文件夹可读" : "文件夹读不到")，\(cloud.count) 个 \(cloud.map { "\($0.project ?? "")｜\($0.title)=\($0.state.rawValue)" }.joined(separator: "，"))\n标签识别自测：\(ok?.name == "对话" && ok?.project == "项目" && ok2?.name == "对话" ? "通过" : "失败")\n有标签的记录：\(tracks.values.filter { $0.label != nil }.count) 个\n最近一小时的 Claude 记录 \(rows.count) 个：\n" + rows.joined(separator: "\n")
    }

    /// 自检：只输出数量，不输出任务内容
    func report() -> String {
        let items = scan()
        return Source.allCases.map { s in
            let mine = items.filter { $0.source == s }
            let exists = FileManager.default.fileExists(atPath: s.root.path)
            let count = Dictionary(grouping: mine, by: \.state.rawValue).mapValues(\.count).sorted { $0.key < $1.key }
                .map { "\($0.key)=\($0.value)" }.joined(separator: " ")
            let named = Dictionary(grouping: mine, by: \.nameFrom).map { "\($0.key)=\($0.value.count)" }.sorted().joined(separator: " ") + "，原名非中文 \(mine.filter { !hasChinese($0.title) }.count)、其中没有中文可代替 \(mine.filter { !hasChinese($0.title) && !hasChinese($0.firstPrompt ?? "") }.count)，有项目名 \(mine.filter { $0.project != nil }.count)"
            return "\(s.label)：\(exists ? "找到记录目录" : "没有记录目录")，记录 \(files(s).count) 个，7 天内任务 \(mine.count) 个（名称：\(named)） \(count)"
                + (s == .claude ? "，藏起子任务 \(hiddenSubtasks) 个，来源 " + Dictionary(grouping: mine, by: { $0.entry ?? "?" }).map { "\($0.key)=\($0.value.count)" }.joined(separator: " ") : "")
                + mine.filter { $0.state == .running || $0.state == .waiting }.map { "，\($0.state.rawValue) 已 \(Int(Date().timeIntervalSince($0.startedAt) / 60)) 分、\(Int(Date().timeIntervalSince($0.lastActivity))) 秒没动静" }.joined()
        }.joined(separator: "\n")
    }
}
