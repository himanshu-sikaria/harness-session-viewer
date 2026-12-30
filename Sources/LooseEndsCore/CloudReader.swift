import Foundation

/// Claude Code sessions that run in the cloud. There are no files to read, so it looks at the list now and then
/// and turns what changed into the same events as the other tools. Off until someone turns it on.
public final class CloudReader: SessionReader, @unchecked Sendable {
    public let tool = Tool.cloud
    public let roots: [URL] = []

    /// Seconds between two looks: while an answer is probably being typed, while something runs or waits, for a while after, and otherwise.
    private static let closely: TimeInterval = 5, often: TimeInterval = 15, sometimes: TimeInterval = 30, seldom: TimeInterval = 120
    private static let lively: TimeInterval = 10 * 60   // after a turn a reply is likely, so keep looking
    private static let forgives: TimeInterval = 180     // a short outage isn't worth a notice

    private let list: CloudListing
    private let queue = DispatchQueue(label: "loose-ends.cloud", qos: .utility)
    private let lock = NSLock()   // guards everything below
    private var _on = false
    private var _onNew: @Sendable () -> Void = {}
    private var looking = false
    private var looked = Date.distantPast
    private var _waits = false, _claudeInFront = false
    private var calls = 0
    private let second: TimeInterval
    /// What the last look found: the list, and the followed sessions by id.
    private var latest: [CloudSession]?
    private var whole = false
    private var found: [String: CloudSession] = [:], gone: Set<String> = [], lookedUp: [String: Date] = [:]
    /// When each followed session was first asked for.
    private var tried: [String: Date] = [:]
    private var _followed: [String] = []
    /// Set while looking fails: why, since when, and how many times in a row.
    private var failure: (error: Error, since: Date, times: Int)?
    /// When each running turn was first seen.
    private var turns: [String: Date] = [:]
    /// When each row's latest event was seen here. The server's clock can be ahead of this Mac's.
    private var moments: [String: (mark: Int64, at: Date)] = [:]

    /// `second`: how long one lasts for this reader's own timer, so tests don't have to wait.
    init(list: CloudListing, second: TimeInterval = 1) { self.list = list; self.second = second }
    public convenience init(home: URL) { self.init(list: ClaudeProgram(home: home)) }

    /// Called when a look has finished, from another queue.
    public var onNew: @Sendable () -> Void {
        get { lock.withLock { _onNew } }
        set { lock.withLock { _onNew = newValue } }
    }

    public var on: Bool {
        get { lock.withLock { _on } }
        set {
            let changed = lock.withLock { () -> Bool in
                defer { _on = newValue; looked = .distantPast; failure = nil }
                return _on != newValue
            }
            if changed, !newValue { queue.async { [list] in list.stop() } }
        }
    }

    /// Sessions of Claude projects, which Claude's list leaves out.
    public var followed: [String] {
        get { lock.withLock { _followed } }
        set {
            change {
                defer { _followed = newValue }
                guard _followed != newValue else { return false }
                found = found.filter { newValue.contains($0.key) }; gone.formIntersection(newValue); lookedUp = lookedUp.filter { newValue.contains($0.key) }; tried = tried.filter { newValue.contains($0.key) }
                looked = .distantPast
                return true
            }
        }
    }

    /// What each followed session that was found is called.
    public var names: [String: String] { lock.withLock { found.mapValues(Self.name) } }

    /// A cloud session is red. The list can't tell, because it doesn't know about Not now and Close.
    public var waits: Bool {
        get { lock.withLock { _waits } }
        set { change { defer { _waits = newValue }; return _waits != newValue } }
    }
    /// The Claude app is where you'd answer it.
    public var claudeInFront: Bool {
        get { lock.withLock { _claudeInFront } }
        set { change { defer { _claudeInFront = newValue }; return _claudeInFront != newValue } }
    }
    private func change(_ apply: () -> Bool) {
        let tell = lock.withLock { apply() && _on ? _onNew : nil }
        tell?()   // it reads again, which works out when to look next
    }

    /// Never waits for the network: it returns what the last look found and starts another when one is due.
    public func read(since: Date, cursors: [String: Int64], now: Date) throws -> Batch {
        try lock.withLock {
            guard _on else { return Batch() }
            let due = looked.addingTimeInterval(pace(now))
            if !looking, now >= due {
                looking = true; looked = now
                queue.async { [weak self] in self?.look(now) }
            } else if !looking {
                callBack(in: due.timeIntervalSince(now))
            }
            if let failure, latest == nil || failure.error is SignedOut || now.timeIntervalSince(failure.since) > Self.forgives { throw failure.error }
            return batch(now: now)
        }
    }

    private func pace(_ now: Date) -> TimeInterval {
        // Each failure starts the program anew, so one that goes on failing is asked less and less.
        // Someone who has just signed in shouldn't have to wait long to see it work.
        if let failure { return min(failure.error is SignedOut ? Self.seldom : 600, Self.sometimes * pow(2, Double(min(failure.times, 10) - 1))) }
        if _waits, _claudeInFront { return Self.closely }
        guard latest != nil else { return Self.sometimes }
        let rows = rows
        if _waits || rows.contains(where: Self.busy) { return Self.often }
        return _claudeInFront || rows.contains { now.timeIntervalSince($0.last) < Self.lively } ? Self.sometimes : Self.seldom
    }

    /// The collector comes by every ten seconds, which can be late for the next look. Only the newest call counts.
    private func callBack(in seconds: TimeInterval) {
        calls += 1
        let mine = calls
        queue.asyncAfter(deadline: .now() + (seconds + 0.05) * second) { [weak self] in
            guard let self, let tell = lock.withLock({ mine == self.calls && self._on ? self._onNew : nil }) else { return }
            tell()
        }
    }

    private func look(_ now: Date) {
        guard on else { return lock.withLock { looking = false } }
        let ids = lock.withLock { _followed.filter { isDue($0, now) } }
        let result = Result { try list.sessions(also: ids) }
        let tell = lock.withLock { () -> @Sendable () -> Void in
            looking = false
            switch result {
            case .success(let list):
                latest = list.rows.filter { !ids.contains($0.id) }
                whole = list.whole
                for id in ids where _followed.contains(id) {
                    tried[id] = tried[id] ?? now
                    let row = list.rows.first { $0.id == id }
                    guard row != nil || list.gone.contains(id) else { continue }   // it couldn't be read just now
                    found[id] = row; lookedUp[id] = now
                    if row == nil { gone.insert(id) } else { gone.remove(id) }
                }
                failure = nil
            case .failure(let error):
                failure = (error, failure?.since ?? now, (failure?.times ?? 0) + 1)
            }
            return _onNew
        }
        tell()
    }

    /// Everything there is: the list, and what you follow.
    private var rows: [CloudSession] {
        let listed = latest ?? [], known = Set(listed.map(\.id))
        return (listed + _followed.compactMap { found[$0] }.filter { !known.contains($0.id) }).filter { $0.active && $0.kind != "bridge" }
    }

    /// The same with one row for each project: its chat hands out the work, so its threads only say whether that work goes on.
    private func shown(_ now: Date) -> [CloudSession] {
        // One that couldn't be read yet may be the chat that a thread belongs to.
        let unsure = _followed.contains { found[$0] == nil && !gone.contains($0) && now.timeIntervalSince(tried[$0] ?? now) < Self.forgives }
        let rows = rows, projects = Set(found.values.filter(\.leads).compactMap(\.project))
        return rows.compactMap { row in
            guard let id = row.project, projects.contains(id) else { return unsure && row.project != nil && !row.leads ? nil : row }
            guard row.leads else { return nil }
            if Self.busy(row) || Self.asks(row) { return row }
            let threads = rows.filter { $0.project == id && !$0.leads }
            // Only you can give a permission. Any other question goes to the project's chat.
            let first = threads.first { $0.status == "requires_action" } ?? threads.first(where: Self.busy)
            var project = row
            project.status = first?.status ?? row.status
            project.last = first?.status == "requires_action" ? first!.last : threads.map(\.last).reduce(row.last, max)
            return project
        }
    }

    private func details(_ row: CloudSession, _ now: Date) -> Details {
        var details = Details()
        details.latest = row.detail.flatMap(firstLine); details.branch = row.branch; details.model = modelName(row.model)
        guard row.leads, let id = row.project else { return details }
        details.project = projectID(id)
        func rank(_ thread: CloudSession) -> Int { thread.status == "requires_action" ? 0 : Self.busy(thread) ? 1 : Self.asks(thread) ? 2 : 3 }
        let threads = rows.filter { $0.project == id && !$0.leads }.sorted { (rank($0), $1.last, $0.id) < (rank($1), $0.last, $1.id) }
        details.parts = threads.map { Line(name: "Thread", text: Self.name($0), note: Self.state($0, now)) }
        return details
    }
    private static func state(_ row: CloudSession, _ now: Date) -> String {
        let spent = now.timeIntervalSince(row.last), ago = spent < 60 ? "just now" : minutesText(spent) + " ago"
        if row.status == "requires_action" { return "needs your permission" }
        if busy(row) { return "working" }
        if asks(row) { return "has a question" }
        return row.status == "failed" ? "failed \(ago)" : row.ending == "review_ready" ? "ready for review" : "finished \(ago)"
    }

    /// Each followed session is a question of its own, so one that has long been quiet is asked after less often.
    private func isDue(_ id: String, _ now: Date) -> Bool {
        guard let at = lookedUp[id] else { return true }
        if now.timeIntervalSince(at) >= Self.seldom { return true }
        guard let row = found[id] else { return false }
        return _claudeInFront || Self.busy(row) || Self.asks(row) || now.timeIntervalSince(row.last) < Self.lively
    }

    /// A project's chat is titled: Project coordinator ("Its name").
    private static func name(_ row: CloudSession) -> String {
        let before = "Project coordinator (\"", after = "\")", title = row.title
        guard row.leads, title.hasPrefix(before), title.hasSuffix(after), title.count > before.count + after.count else { return title.isEmpty ? "Cloud session" : title }
        return String(title.dropFirst(before.count).dropLast(after.count))
    }
    private static func asks(_ row: CloudSession) -> Bool { ["need_input", "blocked", "waiting"].contains(row.ending) }
    private static func busy(_ row: CloudSession) -> Bool { ["running", "pending", "requires_action"].contains(row.status) }

    private func batch(now: Date) -> Batch {
        var batch = Batch()
        let rows = shown(now), unread = _followed.filter { found[$0] == nil && !gone.contains($0) }
        if latest != nil, whole { batch.present = Set((rows.map(\.id) + unread).map { SessionKey(tool: .cloud, id: $0) }) }
        for row in rows where now.timeIntervalSince(row.last) < Collector.keeps {
            let key = SessionKey(tool: .cloud, id: row.id), mark = Int64(row.last.timeIntervalSince1970 * 1000)
            if moments[row.id]?.mark != mark { moments[row.id] = (mark, min(row.last, now)) }
            let last = moments[row.id]!.at
            func add(_ kind: EventKind, _ source: String, at: Date) { batch.events.append(SessionEvent(key: key, at: at, kind: kind, source: source)) }
            batch.sessions.append(SessionInfo(key: key, title: Self.name(row), folder: row.project == nil ? row.repository ?? "" : "Claude project", inTerminal: false))
            batch.details[key] = details(row, now)
            batch.alive[key] = Self.busy(row)
            batch.endings[key] = row.status == "failed" ? .failed : row.ending == "review_ready" ? .toReview : nil

            // The same moment always gives the same events, so looking twice changes nothing.
            func settle(_ source: String, at: Date) {
                add(.askClosed(id: "question"), source + " answered", at: at)
                add(.askClosed(id: "prompt"), source + " allowed", at: at)
            }
            switch row.status {
            case "running", "pending":
                let began = turns[row.id] ?? last, turn = Int64(began.timeIntervalSince1970 * 1000)
                turns[row.id] = began
                settle("turn \(turn)", at: began)
                add(.turnStarted(byUser: false), "turn \(turn)", at: began)
                // A sign of life every ten minutes, so a long turn isn't taken for silence.
                add(.turnStarted(byUser: false), "turn \(turn) goes on \(Int(last.timeIntervalSince(began) / 600))", at: last)
            case "requires_action":
                turns[row.id] = nil
                add(.askClosed(id: "question"), "prompt \(mark) answered", at: last)
                add(.askOpened(.permission, id: "prompt"), "prompt \(mark)", at: last)
            default:
                turns[row.id] = nil
                settle("end \(mark)", at: last)
                let asks = Self.asks(row)
                add(asks ? .askOpened(.endedWithQuestion, id: "question") : .turnEnded(asks: nil), "end \(mark)", at: last)
                if asks, let words = row.asks, !words.isEmpty { batch.questions[key] = [Asked(at: last, text: questionLine(words))] }
            }
        }
        return batch
    }
}

/// The cloud sessions named in a text, such as a project's own answer about itself.
/// The same session is written both as session_… and as cse_….
public func cloudSessionIDs(in text: String) -> [String] {
    var ids: [String] = []
    for match in text.matches(of: #/(?:^|[^A-Za-z0-9_])(?:session|cse)_([A-Za-z0-9]{8,})/#) {
        let id = "session_" + match.1
        if !ids.contains(id) { ids.append(id) }
    }
    return ids
}
