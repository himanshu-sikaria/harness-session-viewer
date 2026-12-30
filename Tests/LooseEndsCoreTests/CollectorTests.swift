import XCTest
@testable import LooseEndsCore

private final class StubReader: SessionReader {
    let tool: Tool
    var roots: [URL]
    private let lock = NSLock()
    private var _reads: [(since: Date, cursors: [String: Int64])] = []
    private var _result: Result<Batch, Error> = .success(Batch())
    var reads: [(since: Date, cursors: [String: Int64])] { lock.withLock { _reads } }
    var result: Result<Batch, Error> { get { lock.withLock { _result } } set { lock.withLock { _result = newValue } } }

    var olderTakes: TimeInterval = 0, failsOnce = false

    init(_ tool: Tool, roots: [URL] = []) { self.tool = tool; self.roots = roots }
    private var _changed: [[URL]?] = []
    var changed: [[URL]?] { lock.withLock { _changed } }
    func read(since: Date, cursors: [String: Int64], now: Date, changed: [URL]?) throws -> Batch {
        lock.withLock { _changed.append(changed) }
        return try read(since: since, cursors: cursors, now: now)
    }
    func read(since: Date, cursors: [String: Int64], now: Date) throws -> Batch {
        if since.timeIntervalSinceNow < -3600 { Thread.sleep(forTimeInterval: olderTakes) }
        if failsOnce { failsOnce = false; throw CocoaError(.fileReadUnknown) }
        return try lock.withLock { _reads.append((since, cursors)); return try _result.get() }
    }
}

final class CollectorTests: XCTestCase {
    private var folder: URL!
    private var file: URL { folder.appendingPathComponent("store/store.sqlite") }
    override func setUpWithError() throws { folder = try temporaryFolder() }
    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    private func batch(_ tool: Tool, question: String? = nil) -> Batch {
        let key = SessionKey(tool: tool, id: "s"), at = Date().addingTimeInterval(-60)
        var batch = Batch()
        batch.sessions = [SessionInfo(key: key, title: "T", folder: "/tmp", inTerminal: false)]
        batch.events = [SessionEvent(key: key, at: at, kind: .turnEnded(asks: question == nil ? nil : .endedWithQuestion), source: "e")]
        batch.cursors = ["file": 9]
        batch.alive = [key: true]
        if let question { batch.questions[key] = [Asked(at: at, text: "An older one?"), Asked(at: at, text: question)] }
        return batch
    }
    /// Starts, and waits until `done` holds after some change.
    private func run(_ collector: Collector, until done: @escaping () -> Bool) {
        let reached = expectation(description: "reached")
        reached.assertForOverFulfill = false
        collector.start { if done() { reached.fulfill() } }
        wait(for: [reached], timeout: 5)
    }

    func testOneBrokenReaderLeavesTheOthers() throws {
        let good = StubReader(.claude), bad = StubReader(.antigravity)
        good.result = .success(batch(.claude)); bad.result = .failure(CocoaError(.fileNoSuchFile))
        let collector = Collector(readers: [bad, good], store: try Store(url: file))
        run(collector) { good.reads.count >= 2 && !collector.problems.isEmpty }
        collector.stop()
        XCTAssertEqual(collector.problems, [.antigravity: "Can't read Antigravity right now"])
        XCTAssertEqual(try Store(url: file).sessions().map(\.key.tool), [.claude])
        XCTAssertEqual(collector.alive(for: SessionKey(tool: .claude, id: "s")), true)
    }

    func testWorkAProjectDoesOnThisMacShowsOnTheProject() throws {
        let mac = StubReader(.claude), cloud = StubReader(.cloud), store = try Store(url: file)
        let local = SessionKey(tool: .claude, id: "s"), project = SessionKey(tool: .cloud, id: "chan_1"), now = Date()
        var here = batch(.claude); here.sessions[0].title = "explore"; here.progress[local] = TaskCount(done: 1, total: 4)
        here.events = [SessionEvent(key: local, at: now.addingTimeInterval(-20), kind: .turnStarted(byUser: true), source: "a"), SessionEvent(key: local, at: now.addingTimeInterval(-10), kind: .step(.app), source: "b")]
        var details = Details(); details.inProject = true; details.cloud = "session_t"; details.latest = "Record the demo"; details.step = "Film it"; here.details[local] = details
        mac.result = .success(here)
        var there = Batch(); there.present = [project]; there.sessions = [SessionInfo(key: project, title: "Garden", folder: "Claude project", inTerminal: false)]
        there.events = [SessionEvent(key: project, at: now.addingTimeInterval(-30), kind: .turnStarted(byUser: false), source: "c")]; there.alive[project] = true
        var whole = Details(); whole.project = "chan_1"; there.details[project] = whole
        cloud.result = .success(there)
        let collector = Collector(readers: [mac, cloud], store: store, every: 0.05)
        @Sendable func rows() -> [Row] { (try? collector.snapshot().sessions) ?? [] }
        func wait(_ why: String, until done: @escaping @Sendable ([Row]) -> Bool) {
            let reached = expectation(description: why); reached.assertForOverFulfill = false
            @Sendable func check() { collector.later(0.02) { if done(rows()) { reached.fulfill() } else { check() } } }
            check(); self.wait(for: [reached], timeout: 5)
        }
        collector.start {}
        wait("the project alone, while nobody knows yet whose work it is") { $0.map(\.title) == ["Garden"] && $0[0].progress == nil }
        whole.members = ["session_t"]; there.details[project] = whole; cloud.result = .success(there)
        wait("then with what goes on here") { $0.map(\.title) == ["Garden"] && $0[0].progress == TaskCount(done: 1, total: 4) }
        collector.later(0) {
            let row = rows()[0]; XCTAssertEqual(row.status, "Using an app"); XCTAssertEqual(row.lines.map(\.text), ["Film it", "Record the demo"])
        }
        collector.show(.cloud, false)
        wait("with the cloud off, what runs here still shows") { $0.map(\.title) == ["explore"] }
        collector.stop()
    }

    /// The cloud only knows about turns. A recording that a thread left running here is still the project's work.
    func testAProjectWorksWhileACommandItStartedOnThisMacRuns() throws {
        let mac = StubReader(.claude), cloud = StubReader(.cloud), now = Date(), project = SessionKey(tool: .cloud, id: "chan_1")
        func at(_ key: SessionKey, _ seconds: Double, _ kind: EventKind) -> SessionEvent { SessionEvent(key: key, at: now.addingTimeInterval(-seconds), kind: kind, source: "\(key.id) \(seconds)") }
        let one = SessionKey(tool: .claude, id: "one"), two = SessionKey(tool: .claude, id: "two"); var here = Batch()
        for (key, name) in [(one, "session_1"), (two, "session_2")] {
            here.sessions.append(SessionInfo(key: key, title: "explore", folder: "/tmp/explore", inTerminal: false))
            var details = Details(); details.inProject = true; details.cloud = name; details.latest = key.id; here.details[key] = details
        }
        here.events = [at(one, 300, .turnStarted(byUser: false)), at(one, 290, .commandStarted(id: "c")), at(two, 200, .step(.edit))]
        here.alive = [one: true, two: false]; mac.result = .success(here)
        var there = Batch(); there.present = [project]; there.sessions = [SessionInfo(key: project, title: "Garden", folder: "Claude project", inTerminal: false)]
        there.events = [at(project, 310, .turnStarted(byUser: false)), at(project, 180, .turnEnded(asks: nil))]; there.alive[project] = false; there.endings[project] = .toReview
        var whole = Details(); whole.project = "chan_1"; whole.members = ["session_1", "session_2"]; whole.threads = ["session_2", "session_1"]
        whole.parts = [Line(name: "Thread", text: "Cut", note: "ready for review"), Line(name: "Thread", text: "Film", note: "ready for review")]; there.details[project] = whole
        cloud.result = .success(there)
        func row() throws -> Row {
            let collector = Collector(readers: [mac, cloud], store: try Store(url: file)); run(collector) { mac.reads.count >= 2 && cloud.reads.count >= 2 }; collector.stop()
            let rows = try collector.snapshot().sessions; XCTAssertEqual(rows.map(\.title), ["Garden"]); return rows[0]
        }
        let busy = try row(); XCTAssertEqual(busy.state, .working); XCTAssertEqual(busy.status, "Running a command")
        XCTAssertEqual(busy.lines, [Line(name: "Latest", text: "one"), Line(name: "Thread", text: "Film", note: "working"), Line(name: "Thread", text: "Cut", note: "ready for review")])
        here.events.append(at(one, 60, .commandEnded(id: "c"))); here.alive[one] = false; mac.result = .success(here)
        let done = try row(); XCTAssertEqual(done.state, .yourTurn); XCTAssertEqual(done.status, "Finished 1 min ago, ready for review")
    }

    func testAProjectsWorkThatNobodyClaimsShowsAfterAWhile() throws {
        let mac = StubReader(.claude), cloud = StubReader(.cloud); var here = batch(.claude), details = Details(); details.inProject = true
        here.details[SessionKey(tool: .claude, id: "s")] = details; mac.result = .success(here)
        let collector = Collector(readers: [mac, cloud], store: try Store(url: file)); run(collector) { mac.reads.count >= 2 }; collector.stop()
        XCTAssertEqual(try collector.snapshot().sessions.count, 0); XCTAssertEqual(try collector.snapshot(now: Date().addingTimeInterval(200)).sessions.count, 1)
    }

    func testAProjectClosedUnderItsChatsIdStaysClosed() throws {
        let cloud = StubReader(.cloud), store = try Store(url: file), project = SessionKey(tool: .cloud, id: "s")
        var there = batch(.cloud), details = Details(); details.members = ["session_t"]; there.details[project] = details; cloud.result = .success(there)
        try store.setClosed(SessionKey(tool: .cloud, id: "session_t"), at: Date())
        let collector = Collector(readers: [cloud], store: store); run(collector) { cloud.reads.count >= 2 }; collector.stop()
        let snapshot = try collector.snapshot(); XCTAssertEqual(snapshot.sessions.count, 0); XCTAssertEqual(snapshot.hidden, 1)
        XCTAssertNotNil(try Store(url: file).closed()[project], "and the next start knows it at once")
    }

    func testSaysHowToSignInAgain() throws {
        let cloud = StubReader(.cloud); cloud.result = .failure(SignedOut())
        let collector = Collector(readers: [cloud], store: try Store(url: file))
        run(collector) { !collector.problems.isEmpty }
        collector.stop()
        XCTAssertEqual(collector.problems, [.cloud: "Claude Code is signed out, so cloud sessions can't be read. To sign in, run claude auth login in Terminal"])
    }

    func testAToolThatIsNotInstalledIsNoProblem() throws {
        let missing = StubReader(.codex, roots: [folder.appendingPathComponent("not-here")]), broken = StubReader(.antigravity, roots: [folder])
        missing.result = .failure(CocoaError(.fileNoSuchFile)); broken.result = .failure(CocoaError(.fileNoSuchFile))
        let collector = Collector(readers: [missing, broken], store: try Store(url: file))
        run(collector) { !collector.problems.isEmpty && missing.reads.count >= 2 }
        collector.stop()
        XCTAssertEqual(collector.problems, [.antigravity: "Can't read Antigravity right now"])
    }

    func testProblemClearsWhenReadingWorksAgain() throws {
        let reader = StubReader(.codex)
        reader.result = .failure(CocoaError(.fileNoSuchFile))
        let collector = Collector(readers: [reader], store: try Store(url: file), every: 0.05, retries: [0.1, 0.2])
        let broke = expectation(description: "broke"), mended = expectation(description: "mended")
        broke.assertForOverFulfill = false; mended.assertForOverFulfill = false
        collector.start {
            if collector.problems.isEmpty { mended.fulfill() } else { broke.fulfill() }
        }
        wait(for: [broke], timeout: 5)
        reader.result = .success(batch(.codex))
        wait(for: [mended], timeout: 5)
        collector.stop()
        XCTAssertEqual(try Store(url: file).sessions().count, 1)
    }

    func testRecentLoadsBeforeOlder() throws {
        let reader = StubReader(.claude)
        reader.result = .success(batch(.claude))
        let collector = Collector(readers: [reader], store: try Store(url: file), every: 0.05)
        run(collector) { reader.reads.count >= 4 }
        collector.stop()
        let reads = reader.reads
        XCTAssertEqual(-reads[0].since.timeIntervalSinceNow, 40 * 60, accuracy: 10)
        XCTAssertEqual(-reads[1].since.timeIntervalSinceNow, 24 * 3600, accuracy: 10)
        XCTAssertEqual(reads[0].cursors, [:])
        XCTAssertEqual(-reads[2].since.timeIntervalSinceNow, 96 * 3600, accuracy: 10, "a question from Friday may still be open on Monday")
        XCTAssertEqual(reads[1].cursors, [:])
        XCTAssertEqual(reads[2].cursors, [:])
        XCTAssertEqual(reads[3].cursors, ["file": 9])
    }

    func testAQuestionOutlivesAWeekend() throws {
        let key = SessionKey(tool: .claude, id: "s"), store = try Store(url: file)
        try store.save(sessions: [SessionInfo(key: key, title: "T", folder: "/tmp", inTerminal: false)],
                       events: [SessionEvent(key: key, at: Date().addingTimeInterval(-70 * 3600), kind: .turnEnded(asks: .question), source: "e")])
        let collector = Collector(readers: [], store: store, every: 0.05)
        var ticks = 0, state: State?
        run(collector) { ticks += 1; state = try? collector.snapshot().sessions.first?.state; return ticks > 6 }
        collector.stop()
        XCTAssertEqual(state, .needsYou)
    }

    func testFirstSessionsShowBeforeTheOlderDaysLoadAndQuittingIsQuick() throws {
        let reader = StubReader(.claude)
        reader.result = .success(batch(.claude)); reader.olderTakes = 1
        let collector = Collector(readers: [reader], store: try Store(url: file))
        let shown = expectation(description: "shown"), start = Date()
        shown.assertForOverFulfill = false
        collector.start { collector.later(0) { shown.fulfill() } }
        wait(for: [shown], timeout: 5)
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.8)
        collector.stop()
        XCTAssertLessThan(Date().timeIntervalSince(start), 1.8, "only the pass under way may finish")
    }

    func testOneFailedReadIsTriedAgainAtOnce() throws {
        let reader = StubReader(.codex)
        reader.result = .success(batch(.codex)); reader.failsOnce = true
        let collector = Collector(readers: [reader], store: try Store(url: file))
        let first = expectation(description: "first")
        first.assertForOverFulfill = false
        collector.start { XCTAssertEqual(collector.problems, [:]); first.fulfill() }
        wait(for: [first], timeout: 5)
        collector.stop()
    }

    func testQuestionsAndDetailsNeverReachTheStore() throws {
        let reader = StubReader(.claude)
        var one = batch(.claude, question: "Zebra crossing?"), details = Details()
        details.latest = "Zebra painted"; details.step = "Zebra step"; details.parts = [Line(name: "Helper", text: "Zebra helper")]; one.details[SessionKey(tool: .claude, id: "s")] = details
        reader.result = .success(one)
        let collector = Collector(readers: [reader], store: try Store(url: file))
        run(collector) { reader.reads.count >= 2 }
        collector.stop()
        XCTAssertEqual(collector.question(for: SessionKey(tool: .claude, id: "s")), "Zebra crossing?")
        XCTAssertEqual(collector.details(for: SessionKey(tool: .claude, id: "s")), details)
        XCTAssertEqual(try Collector(readers: [reader], store: Store(url: file)).snapshot().sessions.first?.lines, [], "a new start knows none of it")
        for name in try FileManager.default.contentsOfDirectory(atPath: file.deletingLastPathComponent().path) {
            let data = try Data(contentsOf: file.deletingLastPathComponent().appendingPathComponent(name))
            XCTAssertNil(data.range(of: Data("Zebra".utf8)), name)
        }
    }

    func testAChangedFileIsNoticedWithinTwoSeconds() throws {
        let watched = folder.appendingPathComponent("watched")
        try FileManager.default.createDirectory(at: watched, withIntermediateDirectories: true)
        let reader = StubReader(.claude, roots: [watched]), other = StubReader(.codex)
        reader.result = .success(batch(.claude)); other.result = .success(batch(.codex))
        let collector = Collector(readers: [reader, other], store: try Store(url: file), every: 60)
        run(collector) { reader.reads.count >= 2 && other.reads.count >= 2 }
        Thread.sleep(forTimeInterval: 0.3)
        let before = reader.reads.count, others = other.reads.count, start = Date()
        try Data("x".utf8).write(to: watched.appendingPathComponent("new.jsonl"))
        while reader.reads.count == before, Date().timeIntervalSince(start) < 5 { Thread.sleep(forTimeInterval: 0.02) }
        collector.stop()
        XCTAssertLessThan(Date().timeIntervalSince(start), 2)
        XCTAssertEqual(reader.changed.last??.map { $0.standardizedFileURL.path }, [watched.standardizedFileURL.path], "it is told where to look")
        XCTAssertEqual(other.reads.count, others)
    }

    func testASessionThatIsGoneFromItsToolIsLeftOutUntilItIsBack() throws {
        let reader = StubReader(.cloud), key = SessionKey(tool: .cloud, id: "s")
        var here = batch(.cloud, question: "Ship it?"); here.present = [key]; reader.result = .success(here)
        let collector = Collector(readers: [reader], store: try Store(url: file), every: 0.05)
        func sees(_ count: Int) { let met = expectation(description: "\(count)"); met.assertForOverFulfill = false
            collector.later(0) { @Sendable func look() { if try! collector.snapshot().sessions.count == count { met.fulfill() } else { collector.later(0.02) { look() } } }; look() }
            wait(for: [met], timeout: 5) }
        run(collector) { reader.reads.count >= 3 }
        sees(1); var gone = Batch(); gone.present = []; reader.result = .success(gone); sees(0)
        reader.result = .failure(CocoaError(.fileNoSuchFile)); Thread.sleep(forTimeInterval: 0.2); sees(0)
        collector.stop()
        // Archived while the app was closed.
        let again = StubReader(.cloud); again.result = .success(gone)
        let later = Collector(readers: [again], store: try Store(url: file)); run(later) { again.reads.count >= 3 }; later.stop()
        XCTAssertEqual(try later.snapshot().sessions.count, 0)
    }

    /// Until the first look comes back, the reader has nothing to say.
    func testWhatWasGoneStaysAwayWhileTheNextStartIsStillLooking() throws {
        let thread = SessionKey(tool: .cloud, id: "s"), chat = SessionKey(tool: .cloud, id: "chat"), new = SessionKey(tool: .cloud, id: "new")
        func batch(_ keys: [SessionKey], present: Set<SessionKey>?) -> Batch {
            var all = Batch(); all.present = present
            for key in keys { all.sessions.append(SessionInfo(key: key, title: key.id, folder: "", inTerminal: false)); all.events.append(SessionEvent(key: key, at: Date().addingTimeInterval(-60), kind: .turnEnded(asks: nil), source: "e")) }
            return all
        }
        func start(_ result: Batch) throws -> [String] {
            let reader = StubReader(.cloud); reader.result = .success(result)
            let collector = Collector(readers: [reader], store: try Store(url: file)); run(collector) { reader.reads.count >= 3 }; collector.stop()
            return try collector.snapshot().sessions.map(\.id).sorted()
        }
        XCTAssertEqual(try start(batch([thread, chat], present: nil)), ["chat", "s"], "nothing is known to be gone")
        XCTAssertEqual(try start(batch([chat], present: [chat])), ["chat"])
        XCTAssertEqual(try start(Batch()), ["chat"], "the next start, before it has looked")
        XCTAssertEqual(try start(batch([new], present: nil)), ["chat", "new"], "a list cut short still brings what is on it")
        XCTAssertEqual(try start(batch([], present: [])), []); XCTAssertEqual(try start(Batch()), [])
    }

    func testNotNowTurnsRedOffInTheSnapshot() throws {
        let reader = StubReader(.claude)
        reader.result = .success(batch(.claude, question: "Ship it?"))
        let collector = Collector(readers: [reader], store: try Store(url: file))
        let red = expectation(description: "red"), calm = expectation(description: "calm")
        red.assertForOverFulfill = false; calm.assertForOverFulfill = false
        collector.start {
            guard let row = try? collector.snapshot().sessions.first else { return }
            if row.state == .needsYou, row.question == "Ship it?" { red.fulfill() }
            if row.state == .yourTurn, row.question == nil { calm.fulfill() }
        }
        wait(for: [red], timeout: 5)
        collector.notNow(SessionKey(tool: .claude, id: "s"))
        wait(for: [calm], timeout: 5)
        collector.stop()
    }

    func testCloseTakesASessionOutAndReopenBringsItBack() throws {
        let reader = StubReader(.claude), key = SessionKey(tool: .claude, id: "s")
        reader.result = .success(batch(.claude, question: "Ship it?"))
        let collector = Collector(readers: [reader], store: try Store(url: file))
        func expectRows(_ count: Int, line: UInt = #line) {
            let done = expectation(description: "read")
            collector.later(0) { XCTAssertEqual(try? collector.snapshot().sessions.count, count, line: line); done.fulfill() }
            wait(for: [done], timeout: 5)
        }
        run(collector) { reader.reads.count >= 3 }
        expectRows(1)
        collector.close(key, at: Date())
        expectRows(0)
        collector.reopenAll()
        expectRows(1)
        collector.stop()
    }

    func testAHiddenToolIsNeitherReadNorShown() throws {
        let cloud = StubReader(.cloud), other = StubReader(.codex)
        cloud.result = .success(batch(.cloud)); other.result = .success(batch(.codex))
        let collector = Collector(readers: [cloud, other], store: try Store(url: file), every: 0.05)
        func expectTools(_ tools: Set<Tool>, line: UInt = #line) {
            let done = expectation(description: "read")
            collector.later(0) { XCTAssertEqual((try? collector.snapshot().sessions.map(\.tool)).map(Set.init), tools, line: line); done.fulfill() }
            wait(for: [done], timeout: 5)
        }
        run(collector) { cloud.reads.count >= 4 }
        expectTools([.cloud, .codex])
        cloud.result = .failure(CocoaError(.fileNoSuchFile))
        while collector.problems.isEmpty { Thread.sleep(forTimeInterval: 0.02) }
        collector.show(.cloud, false)
        expectTools([.codex])
        XCTAssertEqual(collector.problems, [:], "nor is its problem")
        let reads = cloud.reads.count
        Thread.sleep(forTimeInterval: 0.3)
        XCTAssertEqual(cloud.reads.count, reads)
        cloud.result = .success(batch(.cloud))
        collector.show(.cloud, true)
        expectTools([.cloud, .codex])
        XCTAssertGreaterThan(cloud.reads.count, reads, "read at once, even after a failure")
        collector.stop()
    }

    func testAToolHiddenFromTheStartIsNeverRead() throws {
        let cloud = StubReader(.cloud), collector = Collector(readers: [cloud], store: try Store(url: file), every: 0.05)
        collector.show(.cloud, false)
        var ticks = 0
        run(collector) { ticks += 1; return ticks > 5 }
        collector.stop()
        XCTAssertEqual(cloud.reads.count, 0)
    }

    func testOneToolCanBeReadAgainAtOnce() throws {
        let cloud = StubReader(.cloud), other = StubReader(.codex)
        let collector = Collector(readers: [cloud, other], store: try Store(url: file), every: 60)
        run(collector) { cloud.reads.count >= 3 && other.reads.count >= 3 }
        cloud.result = .success(batch(.cloud))
        let done = expectation(description: "read")
        collector.readNow(.cloud)
        collector.later(0) { done.fulfill() }
        wait(for: [done], timeout: 5)
        XCTAssertEqual(cloud.reads.count, 4); XCTAssertEqual(other.reads.count, 3)
        collector.stop()
    }

    func testMinutesKeepCountingWhileEveryReaderFails() throws {
        let reader = StubReader(.codex)
        reader.result = .failure(CocoaError(.fileNoSuchFile))
        let collector = Collector(readers: [reader], store: try Store(url: file), every: 0.05, retries: [60])
        let ticks = expectation(description: "ticks")
        ticks.expectedFulfillmentCount = 5; ticks.assertForOverFulfill = false
        collector.start { ticks.fulfill() }
        wait(for: [ticks], timeout: 5)
        collector.stop()
    }
}
