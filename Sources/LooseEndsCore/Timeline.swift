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
    /// Its own turn is over, but helpers it started are still at work.
    public let onHelpers: Bool
}

private let closesAfter: TimeInterval = 12 * 3600
private let quietLimit: TimeInterval = 30 * 60

public func endsWithQuestion(_ text: String) -> Bool { asks(String(text.suffix(300))) }

/// A question mark that ends a sentence, not one inside a link or a piece of code.
func asks(_ text: String) -> Bool {
    let prose = text.replacingOccurrences(of: "```[\\s\\S]*?```", with: " ", options: .regularExpression)
        .replacingOccurrences(of: "`[^`\n]*`", with: "x", options: .regularExpression)
    return prose.range(of: "[?\u{FF1F}](?=$|[\\s!?)\\]}*_\"'~>|\u{2019}\u{201D}\u{300D}])|\u{FF1F}", options: .regularExpression) != nil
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
                    onHelpers: build.held && build.spans.last?.state == .working)
}

private struct Builder {
    var spans: [Span] = []
    var steps: [Step] = []
    var helpers: [Helper] = []
    /// The turn has ended while helpers still run, so the session is working until the last one ends.
    private(set) var held = false
    private var dialogs = Set<String>()
    private var lastActivity: Date?

    private var state: State { spans.last?.state ?? .closed }
    private var askedAtEnd: Bool {
        guard state == .needsYou else { return false }
        return spans.last?.ask == .endedWithQuestion || spans.last?.ask == .box
    }
    private var running = 0
    private var helpersRunning: Bool { running > 0 }

    mutating func apply(_ kind: EventKind?, at: Date) {
        closeIfForgotten(by: at)
        guard let kind else {
            if state == .needsYou { enter(.yourTurn, at) }
            return
        }
        switch kind {
        case .helperStarted, .helperEnded: break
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
                held = helpersRunning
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
            endHelpers(at)
            if state != .closed { enter(.closed, at) }
        case .helperStarted(let id):
            let taken = Set(helpers.filter { $0.end == nil }.map(\.slot))
            helpers.append(Helper(id: id, start: at, end: nil, slot: (0...).first { !taken.contains($0) }!))
            running += 1
        case .helperEnded(let id):
            if let i = helpers.lastIndex(where: { $0.id == id && $0.end == nil }) { endHelper(i, at) }
            if held, !helpersRunning { held = false; enter(.yourTurn, at) }
        }
        lastActivity = at
    }

    /// What the silence since the last event means.
    mutating func settle(alive: Bool?, now: Date) {
        if state == .working, let last = lastActivity {
            switch alive {
            case false?: endHelpers(last); enter(.yourTurn, last)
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

    private mutating func endHelpers(_ at: Date) {
        if helpersRunning { for i in helpers.indices where helpers[i].end == nil { endHelper(i, at) } }
    }
}
