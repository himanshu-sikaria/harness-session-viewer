import XCTest
@testable import LooseEndsCore

/// Runs a small stand-in for `claude`, so nothing here goes online.
final class ClaudeProgramTests: XCTestCase {
    private var folder: URL!
    override func setUpWithError() throws { folder = try temporaryFolder() }
    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    /// `list` is what the stand-in does when asked for the list; `$id` is the request's number.
    private func program(_ list: String, timeout: TimeInterval = 5, stubborn: Bool = false) throws -> ClaudeProgram {
        let file = folder.appendingPathComponent("claude")
        try """
            #!/bin/sh
            \(stubborn ? "trap '' TERM" : "")
            echo "$@" > "\(folder.path)/arguments"
            env > "\(folder.path)/environment"
            echo started >> "\(folder.path)/starts"
            while read -r line; do
              echo "$line" >> "\(folder.path)/asked"
              id=$(echo "$line" | sed 's/.*"request_id":"\\([^"]*\\)".*/\\1/')
              case "$line" in
                *initialize*) echo '{"type":"system","subtype":"init"}'; echo "{\\"type\\":\\"control_response\\",\\"response\\":{\\"subtype\\":\\"success\\",\\"request_id\\":\\"$id\\",\\"response\\":{}}}" ;;
                *) \(list) ;;
              esac
            done
            \(stubborn ? "while :; do sleep 0.05; done" : "")
            """.write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        return ClaudeProgram(home: folder, places: [folder.appendingPathComponent("missing"), file], timeout: timeout, grace: 0.3)
    }
    private func answer(_ body: String) -> String {
        "echo \"{\\\"type\\\":\\\"control_response\\\",\\\"response\\\":{\\\"subtype\\\":\\\"success\\\",\\\"request_id\\\":\\\"$id\\\",\\\"response\\\":\(body.replacingOccurrences(of: "\"", with: "\\\""))}}\""
    }
    private func lines(_ name: String) -> [String] {
        ((try? String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
    }

    func testReadsTheList() throws {
        let row = #"{"id":"session_1","title":"Example","status":"idle","lifecycle_status":"active","environment_kind":"anthropic_cloud","last_event_at":"2026-01-05T10:20:30.250500Z","summary":{"status_category":"need_input","status_detail":"d","needs_action":"Ship it?"},"tags":[]}"#
        let claude = try program(answer(#"{"status":"ok","sessions":[\#(row),{"title":"no id"}],"truncated":false}"#))
        let found = try claude.sessions(), sessions = found.rows
        XCTAssertTrue(found.whole)
        XCTAssertEqual(sessions.count, 1, "a row that can't be understood is skipped")
        let one = try XCTUnwrap(sessions.first)
        XCTAssertEqual(one, CloudSession(id: "session_1", title: "Example", status: "idle", active: true, kind: "anthropic_cloud", last: one.last, ending: "need_input", asks: "Ship it?"))
        XCTAssertEqual(one.last.timeIntervalSince1970, 1_767_608_430.2505, accuracy: 0.001)
        claude.stop()
    }

    func testOneProgramAnswersEveryTimeAndSavesNothing() throws {
        let claude = try program(answer(#"{"status":"ok","sessions":[]}"#))
        for _ in 0..<3 { XCTAssertEqual(try claude.sessions().rows, []) }
        claude.stop()
        XCTAssertEqual(lines("starts").count, 1)
        for flag in ["--safe-mode", "--no-session-persistence", "--strict-mcp-config"] { XCTAssertTrue(lines("arguments")[0].contains(flag), flag) }
        XCTAssertEqual(lines("asked").count, 4, "one hello, three lists, and never a prompt")
        XCTAssertTrue(lines("asked").allSatisfy { $0.contains("\"control_request\"") })
    }

    func testStartsAgainAfterItStopped() throws {
        let claude = try program(answer(#"{"status":"ok","sessions":[]}"#) + "; exit 0")
        for pause in [0, 0.2, 0, 0.01] {
            XCTAssertEqual(try claude.sessions().rows, [])
            Thread.sleep(forTimeInterval: pause)
        }
        XCTAssertGreaterThan(lines("starts").count, 1)
        claude.stop()
    }

    func testAListThatWasCutShortSaysSo() throws {
        let claude = try program(answer(#"{"status":"ok","sessions":[],"truncated":true}"#))
        XCTAssertFalse(try claude.sessions().whole); claude.stop()
    }

    func testAProgramThatIgnoresBeingStoppedIsEnded() throws {
        let claude = try program(answer(#"{"status":"ok","sessions":[]}"#), stubborn: true)
        _ = try claude.sessions(); let pid = try XCTUnwrap(claude.pid)
        claude.stop(); XCTAssertEqual(kill(pid, 0), 0, "it was only asked to leave")
        for _ in 0..<100 where kill(pid, 0) == 0 { Thread.sleep(forTimeInterval: 0.02) }
        XCTAssertNotEqual(kill(pid, 0), 0)
    }

    func testRefusalsSilenceAndAMissingProgramAreErrors() throws {
        let refused = try program(#"echo "{\"type\":\"control_response\",\"response\":{\"subtype\":\"error\",\"request_id\":\"$id\",\"error\":\"unknown\"}}""#)
        XCTAssertThrowsError(try refused.sessions()); refused.stop()
        let signedOut = try program(answer(#"{"status":"unavailable","message":"Sign in"}"#))
        XCTAssertThrowsError(try signedOut.sessions()); signedOut.stop()
        let silent = try program(":", timeout: 0.4), start = Date()
        XCTAssertThrowsError(try silent.sessions()); silent.stop()
        XCTAssertLessThan(Date().timeIntervalSince(start), 3)
        XCTAssertThrowsError(try ClaudeProgram(home: folder, places: [folder.appendingPathComponent("missing")]).sessions())
    }

    func testTheProgramGetsNoSettingsFromAnotherClaude() throws {
        setenv("CLAUDE_CODE_EXAMPLE", "1", 1); setenv("ANTHROPIC_EXAMPLE", "1", 1)
        defer { unsetenv("CLAUDE_CODE_EXAMPLE"); unsetenv("ANTHROPIC_EXAMPLE") }
        let claude = try program(answer(#"{"status":"ok","sessions":[]}"#))
        _ = try claude.sessions(); claude.stop()
        XCTAssertFalse(lines("environment").contains { $0.hasPrefix("CLAUDE") || $0.hasPrefix("ANTHROPIC") })
        XCTAssertTrue(lines("environment").contains("HOME=\(folder.path)"))
    }
}
