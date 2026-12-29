import XCTest
@testable import LooseEnds
@testable import LooseEndsCore

final class AttentionTests: XCTestCase {
    private let zero = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private func key(_ id: String) -> SessionKey { SessionKey(tool: .claude, id: id) }
    /// Sessions that started to wait at the given second; nil means still working. Looked at in second `now`.
    private func snapshot(_ waits: [String: Double?], now: Double) -> Snapshot {
        makeSnapshot(waits.sorted { $0.key < $1.key }.map { id, since in
            var events = [SessionEvent(key: key(id), at: zero.addingTimeInterval(-9999), kind: .turnStarted(byUser: true), source: "a")]
            if let since { events.append(SessionEvent(key: key(id), at: zero.addingTimeInterval(since), kind: .turnEnded(asks: .question), source: "b\(since)")) }
            return SessionInput(info: SessionInfo(key: key(id), title: "Title \(id)", folder: "", inTerminal: false), events: events, notNow: [], alive: true, question: nil)
        }, problems: [:], now: zero.addingTimeInterval(now))
    }

    func testTheShortcutGoesToTheLongestWait() {
        XCTAssertEqual(longestWaiting(snapshot(["a": 50, "b": 10, "c": nil], now: 60)), key("b"))
        XCTAssertNil(longestWaiting(snapshot(["c": nil], now: 60)))
        XCTAssertNil(longestWaiting(nil))
    }
    func testPressingAgainGoesToTheNextWait() {
        var jumps = Jumps(); let all = snapshot(["a": 50, "b": 10, "c": 30, "d": nil], now: 60)
        func press(_ second: Double, _ s: Snapshot) -> String? { jumps.next(s, now: zero.addingTimeInterval(second))?.id }
        XCTAssertEqual([press(60, all), press(62, all), press(70, all), press(71, all)], ["b", "c", "a", "b"], "and round again")
        XCTAssertEqual(press(75, snapshot(["a": 50, "c": 30], now: 75)), "c", "the one you were at has been answered")
        XCTAssertEqual(press(200, all), "b", "after a while it starts over"); XCTAssertNil(press(201, snapshot(["d": nil], now: 60)))
    }
    func testOnlyARedCloudSessionMakesTheCloudUrgent() {
        func one(_ tool: Tool, asks: AskKind?, notNow: Bool = false) -> Snapshot {
            let key = SessionKey(tool: tool, id: "x"), ended = zero.addingTimeInterval(-60)
            let events = [SessionEvent(key: key, at: zero.addingTimeInterval(-99), kind: .turnStarted(byUser: true), source: "a"), SessionEvent(key: key, at: ended, kind: .turnEnded(asks: asks), source: "b")]
            return makeSnapshot([SessionInput(info: SessionInfo(key: key, title: "T", folder: "", inTerminal: false), events: events, notNow: notNow ? [zero] : [], alive: false, question: nil)], problems: [:], now: zero.addingTimeInterval(1))
        }
        XCTAssertTrue(cloudWaits(one(.cloud, asks: .question)))
        XCTAssertFalse(cloudWaits(one(.cloud, asks: nil)))
        XCTAssertFalse(cloudWaits(one(.cloud, asks: .question, notNow: true)))
        XCTAssertFalse(cloudWaits(one(.claude, asks: .question)))
    }
    func testANewQuestionIsAnnouncedOnceAfterTenSeconds() {
        var news = News(started: zero.addingTimeInterval(-1))
        XCTAssertEqual(news.arrived(snapshot(["a": 0], now: 4)).map(\.id), [], "you may be answering it already")
        XCTAssertEqual(news.arrived(snapshot(["a": 0], now: 12)).map(\.id), ["a"])
        XCTAssertEqual(news.arrived(snapshot(["a": 0], now: 22)).map(\.id), [])
        XCTAssertEqual(news.arrived(snapshot(["a": 100], now: 112)).map(\.id), ["a"], "another question")
    }
    func testAQuestionFromBeforeTheAppStartedIsNoNews() {
        var news = News(started: zero.addingTimeInterval(100))
        XCTAssertEqual(news.arrived(snapshot(["a": 0], now: 112)).map(\.id), [])
        XCTAssertEqual(news.arrived(snapshot(["a": 0, "b": 105], now: 120)).map(\.id), ["b"])
    }
    func testAQuestionThatCameWhileTheMacSleptIsStillAnnounced() {
        var news = News(started: zero)
        XCTAssertEqual(news.arrived(snapshot(["a": 50], now: 5000)).map(\.id), ["a"])
        _ = news.settled(snapshot(["a": nil], now: 5010))
        XCTAssertEqual(news.arrived(snapshot(["a": 50], now: 5020)).map(\.id), [], "brought back from the closed ones, but nothing new")
    }
    func testAnAnsweredQuestionIsTakenBack() {
        var news = News(started: zero.addingTimeInterval(-1))
        _ = news.arrived(snapshot(["a": 0, "b": 0], now: 12))
        XCTAssertEqual(news.settled(snapshot(["a": nil, "b": 0], now: 20)), [key("a")])
        XCTAssertEqual(news.settled(snapshot(["a": nil, "b": 0], now: 30)), [], "said once")
    }
}
