import Foundation

public struct Asked: Equatable, Sendable {
    public let at: Date
    public let text: String
}

/// How far along the agent is on its own list of tasks. Counts only, never the words.
public struct TaskCount: Codable, Equatable, Sendable {
    public let done: Int, total: Int
    public init(done: Int, total: Int) { self.done = done; self.total = total }
}

public struct Batch: Sendable {
    public var sessions: [SessionInfo] = []
    public var events: [SessionEvent] = []
    /// The words of each question, oldest first. Held in memory only, never stored.
    public var questions: [SessionKey: [Asked]] = [:]
    /// Kept in memory only, like the questions. A total of 0 means the list is over.
    public var progress: [SessionKey: TaskCount] = [:]
    /// Whether the agent is still going. A session left out can't be told.
    public var alive: [SessionKey: Bool] = [:]
    /// Everything the tool still has, when it can tell. A session that isn't in here was archived or deleted.
    public var present: Set<SessionKey>?
    /// How the last turn ended, where a tool says more than that it did. Kept in memory only.
    public var endings: [SessionKey: Ending] = [:]
    public var cursors: [String: Int64] = [:]
    public init() {}
}

public enum Ending: Sendable { case failed, toReview }

/// One tool's files. A reader remembers titles and open questions between reads,
/// so use one instance from one queue.
public protocol SessionReader: AnyObject {
    var tool: Tool { get }
    /// Folders to watch for changes.
    var roots: [URL] { get }
    /// With no cursors, reads everything since `since`. With them, only what is new.
    func read(since: Date, cursors: [String: Int64], now: Date) throws -> Batch
    /// The same, after something changed in just these folders. A reader may leave the others alone.
    func read(since: Date, cursors: [String: Int64], now: Date, changed: [URL]?) throws -> Batch
}
extension SessionReader {
    public func read(since: Date, cursors: [String: Int64], now: Date, changed: [URL]?) throws -> Batch {
        try read(since: since, cursors: cursors, now: now)
    }
}

/// The line that holds the last question mark, short enough for a card.
func questionLine(_ text: String) -> String {
    let lines = text.split(separator: "\n"), line = lines.last { asks(String($0)) } ?? lines.last { $0.contains("?") } ?? Substring(text)
    return String(line.trimmingCharacters(in: .whitespaces).suffix(300))
}

func modified(_ url: URL) -> Date? {
    try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
}
