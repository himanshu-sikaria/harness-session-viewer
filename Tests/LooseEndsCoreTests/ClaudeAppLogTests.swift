import XCTest
@testable import LooseEndsCore

final class ClaudeAppLogTests: XCTestCase {
    private var home: URL!
    private var file: URL { home.appendingPathComponent("Library/Logs/Claude/main.log") }
    override func setUpWithError() throws {
        home = try temporaryFolder()
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: home) }

    private func write(_ text: String) throws { try Data(text.utf8).write(to: file) }
    private func append(_ text: String) throws {
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd(); try handle.write(contentsOf: Data(text.utf8)); try handle.close()
    }
    /// The log is written in this Mac's own time.
    private func line(_ hoursAgo: Double, _ text: String) -> String {
        let format = DateFormatter(); format.locale = Locale(identifier: "en_US_POSIX"); format.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return format.string(from: now.addingTimeInterval(-hoursAgo * 3600)) + " [info] " + text + "\n"
    }
    private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private var yesterday: Date { now.addingTimeInterval(-24 * 3600) }

    func testNamesTheCloudSessionsYouHaveOpenedNewestLast() throws {
        try write(line(30, "setFocusedSession: sessionId=session_01ExampleOld") + "a line without a time cse_01ExampleLoose\n"
                  + line(3, "setFocusedSession: sessionId=session_01ExampleOne") + line(2, "admission recorded { sessionId: 'cse_01ExampleTwo' }")
                  + line(1, "setFocusedSession: sessionId=session_01ExampleOne") + line(1, "setFocusedSession: sessionId=local_11111111"))
        XCTAssertEqual(ClaudeAppLog(home: home).sessions(since: yesterday), ["session_01ExampleTwo", "session_01ExampleOne"])
    }

    func testOnlyWhatIsNewIsReadAgain() throws {
        try write(line(3, "sessionId=session_01ExampleOne"))
        let log = ClaudeAppLog(home: home), half = line(1, "sessionId=session_01ExampleTwo")
        XCTAssertEqual(log.sessions(since: yesterday), ["session_01ExampleOne"]); XCTAssertEqual(log.sessions(since: yesterday), [])
        try append(String(half.dropLast(6))); XCTAssertEqual(log.sessions(since: yesterday), [], "half a line has half an id")
        try append(String(half.suffix(6))); XCTAssertEqual(log.sessions(since: yesterday), ["session_01ExampleTwo"])
    }

    func testAFreshLogIsReadFromItsStart() throws {
        try write(line(3, "sessionId=session_01ExampleOne") + line(3, "something long enough to make the old log the longer one"))
        let log = ClaudeAppLog(home: home); _ = log.sessions(since: yesterday)
        try write(line(1, "sessionId=session_01ExampleTwo"))
        XCTAssertEqual(log.sessions(since: yesterday), ["session_01ExampleTwo"])
    }

    func testNoLogIsNoTrouble() { XCTAssertEqual(ClaudeAppLog(home: home.appendingPathComponent("nobody")).sessions(since: yesterday), []) }
}
