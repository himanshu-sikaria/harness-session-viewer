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

    func testAnAnswerToNothingChangesNothing() {
        let waitsForHelper: [(Double, EventKind)] = [(0, .turnStarted(byUser: true)), (1, .helperStarted(id: "h")), (2, .turnEnded(asks: nil)), (3, .askClosed(id: "prompt")), (4, .helperEnded(id: "h"))]
        XCTAssertEqual(run(waitsForHelper, now: 5).state, .yourTurn, "still finished once its last helper is")
        XCTAssertEqual(run(finished + [(6, .askClosed(id: "prompt"))], now: 7).state, .yourTurn)
    }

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

    // MARK: Helpers left running when the turn ends

    private let handedOver: [(Double, EventKind)] = [(0, .turnStarted(byUser: true)), (1, .helperStarted(id: "a")), (2, .helperStarted(id: "b")), (3, .turnEnded(asks: nil))]
    func testStillWorkingUntilTheLastHelperEnds() {
        XCTAssertEqual(run(handedOver, now: 4).state, .working)
        XCTAssertEqual(run(handedOver + [(5, .helperEnded(id: "a"))], now: 6).state, .working)
        let done = run(handedOver + [(5, .helperEnded(id: "a")), (7, .helperEnded(id: "b"))], now: 8)
        XCTAssertEqual(done.state, .yourTurn); XCTAssertEqual(done.since, t(7))
    }
    func testAHelperEndingInTheNextTurnDoesNotEndIt() {
        let next = handedOver + [(4, .turnStarted(byUser: false)), (5, .helperEnded(id: "a")), (6, .helperEnded(id: "b"))]
        XCTAssertEqual(run(next, now: 7).state, .working)
        XCTAssertEqual(run(next + [(8, .turnEnded(asks: nil))], now: 9).state, .yourTurn)
    }
    func testAHelperThatStartsAfterTheTurnEndedIsWaitedFor() {
        let late = finished + [(6, .helperStarted(id: "a"))]
        let busy = run(late, now: 8); XCTAssertEqual(busy.state, .working); XCTAssertEqual(busy.since, t(6)); XCTAssertTrue(busy.onHelpers)
        let done = run(late + [(9, .helperEnded(id: "a"))], now: 10); XCTAssertEqual(done.state, .yourTurn); XCTAssertEqual(done.since, t(9))
        XCTAssertEqual(run(late, alive: false, now: 8).state, .yourTurn, "nothing goes on in one that has stopped")
        XCTAssertEqual(run(late, alive: nil, now: 60).state, .yourTurn, "and it isn't waited for forever")
        XCTAssertEqual(run(asked + [(6, .helperStarted(id: "a"))], now: 8).state, .needsYou, "a question stays")
    }
    func testAQuestionIsRedWhileHelpersRun() {
        XCTAssertEqual(run([(0, .turnStarted(byUser: true)), (1, .helperStarted(id: "a")), (3, .turnEnded(asks: .box))], now: 4).state, .needsYou)
    }
    func testStoppingTheTurnDoesNotWaitForHelpers() {
        XCTAssertEqual(run([(0, .turnStarted(byUser: true)), (1, .helperStarted(id: "a")), (3, .turnStopped)], now: 4).state, .yourTurn)
    }
    func testHelpersThatWentQuietAreNotWaitedForForever() {
        XCTAssertEqual(run(handedOver, alive: nil, now: 20).state, .working)
        XCTAssertEqual(run(handedOver, alive: nil, now: 40).state, .yourTurn)
        XCTAssertEqual(run(handedOver, alive: false, now: 4).state, .yourTurn)
    }

    // MARK: A command left running when the turn ends

    private let recording: [(Double, EventKind)] = [(0, .turnStarted(byUser: true)), (1, .step(.run)), (1, .commandStarted(id: "c")), (3, .turnEnded(asks: nil))]
    func testStillWorkingUntilTheCommandEnds() {
        let line = run(recording, now: 100); XCTAssertEqual(line.state, .working); XCTAssertEqual(line.since, t(0))
        let done = run(recording + [(7, .commandEnded(id: "c"))], now: 8); XCTAssertEqual(done.state, .yourTurn); XCTAssertEqual(done.since, t(7))
        XCTAssertEqual(run(recording + [(7, .commandEnded(id: "c")), (7, .turnStarted(byUser: false))], now: 8).state, .working, "it goes on with what came out")
        let both = recording + [(2, .helperStarted(id: "h")), (5, .helperEnded(id: "h"))]
        XCTAssertEqual(run(both.sorted { $0.0 < $1.0 }, now: 6).state, .working, "the helper is done, the command isn't")
    }
    func testACommandHoldsNothingUpThatIsYours() {
        XCTAssertEqual(run(Array(recording.dropLast()) + [(3, .turnEnded(asks: .box))], now: 4).state, .needsYou)
        XCTAssertEqual(run(Array(recording.dropLast()) + [(3, .turnStopped)], now: 4).state, .yourTurn)
        XCTAssertEqual(run(recording, alive: false, now: 4).state, .yourTurn, "its process is gone, and the command with it")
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
        XCTAssertTrue(endsWithQuestion("? " + String(repeating: "x", count: 298)))
        XCTAssertFalse(endsWithQuestion("? " + String(repeating: "x", count: 299)))
        XCTAssertFalse(endsWithQuestion(""))
    }
    func testAQuestionMarkInsideALinkOrCodeIsNoQuestion() {
        for text in ["The report is at https://example.com/run?id=42 and all tests pass.", "I used `value?.count ?? 0` to fix the crash.", "`name` is now a `String?` everywhere.",
                     "```\nlet a = b ? c : d\nlet e = f?\n```\nDone."] {
            XCTAssertFalse(endsWithQuestion(text), text)
        }
        for text in ["Shall I run `rm -rf build`?", "**Ship it?**", "(Or wait?)", "Really?!", "Merge it? 🙂", "準備はいい？次へ", "See https://example.com/run?id=42. Ship it?", "\u{201C}Ready?\u{201D}", "Which one?\n1. a\n2. b"] {
            XCTAssertTrue(endsWithQuestion(text), text)
        }
    }
    /// Mentioning a question isn't asking it.
    func testAQuestionInQuotesIsNoQuestionToYou() {
        let long = String(repeating: "The option is only in the settings menu. ", count: 9)
        for text in ["I'd have the app ask once, the first time it opens: \"Show cloud sessions too?\"", "The label now says \u{201C}Ready?\u{201D} and all tests pass.", "\"Ready?\" is the new label.",
                     "It says \"" + long + "or not?\" and stops."] {
            XCTAssertFalse(endsWithQuestion(text), text)
        }
        for text in ["Should the label say \"Ready?\" or \"Go?\"?", "The label says \"Ready?\". Keep it?", "It isn't 5\" wide. Is 6 fine?", "\"Ready?\""] {
            XCTAssertTrue(endsWithQuestion(text), text)
        }
    }
    func testTheCardShowsTheQuestionFromItsStart() {
        let before = "I would keep it off for the public version, because people should choose that themselves. The downside is that some may not find it. "
        XCTAssertEqual(questionLine(before + "Shall I add a hint? It takes a few minutes."), "Shall I add a hint?")
        XCTAssertEqual(questionLine(before + "**Two ways.** Add a hint? Or a menu item?"), "Add a hint? Or a menu item?", "questions in a row belong together")
        XCTAssertEqual(questionLine(before + "Shall I run `a ? b : c. d` and open https://example.com/?a=1 now?"), "Shall I run `a ? b : c. d` and open https://example.com/?a=1 now?")
        XCTAssertEqual(questionLine(before + "Ship \u{1F642} it? The dialog asks \"Sure?\" first."), "Ship \u{1F642} it?")
        XCTAssertEqual(questionLine("Both work. Which one?\n1. a\n2. b"), "Both work. Which one?", "a short line is shown whole")
        XCTAssertTrue(questionLine("Shall I " + String(repeating: "really ", count: 90) + "go?").hasPrefix("Shall I really"), "too long loses its end, not its start")
    }
}
