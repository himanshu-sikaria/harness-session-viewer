import Foundation

public struct SessionInfo: Codable, Equatable, Sendable {
    public let key: SessionKey
    public var title: String
    public var folder: String
    public var inTerminal: Bool
    public init(key: SessionKey, title: String, folder: String, inTerminal: Bool) {
        self.key = key; self.title = title; self.folder = folder; self.inTerminal = inTerminal
    }
}

/// Four days of events. Holds times, step kinds, session names and folders, never what anyone wrote.
/// Not thread-safe: the collector uses it from one queue.
public final class Store {
    private let db: SQLite

    public init(url: URL) throws {
        let files = FileManager.default
        try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                  attributes: [.posixPermissions: 0o700])
        do {
            db = try Self.open(url)
        } catch let error as SQLiteError where error.code == 26 || error.code == 11 {   // not a database, or damaged
            // Everything here can be read again from the tools' own files.
            try files.removeItem(at: url)
            db = try Self.open(url)
        }
    }

    private static func open(_ url: URL) throws -> SQLite {
        if !FileManager.default.fileExists(atPath: url.path) {
            FileManager.default.createFile(atPath: url.path, contents: nil)
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        let db = try SQLite(url, readOnly: false)
        try db.run("CREATE TABLE IF NOT EXISTS sessions (tool TEXT, id TEXT, title TEXT, folder TEXT, terminal INTEGER, PRIMARY KEY (tool, id))")
        try db.run("CREATE TABLE IF NOT EXISTS events (tool TEXT, id TEXT, source TEXT, at REAL, kind BLOB, UNIQUE (tool, id, source))")
        try db.run("CREATE INDEX IF NOT EXISTS events_at ON events (at)")
        try db.run("CREATE TABLE IF NOT EXISTS cursors (source TEXT PRIMARY KEY, value INTEGER)")
        try db.run("CREATE TABLE IF NOT EXISTS not_now (tool TEXT, id TEXT, at REAL)")
        try db.run("CREATE TABLE IF NOT EXISTS closed (tool TEXT, id TEXT, at REAL, PRIMARY KEY (tool, id))")
        return db
    }

    public func save(sessions: [SessionInfo], events: [SessionEvent], cursors: [String: Int64]) throws {
        let encoder = JSONEncoder()
        try db.transaction {
            for s in sessions {
                try db.run("INSERT OR REPLACE INTO sessions VALUES (?, ?, ?, ?, ?)",
                           [.text(s.key.tool.rawValue), .text(s.key.id), .text(s.title), .text(s.folder), .int(s.inTerminal ? 1 : 0)])
            }
            for e in events {
                try db.run("""
                    INSERT INTO events VALUES (?, ?, ?, ?, ?)
                    ON CONFLICT (tool, id, source) DO UPDATE SET at = excluded.at, kind = excluded.kind
                    """, [.text(e.key.tool.rawValue), .text(e.key.id), .text(e.source),
                          .real(e.at.timeIntervalSinceReferenceDate), .blob(try encoder.encode(e.kind))])
            }
            for (source, value) in cursors {
                try db.run("INSERT OR REPLACE INTO cursors VALUES (?, ?)", [.text(source), .int(value)])
            }
        }
    }

    public func events(since: Date) throws -> [SessionKey: [SessionEvent]] {
        let decoder = JSONDecoder()
        var result: [SessionKey: [SessionEvent]] = [:]
        for row in try db.run("SELECT tool, id, source, at, kind FROM events WHERE at >= ? ORDER BY at, rowid",
                              [.real(since.timeIntervalSinceReferenceDate)]) {
            guard let key = key(row), let source = row[2].text, let at = row[3].real, let data = row[4].blob,
                  let kind = try? decoder.decode(EventKind.self, from: data) else { continue }
            result[key, default: []].append(SessionEvent(key: key, at: Date(timeIntervalSinceReferenceDate: at), kind: kind, source: source))
        }
        return result
    }

    public func sessions() throws -> [SessionInfo] {
        try db.run("SELECT tool, id, title, folder, terminal FROM sessions ORDER BY tool, id").compactMap { row in
            key(row).map { SessionInfo(key: $0, title: row[2].text ?? "", folder: row[3].text ?? "", inTerminal: row[4].int == 1) }
        }
    }

    public func cursor(_ source: String) throws -> Int64? {
        try db.run("SELECT value FROM cursors WHERE source = ?", [.text(source)]).first?[0].int
    }

    public func setNotNow(_ key: SessionKey, at: Date) throws {
        try db.run("INSERT INTO not_now VALUES (?, ?, ?)",
                   [.text(key.tool.rawValue), .text(key.id), .real(at.timeIntervalSinceReferenceDate)])
    }

    public func notNow(_ key: SessionKey) throws -> [Date] {
        try db.run("SELECT at FROM not_now WHERE tool = ? AND id = ? ORDER BY at", [.text(key.tool.rawValue), .text(key.id)])
            .compactMap { $0[0].real.map(Date.init(timeIntervalSinceReferenceDate:)) }
    }

    public func setClosed(_ key: SessionKey, at: Date) throws {
        try db.run("INSERT OR REPLACE INTO closed VALUES (?, ?, ?)",
                   [.text(key.tool.rawValue), .text(key.id), .real(at.timeIntervalSinceReferenceDate)])
    }

    /// The sessions you closed, and when.
    public func closed() throws -> [SessionKey: Date] {
        var result: [SessionKey: Date] = [:]
        for row in try db.run("SELECT tool, id, at FROM closed") {
            if let key = key(row), let at = row[2].real { result[key] = Date(timeIntervalSinceReferenceDate: at) }
        }
        return result
    }

    public func reopenAll() throws { try db.run("DELETE FROM closed") }

    public func prune(before: Date) throws {
        let limit = SQLValue.real(before.timeIntervalSinceReferenceDate)
        try db.transaction {
            try db.run("DELETE FROM events WHERE at < ?", [limit])
            try db.run("DELETE FROM not_now WHERE at < ?", [limit])
            try db.run("DELETE FROM closed WHERE at < ?", [limit])
            try db.run("DELETE FROM sessions WHERE NOT EXISTS (SELECT 1 FROM events e WHERE e.tool = sessions.tool AND e.id = sessions.id)")
        }
    }

    private func key(_ row: [SQLValue]) -> SessionKey? {
        guard let tool = row[0].text.flatMap(Tool.init(rawValue:)), let id = row[1].text else { return nil }
        return SessionKey(tool: tool, id: id)
    }
}
