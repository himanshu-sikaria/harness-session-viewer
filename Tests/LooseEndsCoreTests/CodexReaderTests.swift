import XCTest
@testable import LooseEndsCore

final class CodexReaderTests: XCTestCase {
    private var home: URL!
    private var db: SQLite!
    private let zero = parseTime("2026-01-01T10:00:00Z")!
    private var rows: [[String: Any]] = []
    private let key = SessionKey(tool: .codex, id: "main")
    private lazy var reader = CodexReader(home: home)
    private var root: URL { home.appendingPathComponent(".codex") }
    private func log(_ id: String = "main") -> URL { root.appendingPathComponent("sessions/\(id).jsonl") }
    private func t(_ minutes: Double) -> Date { zero.addingTimeInterval(minutes * 60) }

    override func setUpWithError() throws {
        home = try temporaryFolder()
        try FileManager.default.createDirectory(at: root.appendingPathComponent("sessions"), withIntermediateDirectories: true)
        db = try SQLite(root.appendingPathComponent("state_5.sqlite"), readOnly: false)
        try db.run("CREATE TABLE threads (id TEXT, title TEXT, name TEXT, cwd TEXT, rollout_path TEXT, archived INTEGER, archived_at INTEGER, originator TEXT, source TEXT, created_at_ms INTEGER, updated_at_ms INTEGER)")
        try db.run("CREATE TABLE thread_spawn_edges (parent_thread_id TEXT, child_thread_id TEXT, status TEXT)")
    }
    override func tearDown() { db = nil; try? FileManager.default.removeItem(at: home) }

    private func thread(_ id: String = "main", name: String? = "My thread", title: String = "First message", archived: Double? = nil,
                        originator: String = "Codex Desktop", source: String = "vscode", created: Double = 0, updated: Double = 0) throws {
        let ms: (Double) -> SQLValue = { .int(Int64(self.t($0).timeIntervalSince1970 * 1000)) }
        try db.run("INSERT INTO threads VALUES (?,?,?,?,?,?,?,?,?,?,?)", [.text(id), .text(title), name.map { .text($0) } ?? .null, .text("/tmp/project"),
            .text(log(id).path), .int(archived == nil ? 0 : 1), archived.map { .int(Int64(self.t($0).timeIntervalSince1970)) } ?? .null,
            .text(originator), .text(source), ms(created), ms(updated)])
    }
    private func add(_ minute: Double, _ payload: [String: Any]) { add(minute, "event_msg", payload) }
    private func add(_ minute: Double, _ type: String, _ payload: [String: Any]) {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        rows.append(["timestamp": f.string(from: t(minute)), "type": type, "payload": payload])
    }
    private func start(_ minute: Double, _ turn: String = "1") { add(minute, ["type": "task_started", "turn_id": turn]) }
    private func end(_ minute: Double, _ text: String = "Done.", _ turn: String = "1") {
        add(minute, ["type": "task_complete", "turn_id": turn, "last_agent_message": text])
    }
    private func item(_ minute: Double, _ type: String, _ id: String) { add(minute, ["type": "item_completed", "item": ["type": type, "id": id]]) }
    private func save(_ id: String = "main") throws {
        try rows.reduce(into: Data()) { $0 += try JSONSerialization.data(withJSONObject: $1) + Data("\n".utf8) }.write(to: log(id))
        rows = []
    }
    private func read(_ cursors: [String: Int64] = [:], now: Double = 20) throws -> Batch { try reader.read(since: t(-60), cursors: cursors, now: t(now)) }
    private func kinds(_ batch: Batch) -> [EventKind] { batch.events.map(\.kind) }

    func testTurn() throws {
        try thread(); start(0); end(3); try save()
        let batch = try read()
        XCTAssertEqual(kinds(batch), [.turnStarted(byUser: true), .turnEnded(asks: nil)])
        XCTAssertEqual(batch.events.map(\.at), [t(0), t(3)])
        XCTAssertEqual(batch.sessions, [SessionInfo(key: key, title: "My thread", folder: "/tmp/project", inTerminal: false)])
        XCTAssertNil(batch.alive[key])
        XCTAssertEqual(kinds(try read(batch.cursors)), [])
    }

    /// A long command says nothing for a while, but its log keeps growing.
    func testAnOpenTurnIsAliveWhileItsLogStillGrows() throws {
        func log(changed minute: Double) throws { try FileManager.default.setAttributes([.modificationDate: t(minute)], ofItemAtPath: self.log().path) }
        try thread(); start(0); item(1, "CommandExecution", "i"); try save(); try log(changed: 44)
        let batch = try read(now: 45), key = batch.sessions[0].key
        XCTAssertEqual(batch.alive, [key: true])
        XCTAssertEqual(timeline(batch.events, notNow: [], alive: batch.alive[key], now: t(45)).state, .working)
        XCTAssertEqual(try read(batch.cursors, now: 45).alive, [key: true], "with nothing new to read")
        XCTAssertEqual(try read(batch.cursors, now: 80).alive, [:], "it may have died")
        start(0); end(3); try save(); try log(changed: 44)
        XCTAssertEqual(try read(now: 45).alive, [:])
    }

    func testThePlanIsCounted() throws {
        try thread(); start(0)
        add(1, "response_item", ["type": "function_call", "name": "update_plan", "call_id": "p", "arguments": #"{"plan":[{"step":"Secret","status":"completed"},{"step":"b","status":"in_progress"}]}"#])
        try save()
        let batch = try read()
        XCTAssertEqual(batch.progress[key], TaskCount(done: 1, total: 2))
        XCTAssertEqual(batch.details[key]?.step, "b"); XCTAssertNil(batch.details[key]?.next)
        XCTAssertEqual(kinds(batch), [.turnStarted(byUser: true)])
    }

    func testItsLastWordsCountUntilTheNextTurn() throws {
        try thread(); start(0); end(3, "**Cleaned up.**\nMore"); try save()
        let batch = try read(); XCTAssertEqual(batch.details[key]?.latest, "Cleaned up.")
        start(0); end(3, "Cleaned up."); start(5, "2"); try save(); XCTAssertNil(try read().details[key]?.latest)
    }

    func testFinalQuestion() throws {
        try thread(); start(0); end(3, "Done.\nShip it?"); try save()
        let batch = try read()
        XCTAssertEqual(kinds(batch).last, .turnEnded(asks: .endedWithQuestion))
        XCTAssertEqual(batch.questions[key]?.last?.text, "Ship it?")
    }

    func testAbortedTurnEnds() throws {
        try thread(); start(0); add(1, ["type": "turn_aborted", "turn_id": "1", "reason": "interrupted"]); try save()
        XCTAssertEqual(kinds(try read()).last, .turnEnded(asks: nil))
    }

    /// The question call returns at once and the turn completes, but you still owe an answer.
    func testQuestionStaysOpenUntilTheNextTurn() throws {
        try thread(); start(0)
        add(1, "response_item", ["type": "function_call", "name": "request_user_input_async", "call_id": "c1",
                                 "arguments": #"{"questions":[{"title":"Red or blue?"}]}"#])
        add(1.1, "response_item", ["type": "function_call_output", "call_id": "c1", "output": "sent"])
        end(2)
        try save()
        let batch = try read()
        XCTAssertEqual(kinds(batch), [.turnStarted(byUser: true), .askOpened(.question, id: "c1"), .turnPaused])
        XCTAssertEqual(batch.questions[key]?.last?.text, "Red or blue?")
        XCTAssertEqual(timeline(batch.events, notNow: [], alive: nil, now: t(200)).since, t(1))
        XCTAssertEqual(timeline(batch.events, notNow: [t(1.5)], alive: nil, now: t(3)).state, .yourTurn)
        start(0); start(5, "2"); end(6, "Done.", "2"); try save()
        XCTAssertEqual(kinds(try read()).last, .turnEnded(asks: nil))
    }

    func testStepKinds() throws {
        try thread()
        for (i, type) in ["CommandExecution", "FileChange", "McpToolCall", "Extension", "ImageView", "Reasoning", "AgentMessage", "New"].enumerated() {
            item(1, type, "i\(i)")
        }
        try save()
        XCTAssertEqual(kinds(try read()), [.step(.run), .step(.edit), .step(.app), .step(.app), .step(.read)])
    }

    func testTitleFallsBack() throws {
        try thread(name: nil, title: "Line one " + String(repeating: "x", count: 100) + "\nLine two")
        XCTAssertEqual(try read().sessions[0].title, "Line one " + String(repeating: "x", count: 71))
        try thread("b", name: "", title: "")
        XCTAssertEqual(try read().sessions.first { $0.key.id == "b" }?.title, "project")
    }

    func testScriptedRunsAreSkipped() throws {
        try thread(originator: "codex_exec", source: "exec"); start(0); try save()
        XCTAssertEqual(try read().sessions, [])
        XCTAssertEqual(try read().events, [])
    }

    func testArchivedIsClosed() throws {
        try thread(archived: 5); start(0); end(1, "Ship it?"); try save()
        let batch = try read()
        XCTAssertEqual(batch.events.last?.kind, .closed)
        XCTAssertEqual(batch.events.last?.at, t(5))
    }

    func testArchivingWhileTheAppIsOpenCloses() throws {
        try thread(); start(0); end(1); try save()
        let batch = try read()
        try db.run("UPDATE threads SET archived = 1, archived_at = ?", [.int(Int64(t(5).timeIntervalSince1970))])
        let later = try read(batch.cursors)
        XCTAssertEqual(kinds(later), [.closed])
        XCTAssertEqual(kinds(try read(batch.cursors.merging(later.cursors) { $1 })), [])
    }

    func testChildThreadIsAHelper() throws {
        try thread(); start(0); try save()
        try thread("kid", created: 1, updated: 4); start(1); end(4); try save("kid")
        try thread("grandkid", created: 2, updated: 3); start(2); try save("grandkid")
        try db.run("INSERT INTO thread_spawn_edges VALUES ('main','kid','open'), ('kid','grandkid','open')")
        let batch = try read()
        XCTAssertEqual(batch.sessions.map(\.key), [key])
        XCTAssertTrue(batch.events.allSatisfy { $0.key == key })
        let helpers = timeline(batch.events, notNow: [], alive: nil, now: t(20)).helpers
        XCTAssertEqual(helpers, [Helper(id: "kid", start: t(1), end: t(4), slot: 0), Helper(id: "grandkid", start: t(2), end: nil, slot: 1)])
        XCTAssertEqual(kinds(try read(batch.cursors)), [])
    }

    func testOldThreadsAreLeftOut() throws {
        try thread(created: -900, updated: -800)
        XCTAssertEqual(try read().sessions, [])
    }

    // MARK: Compressed logs

    func testCompressedLog() throws {
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: "/opt/homebrew/bin/zstd"))
        try thread(); start(0); item(1, "CommandExecution", "i"); end(3); try save()
        let zstd = Process()
        zstd.executableURL = URL(fileURLWithPath: "/opt/homebrew/bin/zstd")
        zstd.arguments = ["-q", "--rm", log().path]
        try zstd.run(); zstd.waitUntilExit()
        let batch = try read()
        XCTAssertEqual(kinds(batch), [.turnStarted(byUser: true), .step(.run), .turnEnded(asks: nil)])
        XCTAssertEqual(kinds(try read(batch.cursors)), [])
    }

    func testZstdIsFoundWhereverHomebrewPutsIt() throws {
        let tool = home.appendingPathComponent("zstd")
        try "#!/bin/sh\necho".write(to: tool, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
        XCTAssertEqual(CodexReader.zstd(in: [home.appendingPathComponent("nowhere"), tool]), tool)
        XCTAssertNil(CodexReader.zstd(in: [home.appendingPathComponent("nowhere")]))
    }

    func testMissingZstdStillListsTheSession() throws {
        try thread(updated: 3)
        try Data([1, 2, 3]).write(to: log().appendingPathExtension("zst"))
        reader = CodexReader(home: home, zstd: nil)
        let batch = try read()
        XCTAssertEqual(batch.sessions.count, 1)
        XCTAssertEqual(kinds(batch), [.turnEnded(asks: nil)])
        XCTAssertEqual(batch.events[0].at, t(3))
    }

    // MARK: The database

    func testMissingDatabaseThrows() throws {
        try FileManager.default.removeItem(at: root.appendingPathComponent("state_5.sqlite"))
        XCTAssertThrowsError(try read())
    }

    func testNewestDatabaseIsUsed() throws {
        try thread()
        try Data("not a database, and older".utf8).write(to: root.appendingPathComponent("state_4.sqlite"))
        XCTAssertEqual(try read().sessions.count, 1)
    }

    func testReadingLeavesNoFilesBehind() throws {
        try db.run("PRAGMA journal_mode=WAL"); try thread()
        try db.run("PRAGMA wal_checkpoint(TRUNCATE)"); db = nil
        // Apple's SQLite leaves these behind; Codex's own copy cleans them up when it quits.
        for end in ["-wal", "-shm"] { try? FileManager.default.removeItem(atPath: root.path + "/state_5.sqlite" + end) }
        let before = try FileManager.default.contentsOfDirectory(atPath: root.path).sorted()
        XCTAssertFalse(before.contains("state_5.sqlite-wal"))
        XCTAssertEqual(try read().sessions.count, 1)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path).sorted(), before)
    }
}
