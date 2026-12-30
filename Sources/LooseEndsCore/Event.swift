import Foundation

public enum Tool: String, Codable, Sendable, CaseIterable { case claude, cloud, codex, antigravity }

/// The four places work happens: a command, a read, a change, another app.
public enum StepKind: String, Codable, Sendable { case run, read, edit, app }

public enum AskKind: String, Codable, Sendable { case question, plan, permission, endedWithQuestion, box }

public enum EventKind: Codable, Equatable, Sendable {
    case turnStarted(byUser: Bool)
    case step(StepKind)
    case turnEnded(asks: AskKind?)
    /// The turn is over, but a question from it may still be open.
    case turnPaused
    /// You stopped the turn, or it broke off. Nothing it started is waited for.
    case turnStopped
    case closed
    case askOpened(AskKind, id: String)
    case askClosed(id: String)
    case helperStarted(id: String)
    case helperEnded(id: String)
    /// A command that goes on in the background, also after the turn that started it.
    case commandStarted(id: String)
    case commandEnded(id: String)
}

public struct SessionKey: Hashable, Codable, Sendable {
    public let tool: Tool
    public let id: String
    public init(tool: Tool, id: String) { self.tool = tool; self.id = id }
}

public struct SessionEvent: Codable, Equatable, Sendable {
    public let key: SessionKey
    public let at: Date
    public let kind: EventKind
    /// Unique within the session, so reading the same row twice is harmless.
    public let source: String
    public init(key: SessionKey, at: Date, kind: EventKind, source: String) {
        self.key = key; self.at = at; self.kind = kind; self.source = source
    }
}
