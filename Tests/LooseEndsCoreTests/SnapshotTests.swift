import XCTest
@testable import LooseEndsCore

final class SnapshotTests: XCTestCase {
    private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private func ago(_ minutes: Double) -> Date { now.addingTimeInterval(-minutes * 60) }

    private func session(_ id: String, question: String? = nil, _ events: (Double, EventKind)...) -> SessionInput {
        let key = SessionKey(tool: .claude, id: id)
        return SessionInput(info: SessionInfo(key: key, title: "Title \(id)", folder: "/tmp", inTerminal: false),
                            events: events.enumerated().map { SessionEvent(key: key, at: ago($1.0), kind: $1.1, source: "\($0)") },
                            notNow: [], alive: true, question: question)
    }
    private func make(_ sessions: [SessionInput], problems: [Tool: String] = [:]) -> Snapshot {
        makeSnapshot(sessions, problems: problems, now: now)
    }

    func testHeadline() {
        let working = session("a", (5, .turnStarted(byUser: true))), other = session("b", (5, .turnStarted(byUser: true)))
        let waiting = session("c", (9, .turnStarted(byUser: true)), (5, .turnEnded(asks: .box)))
        XCTAssertEqual(make([working, other, waiting]).headline, "Two working, one needs you")
        XCTAssertEqual(make([]).headline, "Nobody working, nobody needs you")
        XCTAssertEqual(make([waiting, session("d", (3, .turnEnded(asks: .box)))]).headline, "Nobody working, two need you")
        XCTAssertEqual(make((0..<14).map { session("\($0)", (5, .turnStarted(byUser: true))) }).headline, "14 working, nobody needs you")
    }

    func testWaitedCountsAtMostSixtyMinutesPerQuestion() {
        XCTAssertEqual(make([session("a", (480, .turnEnded(asks: .question)))]).waitedMinutes, 60)
        XCTAssertEqual(make([session("a", (480, .turnEnded(asks: .question)), (470, .turnStarted(byUser: true)), (20, .turnEnded(asks: .box)))]).waitedMinutes, 30)
    }

    func testWaitedLooksBackTwentyFourHours() {
        let old = session("a", (1500, .turnEnded(asks: .question)), (1430, .turnStarted(byUser: true)), (1429, .turnEnded(asks: nil)))
        XCTAssertEqual(make([old]).waitedMinutes, 10)
    }

    func testProgressShowsOnlyWhileThereIsSomethingLeftToDo() {
        func shown(_ kind: EventKind, _ progress: TaskCount?) -> TaskCount? {
            var one = session("a", (5, kind)); one.progress = progress
            return make([one]).light.sessions.first?.progress
        }
        XCTAssertEqual(shown(.turnStarted(byUser: true), TaskCount(done: 4, total: 7)), TaskCount(done: 4, total: 7))
        XCTAssertEqual(shown(.turnEnded(asks: .box), TaskCount(done: 4, total: 7)), TaskCount(done: 4, total: 7))
        XCTAssertNil(shown(.turnEnded(asks: nil), TaskCount(done: 4, total: 7)))
        XCTAssertNil(shown(.turnStarted(byUser: true), TaskCount(done: 0, total: 0)))
        XCTAssertNil(shown(.turnStarted(byUser: true), TaskCount(done: 1, total: 1)))
    }

    func testARowNamesItsFolderUnlessTheTitleAlreadyDoes() {
        func folder(_ path: String, title: String = "T") -> String? {
            let key = SessionKey(tool: .claude, id: "a")
            return make([SessionInput(info: SessionInfo(key: key, title: title, folder: path, inTerminal: false),
                                      events: [SessionEvent(key: key, at: ago(1), kind: .turnStarted(byUser: true), source: "e")], notNow: [], alive: true, question: nil)]).light.sessions.first?.folder
        }
        XCTAssertEqual(folder("/tmp/example-shop"), "example-shop")
        for none in ["", "/"] { XCTAssertNil(folder(none), none) }
        XCTAssertNil(folder("/tmp/example-shop", title: "example-shop"))
    }

    private func card(_ id: String = "a", _ events: (Double, EventKind)..., question: String? = nil, progress: TaskCount? = nil, folder: String = "/tmp/example-shop", edit: (inout Details) -> Void) -> Row? {
        let key = SessionKey(tool: .claude, id: id)
        var one = SessionInput(info: SessionInfo(key: key, title: "T", folder: folder, inTerminal: false),
                               events: events.enumerated().map { SessionEvent(key: key, at: ago($1.0), kind: $1.1, source: "\($0)") }, notNow: [], alive: true, question: question)
        var details = Details(); edit(&details); one.details = details; one.progress = progress
        return make([one]).light.sessions.first
    }
    private func text(_ row: Row?) -> [String] { row?.lines.map { "\($0.name): \($0.text)" } ?? [] }

    func testACardSaysWhichStepComesNowAndWhichIsNext() {
        func fill(_ d: inout Details) { d.step = "Write the tests"; d.next = "Run them"; d.latest = "Edit Shop.swift" }
        let left = TaskCount(done: 1, total: 4)
        XCTAssertEqual(text(card("a", (12, .turnStarted(byUser: true)), progress: left, edit: fill)), ["Now: Write the tests", "Next: Run them", "Latest: Edit Shop.swift"])
        XCTAssertEqual(text(card("a", (12, .turnStarted(byUser: true)), (1, .turnEnded(asks: nil)), progress: left, edit: fill)), ["Latest: Edit Shop.swift"], "a finished one is on no step")
    }

    func testACardSaysWhereItWorksWithWhatAndForHowLong() {
        func fill(_ d: inout Details) { d.branch = "main"; d.model = "Opus 5.6" }
        XCTAssertEqual(card("a", (12, .turnStarted(byUser: true)), edit: fill)?.facts, ["example-shop", "branch main", "Opus 5.6", "12 min so far"])
        XCTAssertEqual(card("a", (0.5, .turnStarted(byUser: true)), folder: "") { $0.branch = "HEAD" }?.facts, [], "no branch, and it only just began")
        XCTAssertEqual(card("a", (12, .turnStarted(byUser: true)), (5, .turnEnded(asks: nil)), edit: fill)?.facts, ["example-shop", "branch main", "Opus 5.6"], "the status already says when")
    }

    func testACardDoesNotRepeatTheQuestion() {
        XCTAssertEqual(text(card("a", (5, .turnEnded(asks: .endedWithQuestion)), question: "Ship it?") { $0.latest = "Tests pass. Ship it?" }), [])
        XCTAssertEqual(text(card("a", (5, .turnEnded(asks: .box)), question: "Ship it?") { $0.latest = "Tests pass." }), ["Latest: Tests pass."])
    }

    func testACardNamesAFewPartsAndCountsTheRest() {
        func threads(_ n: Int) -> [String] { text(card("a", (5, .turnStarted(byUser: true))) { $0.parts = (1...n).map { Line(name: "Thread", text: "T\($0)") } }) }
        XCTAssertEqual(threads(2), ["Thread: T1", "Thread: T2"])
        XCTAssertEqual(threads(5), ["Thread: T1", "Thread: T2", "Thread: T3", "Thread: and 2 more"])
    }

    func testARowKnowsItsProject() { XCTAssertEqual(card("a", (5, .turnStarted(byUser: true))) { $0.project = "chan_01Ex" }?.project, "chan_01Ex") }

    func testOrder() {
        let rows = make([
            session("closed", (9, .turnStarted(byUser: true)), (8, .closed)),
            session("done", (9, .turnEnded(asks: nil))),
            session("busy", (9, .turnStarted(byUser: true))),
            session("new", (2, .turnEnded(asks: .box))),
            session("old", (90, .turnEnded(asks: .box))),
        ]).sessions
        XCTAssertEqual(rows.map(\.id), ["old", "new", "busy", "done", "closed"])
    }

    func testSessionsQuietForADayAreLeftOut() {
        XCTAssertEqual(make([session("a", (2000, .turnStarted(byUser: true)), (1900, .closed)), session("empty")]).sessions.count, 0)
        XCTAssertEqual(make([session("a", (2000, .turnEnded(asks: .question)))]).sessions.count, 1, "an open question never drops out")
    }

    func testAClosedSessionLeavesTheListAndTheCounts() {
        var waiting = session("a", (30, .turnEnded(asks: .question))), done = session("b", (30, .turnEnded(asks: nil)))
        waiting.closed = ago(10); done.closed = ago(10)
        let snapshot = make([waiting, done, session("c", (5, .turnStarted(byUser: true)))])
        XCTAssertEqual(snapshot.sessions.map(\.id), ["c"])
        XCTAssertEqual(snapshot.hidden, 2)
        XCTAssertEqual(snapshot.light.hidden, 2)
        XCTAssertEqual(snapshot.headline, "One working, nobody needs you")
        XCTAssertEqual(snapshot.waitedMinutes, 20, "the wait ended when you closed it")
    }

    func testAClosedSessionComesBackWhenSomethingNewHappens() {
        for (kind, state) in [(EventKind.turnStarted(byUser: true), State.working), (.askOpened(.plan, id: "p"), .needsYou), (.turnEnded(asks: .box), .needsYou)] {
            var one = session("a", (30, .turnEnded(asks: .question)), (5, kind))
            one.closed = ago(10)
            XCTAssertEqual(make([one]).sessions.first?.state, state)
            XCTAssertEqual(make([one]).hidden, 0)
        }
    }

    func testStatusLines() {
        func status(_ s: SessionInput) -> String { make([s]).sessions[0].status }
        XCTAssertEqual(status(session("a", (18, .turnEnded(asks: .box)))), "Waiting for you, 18 min")
        XCTAssertEqual(status(session("a", (109, .turnEnded(asks: .box)))), "Waiting for you, 1 h 49 min")
        XCTAssertEqual(status(session("a", (10, .turnEnded(asks: nil)))), "Finished 10 min ago")
        XCTAssertEqual(status(session("a", (0.5, .turnEnded(asks: nil)))), "Finished just now")
        XCTAssertEqual(status(session("a", (0.5, .turnEnded(asks: .question)))), "Waiting for you")
        XCTAssertEqual(status(session("a", (12, .turnEnded(asks: nil)), (10, .closed))), "Closed 10 min ago")
        XCTAssertEqual(status(session("a", (1, .turnStarted(byUser: true)))), "Getting started")
        XCTAssertEqual(status(session("a", (1, .turnStarted(byUser: true)), (0.5, .step(.edit)), (0.4, .helperStarted(id: "1")))), "Changing a file, with 1 helper")
        XCTAssertEqual(status(session("a", (3, .turnStarted(byUser: true)), (2, .helperStarted(id: "1")), (1, .turnEnded(asks: nil)))), "1 helper still working")
        XCTAssertEqual(status(session("a", (3, .turnStarted(byUser: true)), (2, .helperStarted(id: "1")), (2, .helperStarted(id: "2")), (1, .turnEnded(asks: nil)))), "2 helpers still working")
        let left = session("a", (3, .turnStarted(byUser: true)), (2, .commandStarted(id: "c")), (1.5, .step(.app)), (1, .turnEnded(asks: nil)))
        XCTAssertEqual(status(left), "Running a command"); XCTAssertEqual(make([left]).sessions[0].place, .run, "and stands where commands are run")
        let phrases: [StepKind: String] = [.run: "Running a command", .read: "Reading a file", .edit: "Changing a file", .app: "Using an app"]
        for (kind, phrase) in phrases { XCTAssertEqual(status(session("a", (1, .turnStarted(byUser: true)), (0.5, .step(kind)))), phrase) }
    }

    func testPlaceHoldsFourSeconds() {
        let start = Date(timeIntervalSinceReferenceDate: 800_000_000)   // a multiple of four seconds
        let steps = [Step(at: start.addingTimeInterval(-9), kind: .read), Step(at: start.addingTimeInterval(-8), kind: .read),
                     Step(at: start.addingTimeInterval(0.5), kind: .run), Step(at: start.addingTimeInterval(0.6), kind: .run), Step(at: start.addingTimeInterval(0.7), kind: .run)]
        XCTAssertEqual(place(steps, now: start), .read)
        XCTAssertEqual(place(steps, now: start.addingTimeInterval(3.9)), .read)
        XCTAssertEqual(place(steps, now: start.addingTimeInterval(4)), .run)
        XCTAssertEqual(place([Step(at: start.addingTimeInterval(-300), kind: .app)], now: start), .app, "nothing recent: the latest one")
        XCTAssertNil(place([], now: start))
    }

    func testQuestionShowsOnlyWhileItIsOpen() {
        let open = session("a", question: "Ship it?", (3, .turnEnded(asks: .box)))
        XCTAssertEqual(make([open]).sessions[0].question, "Ship it?")
        XCTAssertNil(make([session("a", question: "Ship it?", (3, .turnEnded(asks: .box)), (1, .turnStarted(byUser: true)))]).sessions[0].question)
        XCTAssertEqual(make([session("a", question: "Older words?", (3, .askOpened(.permission, id: "1")))]).sessions[0].question, "It needs your permission to carry on.")
    }

    func testLookIsStable() {
        let look = make([session("0b7e", (1, .turnStarted(byUser: true)))]).sessions[0].look
        XCTAssertEqual(look, make([session("0b7e", (900, .turnEnded(asks: nil)))]).sessions[0].look)
        XCTAssertTrue((0..<8).contains(look))
        let looks = Set((0..<40).map { make([session("id\($0)", (1, .turnStarted(byUser: true)))]).sessions[0].look })
        XCTAssertEqual(looks.count, 8)
    }

    func testProblemsKeepToolOrder() {
        XCTAssertEqual(make([], problems: [.antigravity: "A", .claude: "C"]).problems, ["C", "A"])
    }

    func testLightVersionHasNoHistory() {
        let light = make([session("a", question: "Q?", (9, .turnStarted(byUser: true)), (8, .step(.run)), (3, .turnEnded(asks: .box)))]).light
        XCTAssertEqual(light.sessions[0].question, "Q?")
        XCTAssertTrue(light.sessions[0].spans.isEmpty && light.sessions[0].steps.isEmpty && light.sessions[0].helpers.isEmpty)
    }

    /// The web tests draw from this file, so both sides agree on the shape.
    func testMatchesFixture() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Fixtures/snapshot.json")
        let made = try fixtureSnapshot().json(pretty: true)
        if ProcessInfo.processInfo.environment["WRITE_FIXTURE"] == "1" { try made.write(to: url, atomically: true, encoding: .utf8) }
        XCTAssertEqual(made, try String(contentsOf: url, encoding: .utf8))
    }

    private func fixtureSnapshot() -> Snapshot {
        func turn(_ start: Double, _ length: Double, _ kinds: [StepKind], _ ask: AskKind?) -> [(Double, EventKind)] {
            let end = max(start - length, 0), count = Int((start - end) / 0.45)
            var events: [(Double, EventKind)] = [(start, .turnStarted(byUser: true))]
            for i in 0..<count { events.append((start - 0.3 - Double(i) * 0.45, .step(kinds[(i * 7 + i / 3) % kinds.count]))) }
            if length < start { events.append((end, .turnEnded(asks: ask))) }
            return events
        }
        func input(_ id: String, _ tool: Tool, _ title: String, _ question: String?, _ events: [(Double, EventKind)]) -> SessionInput {
            let key = SessionKey(tool: tool, id: id)
            return SessionInput(info: SessionInfo(key: key, title: title, folder: "/tmp", inTerminal: false),
                                events: events.enumerated().map { SessionEvent(key: key, at: ago($1.0), kind: $1.1, source: "\($0)") },
                                notNow: [], alive: true, question: question)
        }
        var crew: [(Double, EventKind)] = []
        for i in 0..<6 { crew.append((8 - Double(i) * 0.2, .helperStarted(id: "h\(i)"))) }
        for i in 0..<4 { crew += [(28 - Double(i) * 0.3, .helperStarted(id: "g\(i)")), (22 - Double(i), .helperEnded(id: "g\(i)"))] }
        let query: [(Double, EventKind)] = turn(610, 45, [.run, .read, .edit], .endedWithQuestion) + turn(500, 60, [.read, .edit], nil)
        let queryNow: [(Double, EventKind)] = turn(31, 12, [.run, .read, .edit, .app], nil) + turn(12, 99, [.edit, .edit, .read, .run], nil) + crew
        let page: [(Double, EventKind)] = turn(300, 22, [.run, .edit], .box) + turn(240, 30, [.edit], nil) + turn(39, 21, [.edit, .app, .run], .box)
        let tests: [(Double, EventKind)] = turn(200, 40, [.run], nil) + turn(26, 99, [.run, .run, .edit], nil)
        let notes: [(Double, EventKind)] = turn(420, 15, [.read], .endedWithQuestion) + turn(36, 14, [.read, .app], nil)
        var report = input("demo-query", .claude, "Example report query", nil, query + queryNow), details = Details()
        details.step = "Compare both months"; details.next = "Write the summary"; details.latest = "Run the query for March"; details.branch = "report"; details.model = "Opus 5.6"
        details.parts = [Line(name: "Helper", text: "Check the totals"), Line(name: "Helper", text: "Look for gaps")]
        report.details = details; report.progress = TaskCount(done: 2, total: 5)
        return makeSnapshot([
            report,
            input("demo-page", .claude, "Example landing page", "Keep the old headline?", page),
            input("demo-tests", .codex, "Example test cleanup", nil, tests),
            input("demo-notes", .antigravity, "Example release notes", nil, notes),
        ], problems: [:], now: now)
    }
}
