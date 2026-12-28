import Foundation
import SQLite3

public struct SQLiteError: Error, CustomStringConvertible {
    public let code: Int32
    public let description: String
}

enum SQLValue: Equatable {
    case int(Int64), real(Double), text(String), blob(Data), null
    var int: Int64? { if case .int(let v) = self { v } else { nil } }
    var real: Double? { if case .real(let v) = self { v } else if case .int(let v) = self { Double(v) } else { nil } }
    var text: String? { if case .text(let v) = self { v } else { nil } }
    var blob: Data? { if case .blob(let v) = self { v } else { nil } }
}

/// A thin wrapper over the system SQLite. Values only ever go in as bound parameters.
final class SQLite {
    private var db: OpaquePointer?

    init(_ url: URL, readOnly: Bool) throws {
        let flags = readOnly ? SQLITE_OPEN_READONLY | SQLITE_OPEN_URI : SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE
        let name = readOnly ? url.absoluteString + (Self.isAtRest(url) ? "?immutable=1" : "?mode=ro&readonly_shm=1") : url.path
        let code = sqlite3_open_v2(name, &db, flags | SQLITE_OPEN_NOMUTEX, nil)
        guard code == SQLITE_OK else {
            let error = failure(code)
            sqlite3_close_v2(db)
            db = nil
            throw error
        }
        sqlite3_busy_timeout(db, 1000)
    }

    /// A write-ahead database that nobody has open: anyone who did would have a -shm file there.
    /// Even a read-only open would create side files next to it,
    /// and those folders aren't ours to write in.
    private static func isAtRest(_ url: URL) -> Bool {
        guard !FileManager.default.fileExists(atPath: url.path + "-shm"), let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let header = try? handle.read(upToCount: 20), header.count == 20 else { return false }
        return header[18] == 2
    }

    deinit { sqlite3_close_v2(db) }

    private func failure(_ code: Int32) -> SQLiteError {
        SQLiteError(code: code, description: db.map { String(cString: sqlite3_errmsg($0)) } ?? "can't open")
    }

    @discardableResult
    func run(_ sql: String, _ values: [SQLValue] = []) throws -> [[SQLValue]] {
        var statement: OpaquePointer?
        let prepared = sqlite3_prepare_v2(db, sql, -1, &statement, nil)
        guard prepared == SQLITE_OK else { throw failure(prepared) }
        defer { sqlite3_finalize(statement) }
        let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (offset, value) in values.enumerated() {
            let i = Int32(offset + 1)
            let code: Int32 = switch value {
            case .int(let v): sqlite3_bind_int64(statement, i, v)
            case .real(let v): sqlite3_bind_double(statement, i, v)
            case .text(let v): sqlite3_bind_text(statement, i, v, -1, copy)
            case .blob(let v): v.withUnsafeBytes { sqlite3_bind_blob(statement, i, $0.baseAddress, Int32($0.count), copy) }
            case .null: sqlite3_bind_null(statement, i)
            }
            guard code == SQLITE_OK else { throw failure(code) }
        }
        var rows: [[SQLValue]] = []
        while true {
            let code = sqlite3_step(statement)
            if code == SQLITE_DONE { return rows }
            guard code == SQLITE_ROW else { throw failure(code) }
            rows.append((0..<sqlite3_column_count(statement)).map { column(statement, $0) })
        }
    }

    private func column(_ statement: OpaquePointer?, _ i: Int32) -> SQLValue {
        switch sqlite3_column_type(statement, i) {
        case SQLITE_INTEGER: return .int(sqlite3_column_int64(statement, i))
        case SQLITE_FLOAT: return .real(sqlite3_column_double(statement, i))
        case SQLITE_TEXT: return .text(String(cString: sqlite3_column_text(statement, i)))
        case SQLITE_BLOB:
            let count = Int(sqlite3_column_bytes(statement, i))
            guard count > 0, let bytes = sqlite3_column_blob(statement, i) else { return .blob(Data()) }
            return .blob(Data(bytes: bytes, count: count))
        default: return .null
        }
    }

    func transaction(_ work: () throws -> Void) throws {
        try run("BEGIN IMMEDIATE")
        do { try work(); try run("COMMIT") } catch { _ = try? run("ROLLBACK"); throw error }
    }
}
