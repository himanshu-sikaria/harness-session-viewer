import XCTest
@testable import LooseEndsCore

final class LogTailTests: XCTestCase {
    private var folder: URL!
    private var file: URL { folder.appendingPathComponent("log.jsonl") }
    override func setUpWithError() throws { folder = try temporaryFolder() }
    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    private func row(_ n: Int, minute: Int, padding: Int = 0) -> String {
        #"{"n":\#(n),"timestamp":"2026-01-01T10:\#(String(format: "%02d", minute)):00.000Z","p":"\#(String(repeating: "é", count: padding))"}"# + "\n"
    }
    private func write(_ text: String) throws { try Data(text.utf8).write(to: file) }
    private func append(_ text: String) throws {
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd(); try handle.write(contentsOf: Data(text.utf8)); try handle.close()
    }
    private func numbers(_ rows: [[String: Any]]) -> [Int] { rows.compactMap { $0["n"] as? Int } }
    private let ten = parseTime("2026-01-01T10:00:00Z")!

    func testHalfLineWaitsForTheRest() throws {
        let whole = row(2, minute: 2)
        try write(row(1, minute: 1) + whole.prefix(20))
        let first = try LogTail.rows(file, from: nil, since: ten)
        XCTAssertEqual(numbers(first.rows), [1])
        XCTAssertEqual(numbers(try LogTail.rows(file, from: first.cursor, since: ten).rows), [])
        try append(String(whole.dropFirst(20)))
        let second = try LogTail.rows(file, from: first.cursor, since: ten)
        XCTAssertEqual(numbers(second.rows), [2])
        XCTAssertEqual(numbers(try LogTail.rows(file, from: second.cursor, since: ten).rows), [])
    }

    func testBackwardsReadStopsAtSince() throws {
        try write("not json at the very start\n" + (0..<50).map { row($0, minute: $0) }.joined())
        let since = parseTime("2026-01-01T10:45:00Z")!
        XCTAssertEqual(numbers(try LogTail.rows(file, from: nil, since: since, block: 200).rows), [45, 46, 47, 48, 49])
    }

    /// Compaction appends copies of old rows. They must not hide what came before them.
    func testOldRowNearTheEndDoesNotStopTheRead() throws {
        try write((40..<50).map { row($0, minute: $0) }.joined() + row(1, minute: 1) + row(50, minute: 50))
        let since = parseTime("2026-01-01T10:45:00Z")!
        XCTAssertEqual(numbers(try LogTail.rows(file, from: nil, since: since, block: 400).rows), [45, 46, 47, 48, 49, 50])
    }

    func testRowLongerThanABlock() throws {
        try write(row(1, minute: 1) + row(2, minute: 2, padding: 500) + row(3, minute: 3))
        XCTAssertEqual(numbers(try LogTail.rows(file, from: nil, since: ten, block: 64).rows), [1, 2, 3])
    }

    func testShrunkFileStartsAgain() throws {
        try write((1...5).map { row($0, minute: $0) }.joined())
        let cursor = try LogTail.rows(file, from: nil, since: ten).cursor
        try write(row(9, minute: 9))
        XCTAssertEqual(numbers(try LogTail.rows(file, from: cursor, since: ten).rows), [9])
    }

    func testParseTime() {
        XCTAssertEqual(parseTime("2026-12-26T08:09:10.250Z")?.timeIntervalSince1970, 1_798_272_550.25)
        XCTAssertEqual(parseTime("2024-02-29T00:00:00Z")?.timeIntervalSince1970, 1_709_164_800)
        XCTAssertNil(parseTime("yesterday"))
        XCTAssertNil(parseTime("2026-12-26T08:09:10+05:30"))
    }
}
