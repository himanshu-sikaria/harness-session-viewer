import XCTest
@testable import LooseEndsCore

final class TurnPausedTests: XCTestCase {
    func testOnlyAWorkingAgentIsDone() {
        let key = SessionKey(tool: .codex, id: "a"), zero = Date(timeIntervalSinceReferenceDate: 0)
        func at(_ m: Double, _ kind: EventKind) -> SessionEvent { SessionEvent(key: key, at: zero.addingTimeInterval(m * 60), kind: kind, source: "\(m)") }
        let asked = [at(0, .turnStarted(byUser: true)), at(1, .askOpened(.question, id: "q"))]
        let now = zero.addingTimeInterval(600)
        XCTAssertEqual(timeline(asked + [at(3, .turnPaused)], notNow: [], alive: nil, now: now).state, .needsYou)
        XCTAssertEqual(timeline(asked + [at(2.5, .step(.run)), at(3, .turnPaused)], notNow: [zero.addingTimeInterval(120)], alive: nil, now: now).state, .yourTurn)
    }
}

final class TimelineTests: XCTestCase {
    private let key = SessionKey(tool: .claude, id: "s1")
    private let zero = Date(timeIntervalSince1970: 1_800_000_000)
    private func t(_ minutes: Double) -> Date { zero.addingTimeInterval(minutes * 60) }

    private func events(_ list: [(Double, EventKind)]) -> [SessionEvent] {
        list.enumerated().map { SessionEvent(key: key, at: t($1.0), kind: $1.1, source: "e\($0)") }
    }
    private func run(_ list: [(Double, EventKind)], notNow: [Double] = [], alive: Bool? = true, now: Double) -> Timeline {
        timeline(events(list), notNow: notNow.map(t), alive: alive, now: t(now))
    }
    private let asked: [(Double, EventKind)] = [(0, .turnStarted(byUser: true)), (1, .step(.run)), (5, .turnEnded(asks: .endedWithQuestion))]
    private let finished: [(Double, EventKind)] = [(0, .turnStarted(byUser: true)), (1, .step(.run)), (5, .turnEnded(asks: nil))]

    func testWorkThenQuestionIsNeedsYou() {
        let r = run(asked, now: 23)
        XCTAssertEqual(r.state, .needsYou)
        XCTAssertEqual(r.since, t(5))
        XCTAssertEqual(r.spans, [
            Span(state: .working, start: t(0), end: t(5), byUser: true, ask: nil),
            Span(state: .needsYou, start: t(5), end: nil, byUser: false, ask: .endedWithQuestion),
        ])
    }

    func testFinishedTurnIsYourTurn() {
        let r = run(finished, now: 23)
        XCTAssertEqual(r.state, .yourTurn)
        XCTAssertEqual(r.since, t(5))
    }

    func testReplyClearsRed() {
        let r = run(asked + [(24, .turnStarted(byUser: true))], now: 25)
        XCTAssertEqual(r.state, .working)
        XCTAssertEqual(r.spans[1], Span(state: .needsYou, start: t(5), end: t(24), byUser: false, ask: .endedWithQuestion))
    }

    func testOpenDialogIsNeedsYou() {
        let open: [(Double, EventKind)] = [(0, .turnStarted(byUser: true)), (3, .askOpened(.question, id: "q"))]
        XCTAssertEqual(run(open, now: 6).state, .needsYou)
        XCTAssertEqual(run(open, now: 6).since, t(3))
        XCTAssertEqual(run(open, now: 6).spans.last?.ask, .question)
        XCTAssertEqual(run(open + [(7, .askClosed(id: "q"))], now: 8).state, .working)
    }

    func testClosedClearsRed() {
        XCTAssertEqual(run(asked + [(6, .closed)], now: 23).state, .closed)
        XCTAssertEqual(run(asked + [(6, .closed), (30, .turnStarted(byUser: true))], now: 31).state, .working)
    }

    func testNotNowClearsUntilNextAsk() {
        let r = run(asked, notNow: [10], now: 23)
        XCTAssertEqual(r.state, .yourTurn)
        XCTAssertEqual(r.since, t(10))
        let later = run(asked + [(30, .turnStarted(byUser: true)), (35, .turnEnded(asks: .endedWithQuestion))], notNow: [10], now: 40)
        XCTAssertEqual(later.state, .needsYou)
        XCTAssertEqual(later.since, t(35))
    }

    func testBackgroundTurnKeepsQuestion() {
        let r = run(asked + [(8, .turnStarted(byUser: false)), (8.5, .step(.run)), (9, .turnEnded(asks: nil))], now: 23)
        XCTAssertEqual(r.state, .needsYou)
        XCTAssertEqual(r.since, t(5))
        XCTAssertEqual(r.spans.count, 2)
    }

    func testOpenQuestionNeverTimesOut() {
        XCTAssertEqual(run(asked, alive: false, now: 20 * 60).state, .needsYou)
    }

    func testFinishedTurnClosesAfterTwelveHours() {
        XCTAssertEqual(run(finished, now: 5 + 12 * 60 - 1).state, .yourTurn)
        let r = run(finished, now: 5 + 12 * 60 + 1)
        XCTAssertEqual(r.state, .closed)
        XCTAssertEqual(r.since, t(5 + 12 * 60))
        // The same gap in the past is drawn as closed too.
        let resumed = run(finished + [(1200, .turnStarted(byUser: true))], now: 1201)
        XCTAssertEqual(resumed.spans.map(\.state), [.working, .yourTurn, .closed, .working])
    }

    func testDeadSessionStopsWorking() {
        let stopped: [(Double, EventKind)] = [(0, .turnStarted(byUser: true)), (2, .step(.run))]
        let dead = run(stopped, alive: false, now: 4)
        XCTAssertEqual(dead.state, .yourTurn)
        XCTAssertEqual(dead.since, t(2))
        XCTAssertEqual(run(stopped, alive: nil, now: 31).state, .working)
        XCTAssertEqual(run(stopped, alive: nil, now: 33).state, .yourTurn)
        XCTAssertEqual(run(stopped + [(2, .helperStarted(id: "h"))], alive: nil, now: 33).state, .working)
        XCTAssertEqual(run(stopped + [(2, .askOpened(.question, id: "q"))], alive: nil, now: 33).state, .needsYou)
    }

    /// A turn that died yesterday must not be drawn as hours of work once you come back.
    func testAbandonedTurnIsNotWorkingUntilYouReturn() {
        let r = run([(0, .turnStarted(byUser: true)), (2, .step(.run)), (300, .turnStarted(byUser: true))], now: 301)
        XCTAssertEqual(r.spans.map(\.state), [.working, .yourTurn, .working])
        XCTAssertEqual(r.spans[1].start, t(2))
    }

    func testStepWithoutATurnStartsOne() {
        let r = run([(3, .step(.read))], now: 4)
        XCTAssertEqual(r.state, .working)
        XCTAssertEqual(r.since, t(3))
        XCTAssertFalse(r.spans[0].byUser)
    }

    func testRepeatedEventsCountOnce() {
        let step = SessionEvent(key: key, at: t(1), kind: .step(.run), source: "same")
        XCTAssertEqual(timeline([step, step], notNow: [], alive: true, now: t(2)).steps, [Step(at: t(1), kind: .run)])
    }

    func testHelperSlotsDoNotCollide() {
        let r = run([(0, .turnStarted(byUser: true)),
                     (1, .helperStarted(id: "a")), (2, .helperStarted(id: "b")),
                     (3, .helperEnded(id: "a")), (4, .helperEnded(id: "b")),
                     (5, .helperStarted(id: "c"))], now: 6)
        XCTAssertEqual(r.helpers, [
            Helper(id: "a", start: t(1), end: t(3), slot: 0),
            Helper(id: "b", start: t(2), end: t(4), slot: 1),
            Helper(id: "c", start: t(5), end: nil, slot: 0),
        ])
    }

    func testEndsWithQuestion() {
        XCTAssertTrue(endsWithQuestion("Ship it?"))
        XCTAssertTrue(endsWithQuestion("Which one? Both work."))
        XCTAssertTrue(endsWithQuestion("?" + String(repeating: "x", count: 299)))
        XCTAssertFalse(endsWithQuestion("?" + String(repeating: "x", count: 300)))
        XCTAssertFalse(endsWithQuestion(""))
    }
}
