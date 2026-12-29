import Foundation

public final class AntigravityReader: SessionReader {
    public let tool = Tool.antigravity
    public var roots: [URL] { [root] }
    private let root: URL

    /// The turn being read, kept because its end only shows once something follows it.
    private struct Turn {
        var last: (idx: Int64, at: Date, text: String?)?
        var first: Date?
        var open = false
    }
    private var turns: [String: Turn] = [:]

    public init(home: URL) { root = home.appendingPathComponent(".gemini/antigravity") }

    public func read(since: Date, cursors: [String: Int64], now: Date) throws -> Batch {
        struct Conversation { let id: String, title: String, folder: String, parent: String?, idle: Bool }
        let db = try SQLite(root.appendingPathComponent("conversation_summaries.db"), readOnly: true)
        let all = try db.run("SELECT conversation_id, title, workspace_uris, parent_conversation_id, not_fully_idle, killed FROM conversation_summaries").compactMap { row in
            row[0].text.map {
                Conversation(id: $0, title: row[1].text ?? "", folder: Self.folder(row[2].text ?? ""),
                             parent: row[3].text.flatMap { $0.isEmpty ? nil : $0 }, idle: row[4].int != 1 || row[5].int == 1)
            }
        }
        let parents = Dictionary(all.compactMap { c in c.parent.map { (c.id, $0) } }) { $1 }

        var batch = Batch(), readable = false, failure: Error?
        for one in all {
            let file = root.appendingPathComponent("conversations/\(one.id).db")
            let changed = [file.path, file.path + "-wal"].compactMap { modified(URL(fileURLWithPath: $0)) }.max()
            guard let changed, changed >= since else { continue }
            var top = one.id, steps = 0
            while let parent = parents[top], steps < 20 { top = parent; steps += 1 }

            // It says itself that it is busy, but a crash can leave that behind.
            if !one.idle, now.timeIntervalSince(changed) < 2 * 3600 { batch.alive[SessionKey(tool: .antigravity, id: top)] = true }
            let before = turns[one.id]
            // One that was only just created may be empty still, and shouldn't hide the others.
            let read: (events: [Found], asked: [Asked], cursor: Int64?)
            do {
                read = try readSteps(file, id: one.id, idle: one.idle, since: since, cursor: cursors[file.path])
                readable = true
            } catch { failure = error; continue }
            if let cursor = read.cursor { batch.cursors[file.path] = cursor }
            if top == one.id {
                let key = SessionKey(tool: .antigravity, id: one.id)
                let title = [one.title, URL(fileURLWithPath: one.folder).lastPathComponent].first { !$0.isEmpty && $0 != "/" } ?? "Antigravity"
                batch.sessions.append(SessionInfo(key: key, title: title, folder: one.folder, inTerminal: false))
                batch.events += read.events.map { SessionEvent(key: key, at: $0.at, kind: $0.kind, source: $0.source) }
                if !read.asked.isEmpty { batch.questions[key] = read.asked }
            } else {
                let key = SessionKey(tool: .antigravity, id: top), turn = turns[one.id]
                if cursors[file.path] == nil || before?.first == nil, let first = turn?.first {
                    batch.events.append(SessionEvent(key: key, at: first, kind: .helperStarted(id: one.id), source: "\(one.id)#start"))
                }
                if let end = read.events.last, case .turnEnded = end.kind {
                    batch.events.append(SessionEvent(key: key, at: end.at, kind: .helperEnded(id: one.id), source: "\(one.id)#end"))
                }
            }
        }
        if let failure, !readable { throw failure }
        return batch
    }

    private typealias Found = (at: Date, kind: EventKind, source: String)

    private func readSteps(_ file: URL, id: String, idle: Bool, since: Date, cursor: Int64?) throws -> (events: [Found], asked: [Asked], cursor: Int64?) {
        let db = try SQLite(file, readOnly: true)
        var turn = cursor == nil ? Turn() : turns[id] ?? Turn()
        var events: [Found] = []
        var asked: [Asked] = []
        var cursor = cursor, contiguous = true

        func endTurn() {
            guard turn.open, let last = turn.last else { return }
            let asks = last.text.map(endsWithQuestion) == true
            if asks { asked.append(Asked(at: last.at, text: questionLine(last.text ?? ""))) }
            events.append((last.at, .turnEnded(asks: asks ? .endedWithQuestion : nil), "\(last.idx)#end"))
            turn.open = false
        }

        for row in try db.run("SELECT idx, step_type, status, metadata, CASE step_type WHEN 15 THEN step_payload END FROM steps WHERE idx > ? ORDER BY idx", [.int(cursor ?? -1)]) {
            guard let idx = row[0].int, let type = row[1].int else { continue }
            if [1, 2, 8, 9].contains(row[2].int) { contiguous = false }
            if contiguous { cursor = idx }
            guard [14, 15, 132].contains(type), let meta = row[3].blob.flatMap({ Proto.fields($0, maxDepth: 2) }),
                  let seconds = meta.int(1, 1), seconds < 1 << 40 else { continue }
            let at = Date(timeIntervalSince1970: Double(seconds))
            guard at >= since else { continue }
            if turn.first == nil { turn.first = at }
            switch type {
            case 14:
                endTurn()
                events.append((at, .turnStarted(byUser: true), "\(idx)"))
                turn.last = (idx, at, nil)
            case 132:
                if let kind = meta.text(4, 2).flatMap(Self.step) { events.append((at, .step(kind), "\(idx)")) }
                turn.last = (idx, at, nil)
            default:
                // Field 3 looks like the agent's private reasoning, so it is never read.
                let payload = row[4].blob.flatMap { Proto.fields($0, maxDepth: 2) }
                turn.last = (idx, at, payload?.text(20, 1) ?? payload?.text(20, 8))
            }
            turn.open = true
        }
        if idle { endTurn() }
        turns[id] = turn
        return (events, asked, cursor)
    }

    private static func step(_ name: String) -> StepKind? {
        switch name {
        case "run_command": .run
        case "read_file", "read_resource", "list_resources": .read
        case "write_file", "edit_file": .edit
        case "call_mcp_tool", "webview_browser", "search_web": .app
        default: nil
        }
    }

    private static func folder(_ uris: String) -> String {
        let list = (try? JSONSerialization.jsonObject(with: Data(uris.utf8))) as? [String] ?? [uris]
        return list.first.flatMap(URL.init(string:)).flatMap { $0.isFileURL ? $0.path : nil } ?? ""
    }
}
