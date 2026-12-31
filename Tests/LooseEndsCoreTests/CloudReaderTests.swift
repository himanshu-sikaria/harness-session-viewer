import XCTest
@testable import LooseEndsCore

private final class StubList: CloudListing, @unchecked Sendable {
    private let lock = NSLock()
    private var _result: Result<[CloudSession], Error> = .success([]), _whole = true
    private var _asked = 0, _stopped = 0, _also: [[String]] = [], _known: [String: CloudSession] = [:], _gone: Set<String> = []
    /// What a lookup by id finds. An id that is in neither can't be read right now.
    var known: [String: CloudSession] { get { lock.withLock { _known } } set { lock.withLock { _known = newValue } } }
    var gone: Set<String> { get { lock.withLock { _gone } } set { lock.withLock { _gone = newValue } } }
    var also: [[String]] { lock.withLock { _also } }
    var result: Result<[CloudSession], Error> { get { lock.withLock { _result } } set { lock.withLock { _result = newValue } } }
    var asked: Int { lock.withLock { _asked } }
    var stopped: Int { lock.withLock { _stopped } }
    var whole: Bool { get { lock.withLock { _whole } } set { lock.withLock { _whole = newValue } } }
    func sessions(also ids: [String]) throws -> CloudList {
        try lock.withLock {
            _asked += 1; _also.append(ids)
            let listed = try _result.get(), other = ids.filter { id in !listed.contains { $0.id == id } }.compactMap { _known[$0] }
            return CloudList(rows: listed + other, whole: _whole, gone: _gone.intersection(ids), lookedUp: Set(other.map(\.id)))
        }
    }
    func stop() { lock.withLock { _stopped += 1 } }
}

final class CloudReaderTests: XCTestCase {
    private let start = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private func at(_ minutes: Double) -> Date { start.addingTimeInterval(minutes * 60) }
    private let key = SessionKey(tool: .cloud, id: "session_a")
    private var list: StubList!
    private var reader: CloudReader!
    private var events: [String: SessionEvent] = [:], order: [String] = []
    private var info: SessionInfo?, alive: Bool?, question: String?, ending: Ending?

    override func setUp() {
        list = StubList(); reader = CloudReader(list: list); reader.on = true
        events = [:]; order = []; info = nil; alive = nil; question = nil
    }

    private func row(_ status: String, last: Double, ending: String? = nil, asks: String? = nil, kind: String? = "anthropic_cloud", active: Bool = true) -> CloudSession {
        CloudSession(id: "session_a", title: "Example", status: status, active: active, kind: kind, last: at(last), ending: ending, asks: asks)
    }
    /// One look at the list, with the result kept the way the store keeps it.
    @discardableResult private func look(_ minutes: Double, _ rows: CloudSession...) throws -> Batch {
        list.result = .success(rows)
        let came = expectation(description: "came")
        came.assertForOverFulfill = false
        reader.onNew = { came.fulfill() }
        _ = try reader.read(since: .distantPast, cursors: [:], now: at(minutes))
        wait(for: [came], timeout: 5)
        let batch = try reader.read(since: .distantPast, cursors: [:], now: at(minutes))
        for event in batch.events {
            if events.updateValue(event, forKey: event.source) == nil { order.append(event.source) }
        }
        info = batch.sessions.first ?? info; alive = batch.alive[key]; question = batch.questions[key]?.last?.text ?? question; ending = batch.endings[key]
        return batch
    }
    private func shown(_ minutes: Double, notNow: [Date] = [], closed: Date? = nil) throws -> Row? {
        let input = SessionInput(info: try XCTUnwrap(info), events: order.map { events[$0]! }, notNow: notNow, alive: alive, question: question, closed: closed, ending: ending)
        return makeSnapshot([input], problems: [:], now: at(minutes)).sessions.first
    }

    func testWorkingThenFinished() throws {
        try look(0, row("running", last: 0))
        XCTAssertEqual(try shown(2)?.state, .working)
        XCTAssertEqual(try shown(2)?.status, "Working")
        try look(3, row("running", last: 3))
        XCTAssertEqual(try shown(3)?.since, at(0), "still the same turn")
        try look(6, row("idle", last: 5, ending: "completed"))
        let done = try shown(8)
        XCTAssertEqual(done?.state, .yourTurn); XCTAssertEqual(done?.since, at(5)); XCTAssertEqual(done?.toolName, "Claude cloud")
        XCTAssertEqual(done?.spans.map(\.state), [.working, .yourTurn])
        XCTAssertEqual(done?.spans.contains { $0.byUser }, false, "nobody can tell who started it")
    }

    func testASessionThatIsJustStartingCountsAsWorking() throws {
        try look(0, row("pending", last: 0)); XCTAssertEqual(try shown(0)?.state, .working)
        try look(1, row("running", last: 1)); XCTAssertEqual(try shown(1)?.since, at(0))
    }

    func testALongTurnSurvivesARestartOfTheApp() throws {
        try look(0, row("running", last: 0)); try look(20, row("running", last: 20)); try look(40, row("running", last: 40))
        reader = CloudReader(list: list); reader.on = true
        try look(45, row("running", last: 45))
        XCTAssertEqual(try shown(45)?.since, at(0))
    }

    func testAQuestionTurnsItRedUntilItWorksAgain() throws {
        for ending in ["need_input", "blocked", "waiting"] {
            setUp()
            try look(6, row("idle", last: 5, ending: ending, asks: "Ship it?"))
            XCTAssertEqual(try shown(9)?.state, .needsYou, ending)
            XCTAssertEqual(try shown(9)?.since, at(5)); XCTAssertEqual(try shown(9)?.question, "Ship it?")
            try look(10, row("idle", last: 5, ending: ending, asks: "Ship it?"))
            XCTAssertEqual(try shown(12)?.since, at(5), "looking again doesn't restart the wait")
            XCTAssertEqual(try shown(12, notNow: [at(11)])?.state, .yourTurn, "Not now holds")
            try look(13, row("running", last: 13))
            XCTAssertEqual(try shown(13)?.state, .working)
        }
    }

    func testAShortTurnBetweenTwoLooksIsNoticed() throws {
        try look(6, row("idle", last: 5, ending: "need_input", asks: "Ship it?"))
        try look(9, row("idle", last: 8, ending: "completed"))
        XCTAssertEqual(try shown(9)?.state, .yourTurn); XCTAssertEqual(try shown(9)?.since, at(8))
        try look(12, row("idle", last: 11, ending: "need_input", asks: "Again?"))
        XCTAssertEqual(try shown(12)?.state, .needsYou); XCTAssertEqual(try shown(12)?.since, at(11)); XCTAssertEqual(try shown(12)?.question, "Again?")
    }

    func testTheEndingCanArriveAfterTheTurn() throws {
        try look(6, row("idle", last: 5))
        XCTAssertEqual(try shown(6)?.state, .yourTurn)
        try look(7, row("idle", last: 5, ending: "need_input", asks: "Ship it?"))
        XCTAssertEqual(try shown(7)?.state, .needsYou)
    }

    func testAPermissionPromptIsRedAtOnce() throws {
        try look(0, row("running", last: 0)); try look(2, row("requires_action", last: 1))
        XCTAssertEqual(try shown(4)?.state, .needsYou); XCTAssertEqual(try shown(4)?.since, at(1))
        XCTAssertEqual(try shown(4)?.question, "It needs your permission to carry on.")
        try look(5, row("running", last: 5))
        XCTAssertEqual(try shown(5)?.state, .working)
        try look(7, row("idle", last: 6, ending: "review_ready"))
        XCTAssertEqual(try shown(7)?.state, .yourTurn)
    }

    func testAClosedSessionStaysClosedUntilItMoves() throws {
        try look(6, row("idle", last: 5, ending: "completed")); try look(9, row("idle", last: 5, ending: "completed"))
        XCTAssertNil(try shown(9, closed: at(8)))
        try look(12, row("running", last: 11))
        XCTAssertEqual(try shown(12, closed: at(8))?.state, .working)
    }

    func testOnlyActiveCloudSessionsOfTheLastDays() throws {
        XCTAssertTrue(try look(0, row("idle", last: -1, kind: "bridge")).sessions.isEmpty, "Remote Control sessions run on a computer")
        reader = CloudReader(list: list); reader.on = true
        XCTAssertTrue(try look(0, row("idle", last: -1, active: false)).sessions.isEmpty)
        reader = CloudReader(list: list); reader.on = true
        XCTAssertTrue(try look(0, row("idle", last: -5 * 24 * 60)).sessions.isEmpty)
        reader = CloudReader(list: list); reader.on = true
        XCTAssertEqual(try look(0, row("idle", last: -1, kind: nil)).sessions.count, 1)
    }

    /// Whether a read at `minutes` starts another look.
    private func looks(at minutes: Double) throws -> Bool {
        let before = list.asked
        defer { Thread.sleep(forTimeInterval: 0.03) }
        _ = try? reader.read(since: .distantPast, cursors: [:], now: at(minutes)); Thread.sleep(forTimeInterval: 0.01)
        return list.asked > before
    }

    func testAsksOftenWhileSomethingRunsAndSeldomOtherwise() throws {
        try look(0, row("running", last: 0))
        XCTAssertFalse(try looks(at: 0.2)); XCTAssertTrue(try looks(at: 0.25))
        try look(0.5, row("idle", last: 0.4, ending: "completed"))
        XCTAssertFalse(try looks(at: 0.9)); XCTAssertTrue(try looks(at: 1), "just after it finished, a reply is likely")
        try look(20, row("idle", last: 0.4, ending: "completed"))
        XCTAssertFalse(try looks(at: 21)); XCTAssertTrue(try looks(at: 22))
    }

    func testAsksOftenForAsLongAsSomeoneIsWaitedFor() throws {
        let red = row("idle", last: 0, ending: "need_input", asks: "Ship it?")
        try look(60, red); reader.waits = true
        XCTAssertFalse(try looks(at: 60.2)); XCTAssertTrue(try looks(at: 60.25), "an hour later the answer still has to show")
        reader.claudeInFront = true
        XCTAssertFalse(try looks(at: 60.3)); XCTAssertTrue(try looks(at: 60.34), "the answer is probably being typed")
        reader.waits = false
        XCTAssertFalse(try looks(at: 60.8)); XCTAssertTrue(try looks(at: 60.85))
        reader.claudeInFront = false
        XCTAssertFalse(try looks(at: 62.8)); XCTAssertTrue(try looks(at: 62.85))
    }

    /// The collector comes by only every ten seconds, so the reader calls for itself.
    func testComingToAnswerIsNoticedWithoutWaitingForTheCollector() throws {
        reader = CloudReader(list: list, second: 0.01); reader.on = true
        try look(0, row("idle", last: 0, ending: "need_input", asks: "Ship it?"))
        for (what, change) in [("red", { self.reader.waits = true }), ("Claude in front", { self.reader.claudeInFront = true })] as [(String, () -> Void)] {
            let called = expectation(description: what); called.assertForOverFulfill = false
            reader.onNew = { called.fulfill() }
            change()
            wait(for: [called], timeout: 2)
        }
        let later = expectation(description: "and again when the next look is due"); later.assertForOverFulfill = false
        reader.onNew = {}
        _ = try reader.read(since: .distantPast, cursors: [:], now: at(0.01))
        reader.onNew = { later.fulfill() }
        wait(for: [later], timeout: 2)
    }

    func testAShortOutageShowsNoProblem() throws {
        try look(0, row("idle", last: -20, ending: "completed"))
        list.result = .failure(CocoaError(.fileNoSuchFile))
        func ask(_ minutes: Double) throws { _ = try? reader.read(since: .distantPast, cursors: [:], now: at(minutes)); Thread.sleep(forTimeInterval: 0.05) }
        try ask(2); XCTAssertEqual(try reader.read(since: .distantPast, cursors: [:], now: at(2.1)).sessions.count, 1)
        try ask(6); XCTAssertThrowsError(try reader.read(since: .distantPast, cursors: [:], now: at(6.1)))
        let fresh = CloudReader(list: list); fresh.on = true
        _ = try? fresh.read(since: .distantPast, cursors: [:], now: at(0)); Thread.sleep(forTimeInterval: 0.05)
        XCTAssertThrowsError(try fresh.read(since: .distantPast, cursors: [:], now: at(0.1)), "never worked: say so")
    }

    func testTheGraceStartsWithTheFirstFailureNotWithTheLastLook() throws {
        try look(0, row("idle", last: -20, ending: "completed"))
        list.result = .failure(CocoaError(.fileNoSuchFile))   // the Mac slept for an hour, and the Wi-Fi isn't back yet
        XCTAssertTrue(try looks(at: 60))
        XCTAssertEqual(try reader.read(since: .distantPast, cursors: [:], now: at(60.1)).sessions.count, 1)
        XCTAssertThrowsError(try reader.read(since: .distantPast, cursors: [:], now: at(63.5)))
        list.result = .success([row("idle", last: -20, ending: "completed")]); XCTAssertTrue(try looks(at: 70))
        list.result = .failure(CocoaError(.fileNoSuchFile)); XCTAssertTrue(try looks(at: 90))
        XCTAssertNoThrow(try reader.read(since: .distantPast, cursors: [:], now: at(90.1)), "a new outage gets its own grace")
    }

    func testBeingSignedOutIsSaidAtOnceAndSigningInIsNoticedSoon() throws {
        try look(0, row("idle", last: -20, ending: "completed"))
        list.result = .failure(SignedOut())
        XCTAssertTrue(try looks(at: 10))
        XCTAssertThrowsError(try reader.read(since: .distantPast, cursors: [:], now: at(10.1)), "it won't pass by itself, so no grace") { XCTAssertTrue($0 is SignedOut) }
        for step in 0..<(6 * 30) { _ = try? reader.read(since: .distantPast, cursors: [:], now: at(10.1 + Double(step) / 6)); Thread.sleep(forTimeInterval: 0.004) }
        let asked = list.asked
        list.result = .success([row("idle", last: -20, ending: "completed")])
        for step in 0..<13 { _ = try? reader.read(since: .distantPast, cursors: [:], now: at(40.1 + Double(step) / 6)); Thread.sleep(forTimeInterval: 0.004) }
        XCTAssertGreaterThan(list.asked, asked, "looked again within two minutes")
        XCTAssertNoThrow(try reader.read(since: .distantPast, cursors: [:], now: at(42.3)))
    }

    func testAListThatKeepsFailingIsAskedForLessAndLess() throws {
        list.result = .failure(CocoaError(.fileNoSuchFile))
        for step in 0..<(6 * 60) { _ = try? reader.read(since: .distantPast, cursors: [:], now: at(Double(step) / 6)); Thread.sleep(forTimeInterval: 0.004) }
        XCTAssertLessThanOrEqual(list.asked, 11, "an hour of failures")
        XCTAssertGreaterThanOrEqual(list.asked, 7)
    }

    func testAnArchivedOrDeletedSessionIsNoLongerThere() throws {
        let red = row("idle", last: -1, ending: "need_input", asks: "Which one?")
        XCTAssertEqual(try look(0, red).present, [key])
        XCTAssertEqual(try look(5, row("idle", last: -1, ending: "need_input", asks: "Which one?", active: false)).present, [])
        XCTAssertEqual(try look(10, red).present, [key], "taken out of the archive")
        XCTAssertEqual(try look(15).present, [])
        list.whole = false
        XCTAssertNil(try look(20).present, "a list that was cut short can't tell")
    }

    /// The server's clock is two minutes ahead of this Mac's.
    func testNotNowHoldsWhenTheServersClockIsAhead() throws {
        let red = row("idle", last: 2, ending: "need_input", asks: "Which one?")
        try look(0, red); XCTAssertEqual(try shown(0)?.state, .needsYou)
        let count = order.count
        try look(0.6, red); try look(1.2, red); try look(3, red)
        XCTAssertEqual(order.count, count)
        XCTAssertEqual(try shown(3, notNow: [at(0.1)])?.state, .yourTurn)
    }

    func testAFailedRunSaysSoAndSoDoesOneToReview() throws {
        try look(5, row("failed", last: 0)); XCTAssertEqual(try shown(5)?.status, "Failed 5 min ago"); XCTAssertEqual(try shown(5)?.state, .yourTurn)
        try look(6, row("running", last: 6)); try look(9, row("idle", last: 7, ending: "review_ready")); XCTAssertEqual(try shown(9)?.status, "Finished 2 min ago, ready for review")
        try look(10, row("running", last: 10)); try look(12, row("idle", last: 11, ending: "completed")); XCTAssertEqual(try shown(12)?.status, "Finished 1 min ago")
        try look(14, row("failed", last: 13, ending: "need_input", asks: "Again?")); XCTAssertEqual(try shown(14)?.status, "Waiting for you, 1 min")
    }

    func testOffMeansNoQuestionsAskedAndTheProgramStopped() throws {
        reader = CloudReader(list: list)
        XCTAssertTrue(try reader.read(since: .distantPast, cursors: [:], now: at(0)).sessions.isEmpty)
        Thread.sleep(forTimeInterval: 0.05); XCTAssertEqual(list.asked, 0)
        reader.on = true; try look(0, row("idle", last: -1)); reader.on = false
        Thread.sleep(forTimeInterval: 0.05); XCTAssertEqual(list.stopped, 1)
        XCTAssertTrue(try reader.read(since: .distantPast, cursors: [:], now: at(9)).sessions.isEmpty)
        Thread.sleep(forTimeInterval: 0.05); XCTAssertEqual(list.asked, 1)
    }

    // MARK: Projects. Claude's list leaves their sessions out, so each is looked up by its id.

    private func project(_ id: String, _ title: String, last: Double, status: String = "idle", ending: String? = "completed", asks: String? = nil, leads: Bool = false) -> CloudSession {
        CloudSession(id: id, title: title, status: status, active: true, kind: "anthropic_cloud", last: at(last), ending: ending, asks: asks, project: "project-1", leads: leads)
    }
    private func names(_ batch: Batch) -> [String] { batch.sessions.map { "\($0.title) | \($0.folder)" } }

    private let lead = SessionKey(tool: .cloud, id: "session_lead")
    private func chat(last: Double, status: String = "idle", ending: String? = "completed", asks: String? = nil) -> CloudSession {
        project("session_lead", "Project coordinator (\"Garden \"Shed\" 1/2\")", last: last, status: status, ending: ending, asks: asks, leads: true)
    }
    /// The project's row after a look at its chat and one thread.
    private func project(_ minutes: Double, chat: CloudSession, thread: CloudSession) throws -> Row? {
        list.known = ["session_lead": chat, "session_t": thread]
        if reader.followed.isEmpty { reader.followed = ["session_lead", "session_t"] }
        let batch = try look(minutes)
        XCTAssertEqual(batch.sessions.map(\.key), [lead]); XCTAssertEqual(batch.present, [lead])
        alive = batch.alive[lead]; question = batch.questions[lead]?.last?.text; ending = batch.endings[lead]
        return try shown(minutes)
    }

    func testAProjectIsOneCharacterAndItsThreadsAreNotShown() throws {
        list.known = ["session_lead": chat(last: -1), "session_t": project("session_t", "Compare paints", last: -2)]
        reader.followed = ["session_lead", "session_t"]
        let batch = try look(0, row("idle", last: -3))
        XCTAssertEqual(names(batch), ["Example | ", "Garden \"Shed\" 1/2 | Claude project"])
        XCTAssertEqual(batch.present, [key, lead]); XCTAssertTrue(batch.events.allSatisfy { $0.key.id != "session_t" })
    }

    func testAProjectWorksForAsLongAsOneOfItsThreadsDoes() throws {
        XCTAssertEqual(try project(0, chat: chat(last: 0, status: "running", ending: nil), thread: project("session_t", "T", last: 0))?.state, .working)
        let busy = try project(3, chat: chat(last: 1), thread: project("session_t", "T", last: 2, status: "running", ending: nil))
        XCTAssertEqual(busy?.state, .working); XCTAssertEqual(busy?.since, at(0))
        let done = try project(9, chat: chat(last: 1), thread: project("session_t", "T", last: 8))
        XCTAssertEqual(done?.state, .yourTurn); XCTAssertEqual(done?.since, at(8), "finished when the thread did")
    }

    func testOnlyTheProjectsChatAsksYou() throws {
        XCTAssertEqual(try project(6, chat: chat(last: 1), thread: project("session_t", "T", last: 5, ending: "need_input", asks: "Which one?"))?.state, .yourTurn, "the project's chat handles its threads")
        let red = try project(12, chat: chat(last: 10, ending: "need_input", asks: "Ship it?"), thread: project("session_t", "T", last: 11, status: "running", ending: nil))
        XCTAssertEqual(red?.state, .needsYou); XCTAssertEqual(red?.since, at(10)); XCTAssertEqual(red?.question, "Ship it?")
    }

    func testAThreadThatNeedsPermissionTurnsItsProjectRed() throws {
        let red = try project(6, chat: chat(last: 1), thread: project("session_t", "T", last: 5, status: "requires_action", ending: nil))
        XCTAssertEqual(red?.state, .needsYou, "only you can give it"); XCTAssertEqual(red?.since, at(5))
    }

    func testAProjectsCardTellsAboutItsThreads() throws {
        func thread(_ id: String, _ last: Double, status: String = "idle", ending: String? = "completed") -> CloudSession { project("session_\(id)", id, last: last, status: status, ending: ending) }
        var chat = chat(last: -1); chat.project = "11111111-2222-4333-8444-555555555555"; chat.detail = "Rules are posted"; chat.model = "claude-opus-5-6"
        var threads = [thread("done", -90), thread("review", -30, ending: "review_ready"), thread("asks", -20, ending: "need_input"), thread("failed", -40, status: "failed", ending: nil),
                       thread("busy", 0, status: "running", ending: nil), thread("stuck", 0, status: "requires_action", ending: nil)]
        for i in threads.indices { threads[i].project = chat.project }
        list.known = Dictionary(uniqueKeysWithValues: ([chat] + threads).map { ($0.id, $0) }); reader.followed = [chat.id] + threads.map(\.id)
        let details = try look(0).details[SessionKey(tool: .cloud, id: "chan_0137EWfXHPPeDwCqkCAyqKNk")]
        XCTAssertEqual(details?.parts.map(\.name), Array(repeating: "Thread", count: 6))
        XCTAssertEqual(details?.parts.map { "\($0.text): \($0.note ?? "")" }, ["stuck: needs your permission", "busy: working", "asks: has a question", "review: ready for review", "failed: failed 40 min ago", "done: finished 1 h 30 min ago"])
        XCTAssertEqual(details?.latest, "Rules are posted"); XCTAssertEqual(details?.model, "Opus 5.6"); XCTAssertEqual(details?.project, "chan_0137EWfXHPPeDwCqkCAyqKNk")
    }

    func testACloudSessionsCardTellsWhereItWorks() throws {
        var one = row("idle", last: -3); one.detail = "Fixed the door"; one.repository = "shop"; one.branch = "paint"
        let batch = try look(0, one), details = batch.details[key]
        XCTAssertEqual(names(batch), ["Example | shop"]); XCTAssertEqual(details?.branch, "paint"); XCTAssertEqual(details?.latest, "Fixed the door"); XCTAssertNil(details?.project)
    }

    func testAThreadStaysAwayWhileItsProjectMayStillBeFound() throws {
        list.known = ["session_t": project("session_t", "Compare paints", last: 0)]; reader.followed = ["session_lead", "session_t"]
        XCTAssertEqual(names(try look(0)), [], "its project's chat couldn't be read just now")
        list.known["session_lead"] = chat(last: 0); XCTAssertEqual(names(try look(1)), ["Garden \"Shed\" 1/2 | Claude project"])
        reader = CloudReader(list: list); reader.on = true; list.known["session_lead"] = nil; reader.followed = ["session_lead", "session_t"]
        try look(0); XCTAssertEqual(names(try look(5)), ["Compare paints | Claude project"], "but not for good")
    }

    func testAThreadWithoutItsProjectChatStillSaysItIsFromAProject() throws {
        list.known = ["session_t": project("session_t", "Compare paints", last: -2)]; reader.followed = ["session_t"]
        XCTAssertEqual(names(try look(0)), ["Compare paints | Claude project"])
    }

    func testAProjectWhoseChatIsUnknownIsStillOneCharacter() throws {
        func thread(_ id: String, _ title: String, last: Double, status: String = "idle", ending: String? = "completed", asks: String? = nil) -> CloudSession {
            var row = project("session_\(id)", title, last: last, status: status, ending: ending, asks: asks); row.project = "11111111-2222-4333-8444-555555555555"; return row
        }
        let first = SessionKey(tool: .cloud, id: "chan_0137EWfXHPPeDwCqkCAyqKNk"); reader.followed = ["session_t", "session_u"]
        func see(_ minutes: Double, _ one: CloudSession, _ two: CloudSession) throws -> (Batch, Row?) {
            list.known = ["session_t": one, "session_u": two]
            let batch = try look(minutes); XCTAssertEqual(batch.present, [first]); XCTAssertEqual(names(batch), ["Compare paints | Claude project"])
            alive = batch.alive[first]; question = batch.questions[first]?.last?.text; ending = batch.endings[first]
            return (batch, try shown(minutes))
        }
        let (batch, busy) = try see(3, thread("t", "Compare paints", last: 1), thread("u", "Order wood", last: 2, status: "running", ending: nil))
        XCTAssertEqual(busy?.state, .working, "one of its threads still works")
        XCTAssertEqual(batch.details[first]?.project, "chan_0137EWfXHPPeDwCqkCAyqKNk", "a click opens the project")
        XCTAssertEqual(batch.details[first]?.parts.map(\.text), ["Order wood", "Compare paints"])
        XCTAssertEqual(batch.details[first]?.threads.count, 2); XCTAssertTrue(batch.details[first]!.members.isSuperset(of: batch.details[first]!.threads))
        let (_, red) = try see(6, thread("t", "Compare paints", last: 5, status: "running", ending: nil), thread("u", "Order wood", last: 4, ending: "need_input", asks: "Oak or pine?"))
        XCTAssertEqual(red?.state, .needsYou, "nobody known to answer it but you"); XCTAssertEqual(red?.question, "Oak or pine?")
        let (_, done) = try see(12, thread("t", "Compare paints", last: 8), thread("u", "Order wood", last: 11))
        XCTAssertEqual(done?.state, .yourTurn); XCTAssertEqual(done?.since, at(11))
    }

    // MARK: Finding projects

    /// The Claude app's log, as far as the reader is concerned.
    private final class StubLog: @unchecked Sendable {
        private let lock = NSLock(); private var ids: [String] = [], _kept: [[String]] = []
        func name(_ more: String...) { lock.withLock { ids += more } }
        func take() -> [String] { lock.withLock { defer { ids = [] }; return ids } }
        var kept: [[String]] { lock.withLock { _kept } }
        func keep(_ all: [String]) { lock.withLock { _kept.append(all) } }
    }
    private func finder() -> StubLog {
        let log = StubLog(); reader = CloudReader(list: list, named: { _ in log.take() }); reader.onFollowed = { log.keep($0) }; reader.on = true
        return log
    }

    func testAProjectNamedInTheAppsLogIsFollowedByItself() throws {
        let log = finder(); log.name("session_t", "session_a", "session_other")
        list.known = ["session_t": project("session_t", "Compare paints", last: 0, status: "running", ending: nil),
                      "session_other": CloudSession(id: "session_other", title: "Not in the list", status: "idle", active: true, kind: "anthropic_cloud", last: at(-1), ending: nil, asks: nil)]
        XCTAssertEqual(names(try look(0, row("idle", last: -3))), ["Example | ", "Compare paints | Claude project"], "a session that is no project stays as it was")
        XCTAssertEqual(reader.followed, ["session_t"]); XCTAssertEqual(log.kept, [["session_t"]], "so it can be kept for the next start")
        try look(1, row("idle", last: -3)); XCTAssertEqual(list.also.last, ["session_t"], "the others were asked about once")
        log.name("session_other", "session_lead"); list.known["session_lead"] = chat(last: 0)
        var seen = try look(2, row("idle", last: -3)), tries = 0   // the log may have been looked through a moment before, which is news too, but not yet the look itself
        while list.also.last?.contains("session_lead") != true || names(seen).last?.hasPrefix("Garden") != true, tries < 100 {
            tries += 1; Thread.sleep(forTimeInterval: 0.02); seen = try reader.read(since: .distantPast, cursors: [:], now: at(2))
        }
        XCTAssertEqual(names(seen), ["Example | ", "Garden \"Shed\" 1/2 | Claude project"]); XCTAssertEqual(list.also.last, ["session_t", "session_lead"])
    }

    func testAProjectIsLookedUpAsSoonAsTheLogNamesIt() throws {
        let log = finder(), quiet = row("idle", last: -600); try look(0, quiet)
        let asked = list.asked; log.name("session_a"); _ = try reader.read(since: .distantPast, cursors: [:], now: at(0.2)); Thread.sleep(forTimeInterval: 0.05)
        _ = try reader.read(since: .distantPast, cursors: [:], now: at(0.25)); Thread.sleep(forTimeInterval: 0.05)
        XCTAssertEqual(list.asked, asked, "the list has that one already")
        list.known = ["session_t": project("session_t", "Compare paints", last: 0)]; log.name("session_t")
        let told = expectation(description: "told"); told.assertForOverFulfill = false; reader.onNew = { told.fulfill() }
        _ = try reader.read(since: .distantPast, cursors: [:], now: at(0.3)); wait(for: [told], timeout: 2)
        XCTAssertEqual(names(try look(0.31, quiet)), ["Example | ", "Compare paints | Claude project"], "not only at the next look, two minutes later")
    }

    func testAnOpenProjectIsFoundWithItsRealName() throws {
        let garden = "11111111-2222-4333-8444-555555555555", address = "chan_0137EWfXHPPeDwCqkCAyqKNk"
        final class Pages: @unchecked Sendable { let lock = NSLock(); var open: OpenProject?; var kept: [[String: String]] = []
            func take() -> OpenProject? { lock.withLock { defer { open = nil }; return open } }; func put(_ p: OpenProject) { lock.withLock { open = p } }; func keep(_ all: [String: String]) { lock.withLock { kept.append(all) } } }
        let pages = Pages(); reader = CloudReader(list: list, open: { pages.take() }); reader.onProjects = { pages.keep($0) }; reader.on = true
        /// The name and the lookup arrive separately, so it reads until both are there.
        func see(_ minutes: Double, _ want: String, _ why: String) throws -> Batch {
            var batch = Batch()
            for _ in 0..<300 { batch = try reader.read(since: .distantPast, cursors: [:], now: at(minutes)); if names(batch) == [want] { break }; Thread.sleep(forTimeInterval: 0.01) }
            XCTAssertEqual(names(batch), [want], why); return batch
        }
        var thread = project("session_t", "Compare paints", last: 0); thread.project = garden; list.known = ["session_t": thread]
        pages.put(OpenProject(id: address, name: "Garden", sessions: ["session_t"]))
        let found = try see(0, "Garden | Claude project", "not the name of its thread")
        XCTAssertEqual(found.details.values.first?.parts.map(\.text), ["Compare paints"], "which keeps its own")
        XCTAssertEqual(reader.followed, ["session_t"]); XCTAssertEqual(pages.kept, [[address: "Garden"]], "so it can be kept for the next start")
        pages.put(OpenProject(id: address, name: nil, sessions: [])); _ = try see(1, "Garden | Claude project", "its title isn't there yet")
        pages.put(OpenProject(id: address, name: "Shed", sessions: [])); _ = try see(3, "Shed | Claude project", "renamed"); XCTAssertEqual(pages.kept.count, 2)
        reader = CloudReader(list: list); reader.projects = [address: "Garden"]; reader.followed = ["session_t"]; reader.on = true
        _ = try see(5, "Garden | Claude project", "after the next start")
    }

    func testAnOpenedProjectShowsBeforeAnyOfItsSessionsIsKnown() throws {
        let address = "chan_0137EWfXHPPeDwCqkCAyqKNk", project = SessionKey(tool: .cloud, id: address)
        let page = OpenProject(id: address, name: "Garden", sessions: [], at: at(-2)), once = StubLog(); once.name("x")
        reader = CloudReader(list: list, open: { once.take().isEmpty ? nil : page }); reader.on = true
        func settle(_ minutes: Double, _ want: Set<SessionKey>, always: Int? = nil) throws -> Batch {
            var batch = Batch()
            for _ in 0..<300 {
                batch = try reader.read(since: .distantPast, cursors: [:], now: at(minutes))
                if let always { XCTAssertEqual(batch.sessions.count, always, "it never blinks") }
                if batch.present == want { break }; Thread.sleep(forTimeInterval: 0.01)
            }
            XCTAssertEqual(batch.present, want); return batch
        }
        let batch = try settle(1, [project]); XCTAssertEqual(names(batch), ["Garden | Claude project"]); XCTAssertEqual(batch.details[project]?.project, address, "a click opens it")
        info = batch.sessions.first; batch.events.forEach { events[$0.source] = $0; order.append($0.source) }; alive = batch.alive[project]; ending = batch.endings[project]
        let row = try XCTUnwrap(shown(1)); XCTAssertEqual(row.state, .yourTurn); XCTAssertEqual(row.status, "Opened 3 min ago, status not known yet")
        // Its first thread works on someone's computer, in a folder that was linked to the project.
        let garden = "11111111-2222-4333-8444-555555555555"
        var thread = CloudSession(id: "session_t", title: "Compare paints", status: "running", active: true, kind: "bridge", last: at(-2.5), ending: nil, asks: nil, project: garden)
        func same(_ minutes: Double, _ why: String, until done: (Batch) -> Bool) throws {
            var batch = Batch(), blinks = 0
            for _ in 0..<300 { batch = try reader.read(since: .distantPast, cursors: [:], now: at(minutes)); if done(batch) { break }; blinks += batch.sessions.count == 1 ? 0 : 1; Thread.sleep(forTimeInterval: 0.01) }
            XCTAssertEqual(blinks, 0, "it never blinks")
            XCTAssertTrue(done(batch), why); XCTAssertEqual(names(batch), ["Garden | Claude project"], why)
            for event in batch.events where events.updateValue(event, forKey: event.source) == nil { order.append(event.source) }
            alive = batch.alive[project]; ending = batch.endings[project]
        }
        list.known = ["session_t": thread]; reader.followed = ["session_t"]
        try same(4, "the same character, now with its thread") { $0.details[project]?.members == ["session_t"] }
        XCTAssertEqual(try shown(4)?.state, .working, "although it began before the page was last seen open")
        var lead = chat(last: 5, status: "running", ending: nil); lead.project = garden; thread.last = at(5)
        list.known = ["session_t": thread, "session_lead": lead]; reader.followed = ["session_t", "session_lead"]
        for _ in 0..<300 { if try reader.read(since: .distantPast, cursors: [:], now: at(6)).details[project]?.members.count == 2 { break }; Thread.sleep(forTimeInterval: 0.01) }
        let whole = try settle(6, [project], always: 1); XCTAssertEqual(names(whole), ["Garden \"Shed\" 1/2 | Claude project"], "and still the same once its chat is known")
    }

    /// What the Claude app shows of its projects, as the helper wrote it down.
    private final class Sidebar: @unchecked Sendable {
        private let lock = NSLock(); private var _signs: ProjectSigns?
        var signs: ProjectSigns? { get { lock.withLock { _signs } } set { lock.withLock { _signs = newValue } } }
    }
    private let garden = "11111111-2222-4333-8444-555555555555", address = "chan_0137EWfXHPPeDwCqkCAyqKNk"

    func testAProjectKnownByNameOnlySaysHowItIsDoing() throws {
        let sidebar = Sidebar(), project = SessionKey(tool: .cloud, id: address)
        reader = CloudReader(list: list, signs: { sidebar.signs }); reader.projects = [address: "Garden", "chan_other": "Shed"]; reader.on = true
        func row(_ minutes: Double, _ label: String?, working: Int? = nil, _ want: String?) throws {
            if let label { sidebar.signs = ProjectSigns(states: ["Garden": label, "Shed": "", "Someone": "Running"], open: working == nil ? nil : address, threads: working.map { ["Working": $0, "Idle": 1] }, at: at(minutes)) }
            var got: Row?, parts: [Line] = []
            for _ in 0..<300 {
                let batch = try reader.read(since: .distantPast, cursors: [:], now: at(minutes))
                if let details = batch.details[project] { XCTAssertEqual(details.project, address, "a click opens it") }
                parts = batch.details[project]?.parts ?? []
                XCTAssertLessThan(batch.sessions.count, 2, "a quiet project that nobody opened stays away")
                for event in batch.events where events.updateValue(event, forKey: event.source) == nil { order.append(event.source) }
                info = batch.sessions.first; alive = batch.alive[project]; ending = batch.endings[project]
                got = info == nil ? nil : try shown(minutes)
                if got?.status == want { break }; Thread.sleep(forTimeInterval: 0.01)
            }
            XCTAssertEqual(got?.status, want); if working == 2 { XCTAssertEqual(parts, [Line(name: "Threads", text: "2 working, 1 idle")]) }
            if want != nil { XCTAssertEqual(got?.title, "Garden") }
        }
        try row(0, "", nil)
        try row(1, "Running", "Working")
        try row(3, "", "Answered just now, threads may still work")
        try row(5, "Running", working: 2, "Working")
        try row(6, "", working: 2, "Working")
        try row(9, "Unread messages", working: 0, "Finished just now")
        try row(12, "", "Finished 3 min ago")
        try row(13, "Needs input", "Waiting for you")
        try row(14, "Running", "Working")
        try row(30, nil, "Last seen working 16 min ago")
        try row(31, "Running", "Working")
    }

    func testAKnownThreadThatIsDoneDoesNotFinishAProjectThatStillWorks() throws {
        let sidebar = Sidebar(), project = SessionKey(tool: .cloud, id: address)
        reader = CloudReader(list: list, signs: { sidebar.signs }); reader.projects = [address: "Garden"]; reader.followed = ["session_t"]; reader.on = true
        list.known = ["session_t": CloudSession(id: "session_t", title: "Compare paints", status: "idle", active: true, kind: "anthropic_cloud", last: at(0), ending: "completed", asks: nil, project: garden)]
        func state(_ minutes: Double, _ label: String, _ want: State, _ why: String) throws {
            sidebar.signs = ProjectSigns(states: ["Garden": label], open: nil, threads: nil, at: at(minutes))
            var got: State?
            for _ in 0..<300 {
                let batch = try reader.read(since: .distantPast, cursors: [:], now: at(minutes))
                for event in batch.events where events.updateValue(event, forKey: event.source) == nil { order.append(event.source) }
                info = batch.sessions.first; alive = batch.alive[project]; ending = batch.endings[project]
                got = info == nil ? nil : try shown(minutes)?.state
                if got == want { break }; Thread.sleep(forTimeInterval: 0.01)
            }
            XCTAssertEqual(got, want, why)
        }
        try state(1, "", .yourTurn, "its only known thread is done")
        try state(2, "Running", .working, "but another one works")
        try state(4, "", .yourTurn, "and now that is done too")
        try state(5, "Needs input", .needsYou, "it asks")
    }

    /// After a restart only the store knows what a project did before.
    func testAQuietProjectKeepsItsHistoryAfterARestart() throws {
        let project = SessionKey(tool: .cloud, id: address)
        func after(_ before: [(Double, EventKind)], working: Int?, _ want: String, _ why: String) throws {
            reader = CloudReader(list: list, signs: { [start, address] in ProjectSigns(states: ["Garden": ""], open: working == nil ? nil : address, threads: working.map { ["Working": $0, "Idle": 1] }, at: start) })
            reader.projects = [address: "Garden", "chan_other": "Shed"]; reader.on = true
            events = [:]; order = []; info = SessionInfo(key: project, title: "Garden", folder: "Claude project", inTerminal: false)
            for (i, one) in before.enumerated() { events["old \(i)"] = SessionEvent(key: project, at: at(one.0), kind: one.1, source: "old \(i)"); order.append("old \(i)") }
            var batch = Batch()
            for _ in 0..<300 { batch = try reader.read(since: .distantPast, cursors: [:], now: at(1)); if batch.present == [project] { break }; Thread.sleep(forTimeInterval: 0.01) }
            XCTAssertEqual(batch.present, [project], "\(why): it is still there, and one the app doesn't list isn't"); XCTAssertEqual(batch.sessions.count, 0, "one without a history stays away")
            for event in batch.events where events.updateValue(event, forKey: event.source) == nil { order.append(event.source) }
            alive = batch.alive[project]; ending = batch.endings[project]
            XCTAssertEqual(batch.details[project]?.project, address, "a click opens it"); XCTAssertEqual(try shown(1)?.status, want, why)
        }
        let done: [(Double, EventKind)] = [(-9, .turnStarted(byUser: false)), (-4, .turnEnded(asks: nil))]
        try after(done, working: 0, "Finished 5 min ago", "none of its threads works")
        try after(done, working: nil, "Answered 5 min ago, threads may still work", "nobody has seen its threads")
        try after([(-9, .turnStarted(byUser: false)), (-4, .askOpened(.endedWithQuestion, id: "question"))], working: 0, "Finished 1 min ago", "you answered it meanwhile")
        try after([(-9, .turnStarted(byUser: false))], working: 0, "Finished 1 min ago", "it ended meanwhile")
    }

    func testTwoProjectsWithOneNameAreNotMixedUp() throws {
        reader = CloudReader(list: list, signs: { [start] in ProjectSigns(states: ["Garden": "Running"], open: nil, threads: nil, at: start) }); reader.projects = [address: "Garden", "chan_other": "Garden"]; reader.on = true
        try look(0)
        for _ in 0..<10 { Thread.sleep(forTimeInterval: 0.01); XCTAssertEqual(try reader.read(since: .distantPast, cursors: [:], now: at(0)).sessions.count, 0) }
    }

    func testARemoteControlSessionThatIsNoProjectsStaysAway() throws {
        XCTAssertEqual(names(try look(0, row("running", last: 0, kind: "bridge"))), [], "it is on this Mac's own list")
    }

    func testAFindThatCannotBeReadYetIsTriedAgainForAWhile() throws {
        let log = finder(); log.name("session_t")
        try look(0); XCTAssertEqual(list.also.last, ["session_t"]); try look(1); XCTAssertEqual(list.also.last, ["session_t"])
        list.known = ["session_t": project("session_t", "Compare paints", last: 0)]; try look(2); XCTAssertEqual(reader.followed, ["session_t"])
        log.name("session_never")
        // The log is read beside the list, so it can take one look more until it is asked about.
        for _ in 0..<300 where !list.also.contains(where: { $0.contains("session_never") }) { _ = try reader.read(since: .distantPast, cursors: [:], now: at(3)); Thread.sleep(forTimeInterval: 0.01) }
        XCTAssertEqual(list.also.last?.contains("session_never"), true)
        try look(8); try look(10); XCTAssertEqual(list.also.last?.contains("session_never"), false, "but not for good")
    }

    func testAFindSurvivesAnOutage() throws {
        let log = finder(); try look(0); log.name("session_t"); list.known = ["session_t": project("session_t", "Compare paints", last: 0)]
        list.result = .failure(ClaudeProgramError(reason: "no answer"))
        let came = expectation(description: "came"); came.assertForOverFulfill = false; reader.onNew = { came.fulfill() }
        _ = try? reader.read(since: .distantPast, cursors: [:], now: at(2.1)); wait(for: [came], timeout: 5)
        try look(4); XCTAssertEqual(reader.followed, ["session_t"])
    }

    func testAProjectLongOutOfSightIsHardlyAskedAbout() throws {
        list.known = ["session_t": project("session_t", "Compare paints", last: -5 * 24 * 60)]; reader.followed = ["session_t"]
        try look(0); try look(3); XCTAssertEqual(list.also.last, []); try look(31); XCTAssertEqual(list.also.last, ["session_t"])
    }

    func testAFollowedSessionStaysWhileItCannotBeReadAndGoesWhenItIsGone() throws {
        list.known = ["session_t": project("session_t", "Compare paints", last: -2)]; reader.followed = ["session_t"]
        try look(0); list.known = [:]
        XCTAssertEqual(names(try look(3)).count, 1, "one lookup that failed")
        list.gone = ["session_t"]
        let batch = try look(6)
        XCTAssertEqual(names(batch), []); XCTAssertEqual(batch.present, [])
    }

    func testStoppingToFollowTakesItAwayAtOnce() throws {
        list.known = ["session_t": project("session_t", "Compare paints", last: -2)]; reader.followed = ["session_t"]
        try look(0)
        let called = expectation(description: "reads again"); called.assertForOverFulfill = false
        reader.onNew = { called.fulfill() }
        reader.followed = []
        wait(for: [called], timeout: 2)
        let batch = try reader.read(since: .distantPast, cursors: [:], now: at(0.01))
        XCTAssertEqual(names(batch), []); XCTAssertEqual(batch.present, [])
    }

    func testANewlyFollowedSessionIsLookedUpAtOnce() throws {
        try look(0, row("idle", last: -60))
        XCTAssertFalse(try looks(at: 0.1))
        reader.followed = ["session_t"]
        XCTAssertTrue(try looks(at: 0.11)); XCTAssertEqual(list.also.last, ["session_t"])
    }

    func testAQuietFollowedSessionIsLookedUpSeldom() throws {
        list.known = ["session_quiet": project("session_quiet", "Quiet", last: -60), "session_red": project("session_red", "Red", last: -60, ending: "need_input", asks: "Which one?"),
                      "session_busy": project("session_busy", "Busy", last: 0, status: "running", ending: nil)]
        reader.followed = ["session_quiet", "session_red", "session_busy"]
        try look(0)
        XCTAssertTrue(try looks(at: 1)); XCTAssertEqual(list.also.last, ["session_red", "session_busy"])
        let still = try reader.read(since: .distantPast, cursors: [:], now: at(1.01))
        XCTAssertEqual(still.details.values.map(\.parts.count), [3], "it is still shown")
        XCTAssertTrue(try looks(at: 2)); XCTAssertEqual(list.also.last?.count, 3)
        reader.claudeInFront = true
        XCTAssertTrue(try looks(at: 3)); XCTAssertEqual(list.also.last?.count, 3, "in the Claude app you may be writing to any of them")
    }

    func testFindsTheIdsInWhateverWasPasted() {
        let text = """
            - **This project chat:** `session_01ExampleLead`
            - **[Compare paints](#cmsg_01NotThis)** (the only thread): `cse_01ExampleThread`, also at https://claude.ai/code/session_01ExampleThread?x=1
            mysession_01NotThisEither session_ cshk_01NorThis
            """
        XCTAssertEqual(cloudSessionIDs(in: text), ["session_01ExampleLead", "session_01ExampleThread"])
        XCTAssertEqual(cloudSessionIDs(in: "nothing"), [])
    }
}
