import XCTest
@testable import LooseEndsCore

final class ProjectSignTests: XCTestCase {
    private func at(_ minutes: Double) -> Date { Date(timeIntervalSinceReferenceDate: 800_000_000 + minutes * 60) }
    /// What is known at the end, after the sidebar said these things. A number is how many threads the open page shows at work.
    private func phase(_ seen: [(Double, String, Int?)], now: Double) -> ProjectSign.Phase {
        var sign: ProjectSign?
        for (minutes, label, working) in seen { ProjectSign.see(&sign, label: label, threads: working.map { ["Working": $0, "Idle": 1] }, at: at(minutes)) }
        return sign?.phase(at(now)) ?? .unknown
    }

    func testWhatTheSidebarSays() {
        for (label, chat) in ["": .quiet, "Running": .running, "Working": .running, "Unread messages": .news, "Unread response": .news, "1 thread waiting on you": .news, "2 threads waiting on you": .news, "Needs input": .asks, "Awaiting your input": .asks, "Waiting for you": .asks] as [String: ProjectSign.Chat] {
            XCTAssertEqual(ProjectSign.Chat(label), chat, label)
        }
        XCTAssertNil(ProjectSign.Chat("Archived"), "a word that isn't known says nothing")
    }
    func testItWorksWhileItsChatDoes() {
        XCTAssertEqual(phase([(0, "", nil), (1, "Running", nil), (2, "Running", nil)], now: 2), .working(since: at(1)))
        XCTAssertEqual(phase([(1, "Running", nil), (2, "Archived", nil)], now: 2), .working(since: at(1)))
    }
    func testAnAnswerIsNotTheEndWhileItsThreadsAreOutOfSight() {
        XCTAssertEqual(phase([(1, "Running", nil), (3, "", nil)], now: 4), .answered(at: at(3)))
        XCTAssertEqual(phase([(1, "Running", nil), (3, "Unread messages", nil), (4, "", nil)], now: 5), .answered(at: at(3)), "reading them changes nothing")
        XCTAssertEqual(phase([(1, "", nil), (3, "Unread messages", nil)], now: 5), .answered(at: at(3)), "a turn too short to be seen")
        XCTAssertEqual(phase([(1, "Running", 0), (2, "Running", nil), (3, "", nil)], now: 3), .answered(at: at(3)), "it may have started a thread after the page was closed")
    }
    func testItWorksWhileThePageShowsAThreadAtWork() {
        XCTAssertEqual(phase([(1, "Running", 1), (2, "", 2)], now: 2), .working(since: at(1)), "without a break")
        XCTAssertEqual(phase([(1, "Running", 1), (2, "", 2), (3, "", nil), (10, "", nil)], now: 10), .working(since: at(1)), "also after the page was closed")
        XCTAssertEqual(phase([(1, "Running", 2), (2, "Running", nil), (3, "", nil)], now: 3), .working(since: at(1)), "closed before the chat was done")
        XCTAssertEqual(phase([(1, "", 1), (2, "Running", nil), (3, "", nil)], now: 3), .answered(at: at(3)), "the chat ran again since, maybe because the thread was done")
        XCTAssertEqual(phase([(1, "", 1), (15, "", nil), (17, "", nil)], now: 17), .lost(at: at(1)), "not for long, because a thread can end without a sign")
        XCTAssertEqual(phase([(1, "", 1), (2, "", nil), (3, "Unread messages", nil)], now: 4), .answered(at: at(3)), "something has happened since")
    }
    func testItIsFinishedOnceThePageShowsNoThreadAtWork() {
        XCTAssertEqual(phase([(1, "Running", 1), (2, "", 1), (5, "", 0)], now: 6), .finished(at: at(5)))
        XCTAssertEqual(phase([(1, "Running", nil), (3, "Unread messages", nil), (9, "", 0)], now: 10), .finished(at: at(3)), "and was so when it answered")
    }
    func testAQuestionWaits() {
        XCTAssertEqual(phase([(1, "Running", 1), (2, "Needs input", 1)], now: 3), .asks(since: at(2)))
        XCTAssertEqual(phase([(1, "Needs input", nil), (2, "Running", nil)], now: 3), .working(since: at(2)))
    }
    func testOutOfSightIsNotFinished() {
        XCTAssertEqual(phase([(1, "Running", nil)], now: 5), .working(since: at(1)))
        XCTAssertEqual(phase([(1, "Running", nil)], now: 8), .lost(at: at(1)))
        XCTAssertEqual(phase([(1, "Running", nil), (30, "Running", nil)], now: 30), .working(since: at(30)), "what came between isn't known")
        XCTAssertEqual(phase([(1, "Running", nil), (30, "", nil)], now: 30), .answered(at: at(1)), "it was over by the time it was seen again")
    }
    func testThePageAloneTellsAboutTheThreads() {
        // The sidebar can list other things than projects. "-" is no state, just as when the project isn't there.
        XCTAssertEqual(phase([(1, "-", 2), (3, "-", 1)], now: 3), .working(since: at(1)))
        XCTAssertEqual(phase([(1, "-", 2), (3, "-", 0), (5, "-", 0)], now: 5), .finished(at: at(3)))
        XCTAssertEqual(phase([(1, "-", 0)], now: 1), .idle, "its chat may be busy, but no thread is")
        XCTAssertEqual(phase([(1, "Running", 0), (3, "-", 0)], now: 3), .working(since: at(1)))
        XCTAssertEqual(phase([(1, "-", nil)], now: 1), .unknown)
    }
    func testTellsAboutItsThreadsUntilTheChatRunsAgain() {
        var sign: ProjectSign?
        ProjectSign.see(&sign, label: "Running", threads: ["Idle": 3, "Working": 2, "Waiting on you": 1, "Done": 0], at: at(1))
        XCTAssertEqual(sign?.summary, "1 waiting on you, 2 working, 3 idle")
        ProjectSign.see(&sign, label: "", threads: nil, at: at(2)); XCTAssertNotNil(sign?.summary)
        ProjectSign.see(&sign, label: "Running", threads: nil, at: at(3)); XCTAssertNil(sign?.summary, "it may have changed since")
        ProjectSign.see(&sign, label: "1 thread waiting on you", threads: nil, at: at(4)); XCTAssertEqual(sign?.summary, "1 waiting on you", "the sidebar says so too")
        ProjectSign.see(&sign, label: "", threads: nil, at: at(5)); XCTAssertNil(sign?.summary)
    }
    func testNothingToTellYet() {
        XCTAssertEqual(phase([(1, "", nil)], now: 2), .unknown)
        XCTAssertEqual(phase([(1, "", 0)], now: 2), .idle)
        XCTAssertEqual(phase([(1, "Unread messages", nil)], now: 2), .unread, "nobody knows since when")
    }
}
