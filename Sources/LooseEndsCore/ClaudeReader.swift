import Foundation

public final class ClaudeReader: SessionReader {
    public let tool = Tool.claude
    public var roots: [URL] { [projects, live] }

    private let projects: URL
    private let live: URL
    private let records: URL
    private let startedAt: (Int32) -> Date?

    private struct Task { var name: String?, status = "pending" }
    /// What has to be remembered between reads of one session's log.
    private struct Memory {
        var custom: String?, agent: String?, ai: String?
        var folder = ""
        var entrypoint = ""
        var pending: [String: Bool] = [:]   // tool calls with no result yet; true if it's a question for you
        var box: String?
        var lastRow: Date?
        var closedAt: Date?
        var helping = false   // at least one helper is still at work
        var prompting: Bool?   // a permission prompt is up; nil until the status file has been looked at
        var tasks: [Int: Task] = [:]   // the agent's task list, by number
        var made = 0
        var plan: [Task] = []   // the desktop app's list for the current turn
        /// The list that counts now, in order.
        var list: [Task] { plan.isEmpty ? tasks.sorted { $0.key < $1.key }.map(\.value) : plan }
        var progress: TaskCount { TaskCount(done: list.filter { $0.status == "completed" }.count, total: list.count) }
        var latest: String?, recap: String?
        var branch: String?, model: String?
        var inProject = false, cloud: String?   // it does a Claude project's work, and what the cloud calls it
        var sought = false   // that name was looked for in the app's records
        var helpers: [String] = []   // what the running ones were asked to do
        var commands: [String: Date] = [:]   // left running in the background, and since when
        var servers: Set<String> = []   // tool calls that start something meant to go on running
        var details: Details {
            var all = Details()
            all.step = list.first { $0.status == "in_progress" }?.name; all.next = list.first { $0.status == "pending" }?.name
            all.latest = latest; all.branch = branch; all.model = model
            all.inProject = inProject; all.cloud = cloud
            all.parts = helpers.map { Line(name: "Helper", text: $0) }
            return all
        }
        var title: String { custom ?? agent ?? ai ?? URL(fileURLWithPath: folder).lastPathComponent }
        var scripted: Bool { entrypoint.hasPrefix("sdk") }
        var inTerminal: Bool { entrypoint == "cli" }
    }
    private var memory: [String: Memory] = [:]
    /// When every project folder was last looked through, and which of them hold a session of late.
    private var walked: Date?
    private var current: Set<String> = []

    public init(home: URL, startedAt: @escaping (Int32) -> Date? = processStart) {
        projects = home.appendingPathComponent(".claude/projects")
        live = home.appendingPathComponent(".claude/sessions")
        records = home.appendingPathComponent("Library/Application Support/Claude/claude-code-sessions")
        self.startedAt = startedAt
    }

    public func read(since: Date, cursors: [String: Int64], now: Date) throws -> Batch {
        try read(since: since, cursors: cursors, now: now, changed: nil)
    }

    /// There can be thousands of project folders. After a change only the ones it happened in are looked through, and
    /// otherwise the ones in use, with all of them once a minute in case macOS didn't mention something.
    public func read(since: Date, cursors: [String: Int64], now: Date, changed: [URL]?) throws -> Batch {
        var batch = Batch()
        let files = FileManager.default, places = changed?.map { ($0.path + "/").replacingOccurrences(of: "//", with: "/") }
        let named = places.map { Set($0.filter { $0.hasPrefix(projects.path + "/") }.compactMap { $0.dropFirst(projects.path.count + 1).split(separator: "/").first.map(String.init) }) }
        let due = cursors.isEmpty || walked.map { abs(now.timeIntervalSince($0)) >= 60 } ?? true
        let all = places?.contains(projects.path + "/") ?? due
        let folders = try all ? files.contentsOfDirectory(at: projects, includingPropertiesForKeys: nil) : (named ?? current).sorted().map { projects.appendingPathComponent($0) }
        if all { walked = now; current = [] }
        func touched(_ folder: URL) -> Bool { all || places?.contains { $0.hasPrefix(folder.path + "/") } ?? true }
        for project in folders {
            let entries = (try? files.contentsOfDirectory(at: project, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
            for file in entries where file.pathExtension == "jsonl" {
                guard let changed = modified(file), changed >= since else { continue }
                current.insert(project.lastPathComponent)
                try? readSession(file, since: since, cursor: cursors[file.path], into: &batch)
            }
            for folder in entries where folder.pathExtension.isEmpty {
                guard let known = memory[folder.lastPathComponent], !known.scripted, touched(folder) else { continue }
                readHelpers(of: folder, since: since, cursors: cursors, now: now, into: &batch)
            }
        }
        addLiveness(to: &batch, now: now)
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
        if cursor == nil { known.pending = [:]; known.box = nil; known.closedAt = nil; known.tasks = [:]; known.made = 0; known.plan = []; known.latest = nil; known.recap = nil; known.commands = [:]; known.servers = [] }
        var events: [SessionEvent] = []
        var asked: [Asked] = []
        for row in read.rows {
            if let owner = row["sessionId"] as? String, owner != id { continue }   // copied from the session it was forked from
            known.custom = row["customTitle"] as? String ?? known.custom
            known.agent = row["agentName"] as? String ?? known.agent
            known.ai = row["aiTitle"] as? String ?? known.ai
            if let ended = row["ended"] as? String, known.commands.removeValue(forKey: ended) != nil, let at = time(row) { events.append(Self.commandEnded(ended, key, at)) }
            guard let type = row["type"] as? String, ["user", "assistant", "attachment"].contains(type),
                  row["isSidechain"] as? Bool != true, let at = time(row), let uuid = row["uuid"] as? String else { continue }
            known.folder = row["cwd"] as? String ?? known.folder
            known.entrypoint = row["entrypoint"] as? String ?? known.entrypoint
            known.branch = row["gitBranch"] as? String ?? known.branch
            known.inProject = row["projectsSession"] as? Bool ?? known.inProject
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
            default: known.box = nil; known.recap = nil; kinds = [.turnStarted(byUser: true)]
            }
            kinds.forEach(add)
            if let question { asked.append(Asked(at: at, text: question)) }
        }
        memory[id] = known
        guard !known.scripted, !known.folder.isEmpty else { return }
        batch.sessions.append(SessionInfo(key: key, title: known.title, folder: known.folder, inTerminal: known.inTerminal))
        batch.events += events
        if !asked.isEmpty { batch.questions[key] = asked }
        batch.progress[key] = known.progress
        batch.details[key] = known.details
    }

    /// Keeps only what the events need, dropping tool output, file contents and pictures.
    private static func slim(_ row: [String: Any]) -> [String: Any]? {
        let type = row["type"] as? String
        if type == "attachment" { return typedMidTurn(row) ? row.filter { ["type", "uuid", "timestamp", "sessionId"].contains($0.key) } : nil }
        if type == "queue-operation" {
            guard let ended = endedCommand(row["content"] as? String) else { return nil }
            return row.filter { ["type", "timestamp", "sessionId"].contains($0.key) }.merging(["ended": ended]) { $1 }
        }
        guard type == "user" || type == "assistant" else {
            return row["customTitle"] != nil || row["agentName"] != nil || row["aiTitle"] != nil
                ? row.filter { ["customTitle", "agentName", "aiTitle", "sessionId"].contains($0.key) } : nil
        }
        var row = row; let all = row["toolUseResult"]
        row["toolUseResult"] = nil; row["command"] = (all as? [String: Any])?["backgroundTaskId"]
        guard var message = row["message"] as? [String: Any], let blocks = message["content"] as? [[String: Any]] else { return row }
        message["content"] = blocks.compactMap { block -> [String: Any]? in
            var block = block
            switch block["type"] as? String {
            case "tool_result": block["content"] = nil
            case "tool_use":
                if block["name"] as? String == "Bash" { block["serves"] = serves((block["input"] as? [String: Any])?["command"] as? String ?? "") }
                if !Self.reads(block["name"] as? String ?? "") { block["input"] = (block["input"] as? [String: Any])?.filter { Self.telling.contains($0.key) } }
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

    /// What says in a few words what a tool was used for. Not the command, which may hold a password.
    private static let telling: Set = ["description", "file_path", "notebook_path", "query", "url", "skill", "subject", "task_id"]
    private static func use(_ name: String, _ input: [String: Any]) -> String? {
        func word(_ key: String) -> String? { (input[key] as? String).flatMap(firstLine) }
        func file() -> String? { (input["file_path"] ?? input["notebook_path"]).flatMap { $0 as? String }.map { URL(fileURLWithPath: $0).lastPathComponent } }
        return switch name {
        case "Bash", "Monitor": word("description")
        case "Read": file().map { "Read \($0)" }
        case "Edit", "NotebookEdit": file().map { "Edit \($0)" }
        case "Write": file().map { "Write \($0)" }
        case "WebSearch": word("query").map { "Search the web for \($0)" }
        case "WebFetch": (input["url"] as? String).flatMap { URL(string: $0)?.host }.map { "Read \($0)" }
        case "Skill": word("skill").map { "Use the skill \($0)" }
        case "Agent": word("description").map { "Start a helper: \($0)" }
        default: nil
        }
    }

    /// The tools whose input matters here.
    private static func reads(_ name: String) -> Bool {
        ["AskUserQuestion", "TaskUpdate", "TodoWrite"].contains(name) || name.hasSuffix("ccd_turn__wrap_up") || name.hasSuffix("ccd_turn__update_plan")
    }

    private static func fromUser(_ row: [String: Any], _ known: inout Memory) -> [EventKind] {
        let content = (row["message"] as? [String: Any])?["content"]
        let blocks = content as? [[String: Any]] ?? []
        let results = blocks.filter { $0["type"] as? String == "tool_result" }
        if !results.isEmpty {
            let calls = results.compactMap { $0["tool_use_id"] as? String }, served = calls.contains { known.servers.remove($0) != nil }
            if let command = row["command"] as? String, !served, let at = time(row) { known.commands[command] = at }
            let started = (row["command"] as? String).flatMap { served ? nil : EventKind.commandStarted(id: $0) }
            // A result whose call we never saw may answer a question asked before this read began.
            return calls.filter { known.pending.removeValue(forKey: $0) ?? true }.map { .askClosed(id: $0) } + (started.map { [$0] } ?? [])
        }
        let text = content as? String ?? blocks.lazy.compactMap { $0["text"] as? String }.first ?? ""
        if text.hasPrefix("[Request interrupted") { return [.turnStopped] }
        if row["isMeta"] as? Bool == true || row["isCompactSummary"] as? Bool == true { return [] }
        let origin = (row["origin"] as? [String: Any])?["kind"] as? String
        if origin == nil, ["<command-name>", "<local-command", "<system-reminder>", "<bash-"].contains(where: text.hasPrefix) { return [] }
        known.box = nil; known.recap = nil; known.latest = nil
        known.plan = []
        return [.turnStarted(byUser: origin == nil || origin == "human")]
    }

    private static func fromAssistant(_ row: [String: Any], _ known: inout Memory, _ question: inout String?) -> [EventKind] {
        if row["isApiErrorMessage"] as? Bool == true { return [.turnStopped] }
        let message = row["message"] as? [String: Any] ?? [:]
        let blocks = message["content"] as? [[String: Any]] ?? []
        known.model = modelName(message["model"] as? String) ?? known.model
        var kinds: [EventKind] = []
        for block in blocks where block["type"] as? String == "tool_use" {
            guard let name = block["name"] as? String, let id = block["id"] as? String else { continue }
            let input = block["input"] as? [String: Any] ?? [:]
            let ask: AskKind? = name == "AskUserQuestion" ? .question : name == "ExitPlanMode" ? .plan : nil
            known.pending[id] = ask != nil
            if block["serves"] as? Bool == true { known.servers.insert(id) }
            if name == "TaskStop", let command = input["task_id"] as? String, known.commands.removeValue(forKey: command) != nil { kinds.append(.commandEnded(id: command)) }
            keepCount(name, input, &known)
            known.latest = use(name, input) ?? known.latest
            if let ask {
                kinds.append(.askOpened(ask, id: id))
                let asked = (input["questions"] as? [[String: Any]] ?? []).compactMap { $0["question"] as? String }
                question = ask == .plan ? "Approve the plan?" : asked.joined(separator: " ")
            } else if name.hasSuffix("ccd_turn__wrap_up") {
                known.box = (input["ask"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                known.recap = (input["recap"] as? String).flatMap(firstLine)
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
        known.latest = known.recap ?? firstLine(text) ?? known.latest
        known.box = nil; known.recap = nil
        return kinds
    }

    private static func keepCount(_ name: String, _ input: [String: Any], _ known: inout Memory) {
        switch name {
        case "TaskCreate":
            if known.tasks.values.allSatisfy({ $0.status == "completed" }) { known.tasks = [:] }   // the last list is done, so this starts another
            known.made += 1
            known.tasks[known.made] = Task(name: input["subject"] as? String)
        case "TaskUpdate":
            guard let id = (input["taskId"] as? String).flatMap({ Int($0) }) else { return }
            let status = input["status"] as? String
            if status == "deleted" { known.tasks[id] = nil } else if status != nil || known.tasks[id] != nil {
                var task = known.tasks[id] ?? Task()   // it may have been made before this read began
                task.status = status ?? task.status; task.name = input["subject"] as? String ?? task.name
                known.tasks[id] = task
            }
            known.made = max(known.made, id)
        case "TodoWrite":
            let todos = input["todos"] as? [[String: Any]] ?? []
            known.tasks = Dictionary(uniqueKeysWithValues: todos.enumerated().map { ($0, Self.task($1)) })
        case _ where name.hasSuffix("ccd_turn__wrap_up"):
            known.plan = []
        case _ where name.hasSuffix("ccd_turn__update_plan"):
            if let items = input["items"] as? [[String: Any]] { known.plan = items.map(Self.task) }
            if input["advance"] as? Bool == true {
                if let now = known.plan.firstIndex(where: { $0.status == "in_progress" }) { known.plan[now].status = "completed" }
                if let next = known.plan.firstIndex(where: { $0.status == "pending" }) { known.plan[next].status = "in_progress" }
            }
            for number in input["done"] as? [Int] ?? [] where known.plan.indices.contains(number - 1) { known.plan[number - 1].status = "completed" }
            if let start = input["start"] as? Int, known.plan.indices.contains(start - 1) { known.plan[start - 1].status = "in_progress" }
        default: break
        }
    }

    private static func task(_ item: [String: Any]) -> Task { Task(name: item["content"] as? String, status: item["status"] as? String ?? "pending") }

    private static func step(_ name: String) -> StepKind? {
        switch name {
        case "Read", "Grep", "Glob", "Skill", "ToolSearch": .read
        case "Edit", "Write", "NotebookEdit": .edit
        case "Bash", "Monitor": .run
        case "WebFetch", "WebSearch": .app
        default: name.hasPrefix("mcp__") && !name.hasPrefix("mcp__ccd_") ? .app : nil
        }
    }

    // MARK: Commands left running

    /// Longer than nearly any command takes. One that goes on is more likely a server that doesn't look like one.
    private static let longest: TimeInterval = 2 * 3600

    /// Something that runs until someone stops it. Waiting for that would mean that the session never looks finished.
    private static let server = try! NSRegularExpression(pattern: #"\b(serve|server|runserver|uvicorn|gunicorn|vite|nodemon|ngrok|caffeinate)\b|\b(flask|streamlit) run\b|\b(npm|pnpm|yarn|bun)( run)? (dev|start|preview|watch)\b|\bnext (dev|start)\b|--watch\b|\btail -[fF]\b"#, options: .caseInsensitive)
    private static func serves(_ command: String) -> Bool { server.firstMatch(in: command, range: NSRange(location: 0, length: command.utf16.count)) != nil }

    /// The log says so when one is over: a notice with its number and how it went. Other notices only say that something happened.
    private static func endedCommand(_ text: String?) -> String? {
        guard let text, text.hasPrefix("<task-notification>"), text.contains("<status>"),
              let from = text.range(of: "<task-id>"), let to = text.range(of: "</task-id>", range: from.upperBound..<text.endIndex) else { return nil }
        return String(text[from.upperBound..<to.lowerBound])
    }
    private static func commandEnded(_ id: String, _ key: SessionKey, _ at: Date) -> SessionEvent { SessionEvent(key: key, at: at, kind: .commandEnded(id: id), source: "command \(id)#end") }

    // MARK: Helpers

    /// A helper's cursor is 0 while it runs, and its file's size once it has ended.
    private func readHelpers(of session: URL, since: Date, cursors: [String: Int64], now: Date, into batch: inout Batch) {
        let key = SessionKey(tool: .claude, id: session.lastPathComponent)
        memory[key.id]?.helping = false
        var running: [(at: Date, name: String)] = []
        defer {
            memory[key.id]?.helpers = running.sorted { $0.at > $1.at }.map(\.name)
            batch.details[key] = memory[key.id]?.details
        }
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
            let about = Self.about(file)
            guard about.finished || now.timeIntervalSince(changed) > 30 * 60 else {
                memory[key.id]?.helping = true
                if let name = about.name { running.append((changed, name)) }
                continue
            }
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

    private static func about(_ file: URL) -> (finished: Bool, name: String?) {
        let meta = file.deletingPathExtension().appendingPathExtension("meta.json")
        guard let data = try? Data(contentsOf: meta),
              let fields = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return (false, nil) }
        return (fields["finished"] as? Bool == true, (fields["description"] as? String).flatMap(firstLine))
    }

    /// What the cloud calls a session that has stopped, as the desktop app wrote it down. That can mean reading many files, so it is asked once.
    private func recorded(_ id: String) -> String? {
        guard let walk = FileManager.default.enumerator(at: records, includingPropertiesForKeys: nil) else { return nil }
        for case let file as URL in walk where file.lastPathComponent.hasPrefix("local_") && file.pathExtension == "json" {
            guard let data = try? Data(contentsOf: file), data.range(of: Data(id.utf8)) != nil,
                  let fields = try? JSONSerialization.jsonObject(with: data) as? [String: Any], fields["cliSessionId"] as? String == id else { continue }
            return (fields["bridgeSessionIds"] as? [String])?.last.flatMap { cloudSessionIDs(in: $0).first }
        }
        return nil
    }

    // MARK: Is it still running?

    /// What `waitingFor` says when the agent can't go on without your permission. "dialog open" can be any menu you opened yourself.
    private static let prompts: Set = ["permission prompt", "sandbox request", "worker request"]

    private func addLiveness(to batch: inout Batch, now: Date) {
        guard let entries = try? FileManager.default.contentsOfDirectory(at: live, includingPropertiesForKeys: nil) else { return }
        var status: [String: (idle: Bool, prompts: Bool, updated: Date, began: Date)] = [:]
        for entry in entries where entry.pathExtension == "json" {
            guard let data = try? Data(contentsOf: entry), let fields = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let id = fields["sessionId"] as? String, let pid = fields["pid"] as? Int32, let began = startedAt(pid) else { continue }
            if let name = (fields["bridgeSessionId"] as? String).flatMap({ cloudSessionIDs(in: $0).first }), memory[id] != nil { memory[id]!.cloud = name }
            let written = (fields["statusUpdatedAt"] as? Double).map { Date(timeIntervalSince1970: $0 / 1000) }
            // Left behind by a process that is gone: this number now belongs to another program.
            if let written, began > written.addingTimeInterval(2) { continue }
            let updated = written ?? .distantPast
            let prompts = fields["status"] as? String == "waiting" && Self.prompts.contains(fields["waitingFor"] as? String ?? "")
            status[id] = (fields["status"] as? String == "idle", prompts, updated, began)
        }
        for (id, known) in memory where !known.scripted {
            guard let last = known.lastRow else { continue }
            let key = SessionKey(tool: .claude, id: id)
            if known.inProject {
                if memory[id]!.cloud == nil, !known.sought { memory[id]!.sought = true; memory[id]!.cloud = recorded(id) }
                if batch.details[key] != nil || memory[id]!.cloud != known.cloud || known.cloud != nil { batch.details[key] = memory[id]!.details }
            }
            for (command, start) in known.commands {
                // The process that started it is gone, and a new one goes on with the session.
                let left = status[id].map { $0.began > start } ?? false
                guard left || now.timeIntervalSince(start) > Self.longest else { continue }
                memory[id]!.commands[command] = nil
                batch.events.append(Self.commandEnded(command, key, left ? max(last, start) : start.addingTimeInterval(Self.longest)))
            }
            if let now = status[id] {
                batch.alive[key] = known.helping || !memory[id]!.commands.isEmpty || !(now.idle && now.updated >= last)
                memory[id]?.closedAt = nil
                // A question has a dialog of its own, which the log already told us about. On the first look, a prompt
                // from before the app started may have been answered since, so that is said either way.
                let prompts = now.prompts && !known.pending.values.contains(true)
                if prompts != known.prompting, now.updated > .distantPast {
                    let at = "\(Int64(now.updated.timeIntervalSince1970 * 1000))"
                    batch.events.append(SessionEvent(key: key, at: now.updated, kind: prompts ? .askOpened(.permission, id: "prompt") : .askClosed(id: "prompt"),
                                                     source: "prompt@\(at)" + (prompts ? "" : "#answered")))
                    memory[id]?.prompting = prompts
                }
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
