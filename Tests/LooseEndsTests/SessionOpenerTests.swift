import LooseEndsCore
import XCTest
@testable import LooseEnds

final class SessionOpenerTests: XCTestCase {
    private var home: URL!
    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: home) }

    private func info(_ tool: Tool, _ id: String, terminal: Bool = false) -> SessionInfo {
        SessionInfo(key: SessionKey(tool: tool, id: id), title: "T", folder: "/tmp", inTerminal: terminal)
    }
    private func write(_ path: String, _ json: [String: Any]) throws {
        let url = home.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: json).write(to: url)
    }
    private func opening(_ info: SessionInfo) -> Opening { LooseEnds.opening(for: info, claude: ClaudeSessions(home: home)) }

    func testCodexOpensItsThread() {
        XCTAssertEqual(opening(info(.codex, "0199-ab")), .link(URL(string: "codex://threads/0199-ab")!))
    }
    func testRunningClaudeSessionOpensTheOriginal() throws {
        try write(".claude/sessions/12.json", ["sessionId": "abc", "pid": 12, "hostSessionId": "local_9f-1"])
        XCTAssertEqual(opening(info(.claude, "abc")), .link(URL(string: "claude://code/continue?session=local_9f-1")!))
    }
    func testStoppedClaudeSessionIsFoundInTheDesktopRecords() throws {
        try write("Library/Application Support/Claude/claude-code-sessions/a/b/local_77.json", ["sessionId": "local_77", "cliSessionId": "abc"])
        XCTAssertEqual(opening(info(.claude, "abc")), .link(URL(string: "claude://code/continue?session=local_77")!))
    }
    func testUnknownClaudeSessionOnlyBringsTheAppForward() {
        XCTAssertEqual(opening(info(.claude, "abc")), .app(bundleID: "com.anthropic.claudefordesktop"))
    }
    func testAntigravityBringsTheAppForward() {
        XCTAssertEqual(opening(info(.antigravity, "abc")), .app(bundleID: "com.google.antigravity"))
    }
    func testTerminalSessionBringsItsTerminalForward() throws {
        try write(".claude/sessions/34.json", ["sessionId": "abc", "pid": 34])
        XCTAssertEqual(opening(info(.claude, "abc", terminal: true)), .terminal(pid: 34))
        XCTAssertEqual(opening(info(.codex, "abc", terminal: true)), .terminal(pid: nil))
    }
    func testACloudSessionOpensInTheClaudeAppAndOnlyWithoutItInTheBrowser() {
        XCTAssertEqual(opening(info(.cloud, "session_01Ab")), .link(URL(string: "claude://code/session_01Ab")!, otherwise: URL(string: "https://claude.ai/code/session_01Ab")!))
        for id in ["", "../settings", "session_1?x=1", "x/y", "main-window"] { XCTAssertEqual(opening(info(.cloud, id)), .app(bundleID: "com.anthropic.claudefordesktop"), id) }
    }
    func testAProjectOpensItsOwnPage() {
        func opening(_ project: String) -> Opening { LooseEnds.opening(for: info(.cloud, "session_01Ab"), project: project, claude: ClaudeSessions(home: home)) }
        XCTAssertEqual(opening("chan_01Ab"), .link(URL(string: "claude://code/project/chan_01Ab")!, otherwise: URL(string: "https://claude.ai/code/project/chan_01Ab")!))
        for odd in ["", "x", "chan_01/../..", "chan_1?thread=x"] { XCTAssertEqual(opening(odd), self.opening(info(.cloud, "session_01Ab")), "its chat is the next best: \(odd)") }
    }
    func testAProjectThatIsKnownByItsOwnIdOpensToo() {
        XCTAssertEqual(LooseEnds.opening(for: info(.cloud, "chan_01Ab"), project: "chan_01Ab", claude: ClaudeSessions(home: home)), projectPage("chan_01Ab"))
    }
    func testAnIdCannotAddToALink() throws {
        XCTAssertEqual(opening(info(.codex, "a&x=1")), .app(bundleID: "com.openai.codex"))
        XCTAssertEqual(opening(info(.codex, "../settings")), .app(bundleID: "com.openai.codex"))
        XCTAssertEqual(opening(info(.codex, "")), .app(bundleID: "com.openai.codex"))
        try write(".claude/sessions/12.json", ["sessionId": "abc", "pid": 12, "hostSessionId": "local_1&prompt=x"])
        XCTAssertEqual(opening(info(.claude, "abc")), .app(bundleID: "com.anthropic.claudefordesktop"))
    }
}
