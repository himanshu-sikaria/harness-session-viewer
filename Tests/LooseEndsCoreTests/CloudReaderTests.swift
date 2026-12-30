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
            return CloudList(rows: try _result.get() + ids.compactMap { _known[$0] }, whole: _whole, gone: _gone.intersection(ids))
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
        XCTAssertEqual(reader.names, ["session_lead": "Garden \"Shed\" 1/2", "session_t": "Compare paints"])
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
        let details = try look(0).details[lead]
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
        XCTAssertEqual(names(try reader.read(since: .distantPast, cursors: [:], now: at(1.01))).count, 3, "it is still shown")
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
