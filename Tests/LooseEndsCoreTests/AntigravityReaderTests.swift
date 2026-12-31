import XCTest
@testable import LooseEndsCore

final class AntigravityReaderTests: XCTestCase {
    private var home: URL!
    private var summaries: SQLite!
    private var steps: [String: SQLite] = [:]
    private let zero = parseTime("2026-01-01T10:00:00Z")!
    private let key = SessionKey(tool: .antigravity, id: "main")
    private lazy var reader = AntigravityReader(home: home)
    private var root: URL { home.appendingPathComponent(".gemini/antigravity") }
    private func t(_ minutes: Double) -> Date { zero.addingTimeInterval(minutes * 60) }

    override func setUpWithError() throws {
        home = try temporaryFolder()
        try FileManager.default.createDirectory(at: root.appendingPathComponent("conversations"), withIntermediateDirectories: true)
        summaries = try SQLite(root.appendingPathComponent("conversation_summaries.db"), readOnly: false)
        try summaries.run("CREATE TABLE conversation_summaries (conversation_id TEXT, title TEXT, workspace_uris TEXT, parent_conversation_id TEXT, not_fully_idle NUMERIC, killed NUMERIC, step_count INTEGER)")
    }
    override func tearDown() { summaries = nil; steps = [:]; try? FileManager.default.removeItem(at: home) }

    private func conversation(_ id: String = "main", title: String = "My chat", busy: Bool = false, killed: Bool = false, parent: String = "", count: Int64 = 99) throws {
        try summaries.run("DELETE FROM conversation_summaries WHERE conversation_id = ?", [.text(id)])
        try summaries.run("INSERT INTO conversation_summaries VALUES (?,?,?,?,?,?,?)", [.text(id), .text(title),
            .text(#"["file:///tmp/my%20project"]"#), .text(parent), .int(busy ? 1 : 0), .int(killed ? 1 : 0), .int(count)])
        guard steps[id] == nil else { return }
        steps[id] = try SQLite(root.appendingPathComponent("conversations/\(id).db"), readOnly: false)
        try steps[id]!.run("CREATE TABLE steps (idx INTEGER, step_type INTEGER, status INTEGER, metadata BLOB, step_payload BLOB)")
    }
    private func number(_ value: UInt64) -> [UInt8] {
        var v = value, out: [UInt8] = []
        repeat { out.append(UInt8(v & 127) | (v > 127 ? 128 : 0)); v >>= 7 } while v > 0
        return out
    }
    private func field(_ n: UInt64, _ bytes: [UInt8]) -> [UInt8] { number(n << 3 | 2) + number(UInt64(bytes.count)) + bytes }
    private func add(_ idx: Int64, _ type: Int64, _ minute: Double, id: String = "main", tool: String? = nil, text: [UInt64: String] = [:], status: Int64 = 3) throws {
        var meta = field(1, number(1 << 3) + number(UInt64(t(minute).timeIntervalSince1970)))
        if let tool { meta += field(4, field(1, Array("id-1".utf8)) + field(2, Array(tool.utf8))) }
        let payload = field(20, text.sorted { $0.key < $1.key }.flatMap { field($0.key, Array($0.value.utf8)) })
        try steps[id]!.run("INSERT INTO steps VALUES (?,?,?,?,?)", [.int(idx), .int(type), .int(status), .blob(Data(meta)), .blob(Data(payload))])
    }
    private func read(_ cursors: [String: Int64] = [:], now: Double = 20) throws -> Batch { try reader.read(since: t(-60), cursors: cursors, now: t(now)) }
    private func kinds(_ batch: Batch) -> [EventKind] { batch.events.map(\.kind) }

    func testTurn() throws {
        try conversation()
        try add(0, 14, 0); try add(1, 15, 1, text: [3: "Shall I think?"]); try add(2, 132, 2, tool: "run_command"); try add(3, 15, 3, text: [1: "All done."])
        let batch = try read()
        XCTAssertEqual(kinds(batch), [.turnStarted(byUser: true), .step(.run), .turnEnded(asks: nil)])
        XCTAssertEqual(batch.events.map(\.at), [t(0), t(2), t(3)])
        XCTAssertEqual(batch.sessions, [SessionInfo(key: key, title: "My chat", folder: "/tmp/my project", inTerminal: false)])
        XCTAssertEqual(kinds(try read(batch.cursors)), [])
    }

    func testFinalQuestion() throws {
        try conversation()
        try add(0, 14, 0); try add(1, 15, 1, text: [8: "Ship it?"])
        let batch = try read()
        XCTAssertEqual(kinds(batch).last, .turnEnded(asks: .endedWithQuestion))
        XCTAssertEqual(batch.questions[key]?.last?.text, "Ship it?")
    }

    /// Field 3 looks like private reasoning, so it must never decide anything or be shown.
    func testReasoningIsNeverUsed() throws {
        try conversation()
        try add(0, 14, 0); try add(1, 15, 1, text: [3: "Should I ask?"])
        let batch = try read()
        XCTAssertEqual(kinds(batch).last, .turnEnded(asks: nil))
        XCTAssertNil(batch.questions[key])
    }

    func testBusyConversationIsStillWorking() throws {
        try conversation(busy: true)
        try add(0, 14, 0); try add(1, 15, 1, text: [1: "Ship it?"])
        let batch = try read()
        XCTAssertEqual(kinds(batch), [.turnStarted(byUser: true)])
        try conversation(busy: false)
        XCTAssertEqual(kinds(try read(batch.cursors)), [.turnEnded(asks: .endedWithQuestion)])
    }

    /// Makes a conversation's file look as if it was last written at that minute.
    private func written(_ minute: Double) throws {
        for name in try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("conversations").path) {
            try FileManager.default.setAttributes([.modificationDate: t(minute)], ofItemAtPath: root.appendingPathComponent("conversations/\(name)").path)
        }
    }
    func testIdleDoesNotCountWhileTheSummaryLagsBehind() throws {
        try conversation(count: 2); try add(0, 14, 0); try add(1, 15, 1, text: [1: "All done."])
        var batch = try read(); XCTAssertEqual(kinds(batch).last, .turnEnded(asks: nil))
        // You write again. The summary still speaks of the turn before.
        try add(2, 14, 5); try written(5)
        batch = try read(batch.cursors, now: 5.1); XCTAssertEqual(kinds(batch), [.turnStarted(byUser: true)]); XCTAssertEqual(batch.alive, [key: true])
        try conversation(count: 3); try written(5)
        batch = try read(batch.cursors, now: 5.2); XCTAssertEqual(kinds(batch), [], "it has seen your message, but nothing has answered yet")
        try add(3, 15, 5.3, text: [1: "On it."]); try written(5.3)
        batch = try read(batch.cursors, now: 5.4); XCTAssertEqual(kinds(batch), [])
        try conversation(count: 4); try written(5.3)
        batch = try read(batch.cursors, now: 5.5); XCTAssertEqual(kinds(batch), [.turnEnded(asks: nil)]); XCTAssertEqual(batch.alive, [:])
    }
    func testASummaryThatNeverCatchesUpIsBelievedInTheEnd() throws {
        try conversation(count: 1); try add(0, 14, 0); try add(1, 15, 1); try written(1)
        let batch = try read(now: 1.5); XCTAssertEqual(kinds(batch), [.turnStarted(byUser: true)])
        XCTAssertEqual(kinds(try read(batch.cursors, now: 2.5)), [.turnEnded(asks: nil)], "nothing has happened for more than a minute")
    }
    func testAnAgentThatGoesOnAfterItsTurnWorksAgain() throws {
        try conversation(); try add(0, 14, 0); try add(1, 15, 1)
        let first = try read(); XCTAssertEqual(kinds(first).last, .turnEnded(asks: nil))
        try conversation(busy: true); try add(2, 15, 8)
        let batch = try read(first.cursors); XCTAssertEqual(kinds(batch), [.turnStarted(byUser: false)]); XCTAssertEqual(batch.events.first?.at, t(8), "a helper was done, for example")
    }

    func testABusyConversationIsAliveUntilItsFileHasBeenStillForHours() throws {
        try conversation(busy: true); try add(0, 14, 0); try add(1, 132, 1, tool: "run_command")
        for name in try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("conversations").path) {
            try FileManager.default.setAttributes([.modificationDate: t(1)], ofItemAtPath: root.appendingPathComponent("conversations/\(name)").path)
        }
        XCTAssertEqual(try read(now: 50).alive, [key: true]); XCTAssertEqual(try read(now: 50 * 3).alive, [:], "the app may have crashed")
        try conversation(busy: false); XCTAssertEqual(try read(now: 50).alive, [:])
    }

    func testEarlierTurnsEndWhereYouReplied() throws {
        try conversation(busy: true)
        try add(0, 14, 0); try add(1, 15, 1, text: [1: "Ship it?"]); try add(2, 14, 9); try add(3, 132, 10, tool: "edit_file"); try add(4, 14, 11)
        let batch = try read()
        XCTAssertEqual(kinds(batch), [.turnStarted(byUser: true), .turnEnded(asks: .endedWithQuestion), .turnStarted(byUser: true),
                                      .step(.edit), .turnEnded(asks: nil), .turnStarted(byUser: true)])
        XCTAssertEqual(batch.events[1].at, t(1))
    }

    func testKilledConversationIsNotWorking() throws {
        try conversation(busy: true, killed: true)
        try add(0, 14, 0); try add(1, 132, 1, tool: "run_command")
        XCTAssertEqual(kinds(try read()).last, .turnEnded(asks: nil))
    }

    func testToolNames() throws {
        try conversation(busy: true)
        let names = ["run_command", "read_file", "read_resource", "list_resources", "write_file", "edit_file", "call_mcp_tool", "webview_browser", "search_web", "new_tool"]
        for (i, name) in names.enumerated() { try add(Int64(i), 132, 1, tool: name) }
        XCTAssertEqual(kinds(try read()), [.step(.run), .step(.read), .step(.read), .step(.read), .step(.edit), .step(.edit), .step(.app), .step(.app), .step(.app)])
    }

    func testUnknownStepTypeIsIgnored() throws {
        try conversation(busy: true); try add(0, 14, 0); try add(1, 101, 1); try add(2, 999, 2)
        XCTAssertEqual(kinds(try read()), [.turnStarted(byUser: true)])
    }

    func testUnfinishedStepIsReadAgain() throws {
        try conversation(busy: true); try add(0, 14, 0); try add(1, 15, 1, status: 8)
        let batch = try read()
        try steps["main"]!.run("DELETE FROM steps WHERE idx = 1"); try add(1, 15, 2, text: [1: "Ship it?"])
        try conversation(busy: false)
        XCTAssertEqual(try read(batch.cursors).events.map(\.kind), [.turnEnded(asks: .endedWithQuestion)])
    }

    /// A step left half-done by a crash must not keep a stopped conversation working.
    func testIdleWinsOverAnUnfinishedStep() throws {
        try conversation(); try add(0, 14, 0); try add(1, 132, 1, tool: "run_command", status: 2)
        XCTAssertEqual(kinds(try read()).last, .turnEnded(asks: nil))
    }

    func testChildConversationIsAHelper() throws {
        try conversation(busy: true); try add(0, 14, 0)
        try conversation("kid", parent: "main"); try add(0, 14, 1, id: "kid"); try add(1, 15, 4, id: "kid", text: [1: "Ok?"])
        try conversation("busy-kid", busy: true, parent: "kid"); try add(0, 14, 2, id: "busy-kid")
        let batch = try read()
        XCTAssertEqual(batch.sessions.map(\.key), [key])
        XCTAssertTrue(batch.events.allSatisfy { $0.key == key })
        XCTAssertEqual(timeline(batch.events, notNow: [], alive: nil, now: t(20)).helpers, [
            Helper(id: "kid", start: t(1), end: t(4), slot: 0), Helper(id: "busy-kid", start: t(2), end: nil, slot: 1)])
        XCTAssertNil(batch.questions[key])
        XCTAssertEqual(kinds(try read(batch.cursors)), [])
    }

    func testOnlyRecentStepsAreRead() throws {
        try conversation(); try add(0, 14, -300); try add(1, 15, -299, text: [1: "Old?"]); try add(2, 14, 0); try add(3, 15, 1, text: [1: "New."])
        XCTAssertEqual(try read().events.map(\.at), [t(0), t(1)])
    }

    func testMissingColumnThrows() throws {
        try conversation()
        try summaries.run("ALTER TABLE conversation_summaries DROP COLUMN not_fully_idle")
        XCTAssertThrowsError(try read())
    }

    func testStepsInANewFormatThrow() throws {
        try conversation(); try add(0, 14, 0)
        try steps["main"]!.run("ALTER TABLE steps RENAME COLUMN step_type TO kind")
        XCTAssertThrowsError(try read())
    }

    func testOneUnreadableConversationLeavesTheOthers() throws {
        try conversation(); try add(0, 14, 0); try add(1, 15, 1); try conversation("new")
        try steps["new"]!.run("DROP TABLE steps")
        XCTAssertEqual(kinds(try read()), [.turnStarted(byUser: true), .turnEnded(asks: nil)])
    }

    func testMissingFolderThrows() throws {
        summaries = nil
        try FileManager.default.removeItem(at: root)
        XCTAssertThrowsError(try read())
    }
}
