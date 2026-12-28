import XCTest
@testable import LooseEndsCore

/// The tools' folders aren't ours: reading must leave every file in them exactly as it was.
final class SQLiteTests: XCTestCase {
    private var folder: URL!
    private var file: URL { folder.appendingPathComponent("tool.sqlite") }
    override func setUpWithError() throws { folder = try temporaryFolder() }
    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    private func files() throws -> [String: String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path).reduce(into: [:]) { all, name in
            var s = stat()
            XCTAssertEqual(stat(folder.appendingPathComponent(name).path, &s), 0)
            all[name] = "\(s.st_size) \(s.st_mtimespec.tv_sec).\(s.st_mtimespec.tv_nsec)"
        }
    }
    private func readTwice() throws -> [Int64?] {
        try (0..<2).map { _ in try SQLite(file, readOnly: true).run("SELECT count(*) FROM t")[0][0].int }
    }
    /// Another process holding the database open, as the real tools do.
    private final class OtherProcess {
        private let process = Process(), into = Pipe(), out = Pipe()
        init(_ file: URL) throws {
            process.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
            process.arguments = [file.path]
            process.standardInput = into
            process.standardOutput = out
            try process.run()
        }
        func run(_ sql: String) {
            into.fileHandleForWriting.write(Data((sql + "; SELECT 'done';\n").utf8))
            var said = Data()
            while !said.suffix(5).elementsEqual(Data("done\n".utf8)) {
                let more = out.fileHandleForReading.availableData
                if more.isEmpty { return XCTFail("sqlite3 stopped") }
                said += more
            }
        }
        /// Stops it with no chance to tidy up.
        func crash() { kill(process.processIdentifier, SIGKILL); process.waitUntilExit() }
    }
    private func tool() throws -> OtherProcess {
        let tool = try OtherProcess(file)
        tool.run("PRAGMA journal_mode=WAL; CREATE TABLE t (n); INSERT INTO t VALUES (1), (2), (3)")
        return tool
    }

    func testReadingWhileTheToolHasItOpenTouchesNothing() throws {
        let tool = try tool(), before = try files()
        defer { tool.crash() }
        XCTAssertEqual(try readTwice(), [3, 3])
        XCTAssertEqual(try files(), before)
        tool.run("INSERT INTO t VALUES (9)")
        XCTAssertEqual(try readTwice(), [4, 4], "new rows still arrive")
    }

    func testReadingWithAnEmptiedLogTouchesNothing() throws {
        let tool = try tool()
        defer { tool.crash() }
        tool.run("PRAGMA wal_checkpoint(TRUNCATE)")
        let before = try files()
        XCTAssertEqual(try readTwice(), [3, 3])
        XCTAssertEqual(try files(), before)
        tool.run("INSERT INTO t VALUES (9)")
        XCTAssertEqual(try readTwice(), [4, 4])
    }

    func testReadingWhatACrashLeftBehindTouchesNothing() throws {
        try tool().crash()
        let before = try files()
        XCTAssertEqual(before.count, 3)
        XCTAssertEqual(try readTwice(), [3, 3])
        XCTAssertEqual(try files(), before)
    }

    func testAnEmptyLogOnItsOwnTouchesNothing() throws {
        let tool = try tool()
        tool.run("PRAGMA wal_checkpoint(TRUNCATE)")
        tool.crash()
        try FileManager.default.removeItem(atPath: file.path + "-shm")
        let before = try files()
        XCTAssertEqual(try readTwice(), [3, 3])
        XCTAssertEqual(try files(), before)
    }
}
