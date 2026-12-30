import Foundation

public final class CodexReader: SessionReader {
    public let tool = Tool.codex
    public var roots: [URL] { [root] }

    private let root: URL
    private let zstd: URL?

    private struct Thread {
        let id: String, title: String, folder: String, log: URL
        let archived: Date?, created: Date, updated: Date
        let scripted: Bool, inTerminal: Bool
    }

    /// Questions waiting for your next turn, by thread.
    private var waiting: [String: Set<String>] = [:]
    /// Threads whose latest turn is still going.
    private var busy: [String: Bool] = [:]
    private var closed: [String: Date] = [:]
    private var details: [String: Details] = [:]

    /// macOS has no zstd of its own. Homebrew's place depends on the kind of Mac.
    public static func zstd(in places: [URL] = ["/opt/homebrew/bin/zstd", "/usr/local/bin/zstd", "/opt/local/bin/zstd"].map(URL.init(fileURLWithPath:))) -> URL? {
        places.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    public init(home: URL, zstd: URL? = CodexReader.zstd()) {
        root = home.appendingPathComponent(".codex")
        self.zstd = zstd
    }

    public func read(since: Date, cursors: [String: Int64], now: Date) throws -> Batch {
        let db = try SQLite(try newestDatabase(), readOnly: true)
        let threads = try Dictionary(self.threads(db).map { ($0.id, $0) }) { $1 }
        var parents: [String: String] = [:]
        for row in try db.run("SELECT child_thread_id, parent_thread_id FROM thread_spawn_edges") {
            if let child = row[0].text { parents[child] = row[1].text }
        }

        var batch = Batch()
        for thread in threads.values.sorted(by: { ($0.created, $0.id) < ($1.created, $1.id) }) {
            guard max(thread.updated, modified(thread.log) ?? .distantPast) >= since else { continue }
            var top = thread.id, steps = 0
            while let parent = parents[top], steps < 20 { top = parent; steps += 1 }
            guard let owner = threads[top], !owner.scripted else { continue }
            if top == thread.id {
                readSession(thread, since: since, cursors: cursors, now: now, into: &batch)
            } else {
                readHelper(thread, of: SessionKey(tool: .codex, id: top), since: since, cursors: cursors, now: now, into: &batch)
            }
        }
        return batch
    }

    // MARK: The database

    private func newestDatabase() throws -> URL {
        let names = try FileManager.default.contentsOfDirectory(atPath: root.path)
        let versions = names.compactMap { name -> Int? in
            guard name.hasPrefix("state_"), name.hasSuffix(".sqlite") else { return nil }
            return Int(name.dropFirst(6).dropLast(7))
        }
        guard let newest = versions.max() else { throw CocoaError(.fileNoSuchFile) }
        return root.appendingPathComponent("state_\(newest).sqlite")
    }

    private func threads(_ db: SQLite) throws -> [Thread] {
        try db.run("""
            SELECT id, name, title, cwd, rollout_path, archived, archived_at, originator, source, created_at_ms, updated_at_ms FROM threads
            """).compactMap { row in
            guard let id = row[0].text, let log = row[4].text else { return nil }
            let folder = row[3].text ?? ""
            let names = [row[1].text, row[2].text, URL(fileURLWithPath: folder).lastPathComponent]
            let title = names.lazy.compactMap { $0?.split(separator: "\n").first }.first ?? ""
            let ms: (SQLValue) -> Date? = { $0.real.map { Date(timeIntervalSince1970: $0 / 1000) } }
            let updated = ms(row[10]) ?? .distantPast
            return Thread(id: id, title: String(title.prefix(80)), folder: folder, log: URL(fileURLWithPath: log),
                          archived: row[5].int == 1 ? row[6].real.map { Date(timeIntervalSince1970: $0) } ?? updated : nil,
                          created: ms(row[9]) ?? updated, updated: updated,
                          scripted: row[7].text == "codex_exec" || row[8].text == "exec", inTerminal: row[8].text == "cli")
        }
    }

    // MARK: Logs

    /// Nil when the log can't be read; empty when there is nothing new.
    private func rows(_ log: URL, since: Date, cursors: [String: Int64], into batch: inout Batch) -> [[String: Any]]? {
        if FileManager.default.fileExists(atPath: log.path) {
            guard let read = try? LogTail.rows(log, from: cursors[log.path], since: since, slim: Self.slim) else { return nil }
            batch.cursors[log.path] = read.cursor
            return read.rows
        }
        // Codex compresses a log once the thread goes quiet, and it doesn't change after that.
        let packed = log.appendingPathExtension("zst")
        guard let size = (try? packed.resourceValues(forKeys: [.fileSizeKey]))?.fileSize.map(Int64.init) else { return nil }
        if cursors[packed.path] == size { return [] }
        batch.cursors[packed.path] = size
        return unpack(packed).map { LogTail.parse($0) { row in (time(row) ?? .distantPast) >= since ? Self.slim(row) : nil } }
    }

    /// Drops command output and everything else the events don't need.
    private static func slim(_ row: [String: Any]) -> [String: Any]? {
        guard let payload = row["payload"] as? [String: Any] else { return nil }
        let kept: [String: Any]
        switch payload["type"] as? String {
        case "task_started", "task_complete", "turn_aborted", "function_call": kept = payload
        case "item_completed":
            let item = payload["item"] as? [String: Any] ?? [:]
            kept = ["type": "item_completed", "item": item.filter { $0.key == "id" || $0.key == "type" }]
        default: return nil
        }
        return ["timestamp": row["timestamp"] ?? "", "type": row["type"] ?? "", "payload": kept]
    }

    private func unpack(_ file: URL) -> Data? {
        guard let zstd else { return nil }
        let process = Process(), output = Pipe()
        process.executableURL = zstd
        process.arguments = ["-dcq", "--", file.path]
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        let data = (try? output.fileHandleForReading.readToEnd()) ?? Data()
        process.waitUntilExit()
        return process.terminationStatus == 0 ? data : nil
    }

    private func readSession(_ thread: Thread, since: Date, cursors: [String: Int64], now: Date, into batch: inout Batch) {
        let key = SessionKey(tool: .codex, id: thread.id)
        let fresh = cursors[thread.log.path] == nil && cursors[thread.log.path + ".zst"] == nil
        batch.sessions.append(SessionInfo(key: key, title: thread.title, folder: thread.folder, inTerminal: thread.inTerminal))
        if fresh { waiting[thread.id] = nil; busy[thread.id] = nil; details[thread.id] = nil }
        if let rows = rows(thread.log, since: since, cursors: cursors, into: &batch) {
            for row in rows {
                var question: String?
                if let plan = Self.plan(row["payload"] as? [String: Any]) {
                    batch.progress[key] = TaskCount(done: plan.filter { $0["status"] as? String == "completed" }.count, total: plan.count)
                    details[thread.id, default: Details()].step = plan.first { $0["status"] as? String == "in_progress" }?["step"] as? String
                    details[thread.id]?.next = plan.first { $0["status"] as? String == "pending" }?["step"] as? String
                }
                switch (row["payload"] as? [String: Any])?["type"] as? String {
                case "task_started": busy[thread.id] = true; details[thread.id]?.latest = nil
                case "task_complete", "turn_aborted":
                    busy[thread.id] = false
                    details[thread.id, default: Details()].latest = ((row["payload"] as? [String: Any])?["last_agent_message"] as? String).flatMap(firstLine)
                default: break
                }
                guard let at = time(row), let payload = row["payload"] as? [String: Any],
                      let found = event(row["type"] as? String, payload, thread: thread.id, question: &question) else { continue }
                if let question { batch.questions[key, default: []].append(Asked(at: at, text: question)) }
                batch.events.append(SessionEvent(key: key, at: at, kind: found.kind, source: found.source))
            }
            batch.details[key] = details[thread.id]
        } else {
            batch.events.append(SessionEvent(key: key, at: thread.updated, kind: .turnEnded(asks: nil), source: "updated"))
        }
        // One command can take an hour. The log still grows meanwhile, so silence here means that it is over.
        if busy[thread.id] == true, !silent(thread, now) { batch.alive[key] = true }
        if let archived = thread.archived, fresh || closed[thread.id] != archived {
            closed[thread.id] = archived
            batch.events.append(SessionEvent(key: key, at: archived, kind: .closed, source: "archived"))
        }
    }

    private func silent(_ thread: Thread, _ now: Date) -> Bool {
        now.timeIntervalSince(max(thread.updated, modified(thread.log) ?? .distantPast)) > 30 * 60
    }

    private static func plan(_ payload: [String: Any]?) -> [[String: Any]]? {
        guard payload?["type"] as? String == "function_call", payload?["name"] as? String == "update_plan", let text = payload?["arguments"] as? String,
              let arguments = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any], let plan = arguments["plan"] as? [[String: Any]] else { return nil }
        return plan
    }

    private func event(_ type: String?, _ payload: [String: Any], thread: String, question: inout String?) -> (kind: EventKind, source: String)? {
        let turn = payload["turn_id"] as? String ?? ""
        switch (type, payload["type"] as? String) {
        case ("event_msg", "task_started"):
            waiting[thread] = nil
            return (.turnStarted(byUser: true), "\(turn)#start")
        case ("event_msg", "turn_aborted"):
            waiting[thread] = nil
            return (.turnEnded(asks: nil), "\(turn)#end")
        case ("event_msg", "task_complete"):
            // You answer a Codex question in your next turn, so it outlives the turn that asked.
            if waiting[thread]?.isEmpty == false { return (.turnPaused, "\(turn)#end") }
            let text = payload["last_agent_message"] as? String ?? ""
            guard endsWithQuestion(text) else { return (.turnEnded(asks: nil), "\(turn)#end") }
            question = questionLine(text)
            return (.turnEnded(asks: .endedWithQuestion), "\(turn)#end")
        case ("event_msg", "item_completed"):
            guard let item = payload["item"] as? [String: Any], let id = item["id"] as? String else { return nil }
            let kind: StepKind
            switch item["type"] as? String {
            case "CommandExecution": kind = .run
            case "FileChange": kind = .edit
            case "McpToolCall", "Extension": kind = .app
            case "ImageView": kind = .read
            default: return nil
            }
            return (.step(kind), id)
        case ("response_item", "function_call"):
            guard payload["name"] as? String == "request_user_input_async", let id = payload["call_id"] as? String else { return nil }
            waiting[thread, default: []].insert(id)
            let arguments = (payload["arguments"] as? String).flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
            question = (arguments?["questions"] as? [[String: Any]] ?? []).compactMap { $0["title"] as? String }.joined(separator: " ")
            return (.askOpened(.question, id: id), id)
        default:
            return nil
        }
    }

    private func readHelper(_ thread: Thread, of key: SessionKey, since: Date, cursors: [String: Int64], now: Date, into batch: inout Batch) {
        let fresh = cursors[thread.log.path] == nil && cursors[thread.log.path + ".zst"] == nil
        if fresh {
            batch.events.append(SessionEvent(key: key, at: thread.created, kind: .helperStarted(id: thread.id), source: "\(thread.id)#start"))
            busy[thread.id] = true
        }
        var ended: Date?
        for row in rows(thread.log, since: since, cursors: cursors, into: &batch) ?? [] {
            guard row["type"] as? String == "event_msg", let at = time(row) else { continue }
            switch (row["payload"] as? [String: Any])?["type"] as? String {
            case "task_started": busy[thread.id] = true; ended = nil
            case "task_complete", "turn_aborted": busy[thread.id] = false; ended = at
            default: break
            }
        }
        if ended == nil, busy[thread.id] == true, silent(thread, now) {
            busy[thread.id] = false
            ended = thread.updated
        }
        if let ended {
            batch.events.append(SessionEvent(key: key, at: ended, kind: .helperEnded(id: thread.id), source: "\(thread.id)#end"))
        }
    }
}
