import Foundation

public struct Asked: Equatable, Sendable {
    public let at: Date
    public let text: String
}

public struct Batch: Sendable {
    public var sessions: [SessionInfo] = []
    public var events: [SessionEvent] = []
    /// The words of each question, oldest first. Held in memory only, never stored.
    public var questions: [SessionKey: [Asked]] = [:]
    /// Whether the agent is still going. A session left out can't be told.
    public var alive: [SessionKey: Bool] = [:]
    public var cursors: [String: Int64] = [:]
    public init() {}
}

/// One tool's files. A reader remembers titles and open questions between reads,
/// so use one instance from one queue.
public protocol SessionReader: AnyObject {
    var tool: Tool { get }
    /// Folders to watch for changes.
    var roots: [URL] { get }
    /// With no cursors, reads everything since `since`. With them, only what is new.
    func read(since: Date, cursors: [String: Int64], now: Date) throws -> Batch
}

/// The line that holds the last question mark, short enough for a card.
func questionLine(_ text: String) -> String {
    let line = text.split(separator: "\n").last { $0.contains("?") } ?? Substring(text)
    return String(line.trimmingCharacters(in: .whitespaces).suffix(300))
}

func modified(_ url: URL) -> Date? {
    try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
}
