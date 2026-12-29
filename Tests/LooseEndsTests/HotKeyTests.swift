import Carbon
import XCTest
@testable import LooseEnds

@MainActor final class HotKeyTests: XCTestCase {
    /// What macOS sends when a registered shortcut is pressed.
    private func press(_ id: UInt32, signature: OSType = 0x4C45_4E44) throws {
        var event: EventRef?
        CreateEvent(nil, OSType(kEventClassKeyboard), UInt32(kEventHotKeyPressed), 0, 0, &event)
        var key = EventHotKeyID(signature: signature, id: id)
        SetEventParameter(try XCTUnwrap(event), EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), MemoryLayout<EventHotKeyID>.size, &key)
        SendEventToEventTarget(event, GetApplicationEventTarget())
    }

    func testEachShortcutDoesOnlyItsOwnThing() async throws {
        var heard: [String] = []
        let hide = HotKey(.hideAll) { heard.append("hide") }, jump = HotKey(.jump) { heard.append("jump") }
        try press(HotKey.Name.jump.rawValue); try press(HotKey.Name.hideAll.rawValue); try press(9); try press(1, signature: 7)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(heard, ["jump", "hide"])
        withExtendedLifetime((hide, jump)) {}
    }
}
