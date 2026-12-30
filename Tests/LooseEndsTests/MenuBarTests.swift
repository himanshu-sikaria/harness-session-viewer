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
    @MainActor func testTheCloudSwitchShowsWhetherItIsOn() throws {
        let bar = MenuBar(), menu = NSMenu()
        var on = false
        bar.cloudShown = { on }; bar.onCloud = { on.toggle() }
        for expected in [NSControl.StateValue.off, .on, .off] {
            bar.menuNeedsUpdate(menu)
            let index = menu.indexOfItem(withTitle: "Show Cloud Sessions")
            XCTAssertEqual(try XCTUnwrap(menu.item(at: index)).state, expected)
            menu.performActionForItem(at: index)
        }
    }
    @MainActor func testAProjectCanBeFollowedOnlyWhileCloudSessionsShow() throws {
        let bar = MenuBar(), menu = NSMenu()
        var on = false, asked = 0
        bar.cloudShown = { on }; bar.onFollow = { asked += 1 }
        bar.menuNeedsUpdate(menu)
        XCTAssertNil(try XCTUnwrap(menu.item(withTitle: "Follow a Claude Project…")).action)
        on = true
        bar.menuNeedsUpdate(menu); menu.performActionForItem(at: menu.indexOfItem(withTitle: "Follow a Claude Project…"))
        XCTAssertEqual(asked, 1)
    }
    func testTheListOfFollowedSessionsCanBeEditedAndPastedInto() {
        let text = followedText(["session_01ExampleLead", "session_01ExampleOther"], ["session_01ExampleLead": "Garden"])
        XCTAssertEqual(text, "session_01ExampleLead  Garden\nsession_01ExampleOther  (not found)\n")
        XCTAssertEqual(cloudSessionIDs(in: text + "cse_01ExampleNew"), ["session_01ExampleLead", "session_01ExampleOther", "session_01ExampleNew"])
        XCTAssertEqual(followedText([], [:]), "")
    }
    @MainActor func testAShortcutThatIsTakenIsNotPromised() throws {
        let bar = MenuBar(), menu = NSMenu()
        bar.menuNeedsUpdate(menu)
        XCTAssertEqual(try XCTUnwrap(menu.item(withTitle: "Go to the Longest Wait")).keyEquivalent, "j")
        XCTAssertNil(menu.item(withTitle: "Control-Option-J is taken by another app"))
        bar.taken = { ["J"] }
        bar.menuNeedsUpdate(menu)
        XCTAssertEqual(try XCTUnwrap(menu.item(withTitle: "Go to the Longest Wait")).keyEquivalent, "")
        XCTAssertNotNil(menu.item(withTitle: "Control-Option-J is taken by another app"))
    }
    func testText() {
        XCTAssertEqual(text(waiting: [], working: 0), "")
        XCTAssertEqual(text(waiting: [], working: 3), "3 working")
        XCTAssertEqual(text(waiting: [18], working: 2), "One needs you, 18 min")
        XCTAssertEqual(text(waiting: [5, 65], working: 0), "Two need you, 1 h 5 min")
    }
}
