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
/// The file is read once, at the start. After that everything is answered from memory, and only what is new is written.
/// Not thread-safe: the collector uses it from one queue.
public final class Store {
    private var db: SQLite
    private var infos: [SessionKey: SessionInfo] = [:]
    private var past: [SessionKey: Past] = [:]
    private var refused: [SessionKey: [Date]] = [:]
    private var shut: [SessionKey: Date] = [:]
    /// The sessions a tool still had when it last said so.
    public private(set) var present: [Tool: Set<SessionKey>] = [:]

    /// One session's events, oldest first, and the same by source.
    private struct Past {
        var events: [SessionEvent] = [], known: [String: SessionEvent] = [:]
        mutating func add(_ new: [SessionEvent]) {
            var sorted = true
            for event in new {
                if known.updateValue(event, forKey: event.source) != nil, let i = events.firstIndex(where: { $0.source == event.source }) {
                    events[i] = event; sorted = false
                } else {
                    if let last = events.last, last.at > event.at { sorted = false }
                    events.append(event)
                }
            }
            if !sorted { events.sort { $0.at < $1.at } }
        }
    }

    public init(url: URL) throws {
        let files = FileManager.default
        try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                  attributes: [.posixPermissions: 0o700])
        do {
            db = try Self.open(url)
            try load()
        } catch let error as SQLiteError where error.code == 26 || error.code == 11 {   // not a database, or damaged
            // Everything here can be read again from the tools' own files.
            try files.removeItem(at: url)
            db = try Self.open(url)
            try load()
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
        try db.run("DROP TABLE IF EXISTS cursors")   // an earlier version filled it, and nothing read it
        try db.run("CREATE TABLE IF NOT EXISTS not_now (tool TEXT, id TEXT, at REAL)")
        try db.run("CREATE TABLE IF NOT EXISTS closed (tool TEXT, id TEXT, at REAL, PRIMARY KEY (tool, id))")
        try db.run("CREATE TABLE IF NOT EXISTS present (tool TEXT PRIMARY KEY, ids BLOB)")
        return db
    }

    private func load() throws {
        infos = [:]; past = [:]; refused = [:]; shut = [:]; present = [:]
        for row in try db.run("SELECT tool, ids FROM present") {
            guard let tool = row[0].text.flatMap(Tool.init(rawValue:)), let ids = row[1].blob.flatMap({ try? JSONDecoder().decode([String].self, from: $0) }) else { continue }
            present[tool] = Set(ids.map { SessionKey(tool: tool, id: $0) })
        }
        for row in try db.run("SELECT tool, id, title, folder, terminal FROM sessions") {
            if let key = key(row) { infos[key] = SessionInfo(key: key, title: row[2].text ?? "", folder: row[3].text ?? "", inTerminal: row[4].int == 1) }
        }
        let decoder = JSONDecoder()
        var found: [SessionKey: [SessionEvent]] = [:]
        for row in try db.run("SELECT tool, id, source, at, kind FROM events ORDER BY at, rowid") {
            guard let key = key(row), let source = row[2].text, let at = row[3].real, let data = row[4].blob,
                  let kind = try? decoder.decode(EventKind.self, from: data) else { continue }
            found[key, default: []].append(SessionEvent(key: key, at: Date(timeIntervalSinceReferenceDate: at), kind: kind, source: source))
        }
        for (key, events) in found { past[key, default: Past()].add(events) }
        for row in try db.run("SELECT tool, id, at FROM not_now ORDER BY at") {
            if let key = key(row), let at = row[2].real { refused[key, default: []].append(Date(timeIntervalSinceReferenceDate: at)) }
        }
        for row in try db.run("SELECT tool, id, at FROM closed") {
            if let key = key(row), let at = row[2].real { shut[key] = Date(timeIntervalSinceReferenceDate: at) }
        }
    }

    /// Readers say the same things again and again. What is already here costs nothing.
    public func save(sessions: [SessionInfo], events: [SessionEvent]) throws {
        let named = sessions.filter { infos[$0.key] != $0 }
        var fresh: [SessionKey: [String: SessionEvent]] = [:], new: [SessionEvent] = []
        for event in events where (fresh[event.key]?[event.source] ?? past[event.key]?.known[event.source]) != event {
            fresh[event.key, default: [:]][event.source] = event
            new.append(event)
        }
        guard !named.isEmpty || !new.isEmpty else { return }
        let encoder = JSONEncoder()
        try db.transaction {
            for s in named {
                try db.run("INSERT OR REPLACE INTO sessions VALUES (?, ?, ?, ?, ?)",
                           [.text(s.key.tool.rawValue), .text(s.key.id), .text(s.title), .text(s.folder), .int(s.inTerminal ? 1 : 0)])
            }
            for e in new {
                try db.run("""
                    INSERT INTO events VALUES (?, ?, ?, ?, ?)
                    ON CONFLICT (tool, id, source) DO UPDATE SET at = excluded.at, kind = excluded.kind
                    """, [.text(e.key.tool.rawValue), .text(e.key.id), .text(e.source),
                          .real(e.at.timeIntervalSinceReferenceDate), .blob(try encoder.encode(e.kind))])
            }
        }
        // Only now, so that a write that failed is tried again.
        for s in named { infos[s.key] = s }
        for (key, events) in Dictionary(grouping: new, by: \.key) { past[key, default: Past()].add(events) }
    }

    public func events(since: Date) throws -> [SessionKey: [SessionEvent]] {
        past.compactMapValues { past in
            guard let first = past.events.first else { return nil }
            if first.at >= since { return past.events }
            let recent = Array(past.events.drop { $0.at < since })
            return recent.isEmpty ? nil : recent
        }
    }

    public func sessions() throws -> [SessionInfo] {
        infos.values.sorted { ($0.key.tool.rawValue, $0.key.id) < ($1.key.tool.rawValue, $1.key.id) }
    }

    public func setPresent(_ keys: Set<SessionKey>, for tool: Tool) throws {
        guard present[tool] != keys else { return }
        try db.run("INSERT OR REPLACE INTO present VALUES (?, ?)", [.text(tool.rawValue), .blob(try JSONEncoder().encode(keys.map(\.id).sorted()))])
        present[tool] = keys
    }

    public func setNotNow(_ key: SessionKey, at: Date) throws {
        try db.run("INSERT INTO not_now VALUES (?, ?, ?)",
                   [.text(key.tool.rawValue), .text(key.id), .real(at.timeIntervalSinceReferenceDate)])
        refused[key, default: []].append(at)
    }

    public func notNow(_ key: SessionKey) throws -> [Date] { refused[key] ?? [] }

    public func setClosed(_ key: SessionKey, at: Date) throws {
        try db.run("INSERT OR REPLACE INTO closed VALUES (?, ?, ?)",
                   [.text(key.tool.rawValue), .text(key.id), .real(at.timeIntervalSinceReferenceDate)])
        shut[key] = at
    }

    /// The sessions you closed, and when.
    public func closed() throws -> [SessionKey: Date] { shut }

    public func reopenAll() throws {
        try db.run("DELETE FROM closed")
        shut = [:]
    }

    public func prune(before: Date) throws {
        let limit = SQLValue.real(before.timeIntervalSinceReferenceDate)
        try db.transaction {
            try db.run("DELETE FROM events WHERE at < ?", [limit])
            try db.run("DELETE FROM not_now WHERE at < ?", [limit])
            try db.run("DELETE FROM closed WHERE at < ?", [limit])
            try db.run("DELETE FROM sessions WHERE NOT EXISTS (SELECT 1 FROM events e WHERE e.tool = sessions.tool AND e.id = sessions.id)")
        }
        try load()
    }

    private func key(_ row: [SQLValue]) -> SessionKey? {
        guard let tool = row[0].text.flatMap(Tool.init(rawValue:)), let id = row[1].text else { return nil }
        return SessionKey(tool: tool, id: id)
    }
}
