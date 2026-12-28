import Foundation

public final class ClaudeReader: SessionReader {
    public let tool = Tool.claude
    public var roots: [URL] { [projects, live] }

    private let projects: URL
    private let live: URL
    private let startedAt: (Int32) -> Date?

    /// What has to be remembered between reads of one session's log.
    private struct Memory {
        var custom: String?, agent: String?, ai: String?
        var folder = ""
        var entrypoint = ""
        var pending: [String: Bool] = [:]   // tool calls with no result yet; true if it's a question for you
        var box: String?
        var lastRow: Date?
        var closedAt: Date?
        var title: String { custom ?? agent ?? ai ?? URL(fileURLWithPath: folder).lastPathComponent }
        var scripted: Bool { entrypoint.hasPrefix("sdk") }
        var inTerminal: Bool { entrypoint == "cli" }
    }
    private var memory: [String: Memory] = [:]

    public init(home: URL, startedAt: @escaping (Int32) -> Date? = processStart) {
        projects = home.appendingPathComponent(".claude/projects")
        live = home.appendingPathComponent(".claude/sessions")
        self.startedAt = startedAt
    }

    public func read(since: Date, cursors: [String: Int64], now: Date) throws -> Batch {
        var batch = Batch()
        let files = FileManager.default
        for project in try files.contentsOfDirectory(at: projects, includingPropertiesForKeys: nil) {
            let entries = (try? files.contentsOfDirectory(at: project, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
            for file in entries where file.pathExtension == "jsonl" {
                guard let changed = modified(file), changed >= since else { continue }
                try? readSession(file, since: since, cursor: cursors[file.path], into: &batch)
            }
            for folder in entries where folder.pathExtension.isEmpty {
                guard let known = memory[folder.lastPathComponent], !known.scripted else { continue }
                readHelpers(of: folder, since: since, cursors: cursors, now: now, into: &batch)
            }
        }
        addLiveness(to: &batch)
        return batch
    }

    // MARK: One session's log

    private func readSession(_ file: URL, since: Date, cursor: Int64?, into batch: inout Batch) throws {
        let id = file.deletingPathExtension().lastPathComponent
        let key = SessionKey(tool: .claude, id: id)
        let read = try LogTail.rows(file, from: cursor, since: since, slim: Self.slim)
        batch.cursors[file.path] = read.cursor
        guard !read.rows.isEmpty else { return }

        var known = memory[id] ?? Memory()
        if cursor == nil { known.pending = [:]; known.box = nil; known.closedAt = nil }
        var events: [SessionEvent] = []
        var asked: [Asked] = []
        for row in read.rows {
            if let owner = row["sessionId"] as? String, owner != id { continue }   // copied from the session it was forked from
            known.custom = row["customTitle"] as? String ?? known.custom
            known.agent = row["agentName"] as? String ?? known.agent
            known.ai = row["aiTitle"] as? String ?? known.ai
            guard let type = row["type"] as? String, ["user", "assistant", "attachment"].contains(type),
                  row["isSidechain"] as? Bool != true, let at = time(row), let uuid = row["uuid"] as? String else { continue }
            known.folder = row["cwd"] as? String ?? known.folder
            known.entrypoint = row["entrypoint"] as? String ?? known.entrypoint
            known.lastRow = max(known.lastRow ?? at, at)
            var position = 0
            func add(_ kind: EventKind) {
                events.append(SessionEvent(key: key, at: at, kind: kind, source: "\(uuid)#\(position)"))
                position += 1
            }
            var question: String?
            let kinds: [EventKind]
            switch type {
            case "user": kinds = Self.fromUser(row, &known)
            case "assistant": kinds = Self.fromAssistant(row, &known, &question)
            default: known.box = nil; kinds = [.turnStarted(byUser: true)]
            }
            kinds.forEach(add)
            if let question { asked.append(Asked(at: at, text: question)) }
        }
        memory[id] = known
        guard !known.scripted, !known.folder.isEmpty else { return }
        batch.sessions.append(SessionInfo(key: key, title: known.title, folder: known.folder, inTerminal: known.inTerminal))
        batch.events += events
        if !asked.isEmpty { batch.questions[key] = asked }
    }

    /// Keeps only what the events need, dropping tool output, file contents and pictures.
    private static func slim(_ row: [String: Any]) -> [String: Any]? {
        let type = row["type"] as? String
        if type == "attachment" { return typedMidTurn(row) ? row.filter { ["type", "uuid", "timestamp", "sessionId"].contains($0.key) } : nil }
        guard type == "user" || type == "assistant" else {
            return row["customTitle"] != nil || row["agentName"] != nil || row["aiTitle"] != nil
                ? row.filter { ["customTitle", "agentName", "aiTitle", "sessionId"].contains($0.key) } : nil
        }
        var row = row
        row["toolUseResult"] = nil
        guard var message = row["message"] as? [String: Any], let blocks = message["content"] as? [[String: Any]] else { return row }
        message["content"] = blocks.compactMap { block -> [String: Any]? in
            var block = block
            switch block["type"] as? String {
            case "tool_result": block["content"] = nil
            case "tool_use": if !Self.asks(block["name"] as? String ?? "") { block["input"] = nil }
            case "text": break
            default: return nil
            }
            return block
        }
        row["message"] = message
        return row
    }

    /// What you type while the agent works is logged like this, once it has been passed on.
    private static func typedMidTurn(_ row: [String: Any]) -> Bool {
        guard let queued = row["attachment"] as? [String: Any], queued["type"] as? String == "queued_command" else { return false }
        return (queued["origin"] as? [String: Any])?["kind"] as? String == "human"
    }

    private static func asks(_ name: String) -> Bool { name == "AskUserQuestion" || name.hasSuffix("ccd_turn__wrap_up") }

    private static func fromUser(_ row: [String: Any], _ known: inout Memory) -> [EventKind] {
        let content = (row["message"] as? [String: Any])?["content"]
        let blocks = content as? [[String: Any]] ?? []
        let results = blocks.filter { $0["type"] as? String == "tool_result" }
        if !results.isEmpty {
            // A result whose call we never saw may answer a question asked before this read began.
            return results.compactMap { $0["tool_use_id"] as? String }
                .filter { known.pending.removeValue(forKey: $0) ?? true }.map { .askClosed(id: $0) }
        }
        let text = content as? String ?? blocks.lazy.compactMap { $0["text"] as? String }.first ?? ""
        if text.hasPrefix("[Request interrupted") { return [.turnEnded(asks: nil)] }
        if row["isMeta"] as? Bool == true || row["isCompactSummary"] as? Bool == true { return [] }
        let origin = (row["origin"] as? [String: Any])?["kind"] as? String
        if origin == nil, ["<command-name>", "<local-command", "<system-reminder>", "<bash-"].contains(where: text.hasPrefix) { return [] }
        known.box = nil
        return [.turnStarted(byUser: origin == nil || origin == "human")]
    }

    private static func fromAssistant(_ row: [String: Any], _ known: inout Memory, _ question: inout String?) -> [EventKind] {
        if row["isApiErrorMessage"] as? Bool == true { return [.turnEnded(asks: nil)] }
        let message = row["message"] as? [String: Any] ?? [:]
        let blocks = message["content"] as? [[String: Any]] ?? []
        var kinds: [EventKind] = []
        for block in blocks where block["type"] as? String == "tool_use" {
            guard let name = block["name"] as? String, let id = block["id"] as? String else { continue }
            let input = block["input"] as? [String: Any] ?? [:]
            let ask: AskKind? = name == "AskUserQuestion" ? .question : name == "ExitPlanMode" ? .plan : nil
            known.pending[id] = ask != nil
            if let ask {
                kinds.append(.askOpened(ask, id: id))
                let asked = (input["questions"] as? [[String: Any]] ?? []).compactMap { $0["question"] as? String }
                question = ask == .plan ? "Approve the plan?" : asked.joined(separator: " ")
            } else if name.hasSuffix("ccd_turn__wrap_up") {
                known.box = (input["ask"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            } else if let kind = step(name) {
                kinds.append(.step(kind))
            }
        }
        guard message["stop_reason"] as? String == "end_turn" else { return kinds }
        let text = blocks.compactMap { $0["text"] as? String }.joined(separator: "\n")
        guard !text.isEmpty else { return kinds }   // thinking comes first, in a row of its own
        if let box = known.box {
            question = box
            kinds.append(.turnEnded(asks: .box))
        } else if endsWithQuestion(text) {
            question = questionLine(text)
            kinds.append(.turnEnded(asks: .endedWithQuestion))
        } else {
            kinds.append(.turnEnded(asks: nil))
        }
        known.box = nil
        return kinds
    }

    private static func step(_ name: String) -> StepKind? {
        switch name {
        case "Read", "Grep", "Glob", "Skill", "ToolSearch": .read
        case "Edit", "Write", "NotebookEdit": .edit
        case "Bash", "Monitor": .run
        case "WebFetch", "WebSearch": .app
        default: name.hasPrefix("mcp__") && !name.hasPrefix("mcp__ccd_") ? .app : nil
        }
    }

    // MARK: Helpers

    /// A helper's cursor is 0 while it runs, and its file's size once it has ended.
    private func readHelpers(of session: URL, since: Date, cursors: [String: Int64], now: Date, into batch: inout Batch) {
        let key = SessionKey(tool: .claude, id: session.lastPathComponent)
        let wanted: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey]
        guard let walk = FileManager.default.enumerator(at: session.appendingPathComponent("subagents"), includingPropertiesForKeys: Array(wanted)) else { return }
        for case let file as URL in walk where file.pathExtension == "jsonl" && file.lastPathComponent.hasPrefix("agent-") {
            guard let values = try? file.resourceValues(forKeys: wanted), let changed = values.contentModificationDate,
                  let size = values.fileSize.map(Int64.init), changed >= since else { continue }
            let cursor = cursors[file.path]
            if cursor == size, size > 0 { continue }
            let id = file.deletingPathExtension().lastPathComponent
            if cursor == nil {
                guard let start = Self.firstTime(file) else { continue }
                batch.events.append(SessionEvent(key: key, at: start, kind: .helperStarted(id: id), source: "\(id)#start"))
                batch.cursors[file.path] = 0
            }
            guard Self.saysFinished(file) || now.timeIntervalSince(changed) > 30 * 60 else { continue }
            let last = (try? LogTail.lastTime(file)) ?? changed
            batch.events.append(SessionEvent(key: key, at: last, kind: .helperEnded(id: id), source: "\(id)#end"))
            batch.cursors[file.path] = size
        }
    }

    private static func firstTime(_ file: URL) -> Date? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        var data = Data()
        while data.count < 8 << 20, let more = try? handle.read(upToCount: 1 << 16), !more.isEmpty {
            data.append(more)
            guard let end = data.firstIndex(of: UInt8(ascii: "\n")) else { continue }
            guard let row = try? JSONSerialization.jsonObject(with: data[..<end]) as? [String: Any] else { return nil }
            if let at = time(row) { return at }
            data = Data(data[(end + 1)...])
        }
        return nil
    }

    private static func saysFinished(_ file: URL) -> Bool {
        let meta = file.deletingPathExtension().appendingPathExtension("meta.json")
        guard let data = try? Data(contentsOf: meta),
              let fields = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        return fields["finished"] as? Bool == true
    }

    // MARK: Is it still running?

    private func addLiveness(to batch: inout Batch) {
        guard let entries = try? FileManager.default.contentsOfDirectory(at: live, includingPropertiesForKeys: nil) else { return }
        var status: [String: (idle: Bool, updated: Date)] = [:]
        for entry in entries where entry.pathExtension == "json" {
            guard let data = try? Data(contentsOf: entry), let fields = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let id = fields["sessionId"] as? String, let pid = fields["pid"] as? Int32, let began = startedAt(pid) else { continue }
            let written = (fields["statusUpdatedAt"] as? Double).map { Date(timeIntervalSince1970: $0 / 1000) }
            // Left behind by a process that is gone: this number now belongs to another program.
            if let written, began > written.addingTimeInterval(2) { continue }
            let updated = written ?? .distantPast
            status[id] = (fields["status"] as? String == "idle", updated)
        }
        for (id, known) in memory where !known.scripted {
            guard let last = known.lastRow else { continue }
            let key = SessionKey(tool: .claude, id: id)
            if let now = status[id] {
                batch.alive[key] = !(now.idle && now.updated >= last)
                memory[id]?.closedAt = nil
            } else {
                batch.alive[key] = false
                // The desktop app stops idle sessions by itself, so only a terminal one has really been closed.
                if known.inTerminal, known.closedAt != last {
                    batch.events.append(SessionEvent(key: key, at: last, kind: .closed, source: "closed@\(last.timeIntervalSince1970)"))
                    memory[id]?.closedAt = last
                }
            }
        }
    }
}

/// When a running process began; nil if there's none with this number.
public func processStart(_ pid: Int32) -> Date? {
    var info = proc_bsdinfo()
    let size = Int32(MemoryLayout<proc_bsdinfo>.size)
    guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
    return Date(timeIntervalSince1970: Double(info.pbi_start_tvsec) + Double(info.pbi_start_tvusec) / 1_000_000)
}
