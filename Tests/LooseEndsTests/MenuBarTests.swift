import XCTest
@testable import LooseEnds
@testable import LooseEndsCore

final class MenuBarTests: XCTestCase {
    private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private func text(waiting: [Double], working: Int) -> String {
        var inputs: [SessionInput] = []
        func add(_ minutes: Double, _ kind: EventKind) {
            let key = SessionKey(tool: .codex, id: "s\(inputs.count)")
            inputs.append(SessionInput(info: SessionInfo(key: key, title: "Secret", folder: "", inTerminal: false),
                                       events: [SessionEvent(key: key, at: now.addingTimeInterval(-minutes * 60), kind: kind, source: "e")], notNow: [], alive: true, question: nil))
        }
        waiting.forEach { add($0, .turnEnded(asks: .question)) }
        (0..<working).forEach { _ in add(1, .turnStarted(byUser: true)) }
        return barText(makeSnapshot(inputs, problems: [:], now: now))
    }
    func testText() {
        XCTAssertEqual(text(waiting: [], working: 0), "")
        XCTAssertEqual(text(waiting: [], working: 3), "3 working")
        XCTAssertEqual(text(waiting: [18], working: 2), "One needs you, 18 min")
        XCTAssertEqual(text(waiting: [5, 65], working: 0), "Two need you, 1 h 5 min")
    }
}
