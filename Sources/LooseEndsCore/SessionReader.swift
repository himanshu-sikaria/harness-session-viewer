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

/// One line of a session's card: what kind of thing it is, its words, and how it is doing.
public struct Line: Codable, Equatable, Sendable {
    public let name, text: String
    public let note: String?
    public init(name: String, text: String, note: String? = nil) { self.name = name; self.text = text; self.note = note }
}

/// What a card can say beyond the status, mostly in the agent's own words. Held in memory only, like the questions.
public struct Details: Equatable, Sendable {
    /// The step of its own list that it is on, and the one after that.
    public var step: String?, next: String?
    /// The last thing it said or did.
    public var latest: String?
    /// What goes on under it: a project's threads, or its helpers.
    public var parts: [Line] = []
    public var branch: String?, model: String?
    /// Set when this is a Claude project: its id, the way its address has it.
    public var project: String?
    /// For a project: the cloud sessions it is made of.
    public var members: Set<String> = []
    /// For a project: which of these each of its parts is.
    public var threads: [String] = []
    /// For a session on this Mac: whether it does a project's work, and what the cloud calls it.
    public var inProject = false, cloud: String?
    public init() {}
}

public struct Batch: Sendable {
    public var sessions: [SessionInfo] = []
    public var events: [SessionEvent] = []
    /// The words of each question, oldest first. Held in memory only, never stored.
    public var questions: [SessionKey: [Asked]] = [:]
    /// Kept in memory only, like the questions. A total of 0 means the list is over.
    public var progress: [SessionKey: TaskCount] = [:]
    public var details: [SessionKey: Details] = [:]
    /// Whether the agent is still going. A session left out can't be told.
    public var alive: [SessionKey: Bool] = [:]
    /// Everything the tool still has, when it can tell. A session that isn't in here was archived or deleted.
    public var present: Set<SessionKey>?
    /// How the last turn ended, where a tool says more than that it did. Kept in memory only.
    public var endings: [SessionKey: Ending] = [:]
    public var cursors: [String: Int64] = [:]
    public init() {}
}

/// `unknown`: nothing is known of its turns, only when someone had it open.
public enum Ending: Sendable {
    case failed, toReview
    /// For a Claude project of which only this much is known. See `ProjectSign.Phase`.
    case unknown, answered, lost, unread, idle
}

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

func modified(_ url: URL) -> Date? {
    try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
}
