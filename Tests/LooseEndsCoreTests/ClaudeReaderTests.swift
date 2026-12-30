import XCTest
@testable import LooseEndsCore

final class ClaudeReaderTests: XCTestCase {
    private var home: URL!
    private let id = "11111111-aaaa"
    private var key: SessionKey { SessionKey(tool: .claude, id: id) }
    private let zero = parseTime("2026-01-01T10:00:00Z")!
    private var running: Set<Int32> = [77]
    private lazy var began = t(-30)
    private var rows: [[String: Any]] = []
    private var count = 0
    private lazy var reader = ClaudeReader(home: home, startedAt: { [unowned self] in running.contains($0) ? began : nil })

    override func setUpWithError() throws { home = try temporaryFolder() }
    override func tearDown() { try? FileManager.default.removeItem(at: home) }

    private func t(_ minutes: Double) -> Date { zero.addingTimeInterval(minutes * 60) }
    private func stamp(_ minutes: Double) -> String {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.string(from: t(minutes))
    }

    // MARK: Made-up rows

    private func add(_ type: String, _ minute: Double, content: Any, message: [String: Any] = [:], _ extra: [String: Any] = [:]) {
        count += 1
        let base: [String: Any] = ["type": type, "uuid": "u\(count)", "timestamp": stamp(minute), "sessionId": id, "cwd": "/tmp/project",
                                   "entrypoint": "claude-desktop", "message": message.merging(["content": content]) { $1 }]
        rows.append(base.merging(extra) { $1 })
    }
    private func user(_ minute: Double, _ text: String = "Do it", _ extra: [String: Any] = ["origin": ["kind": "human"]]) {
        add("user", minute, content: text, extra)
    }
    private func tool(_ minute: Double, _ name: String, id: String = "t", input: [String: Any] = [:]) {
        add("assistant", minute, content: [["type": "tool_use", "id": id, "name": name, "input": input]], message: ["stop_reason": "tool_use"])
    }
    private func result(_ minute: Double, id: String = "t") {
        add("user", minute, content: [["type": "tool_result", "tool_use_id": id, "content": "ok"]])
    }
    private func end(_ minute: Double, _ text: String = "Done.") {
        add("assistant", minute, content: [["type": "text", "text": text]], message: ["stop_reason": "end_turn"])
    }

    private var folder: URL { home.appendingPathComponent(".claude/projects/-tmp-project") }
    private var log: URL { folder.appendingPathComponent("\(id).jsonl") }
    private func lines(_ rows: [[String: Any]]) -> Data {
        rows.reduce(into: Data()) { $0 += try! JSONSerialization.data(withJSONObject: $1) + Data("\n".utf8) }
    }
    private func save(_ rows: [[String: Any]]? = nil, to url: URL? = nil) throws {
        let url = url ?? log
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try lines(rows ?? self.rows).write(to: url)
    }
    private func live(status: String = "busy", updated: Double = 0, pid: Int = 77, waitingFor: String? = nil) throws {
        let dir = home.appendingPathComponent(".claude/sessions")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var fields: [String: Any] = ["pid": pid, "sessionId": id, "status": status, "statusUpdatedAt": Int(t(updated).timeIntervalSince1970 * 1000)]
        fields["waitingFor"] = waitingFor
        try JSONSerialization.data(withJSONObject: fields).write(to: dir.appendingPathComponent("\(pid).json"))
    }
    private func read(cursors: [String: Int64] = [:], now: Double = 60) throws -> Batch {
        try save()
        return try reader.read(since: t(-60), cursors: cursors, now: t(now))
    }
    private func kinds(_ batch: Batch) -> [EventKind] { batch.events.map(\.kind) }

    // MARK: A project's work on this Mac

    func testASessionThatWorksForAProjectSaysSoAndWhatTheCloudCallsIt() throws {
        user(0); XCTAssertEqual(try read().details[key]?.inProject, false)
        user(1, "Go on", ["projectsSession": true]); try live()
        let pid = home.appendingPathComponent(".claude/sessions/77.json")
        var fields = try JSONSerialization.jsonObject(with: Data(contentsOf: pid)) as! [String: Any]; fields["bridgeSessionId"] = "session_01ExampleOne"
        try JSONSerialization.data(withJSONObject: fields).write(to: pid)
        XCTAssertEqual(try read().details[key]?.inProject, true); XCTAssertEqual(try read().details[key]?.cloud, "session_01ExampleOne")
        try FileManager.default.removeItem(at: pid); XCTAssertEqual(try read().details[key]?.cloud, "session_01ExampleOne", "still, once it has stopped")
    }

    func testAStoppedSessionsCloudNameComesFromTheAppsRecord() throws {
        let record = home.appendingPathComponent("Library/Application Support/Claude/claude-code-sessions/a/b/local_1.json")
        try FileManager.default.createDirectory(at: record.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: ["cliSessionId": id, "bridgeSessionIds": ["cse_01ExampleOne"]]).write(to: record)
        running = []; try live()
        user(0); XCTAssertNil(try read().details[key]?.cloud, "one that is no project's isn't looked up")
        user(1, "Go on", ["projectsSession": true]); XCTAssertEqual(try read().details[key]?.cloud, "session_01ExampleOne")
    }

    // MARK: Found in review

    func testASessionClosedTwiceIsClosedBothTimes() throws {
        let store = try Store(url: home.appendingPathComponent("store.sqlite"))
        func state(_ now: Double) throws -> State {
            let batch = try read(now: now)
            try store.save(sessions: batch.sessions, events: batch.events)
            return timeline(try store.events(since: t(-60))[key] ?? [], notNow: [], alive: batch.alive[key], now: t(now)).state
        }
        func reply(_ minute: Double) { user(minute, "Go", ["origin": ["kind": "human"], "entrypoint": "cli"]) }
        func ask(_ minute: Double, _ text: String) {
            add("assistant", minute, content: [["type": "text", "text": text]], message: ["stop_reason": "end_turn"], ["entrypoint": "cli"])
        }
        reply(0); ask(1, "Ship it?"); try live(); running = []
        XCTAssertEqual(try state(2), .closed)
        reply(3); ask(4, "And now?"); running = [77]
        XCTAssertEqual(try state(5), .needsYou)
        running = []
        XCTAssertEqual(try state(6), .closed)
    }

    /// What you type while the agent works is logged as an attachment, not as a message.
    func testAReplyTypedMidTurnClearsTheQuestion() throws {
        func queued(_ minute: Double, _ kind: String, mode: String = "prompt") {
            rows.append(["type": "attachment", "uuid": "q\(minute)", "timestamp": stamp(minute), "sessionId": id,
                         "attachment": ["type": "queued_command", "prompt": "Secret words", "commandMode": mode, "origin": ["kind": kind]]])
        }
        user(0); end(1, "Ship it?"); user(2, "<x>", ["origin": ["kind": "task-notification"]])
        queued(3, "task-notification", mode: "task-notification"); queued(4, "peer")
        XCTAssertEqual(timeline(try read().events, notNow: [], alive: true, now: t(5)).state, .needsYou)
        queued(6, "human")
        let batch = try read(), line = timeline(batch.events, notNow: [], alive: true, now: t(7))
        XCTAssertEqual(line.state, .working)
        XCTAssertEqual(line.since, t(6))
        XCTAssertEqual(line.spans.last?.byUser, true)
    }

    /// After a restart, the number in a leftover status file can belong to another program.
    func testAStatusFileFromBeforeTheProcessBeganIsIgnored() throws {
        user(0); tool(1, "Bash"); try live(updated: 1)
        XCTAssertEqual(try read().alive[key], true)
        began = t(30)
        XCTAssertEqual(try read().alive[key], false)
    }

    func testProcessStart() {
        XCTAssertLessThan(abs(processStart(getpid())?.timeIntervalSinceNow ?? 9999), 3600)
        XCTAssertNil(processStart(-5))
    }

    // MARK: Turns

    func testPlainTurn() throws {
        user(0); end(2)
        let batch = try read()
        XCTAssertEqual(kinds(batch), [.turnStarted(byUser: true), .turnEnded(asks: nil)])
        XCTAssertEqual(batch.events.map(\.at), [t(0), t(2)])
        XCTAssertEqual(batch.events[0].source, "u1#0")
        XCTAssertEqual(batch.sessions, [SessionInfo(key: key, title: "project", folder: "/tmp/project", inTerminal: false)])
        XCTAssertNil(batch.questions[key])
    }

    func testFinalQuestion() throws {
        user(0); end(2, "All set.\n\nShall I ship it?")
        let batch = try read()
        XCTAssertEqual(kinds(batch).last, .turnEnded(asks: .endedWithQuestion))
        XCTAssertEqual(batch.questions[key]?.last?.text, "Shall I ship it?")
    }

    /// The desktop app draws the question in a box, and the final text often leaves it out.
    func testQuestionInTheBox() throws {
        user(0); tool(1, "mcp__ccd_turn__wrap_up", input: ["recap": "Done.", "ask": "Merge it?"]); result(1); end(2)
        let batch = try read()
        XCTAssertEqual(kinds(batch), [.turnStarted(byUser: true), .turnEnded(asks: .box)])
        XCTAssertEqual(batch.questions[key]?.last?.text, "Merge it?")
    }

    func testBoxWithoutAQuestionIsNotAnAsk() throws {
        user(0); tool(1, "mcp__ccd_turn__wrap_up", input: ["recap": "Done."]); result(1); end(2)
        XCTAssertEqual(kinds(try read()).last, .turnEnded(asks: nil))
    }

    func testBoxQuestionDoesNotOutliveYourReply() throws {
        user(0); tool(1, "mcp__ccd_turn__wrap_up", input: ["ask": "Merge it?"]); result(1); end(2)
        user(3); end(4)
        XCTAssertEqual(kinds(try read()).last, .turnEnded(asks: nil))
    }

    func testThinkingBeforeTheAnswerIsNotTheEnd() throws {
        user(0)
        add("assistant", 1, content: [["type": "thinking", "thinking": "x"]], message: ["stop_reason": "end_turn"])
        end(2, "Ship it?")
        XCTAssertEqual(kinds(try read()), [.turnStarted(byUser: true), .turnEnded(asks: .endedWithQuestion)])
    }

    func testInterruptedTurnEnds() throws {
        user(0); tool(1, "Bash")
        add("user", 2, content: [["type": "text", "text": "[Request interrupted by user for tool use]"]])
        XCTAssertEqual(kinds(try read()), [.turnStarted(byUser: true), .step(.run), .turnStopped])
    }

    func testApiErrorEndsTheTurn() throws {
        user(0)
        add("assistant", 1, content: [["type": "text", "text": "Error?"]], message: ["stop_reason": "stop_sequence"], ["isApiErrorMessage": true])
        XCTAssertEqual(kinds(try read()).last, .turnStopped)
    }

    func testBackgroundNoticeIsNotYou() throws {
        user(0, "<task-notification>", ["origin": ["kind": "task-notification"]])
        XCTAssertEqual(kinds(try read()), [.turnStarted(byUser: false)])
    }

    func testRowsThatAreNotReplies() throws {
        user(0, "skill text", ["isMeta": true])
        user(0, "from a helper", ["isSidechain": true])
        for text in ["<command-name>/model</command-name>", "<local-command-stdout>", "<system-reminder>", "<bash-input>ls"] { user(0, text, [:]) }
        XCTAssertEqual(kinds(try read()), [])
        user(1, "an older version leaves out the origin", [:])
        XCTAssertEqual(kinds(try read()), [.turnStarted(byUser: true)])
    }

    func testCompactSummaryIsNotAReply() throws {
        user(0); end(1, "Ship it?"); user(2, "Summary of the conversation", ["isCompactSummary": true])
        XCTAssertEqual(kinds(try read()).count, 2)
    }

    func testRepeatedRowsAfterCompactionCountOnce() throws {
        user(0); tool(1, "Bash"); end(2)
        rows += rows
        let batch = try read()
        XCTAssertEqual(timeline(batch.events, notNow: [], alive: true, now: t(3)).steps.count, 1)
    }

    func testRowsCopiedFromAnotherSessionAreSkipped() throws {
        user(0, "parent's message", ["sessionId": "22222222-bbbb"]); user(1)
        XCTAssertEqual(try read().events.map(\.at), [t(1)])
    }

    // MARK: Questions and steps

    func testDialogOpensAndCloses() throws {
        user(0); tool(1, "AskUserQuestion", id: "q", input: ["questions": [["question": "Red or blue?"], ["question": "When?"]]])
        let open = try read()
        XCTAssertEqual(kinds(open).last, .askOpened(.question, id: "q"))
        XCTAssertEqual(open.questions[key]?.last?.text, "Red or blue? When?")
        result(5, id: "q")
        XCTAssertEqual(kinds(try read(cursors: open.cursors)), [.askClosed(id: "q")])
    }

    func testPlanOpensAndCloses() throws {
        user(0); tool(1, "ExitPlanMode", id: "p", input: ["plan": "Secret plan"]); result(2, id: "p")
        let batch = try read()
        XCTAssertEqual(kinds(batch).suffix(2), [.askOpened(.plan, id: "p"), .askClosed(id: "p")])
    }

    // MARK: Permission prompts, which only the status file shows

    private func now(_ events: [SessionEvent], _ minute: Double) -> Timeline { timeline(events, notNow: [], alive: true, now: t(minute)) }

    func testAPermissionPromptNeedsYouUntilItIsAnswered() throws {
        user(0); tool(1, "Bash"); try live(status: "waiting", updated: 2, waitingFor: "permission prompt")
        let asked = try read()
        XCTAssertEqual(now(asked.events, 3).state, .needsYou)
        XCTAssertEqual(now(asked.events, 3).spans.last?.ask, .permission)
        XCTAssertEqual(now(asked.events, 3).since, t(2))
        XCTAssertEqual(try read(cursors: asked.cursors).events, [], "said once")
        try live(updated: 6)
        let answered = try read(cursors: asked.cursors)
        XCTAssertEqual(now(asked.events + answered.events, 7).state, .working)
    }

    func testEveryKindOfPermissionPromptCountsAndAnOpenDialogDoesNot() throws {
        user(0); tool(1, "Bash")
        for (reason, state) in [("permission prompt", State.needsYou), ("sandbox request", .needsYou), ("worker request", .needsYou), ("dialog open", .working), ("something new", .working)] {
            reader = ClaudeReader(home: home, startedAt: { [unowned self] _ in began })
            try live(status: "waiting", updated: 2, waitingFor: reason)
            XCTAssertEqual(now(try read().events, 3).state, state, reason)
        }
    }

    func testAPromptAnsweredWhileTheAppWasOffIsClosed() throws {
        user(0); tool(1, "Bash"); try live(status: "waiting", updated: 2, waitingFor: "permission prompt")
        let before = try read()
        reader = ClaudeReader(home: home, startedAt: { [unowned self] _ in began })
        try live(updated: 6)
        XCTAssertEqual(now(before.events + (try read()).events, 7).state, .working)
    }

    func testAQuestionInItsOwnDialogStaysAQuestion() throws {
        user(0); tool(1, "AskUserQuestion", id: "q", input: ["questions": [["question": "Red or blue?"]]])
        try live(status: "waiting", updated: 1.1, waitingFor: "permission prompt")
        XCTAssertEqual(now(try read().events, 3).spans.last?.ask, .question)
    }

    // MARK: How far along its own list it is

    private func progress() throws -> TaskCount? { try read().progress[key] }

    func testTheTaskListIsCounted() throws {
        user(0); for i in 1...3 { tool(1, "TaskCreate", id: "c\(i)", input: ["subject": "Secret"]) }
        XCTAssertEqual(try progress(), TaskCount(done: 0, total: 3))
        tool(2, "TaskUpdate", input: ["taskId": "1", "status": "completed"]); tool(2, "TaskUpdate", input: ["taskId": "2", "status": "in_progress"])
        XCTAssertEqual(try progress(), TaskCount(done: 1, total: 3))
        tool(3, "TaskUpdate", input: ["taskId": "3", "status": "deleted"])
        XCTAssertEqual(try progress(), TaskCount(done: 1, total: 2))
    }

    func testANewTaskListStartsOnceTheLastOneIsDone() throws {
        user(0); tool(1, "TaskCreate"); tool(2, "TaskUpdate", input: ["taskId": "1", "status": "completed"]); tool(3, "TaskCreate")
        XCTAssertEqual(try progress(), TaskCount(done: 0, total: 1))
        tool(4, "TaskUpdate", input: ["taskId": "2", "status": "completed"])
        XCTAssertEqual(try progress(), TaskCount(done: 1, total: 1))
    }

    func testATaskFromBeforeTheReadStillCounts() throws {
        user(0); tool(1, "TaskUpdate", input: ["taskId": "7", "status": "completed"]); tool(2, "TaskUpdate", input: ["taskId": "8", "status": "in_progress"])
        XCTAssertEqual(try progress(), TaskCount(done: 1, total: 2))
    }

    func testTheOlderTodoListIsCounted() throws {
        user(0); tool(1, "TodoWrite", input: ["todos": [["content": "Secret", "status": "completed"], ["content": "b", "status": "pending"]]])
        XCTAssertEqual(try progress(), TaskCount(done: 1, total: 2))
    }

    func testTheDesktopAppsListIsCounted() throws {
        let name = "mcp__ccd_turn__update_plan"
        user(0); tool(1, name, input: ["items": [["content": "a", "status": "in_progress"], ["content": "b", "status": "pending"], ["content": "c", "status": "pending"]]])
        XCTAssertEqual(try progress(), TaskCount(done: 0, total: 3))
        tool(2, name, input: ["advance": true])
        XCTAssertEqual(try progress(), TaskCount(done: 1, total: 3))
        tool(3, name, input: ["done": [2, 9], "start": 3])
        XCTAssertEqual(try progress(), TaskCount(done: 2, total: 3))
        tool(4, "mcp__ccd_turn__wrap_up", input: ["recap": "x"])
        XCTAssertEqual(try progress(), TaskCount(done: 0, total: 0), "the list is over")
    }

    // MARK: Details for the card

    private func details() throws -> Details? { try read().details[key] }

    func testTheStepItIsOnAndTheNextOne() throws {
        let name = "mcp__ccd_turn__update_plan"
        user(0); tool(1, name, input: ["items": [["content": "Look", "status": "in_progress"], ["content": "Write", "status": "pending"], ["content": "Test", "status": "pending"]]])
        var now = try details(); XCTAssertEqual(now?.step, "Look"); XCTAssertEqual(now?.next, "Write")
        tool(2, name, input: ["advance": true]); now = try details(); XCTAssertEqual(now?.step, "Write"); XCTAssertEqual(now?.next, "Test")
        tool(3, "mcp__ccd_turn__wrap_up", input: ["recap": "x"]); now = try details(); XCTAssertNil(now?.step); XCTAssertNil(now?.next)
    }

    func testStepsFromTheAgentsOwnTaskLists() throws {
        user(0); for i in 1...11 { tool(1, "TaskCreate", id: "c\(i)", input: ["subject": "Task \(i)"]) }
        for i in 1...9 { tool(2, "TaskUpdate", input: ["taskId": "\(i)", "status": i == 9 ? "in_progress" : "completed"]) }
        var now = try details(); XCTAssertEqual(now?.step, "Task 9"); XCTAssertEqual(now?.next, "Task 10", "in order of number, not of letters")
        tool(3, "TaskUpdate", input: ["taskId": "10", "subject": "Renamed"]); now = try details(); XCTAssertEqual(now?.next, "Renamed")
        XCTAssertEqual(try progress(), TaskCount(done: 8, total: 11), "a new name changes no count")
        tool(4, "TodoWrite", input: ["todos": [["content": "One", "status": "in_progress"], ["content": "Two", "status": "pending"]]])
        now = try details(); XCTAssertEqual(now?.step, "One"); XCTAssertEqual(now?.next, "Two")
    }

    func testTheLatestThingItDid() throws {
        user(0)
        for (name, input, says) in [("Bash", ["command": "secret --token abc", "description": "Run the tests"], "Run the tests"), ("Read", ["file_path": "/tmp/a/Shop.swift"], "Read Shop.swift"),
                                    ("Edit", ["file_path": "/tmp/a/Shop.swift", "old_string": "x"], "Edit Shop.swift"), ("Write", ["file_path": "/tmp/New.md"], "Write New.md"),
                                    ("WebSearch", ["query": "paint colors"], "Search the web for paint colors"), ("WebFetch", ["url": "https://example.com/a?b=c"], "Read example.com"),
                                    ("Agent", ["description": "Check the docs", "prompt": "Secret"], "Start a helper: Check the docs"), ("Skill", ["skill": "example-skill"], "Use the skill example-skill")] {
            tool(1, name, input: input); XCTAssertEqual(try details()?.latest, says)
        }
        tool(2, "Bash", input: ["command": "secret --token abc"]); XCTAssertEqual(try details()?.latest, "Use the skill example-skill", "a command may hold a password, so only its description counts")
        tool(2, "TaskUpdate", input: ["taskId": "1", "status": "completed"]); XCTAssertEqual(try details()?.latest, "Use the skill example-skill", "its bookkeeping isn't work")
    }

    func testAtTheEndItsLastWordsCount() throws {
        user(0); tool(1, "Bash", input: ["description": "Run the tests"]); end(2, "**All pass.**\n\nDetails follow."); XCTAssertEqual(try details()?.latest, "All pass.")
        user(3); XCTAssertNil(try details()?.latest, "a new turn starts afresh")
        tool(4, "mcp__ccd_turn__wrap_up", input: ["recap": "The shop works. Nothing is saved yet.", "ask": "Save it?"]); end(5, "# Long answer")
        XCTAssertEqual(try details()?.latest, "The shop works. Nothing is saved yet.")
    }

    func testBranchAndModel() throws {
        user(0); add("assistant", 1, content: [["type": "text", "text": "Hm"]], message: ["model": "claude-opus-5-6"], ["gitBranch": "shop"])
        add("assistant", 2, content: [["type": "text", "text": "Hm"]], message: ["model": "<synthetic>"], ["gitBranch": "shop"])
        XCTAssertEqual(try details()?.model, "Opus 5.6"); XCTAssertEqual(try details()?.branch, "shop")
    }

    func testRunningHelpersAreNamed() throws {
        user(0); let nested = folder.appendingPathComponent("\(id)/subagents")
        for (name, meta) in [("a", #"{"finished":true,"description":"Gone"}"#), ("b", #"{"finished":false,"description":"Check the docs"}"#)] {
            let file = nested.appendingPathComponent("agent-\(name).jsonl")
            try save([["type": "assistant", "timestamp": stamp(1), "isSidechain": true]], to: file); try Data(meta.utf8).write(to: nested.appendingPathComponent("agent-\(name).meta.json"))
            try FileManager.default.setAttributes([.modificationDate: t(5)], ofItemAtPath: file.path)
        }
        let first = try read(now: 6); XCTAssertEqual(first.details[key]?.parts, [Line(name: "Helper", text: "Check the docs")])
        try Data(#"{"finished":true,"description":"Check the docs"}"#.utf8).write(to: nested.appendingPathComponent("agent-b.meta.json"))
        XCTAssertEqual(try read(cursors: first.cursors, now: 7).details[key]?.parts, [], "gone once it is done, though the session's own log is the same")
    }

    /// The question may have been asked before the part of the log being read.
    func testAnswerToAnOlderQuestionStillClosesIt() throws {
        result(5, id: "long-ago")
        XCTAssertEqual(kinds(try read()), [.askClosed(id: "long-ago")])
    }

    func testStepKinds() throws {
        let expected: [(StepKind, [String])] = [
            (.read, ["Read", "Grep", "Glob", "Skill", "ToolSearch"]), (.edit, ["Edit", "Write", "NotebookEdit"]),
            (.run, ["Bash", "Monitor"]), (.app, ["mcp__slack__send", "WebFetch", "WebSearch"]),
        ]
        for (_, names) in expected { for name in names { tool(1, name) } }
        for name in ["mcp__ccd_turn__update_plan", "Agent", "TaskCreate", "SomethingNew"] { tool(2, name) }
        XCTAssertEqual(kinds(try read()), expected.flatMap { kind, names in names.map { _ in .step(kind) } })
    }

    // MARK: Sessions

    func testTitleOrder() throws {
        user(0)
        XCTAssertEqual(try read().sessions[0].title, "project")
        rows.append(["type": "ai-title", "aiTitle": "AI", "sessionId": id])
        XCTAssertEqual(try read().sessions[0].title, "AI")
        rows.append(["type": "agent-name", "agentName": "Agent", "sessionId": id])
        XCTAssertEqual(try read().sessions[0].title, "Agent")
        rows.append(["type": "custom-title", "customTitle": "First", "sessionId": id])
        rows.append(["type": "custom-title", "customTitle": "Mine", "sessionId": id])
        let titled = try read()
        XCTAssertEqual(titled.sessions[0].title, "Mine")
        // Later rows don't repeat the title, and it must not be lost.
        user(1)
        XCTAssertEqual(try read(cursors: titled.cursors).sessions[0].title, "Mine")
    }

    func testScriptedRunsAreSkipped() throws {
        user(0, "Digest", ["entrypoint": "sdk-cli"])
        let batch = try read()
        XCTAssertEqual(batch.sessions, [])
        XCTAssertEqual(batch.events, [])
    }

    func testAlive() throws {
        user(0); tool(1, "Bash")
        XCTAssertNil(try read().alive[key])                       // no status folder: can't tell
        try live()
        XCTAssertEqual(try read().alive[key], true)
        try live(status: "idle", updated: 0.5)                    // idle, but older than the last row
        XCTAssertEqual(try read().alive[key], true)
        try live(status: "idle", updated: 2)
        XCTAssertEqual(try read().alive[key], false)
        try live(); running = []
        XCTAssertEqual(try read().alive[key], false)
    }

    func testOnlyATerminalSessionCloses() throws {
        try live(); running = []
        user(0); end(2)
        XCTAssertFalse(kinds(try read()).contains(.closed))
        rows = rows.map { $0.merging(["entrypoint": "cli"]) { $1 } }
        let batch = try read()
        XCTAssertTrue(batch.sessions[0].inTerminal)
        XCTAssertEqual(batch.events.last?.kind, .closed)
        XCTAssertEqual(batch.events.last?.at, t(2))
        running = [77]
        XCTAssertFalse(kinds(try read()).contains(.closed))
    }

    func testOldFilesAreNotRead() throws {
        user(0); try save()
        try FileManager.default.setAttributes([.modificationDate: t(-120)], ofItemAtPath: log.path)
        XCTAssertEqual(try reader.read(since: t(-60), cursors: [:], now: t(1)).events, [])
    }

    func testMissingFolderThrows() {
        XCTAssertThrowsError(try reader.read(since: t(0), cursors: [:], now: t(1)))
    }

    func testAnIdleSessionIsAliveWhileAHelperRuns() throws {
        user(0); end(3); try save(); try live(status: "idle", updated: 4)
        let file = folder.appendingPathComponent("\(id)/subagents/agent-a.jsonl")
        try save([["type": "assistant", "timestamp": stamp(1), "isSidechain": true]], to: file)
        XCTAssertEqual(try read().alive[key], true)
        try Data(#"{"finished":true}"#.utf8).write(to: file.deletingPathExtension().appendingPathExtension("meta.json"))
        XCTAssertEqual(try read().alive[key], false)
        try FileManager.default.removeItem(at: file.deletingPathExtension().appendingPathExtension("meta.json"))
        running = []
        XCTAssertEqual(try read().alive[key], false, "its process is gone, and its helpers with it")
    }

    // MARK: Commands left running

    private func background(_ minute: Double, _ command: String = "./record.sh --token Secret", task: String = "b1", input: [String: Any] = ["run_in_background": true]) {
        tool(minute, "Bash", id: "call-\(task)", input: input.merging(["command": command, "description": "Record the demo"]) { $1 })
        add("user", minute, content: [["type": "tool_result", "tool_use_id": "call-\(task)", "content": "ok"]], ["toolUseResult": ["backgroundTaskId": task, "stdout": "Secret"]])
    }
    private func notice(_ minute: Double, task: String = "b1", status: String? = "completed") {
        let text = "<task-notification>\n<task-id>\(task)</task-id>\n" + (status.map { "<status>\($0)</status>\n" } ?? "") + "<summary>Secret</summary>\n</task-notification>"
        rows.append(["type": "queue-operation", "operation": "enqueue", "timestamp": stamp(minute), "sessionId": id, "content": text])
    }
    private func state(_ now: Double) throws -> State {
        let batch = try read(now: now); return timeline(batch.events, notNow: [], alive: batch.alive[key], now: t(now)).state
    }

    func testACommandLeftRunningIsStillWork() throws {
        user(0); background(1); end(2); try live(status: "idle", updated: 2)
        XCTAssertEqual(try state(9), .working); XCTAssertEqual(try read(now: 9).alive[key], true)
        notice(9, status: nil); XCTAssertEqual(try state(9.5), .working, "word of something that happened isn't the end")
        notice(10, task: "other"); XCTAssertEqual(try state(10.5), .working)
        notice(11); XCTAssertEqual(try state(12), .yourTurn); let batch = try read(now: 12); XCTAssertEqual(batch.alive[key], false)
        XCTAssertEqual(batch.events.last?.kind, .commandEnded(id: "b1")); XCTAssertEqual(batch.events.last?.at, t(11))
        XCTAssertFalse("\(batch)".contains("Secret"))
    }

    func testItsEndIsNoticedByTheNextRead() throws {
        user(0); background(1); end(2); try live(status: "idle", updated: 2)
        let first = try read(now: 5); notice(6); let second = try read(cursors: first.cursors, now: 7)
        XCTAssertEqual(kinds(second), [.commandEnded(id: "b1")]); XCTAssertEqual(second.alive[key], false)
    }

    func testACommandThatWasSentToTheBackgroundCountsToo() throws {
        user(0); background(1, input: [:]); end(2); try live(status: "idle", updated: 2)
        XCTAssertEqual(try state(9), .working)
    }

    func testAStoppedCommandIsOver() throws {
        user(0); background(1); tool(3, "TaskStop", id: "s", input: ["task_id": "b1"]); result(3, id: "s"); end(4); try live(status: "idle", updated: 4)
        XCTAssertEqual(try state(5), .yourTurn); XCTAssertTrue(kinds(try read(now: 5)).contains(.commandEnded(id: "b1")))
    }

    /// Those run until someone stops them, so waiting for one would mean that a session never looks finished.
    func testAServerIsNotWaitedFor() throws {
        try live(status: "idle", updated: 2)
        for command in ["npm run dev", "cd site && python3 -m http.server 8000", "yarn start", "npx vite --port 3000", "node server.js", "tail -f app.log", "tsc --watch"] {
            rows = []; user(0); background(1, command); end(2); XCTAssertEqual(try state(3), .yourTurn, command)
        }
        for command in ["npm test", "./build.sh start-page", "python3 render.py", "swift build"] {
            rows = []; user(0); background(1, command); end(2); XCTAssertEqual(try state(3), .working, command)
        }
    }

    func testACommandIsNotWaitedForForever() throws {
        user(0); background(1); end(2); try live(status: "idle", updated: 2)
        XCTAssertEqual(try state(120), .working); XCTAssertEqual(try state(122), .yourTurn)
        XCTAssertEqual(try read(now: 122).events.filter { $0.kind == .commandEnded(id: "b1") }.map(\.at), [t(121)])
    }

    func testACommandEndsWithTheProcessThatStartedIt() throws {
        user(0); background(1); end(2); began = t(30); try live(status: "idle", updated: 31)
        XCTAssertEqual(try state(32), .yourTurn, "it was started again since"); XCTAssertTrue(kinds(try read(now: 32)).contains(.commandEnded(id: "b1")))
    }

    // MARK: Helpers

    func testOnlyTheFoldersThatChangedAreRead() throws {
        let other = home.appendingPathComponent(".claude/projects/-tmp-other/two.jsonl"), projects = home.appendingPathComponent(".claude/projects")
        user(0); let before = try read().cursors
        user(5, "More"); try save()
        try save([rows[0].merging(["sessionId": "two"]) { $1 }], to: other)
        func found(_ changed: [String]?) throws -> [String] {
            try reader.read(since: t(-60), cursors: before, now: t(60), changed: changed?.map { projects.appendingPathComponent($0) }).sessions.map(\.key.id).sorted()
        }
        XCTAssertEqual(try found(["-tmp-other/"]), ["two"]); XCTAssertEqual(try found(["-tmp-project"]), [id])
        XCTAssertEqual(try found(["-tmp-project/\(id)/subagents"]), [id], "something inside it")
        XCTAssertEqual(try found([""]), [id, "two"], "a new folder shows as a change in the one above"); XCTAssertEqual(try found(nil), [id, "two"])
        XCTAssertEqual(try found([]), []); XCTAssertEqual(try found(["-tmp"]), [], "only whole names count")
    }

    func testAllFoldersAreLookedThroughOnlyOnceAMinute() throws {
        user(0); let before = try read(now: 60).cursors
        let other = home.appendingPathComponent(".claude/projects/-tmp-other/two.jsonl")
        user(5, "More"); try save(); try save([rows[0].merging(["sessionId": "two"]) { $1 }], to: other)
        func found(_ minute: Double, _ changed: [URL]? = nil) throws -> [String] {
            try reader.read(since: t(-60), cursors: before, now: t(minute), changed: changed).sessions.map(\.key.id).sorted()
        }
        XCTAssertEqual(try found(60.5), [id], "the folders with something going on are looked at every time")
        XCTAssertEqual(try found(61), [id, "two"])
        try save([rows[0].merging(["sessionId": "three"]) { $1 }], to: home.appendingPathComponent(".claude/projects/-tmp-third/three.jsonl"))
        XCTAssertEqual(try found(61.2), [id, "two"]); XCTAssertEqual(try found(61.3, [home.appendingPathComponent(".claude/projects/-tmp-third")]), ["three"])
        XCTAssertEqual(try found(61.4), [id, "three", "two"], "and from then on")
    }

    func testHelpers() throws {
        user(0)
        let nested = folder.appendingPathComponent("\(id)/subagents")
        let helper: (Double) -> [String: Any] = { ["type": "assistant", "timestamp": self.stamp($0), "isSidechain": true] }
        try save([helper(1), helper(4)], to: nested.appendingPathComponent("agent-a.jsonl"))
        try Data(#"{"finished":true}"#.utf8).write(to: nested.appendingPathComponent("agent-a.meta.json"))
        let second = nested.appendingPathComponent("workflows/wf/agent-b.jsonl")
        try save([helper(2), helper(5)], to: second)
        try FileManager.default.setAttributes([.modificationDate: t(5)], ofItemAtPath: second.path)

        let batch = try read(now: 20)
        XCTAssertEqual(Set(batch.events.dropFirst().map { "\($0.kind) \($0.at)" }), Set([
            "\(EventKind.helperStarted(id: "agent-a")) \(t(1))", "\(EventKind.helperEnded(id: "agent-a")) \(t(4))",
            "\(EventKind.helperStarted(id: "agent-b")) \(t(2))",
        ]))
        // The second never says it finished, so half an hour of silence ends it.
        let later = try read(cursors: batch.cursors, now: 36)
        XCTAssertEqual(kinds(later), [.helperEnded(id: "agent-b")])
        XCTAssertEqual(later.events[0].at, t(5))
        XCTAssertEqual(kinds(try read(cursors: batch.cursors.merging(later.cursors) { $1 }, now: 40)), [])
    }
}
