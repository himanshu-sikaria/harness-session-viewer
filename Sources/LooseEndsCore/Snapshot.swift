import Foundation

/// Everything the views need at one moment. Built fresh each time, never saved.
public struct Snapshot: Codable, Sendable {
    public let now: Date
    public let headline: String
    public let waitedMinutes: Int
    public let problems: [String]
    public let sessions: [Row]
    /// Sessions you closed that have been quiet since.
    public let hidden: Int

    /// Without the history, for the strip and the menu bar.
    public var light: Snapshot {
        Snapshot(now: now, headline: headline, waitedMinutes: waitedMinutes, problems: problems, sessions: sessions.map(\.light), hidden: hidden)
    }

    /// Times as whole milliseconds, which is what the pages use.
    public func json(pretty: Bool = false) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = pretty ? [.sortedKeys, .prettyPrinted] : []
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var value = encoder.singleValueContainer()
            try value.encode(Int64((date.timeIntervalSince1970 * 1000).rounded()))
        }
        return String(decoding: try encoder.encode(self), as: UTF8.self)
    }
}

public struct Row: Codable, Sendable {
    public let tool: Tool
    public let toolName, id, title, status: String
    public let state: State
    public let since: Date
    public let question: String?
    /// Which of the eight characters this session always gets.
    public let look: Int
    /// Where its character stands while it works.
    public let place: StepKind?
    public let spans: [Span]
    public let steps: [Step]
    public let helpers: [Helper]
    public let helpersNow: Int
    public let inTerminal: Bool
    /// The name of the folder it works in, when the title doesn't say it already.
    public let folder: String?
    /// Only while there is something left to do.
    public let progress: TaskCount?
    /// For the card: what it is on, what it did last and what works under it, then where it works and with what.
    public let lines: [Line], facts: [String]
    /// The id of the Claude project this is.
    public let project: String?

    public var key: SessionKey { SessionKey(tool: tool, id: id) }
    var light: Row {
        Row(tool: tool, toolName: toolName, id: id, title: title, status: status, state: state, since: since, question: question,
            look: look, place: place, spans: [], steps: [], helpers: [], helpersNow: helpersNow, inTerminal: inTerminal,
            folder: folder, progress: progress, lines: lines, facts: facts, project: project)
    }
}

public struct SessionInput {
    let info: SessionInfo
    var events: [SessionEvent]
    let notNow: [Date]
    var alive: Bool?
    let question: String?
    /// When you took it off the list.
    var closed: Date? = nil
    var progress: TaskCount? = nil
    var ending: Ending? = nil
    var details: Details? = nil
}

private let day: TimeInterval = 24 * 3600
private let mostPerQuestion: TimeInterval = 3600

func makeSnapshot(_ inputs: [SessionInput], problems: [Tool: String], now: Date) -> Snapshot {
    let start = now.addingTimeInterval(-day)
    var rows: [Row] = [], hidden = 0, waited: TimeInterval = 0, count: [State: Int] = [:]
    for input in inputs {
        let closing = input.closed.map { [SessionEvent(key: input.info.key, at: $0, kind: .closed, source: "closed by you")] } ?? []
        let line = timeline(input.events + closing, notNow: input.notNow, alive: input.alive, now: now)
        guard !line.spans.isEmpty, line.state != .closed || line.since > start else { continue }
        for span in line.spans where span.state == .needsYou {
            waited += min(mostPerQuestion, max(0, (span.end ?? now).timeIntervalSince(max(span.start, start))))
        }
        // Anything new in the session opens it again, so only a quiet one stays off the list.
        if let closed = input.closed, line.state == .closed, line.since <= closed { hidden += 1; continue }
        count[line.state, default: 0] += 1
        let running = line.state == .working ? line.helpers.filter { $0.end == nil }.count : 0
        let place = line.onCommand ? .run : line.state == .working ? place(line.steps.filter { $0.at >= line.since }, now: now) : nil
        let progress = line.state == .working || line.state == .needsYou ? left(input.progress) : nil
        let question = line.state == .needsYou ? words(line.spans.last?.ask, input.question) : nil
        rows.append(Row(tool: input.info.key.tool, toolName: input.info.key.tool.name, id: input.info.key.id, title: input.info.title,
                        status: status(line, tool: input.info.key.tool, place: place, helpers: running, ending: input.ending, now: now), state: line.state, since: line.since,
                        question: question,
                        look: look(input.info.key.id), place: place,
                        spans: line.spans.filter { ($0.end ?? now) > start }, steps: line.steps.filter { $0.at > start },
                        helpers: line.helpers.filter { ($0.end ?? now) > start }, helpersNow: running, inTerminal: input.info.inTerminal,
                        folder: folder(input.info), progress: progress,
                        lines: lines(input.details, onList: progress != nil, question: question, helpers: running), facts: facts(input, line, now: now), project: input.details?.project))
    }
    let order: [State] = [.needsYou, .working, .yourTurn, .closed]
    rows.sort { a, b in
        let i = order.firstIndex(of: a.state)!, j = order.firstIndex(of: b.state)!
        if i != j { return i < j }
        // Longest wait first; for the rest, the latest first.
        if a.since != b.since { return a.state == .needsYou ? a.since < b.since : a.since > b.since }
        return a.id < b.id
    }
    return Snapshot(now: now, headline: headline(working: count[.working] ?? 0, waiting: count[.needsYou] ?? 0),
                    waitedMinutes: Int(waited / 60), problems: Tool.allCases.compactMap { problems[$0] }, sessions: rows, hidden: hidden)
}

private func folder(_ info: SessionInfo) -> String? {
    let name = URL(fileURLWithPath: info.folder.isEmpty ? "/" : info.folder).lastPathComponent
    return name == "/" || name == info.title ? nil : name
}

private let mostParts = 3   // a card stays small

private func lines(_ details: Details?, onList: Bool, question: String?, helpers: Int) -> [Line] {
    guard let details else { return [] }
    var lines: [Line] = []
    func add(_ name: String, _ text: String?) { if let text, !text.isEmpty { lines.append(Line(name: name, text: text)) } }
    if onList { add("Now", details.step); add("Next", details.next) }
    if question.map({ details.latest?.contains($0) == true }) != true { add("Latest", details.latest) }
    let parts = details.parts.filter { $0.name != "Helper" || helpers > 0 }
    lines += parts.prefix(mostParts)
    if parts.count > mostParts { add(parts[0].name, "and \(parts.count - mostParts) more") }
    return lines
}

private func facts(_ input: SessionInput, _ line: Timeline, now: Date) -> [String] {
    let branch = input.details?.branch.flatMap { $0.isEmpty || $0 == "HEAD" ? nil : "branch \($0)" }, spent = now.timeIntervalSince(line.since)
    return [folder(input.info), branch, input.details?.model, line.state == .working && spent >= 60 ? "\(minutesText(spent)) so far" : nil].compactMap { $0 }
}

private func left(_ progress: TaskCount?) -> TaskCount? { progress.flatMap { $0.done < $0.total ? $0 : nil } }

/// What it did most in the last 20 seconds, looked at every 4 seconds so a character doesn't dart about.
func place(_ steps: [Step], now: Date) -> StepKind? {
    let tick = Date(timeIntervalSinceReferenceDate: (now.timeIntervalSinceReferenceDate / 4).rounded(.down) * 4)
    let settled = steps.filter { $0.at <= tick }
    let recent = settled.filter { $0.at > tick.addingTimeInterval(-20) }
    guard let latest = recent.last else { return (settled.last ?? steps.last)?.kind }
    let count = Dictionary(grouping: recent, by: \.kind).mapValues(\.count), most = count.values.max()!
    return count[latest.kind] == most ? latest.kind : recent.last { count[$0.kind] == most }!.kind
}

public func countWord(_ n: Int) -> String {
    let words = ["Nobody", "One", "Two", "Three", "Four", "Five", "Six", "Seven", "Eight", "Nine", "Ten", "Eleven", "Twelve"]
    return n < words.count ? words[n] : "\(n)"
}

public func minutesText(_ seconds: TimeInterval) -> String {
    let minutes = max(0, Int(seconds / 60)), hours = minutes / 60, rest = minutes % 60
    return hours == 0 ? "\(rest) min" : rest == 0 ? "\(hours) h" : "\(hours) h \(rest) min"
}

private func headline(working: Int, waiting: Int) -> String {
    "\(countWord(working)) working, \(countWord(waiting).lowercased()) \(waiting < 2 ? "needs" : "need") you"
}

private func status(_ line: Timeline, tool: Tool, place: StepKind?, helpers: Int, ending: Ending?, now: Date) -> String {
    let seconds = now.timeIntervalSince(line.since), time = minutesText(seconds), ago = seconds < 60 ? "just now" : "\(time) ago"
    switch line.state {
    case .needsYou: return seconds < 60 ? "Waiting for you" : "Waiting for you, \(time)"
    case .yourTurn where ending == .unknown: return "Opened \(ago), status not known yet"
    case .yourTurn where ending == .answered: return "Answered \(ago), threads may still work"
    case .yourTurn where ending == .lost: return "Last seen working \(ago)"
    case .yourTurn where ending == .unread: return "Unread messages"
    case .yourTurn where ending == .idle: return "No threads working"
    case .yourTurn: return ending == .failed ? "Failed \(ago)" : "Finished \(ago)" + (ending == .toReview ? ", ready for review" : "")
    case .closed: return "Closed \(ago)"
    case .working where line.onHelpers:
        return "\(helpers) \(helpers == 1 ? "helper" : "helpers") still working"
    case .working:
        let doing = switch place {
        case .run?: "Running a command"
        case .read?: "Reading a file"
        case .edit?: "Changing a file"
        case .app?: "Using an app"
        // The cloud says that it works, not what it does.
        case nil: tool == .cloud ? "Working" : "Getting started"
        }
        return helpers == 0 ? doing : "\(doing), with \(helpers) \(helpers == 1 ? "helper" : "helpers")"
    }
}

private func words(_ ask: AskKind?, _ question: String?) -> String? {
    // The last question kept may belong to an earlier wait, so a prompt gets its own words.
    ask == .permission ? "It needs your permission to carry on." : question
}

/// The same for a session every time, unlike Swift's own hash.
private func look(_ id: String) -> Int {
    var hash = id.utf8.reduce(UInt64(14_695_981_039_346_656_037)) { ($0 ^ UInt64($1)) &* 1_099_511_628_211 }
    hash = (hash ^ (hash >> 33)) &* 0xff51_afd7_ed55_8ccd   // ids that differ by one letter still spread out
    return Int((hash ^ (hash >> 33)) % 8)
}
