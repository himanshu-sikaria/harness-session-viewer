import LooseEndsCore
import XCTest
@testable import LooseEnds

final class PageBridgeTests: XCTestCase {
    func testKnownMessages() {
        XCTAssertEqual(PageMessage(["type": "open", "tool": "codex", "id": "a"]), .open(SessionKey(tool: .codex, id: "a")))
        XCTAssertEqual(PageMessage(["type": "notNow", "tool": "claude", "id": "a"]), .notNow(SessionKey(tool: .claude, id: "a")))
        XCTAssertEqual(PageMessage(["type": "close", "tool": "claude", "id": "a"]), .close(SessionKey(tool: .claude, id: "a")))
        XCTAssertEqual(PageMessage(["type": "view", "name": "rooms"]), .view("rooms"))
        XCTAssertEqual(PageMessage(["type": "view", "name": "list"]), .view("list"))
        XCTAssertEqual(PageMessage(["type": "ready"]), .ready)
        XCTAssertEqual(PageMessage(["type": "reopen"]), .reopen)
        XCTAssertEqual(PageMessage(["type": "window"]), .window)
        XCTAssertEqual(PageMessage(["type": "menu"]), .menu)
        XCTAssertEqual(PageMessage(["type": "size", "h": 320.5]), .size(320.5))
        XCTAssertEqual(PageMessage(["type": "place", "tool": "codex", "id": "a", "x": 0.25]), .place(SessionKey(tool: .codex, id: "a"), 0.25))
        XCTAssertEqual(PageMessage(["type": "hits", "rects": [["x": 1, "y": 2.5, "w": 3, "h": 4]]]), .hits([CGRect(x: 1, y: 2.5, width: 3, height: 4)]))
    }
    func testAnythingElseIsIgnored() {
        let bad: [Any] = ["open", ["type": "run", "id": "a"], ["type": "open", "tool": "bash", "id": "a"], ["type": "open", "tool": "codex"], ["type": "view", "name": "x"], ["type": "hits"], ["type": "size"], ["type": "size", "h": -4], ["type": "size", "h": 1e9],
                          ["type": "place", "tool": "codex", "id": "a"], ["type": "place", "tool": "codex", "id": "a", "x": 1.5], ["type": "place", "tool": "codex", "id": "a", "x": Double.nan]]
        bad.forEach { XCTAssertNil(PageMessage($0)) }
    }
    func testPagesComeOnlyFromTheirFolder() throws {
        let web = URL(fileURLWithPath: "/tmp/Web")
        XCTAssertEqual(pageFile(URL(string: "looseends://app/main.html")!, in: web)?.path, "/tmp/Web/main.html")
        for bad in ["looseends://app/../secret.html", "looseends://app/%2e%2e/secret.html", "looseends://app/a/b.js", "looseends://app/", "looseends://app/store.sqlite"] {
            XCTAssertNil(pageFile(URL(string: bad)!, in: web), bad)
        }
    }
}
