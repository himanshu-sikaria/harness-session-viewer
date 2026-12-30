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
    @MainActor func testFindingProjectsIsASwitchThatSaysWhenMacOSStillHasToAllowIt() throws {
        let bar = MenuBar(), menu = NSMenu()
        var cloud = false, finds = Finding.off, pressed = 0
        bar.cloudShown = { cloud }; bar.finding = { finds }; bar.onFind = { pressed += 1 }
        func item(_ title: String) throws -> NSMenuItem { bar.menuNeedsUpdate(menu); return try XCTUnwrap(menu.item(withTitle: title)) }
        XCTAssertNil(try item("Find Claude Projects").action, "they are cloud sessions")
        cloud = true; XCTAssertEqual(try item("Find Claude Projects").state, .off); menu.performActionForItem(at: menu.indexOfItem(withTitle: "Find Claude Projects")); XCTAssertEqual(pressed, 1)
        finds = .on; XCTAssertEqual(try item("Find Claude Projects").state, .on)
        finds = .notAllowed; XCTAssertEqual(try item("Allow Finding Claude Projects…").state, .off)
    }
    func testTheHelperIsStartedAgainSoonAfterAskingAndSeldomLater() {
        XCTAssertEqual(helperWait(allowed: true, sinceAsked: 1e6), 15); XCTAssertEqual(helperWait(allowed: nil, sinceAsked: 1e6), 15)
        XCTAssertEqual(helperWait(allowed: false, sinceAsked: 60), 5); XCTAssertEqual(helperWait(allowed: false, sinceAsked: 3600), 300)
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
