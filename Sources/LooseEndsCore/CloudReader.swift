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
    private var latest: [CloudSession]?
    private var present: Set<SessionKey>?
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
            if let failure, latest == nil || now.timeIntervalSince(failure.since) > Self.forgives { throw failure.error }
            return batch(latest ?? [], now: now)
        }
    }

    private func pace(_ now: Date) -> TimeInterval {
        // Each failure starts the program anew, so one that goes on failing is asked less and less.
        if let failure { return min(600, Self.sometimes * pow(2, Double(min(failure.times, 10) - 1))) }
        if _waits, _claudeInFront { return Self.closely }
        guard let rows = latest else { return Self.sometimes }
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
        let result = Result { try list.sessions() }
        let tell = lock.withLock { () -> @Sendable () -> Void in
            looking = false
            switch result {
            case .success(let list):
                let mine = list.rows.filter { $0.active && $0.kind != "bridge" }
                present = list.whole ? Set(mine.map { SessionKey(tool: .cloud, id: $0.id) }) : nil
                latest = mine.filter { now.timeIntervalSince($0.last) < Collector.keeps }
                failure = nil
            case .failure(let error):
                failure = (error, failure?.since ?? now, (failure?.times ?? 0) + 1)
            }
            return _onNew
        }
        tell()
    }

    private static func busy(_ row: CloudSession) -> Bool { ["running", "pending", "requires_action"].contains(row.status) }

    private func batch(_ rows: [CloudSession], now: Date) -> Batch {
        var batch = Batch()
        batch.present = present
        for row in rows {
            let key = SessionKey(tool: .cloud, id: row.id), mark = Int64(row.last.timeIntervalSince1970 * 1000)
            if moments[row.id]?.mark != mark { moments[row.id] = (mark, min(row.last, now)) }
            let last = moments[row.id]!.at
            func add(_ kind: EventKind, _ source: String, at: Date) { batch.events.append(SessionEvent(key: key, at: at, kind: kind, source: source)) }
            batch.sessions.append(SessionInfo(key: key, title: row.title.isEmpty ? "Cloud session" : row.title, folder: "", inTerminal: false))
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
                let asks = ["need_input", "blocked", "waiting"].contains(row.ending)
                add(asks ? .askOpened(.endedWithQuestion, id: "question") : .turnEnded(asks: nil), "end \(mark)", at: last)
                if asks, let words = row.asks, !words.isEmpty { batch.questions[key] = [Asked(at: last, text: questionLine(words))] }
            }
        }
        return batch
    }
}
