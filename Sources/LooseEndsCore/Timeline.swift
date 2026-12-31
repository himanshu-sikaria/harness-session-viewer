import Foundation

public enum State: String, Codable, Sendable { case working, needsYou, yourTurn, closed }

public struct Span: Codable, Equatable, Sendable {
    public let state: State
    public let start: Date
    public let end: Date?
    /// True only for a working span that one of your messages started.
    public let byUser: Bool
    public let ask: AskKind?
}

public struct Step: Codable, Equatable, Sendable { public let at: Date; public let kind: StepKind }

public struct Helper: Codable, Equatable, Sendable {
    public let id: String
    public let start: Date
    public let end: Date?
    /// The lowest place free when it started, so helpers side by side never share one.
    public let slot: Int
}

public struct Timeline: Equatable, Sendable {
    public let spans: [Span]
    public let steps: [Step]
    public let helpers: [Helper]
    public let state: State
    public let since: Date
    /// Its own turn is over, but helpers it started are still at work, or if there are none, a command.
    public let onHelpers: Bool, onCommand: Bool
}

private let closesAfter: TimeInterval = 12 * 3600
private let quietLimit: TimeInterval = 30 * 60

public func endsWithQuestion(_ text: String) -> Bool { matches(questionMark, String(prose(text).suffix(300))) != [] }

/// A question mark that ends a sentence.
private let questionMark = "[?\u{FF1F}](?=$|[\\s!?)\\]}*_\"'~>|\u{2019}\u{201D}\u{300D}])|\u{FF1F}"

private func matches(_ pattern: String, _ text: String) -> [NSRange] {
    (try? NSRegularExpression(pattern: pattern, options: .anchorsMatchLines))?.matches(in: text, range: NSRange(location: 0, length: text.utf16.count)).map(\.range) ?? []
}

/// The text with code and quotations blanked out, because a question mark in there asks you nothing.
/// It keeps its length, so that a place in it is the same place in the text. A line that is nothing but a quotation stays.
private func prose(_ text: String) -> String {
    let quoted = "(?:\"[^\"\n]*\"|\u{201C}[^\u{201D}\n]*\u{201D})", all = NSMutableString(string: text)
    for (pattern, blank) in [("```[\\s\\S]*?```", "\n"), ("`[^`\n]*`", "x"), ("(?!^\(quoted)[ \t]*$)\(quoted)", "x")] {
        for range in matches(pattern, all as String) { all.replaceCharacters(in: range, with: String(repeating: blank, count: range.length)) }
    }
    return all as String
}

/// The last question, from its start, for a card. Questions in a row belong together, and a short line is shown whole.
func questionLine(_ text: String) -> String {
    let all = text as NSString, clean = prose(text), plain = clean as NSString
    let mark = matches(questionMark, clean).last ?? all.range(of: "?", options: .backwards)
    guard mark.location != NSNotFound else { return String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(300)) }
    var line = NSRange(location: 0, length: 0)
    all.getLineStart(&line.location, end: nil, contentsEnd: &line.length, for: mark)
    line.length -= line.location
    var show = line
    if line.length > 90 {
        // Where each sentence of the line starts, and whether the one before it was a question.
        let ends = matches("[.!?\u{2026}\u{FF1F}\u{3002}][\"')\\]*_\u{201D}\u{2019}]*(?:\\s+|$)", plain.substring(with: line))
            .map { NSRange(location: $0.location + line.location, length: $0.length) }
        let end = ends.first { NSMaxRange($0) > mark.location } ?? NSRange(location: mark.location, length: 1)
        let start = ends.last { NSMaxRange($0) <= mark.location && !"?\u{FF1F}".contains(plain.substring(with: NSRange(location: $0.location, length: 1))) }
        show.location = start.map(NSMaxRange) ?? line.location
        show.length = NSMaxRange(end) - show.location
    }
    return String(all.substring(with: show).trimmingCharacters(in: .whitespaces).prefix(300))
}

/// Turns one session's events into what the views draw.
/// `alive`: false when the agent has certainly stopped, nil when we can't tell.
public func timeline(_ events: [SessionEvent], notNow: [Date], alive: Bool?, now: Date) -> Timeline {
    var seen = Set<String>()
    var moments: [(at: Date, order: Int, kind: EventKind?)] = []   // nil means "Not now"
    for event in events where event.at <= now && seen.insert(event.source).inserted {
        moments.append((event.at, moments.count, event.kind))
    }
    for at in notNow where at <= now { moments.append((at, moments.count, nil)) }
    moments.sort { ($0.at, $0.order) < ($1.at, $1.order) }

    var build = Builder()
    for moment in moments { build.apply(moment.kind, at: moment.at) }
    build.settle(alive: alive, now: now)
    return Timeline(spans: build.spans, steps: build.steps, helpers: build.helpers,
                    state: build.spans.last?.state ?? .closed, since: build.spans.last?.start ?? now,
                    onHelpers: build.held && build.helpersRunning && build.spans.last?.state == .working,
                    onCommand: build.held && !build.helpersRunning && build.spans.last?.state == .working)
}

private struct Builder {
    var spans: [Span] = []
    var steps: [Step] = []
    var helpers: [Helper] = []
    /// The turn has ended while helpers or commands still run, so the session is working until the last one ends.
    private(set) var held = false
    private var dialogs = Set<String>()
    private var lastActivity: Date?

    private var state: State { spans.last?.state ?? .closed }
    private var askedAtEnd: Bool {
        guard state == .needsYou else { return false }
        return spans.last?.ask == .endedWithQuestion || spans.last?.ask == .box
    }
    private var running = 0
    var helpersRunning: Bool { running > 0 }
    private var commands = Set<String>()
    private var underWay: Bool { helpersRunning || !commands.isEmpty }

    mutating func apply(_ kind: EventKind?, at: Date) {
        closeIfForgotten(by: at)
        guard let kind else {
            if state == .needsYou { enter(.yourTurn, at) }
            return
        }
        switch kind {
        case .helperStarted, .helperEnded, .commandStarted, .commandEnded: break
        case .askClosed(let id) where !dialogs.contains(id): break   // nothing was open, so nothing changes
        default: held = false
        }
        switch kind {
        case .turnStarted(byUser: true):
            dialogs.removeAll()
            stopIfQuiet(by: at)
            enter(.working, at, byUser: true)
        case .turnStarted(byUser: false):
            stopIfQuiet(by: at)
            if state == .yourTurn || state == .closed { enter(.working, at) }
        case .step(let step):
            steps.append(Step(at: at, kind: step))
            if state == .yourTurn || state == .closed { enter(.working, at) }
        case .turnEnded(let ask):
            dialogs.removeAll()
            if let ask { enter(.needsYou, at, ask: ask) }
            else if !askedAtEnd, state != .yourTurn {
                held = underWay
                if !held { enter(.yourTurn, at) } else if state != .working { enter(.working, at) }
            }
        case .turnStopped:
            dialogs.removeAll()
            if !askedAtEnd, state != .yourTurn { enter(.yourTurn, at) }
        case .askOpened(let ask, let id):
            let alreadyOpen = state == .needsYou && !dialogs.isEmpty
            dialogs.insert(id)
            if !alreadyOpen { enter(.needsYou, at, ask: ask) }
        case .askClosed(let id):
            if dialogs.remove(id) != nil, dialogs.isEmpty { enter(.working, at) }
        case .turnPaused:
            if state == .working { enter(.yourTurn, at) }
        case .closed:
            dialogs.removeAll()
            endAll(at)
            if state != .closed { enter(.closed, at) }
        case .helperStarted(let id):
            let taken = Set(helpers.filter { $0.end == nil }.map(\.slot))
            helpers.append(Helper(id: id, start: at, end: nil, slot: (0...).first { !taken.contains($0) }!))
            running += 1
            // One that starts when the turn seems over shows that work goes on.
            if state == .yourTurn || state == .closed { held = true; enter(.working, at) }
        case .helperEnded(let id):
            if let i = helpers.lastIndex(where: { $0.id == id && $0.end == nil }) { endHelper(i, at) }
            if held, !underWay { held = false; enter(.yourTurn, at) }
        case .commandStarted(let id): commands.insert(id)
        case .commandEnded(let id):
            commands.remove(id)
            if held, !underWay { held = false; enter(.yourTurn, at) }
        }
        lastActivity = at
    }

    /// What the silence since the last event means.
    mutating func settle(alive: Bool?, now: Date) {
        if state == .working, let last = lastActivity {
            switch alive {
            case false?: endAll(last); enter(.yourTurn, last)
            case nil: stopIfQuiet(by: now)
            case true?: break
            }
        }
        closeIfForgotten(by: now)
    }

    private mutating func closeIfForgotten(by at: Date) {
        guard state == .yourTurn, let since = spans.last?.start else { return }
        let end = since.addingTimeInterval(closesAfter)
        if at > end { enter(.closed, end) }
    }

    private mutating func stopIfQuiet(by at: Date) {
        guard state == .working, held || !helpersRunning, let last = lastActivity,
              at.timeIntervalSince(last) > quietLimit else { return }
        enter(.yourTurn, last)
        closeIfForgotten(by: at)
    }

    private mutating func enter(_ state: State, _ at: Date, byUser: Bool = false, ask: AskKind? = nil) {
        if let open = spans.popLast(), open.start < at {
            spans.append(Span(state: open.state, start: open.start, end: at, byUser: open.byUser, ask: open.ask))
        }
        spans.append(Span(state: state, start: at, end: nil, byUser: byUser, ask: ask))
    }

    private mutating func endHelper(_ i: Int, _ at: Date) {
        running -= 1
        helpers[i] = Helper(id: helpers[i].id, start: helpers[i].start, end: at, slot: helpers[i].slot)
    }

    private mutating func endAll(_ at: Date) {
        commands.removeAll()
        if helpersRunning { for i in helpers.indices where helpers[i].end == nil { endHelper(i, at) } }
    }
}
