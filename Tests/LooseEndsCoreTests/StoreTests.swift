import XCTest
@testable import LooseEndsCore

final class StoreTests: XCTestCase {
    private var folder: URL!
    private var file: URL { folder.appendingPathComponent("inner/store.sqlite") }
    private let key = SessionKey(tool: .codex, id: "s1")
    private let now = Date(timeIntervalSince1970: 1_800_000_000.123)

    override func setUpWithError() throws { folder = try temporaryFolder() }
    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    private func event(_ source: String, hoursAgo: Double = 0, _ kind: EventKind = .step(.run)) -> SessionEvent {
        SessionEvent(key: key, at: now.addingTimeInterval(-hoursAgo * 3600), kind: kind, source: source)
    }
    private var info: SessionInfo { SessionInfo(key: key, title: "It's a \"title\"", folder: "/tmp/x", inTerminal: true) }

    func testRoundTrip() throws {
        let store = try Store(url: file)
        let events = [event("a", hoursAgo: 2, .turnStarted(byUser: true)), event("b", hoursAgo: 1, .askOpened(.plan, id: "q")),
                      event("c", .turnEnded(asks: .box))]
        try store.save(sessions: [info], events: events.reversed(), cursors: ["f": 42])
        XCTAssertEqual(try store.events(since: now.addingTimeInterval(-86400))[key], events)
        XCTAssertEqual(try store.events(since: now.addingTimeInterval(-5400))[key]?.count, 2)
        XCTAssertEqual(try store.sessions(), [info])
        XCTAssertEqual(try store.cursor("f"), 42)
        XCTAssertNil(try store.cursor("other"))
        try store.setNotNow(key, at: now)
        XCTAssertEqual(try store.notNow(key), [now])
        try store.setClosed(key, at: now.addingTimeInterval(-60)); try store.setClosed(key, at: now)
        XCTAssertEqual(try store.closed(), [key: now])
        try store.reopenAll()
        XCTAssertEqual(try store.closed(), [:])
    }

    func testSavingTwiceKeepsOne() throws {
        let store = try Store(url: file)
        try store.save(sessions: [info], events: [event("a", hoursAgo: 1)], cursors: [:])
        try store.save(sessions: [info], events: [event("a")], cursors: [:])
        // The later reading wins: a helper's end can move.
        XCTAssertEqual(try store.events(since: .distantPast)[key], [event("a")])
        XCTAssertEqual(try store.sessions().count, 1)
    }

    func testPruneDropsOlderThanTwoDays() throws {
        let store = try Store(url: file)
        let old = SessionInfo(key: SessionKey(tool: .claude, id: "old"), title: "", folder: "", inTerminal: false)
        try store.save(sessions: [info, old], events: [event("a", hoursAgo: 49), event("b", hoursAgo: 47),
            SessionEvent(key: old.key, at: now.addingTimeInterval(-49 * 3600), kind: .closed, source: "x")], cursors: [:])
        try store.setNotNow(key, at: now.addingTimeInterval(-49 * 3600))
        try store.setClosed(key, at: now.addingTimeInterval(-49 * 3600))
        try store.prune(before: now.addingTimeInterval(-48 * 3600))
        XCTAssertEqual(try store.events(since: .distantPast)[key]?.map(\.source), ["b"])
        XCTAssertEqual(try store.sessions(), [info])
        XCTAssertEqual(try store.notNow(key), [])
        XCTAssertEqual(try store.closed(), [:])
    }

    func testCursorSurvivesReopen() throws {
        try Store(url: file).save(sessions: [], events: [], cursors: ["f": 1])
        try Store(url: file).save(sessions: [], events: [], cursors: ["f": 7])
        XCTAssertEqual(try Store(url: file).cursor("f"), 7)
    }

    func testOnlyOwnerCanRead() throws {
        _ = try Store(url: file)
        let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)
    }

    func testDamagedFileIsReplaced() throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 0x5A, count: 9000).write(to: file)
        let store = try Store(url: file)
        XCTAssertEqual(try store.sessions(), [])
        try store.save(sessions: [info], events: [], cursors: [:])
        XCTAssertEqual(try store.sessions(), [info])
    }
}
