import Foundation

/// Claude Code sessions that run in the cloud. There are no files to read, so it looks at the list now and then
/// and turns what changed into the same events as the other tools. Off until someone turns it on.
public final class CloudReader: SessionReader, @unchecked Sendable {
    public let tool = Tool.cloud
    public let roots: [URL] = []

    /// Seconds between two looks: while an answer is probably being typed, while something runs or waits, for a while after, and otherwise. The last is for a project's session that is too old to show.
    private static let closely: TimeInterval = 5, often: TimeInterval = 15, sometimes: TimeInterval = 30, seldom: TimeInterval = 120, rarely: TimeInterval = 30 * 60
    private static let lively: TimeInterval = 10 * 60   // after a turn a reply is likely, so keep looking
    private static let forgives: TimeInterval = 180     // a short outage isn't worth a notice

    private let list: CloudListing
    private let queue = DispatchQueue(label: "loose-ends.cloud", qos: .utility)
    private let lock = NSLock()   // guards everything below
    private var _on = false
    private var _onNew: @Sendable () -> Void = {}
    private var looking = false, peeking = false
    private var looked = Date.distantPast
    private var _waits = false, _claudeInFront = false
    private var calls = 0
    private let second: TimeInterval
    private let named: @Sendable (Date) -> [String]
    private let open: @Sendable () -> OpenProject?, signs: @Sendable () -> ProjectSigns?
    private var _onFollowed: @Sendable ([String]) -> Void = { _ in }, _onProjects: @Sendable ([String: String]) -> Void = { _ in }
    /// What each project is called, by its address.
    private var _projects: [String: String] = [:]
    /// When each project was seen open, by its address.
    private var opened: [String: Date] = [:]
    /// How each project is doing, going by what the Claude app shows of it, by its address.
    private var doing: [String: ProjectSign] = [:]
    /// When one that nobody opened first had something new.
    private var seenFirst: [String: Date] = [:]
    /// When one without any news was first seen so.
    private var quietFrom: [String: Date] = [:]
    /// The projects that show although none of their sessions is known.
    private var bare: Set<String> = []
    /// What the last look found: the list, and the followed sessions by id.
    private var latest: [CloudSession]?
    private var whole = false
    private var found: [String: CloudSession] = [:], gone: Set<String> = [], lookedUp: [String: Date] = [:]
    /// When each followed session was first asked for.
    private var tried: [String: Date] = [:]
    private var _followed: [String] = []
    /// Sessions named in the Claude app's log that may belong to a project, and the ones that turned out not to.
    private var maybe: [String] = [], passed: Set<String> = []
    private static let most = 20   // questions about them in one look
    /// Set while looking fails: why, since when, and how many times in a row.
    private var failure: (error: Error, since: Date, times: Int)?
    /// When each running turn was first seen.
    private var turns: [String: Date] = [:]
    /// When each row's latest event was seen here. The server's clock can be ahead of this Mac's.
    private var moments: [String: (mark: Int64, at: Date)] = [:]

    /// `second`: how long one lasts for this reader's own timer, so tests don't have to wait.
    /// `named`: the cloud sessions that turned up in the Claude app's log since the last call, no older than the date.
    /// `open`: the project that was opened in the Claude app since the last call. `signs`: what that app last showed of its projects.
    init(list: CloudListing, second: TimeInterval = 1, named: @escaping @Sendable (Date) -> [String] = { _ in [] }, open: @escaping @Sendable () -> OpenProject? = { nil },
         signs: @escaping @Sendable () -> ProjectSigns? = { nil }) {
        self.list = list; self.second = second; self.named = named; self.open = open; self.signs = signs
    }
    public convenience init(home: URL, pages: ProjectPages) {
        let log = ClaudeAppLog(home: home)
        self.init(list: ClaudeProgram(home: home), named: { log.sessions(since: $0) }, open: { pages.next() }, signs: { pages.signs() })
    }

    /// Called with everything that is followed, when a project was found, from another queue.
    public var onFollowed: @Sendable ([String]) -> Void {
        get { lock.withLock { _onFollowed } }
        set { lock.withLock { _onFollowed = newValue } }
    }
    /// Called with the names of all projects, when one is new or has changed, from another queue.
    public var onProjects: @Sendable ([String: String]) -> Void {
        get { lock.withLock { _onProjects } }
        set { lock.withLock { _onProjects = newValue } }
    }
    /// The names found before, by the projects' addresses.
    public var projects: [String: String] {
        get { lock.withLock { _projects } }
        set { lock.withLock { _projects = newValue } }
    }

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
            if !peeking { peeking = true; queue.async { [weak self] in self?.peek(now) } }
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
        return _claudeInFront || !maybe.isEmpty || rows.contains { now.timeIntervalSince($0.last) < Self.lively } ? Self.sometimes : Self.seldom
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

    /// Whether the open project or the Claude app's log names a session that isn't known here. One in Claude's list is no project's.
    private func peek(_ now: Date) {
        let page = open(), signs = signs(), new = named(now.addingTimeInterval(-Collector.keeps)) + (page?.sessions ?? [])
        let tell = lock.withLock { () -> (@Sendable () -> Void)? in
            peeking = false
            var renamed: (@Sendable () -> Void)?
            if let page { opened[page.id] = min(page.at, now) }
            if let page, let name = page.name, _projects[page.id] != name {
                _projects[page.id] = name
                renamed = { [_projects, _onProjects, _onNew] in _onProjects(_projects); _onNew() }
            }
            if let signs, notice(signs, now) { renamed = { [_onNew, renamed] in renamed?(); _onNew() } }
            let known = Set((latest ?? []).map(\.id) + _followed + maybe).union(passed)
            var more: [String] = []
            for id in new where !known.contains(id) && !more.contains(id) { more.append(id) }
            maybe += more
            guard _on, !more.isEmpty, !looking, failure == nil else { return renamed }
            looked = .distantPast
            return { [_onNew, renamed] in renamed?(); _onNew() }
        }
        tell?()
    }

    /// Takes in what the Claude app shows of its projects, and says whether anything about them is new. The app names them only, so two of the same name can't be told apart.
    private func notice(_ signs: ProjectSigns, _ now: Date) -> Bool {
        let before = doing, names = Dictionary(grouping: _projects.keys) { _projects[$0]! }, at = min(signs.at, now)
        for (name, ids) in names where ids.count == 1 {
            ProjectSign.see(&doing[ids[0]], label: signs.states[name], threads: signs.open == ids[0] ? signs.threads : nil, at: at)
        }
        return doing != before
    }

    private func look(_ now: Date) {
        guard on else { return lock.withLock { looking = false } }
        let (ids, finds) = lock.withLock { () -> ([String], [String]) in
            maybe.removeAll { _followed.contains($0) }
            return (_followed.filter { isDue($0, now) }, Array(maybe.suffix(Self.most)))
        }
        let result = Result { try list.sessions(also: ids + finds) }
        let tell = lock.withLock { () -> @Sendable () -> Void in
            looking = false
            var followed: (@Sendable () -> Void)?
            switch result {
            case .success(let list):
                latest = list.rows.filter { !ids.contains($0.id) && !list.lookedUp.contains($0.id) }
                whole = list.whole
                let projects = finds.filter { id in !_followed.contains(id) && list.rows.contains { $0.id == id && $0.project != nil } }
                if !projects.isEmpty {
                    _followed += projects
                    followed = { [_followed, _onFollowed] in _onFollowed(_followed) }
                }
                for id in ids + finds {
                    tried[id] = tried[id] ?? now
                    let row = list.rows.first { $0.id == id }, sure = row != nil || list.gone.contains(id)
                    if !_followed.contains(id) {
                        // It is no project, or it couldn't be read for a while.
                        if sure || now.timeIntervalSince(tried[id]!) >= Self.forgives { passed.insert(id); tried[id] = nil }
                        continue
                    }
                    guard sure else { continue }   // it couldn't be read just now
                    found[id] = row; lookedUp[id] = now
                    if row == nil { gone.insert(id) } else { gone.remove(id) }
                }
                maybe.removeAll { _followed.contains($0) || passed.contains($0) }
                failure = nil
            case .failure(let error):
                failure = (error, failure?.since ?? now, (failure?.times ?? 0) + 1)
            }
            return { [_onNew, followed] in followed?(); _onNew() }
        }
        tell()
    }

    /// Everything there is: the list, and what you follow.
    private var rows: [CloudSession] {
        let listed = latest ?? [], known = Set(listed.map(\.id))
        return (listed + _followed.compactMap { found[$0] }.filter { !known.contains($0.id) }).filter { $0.active && ($0.kind != "bridge" || $0.project != nil) }
    }
    /// What a row is known by. A project goes by its own id from the first moment on, whichever of its sessions turn up later, so its character stays the same one.
    private static func id(_ row: CloudSession) -> String { row.project.flatMap(projectID) ?? row.id }

    /// The same with one row for each project: its chat hands out the work, so its threads only say whether that work goes on.
    /// Until the chat is known, the first thread stands in for all of them.
    private func shown(_ now: Date) -> [CloudSession] {
        // One that couldn't be read yet may be the chat that a thread belongs to.
        let unsure = _followed.contains { found[$0] == nil && !gone.contains($0) && now.timeIntervalSince(tried[$0] ?? now) < Self.forgives }
        let rows = rows, projects = Set(rows.filter(\.leads).compactMap(\.project))
        return rows.compactMap { row in
            guard let id = row.project else { return row }
            let unsure = unsure && projectID(id).flatMap { _projects[$0] } == nil   // one whose name is known needs no waiting
            let threads = rows.filter { $0.project == id && !$0.leads }
            if row.leads { return asSeen(Self.withThreads(row, threads), now) }
            return projects.contains(id) || unsure || threads.first?.id != row.id ? nil : asSeen(Self.standIn(row, threads), now)
        }
    }
    /// A project may have threads that aren't known here, so what the Claude app shows counts as well.
    private func asSeen(_ row: CloudSession, _ now: Date) -> CloudSession {
        guard !Self.busy(row), !Self.asks(row), let phase = doing[Self.id(row)]?.phase(now) else { return row }
        var row = row
        switch phase {
        case .working: row.status = "running"; row.last = max(row.last, now)
        case .asks(let since): row.ending = "need_input"; row.asks = nil; row.last = max(row.last, since)
        case .finished(let at), .answered(let at), .lost(let at): row.last = max(row.last, at)
        case .unread, .idle, .unknown: break
        }
        return row
    }
    private static func withThreads(_ chat: CloudSession, _ threads: [CloudSession]) -> CloudSession {
        if busy(chat) || asks(chat) { return chat }
        // Only you can give a permission. Any other question goes to the project's chat.
        let first = threads.first { $0.status == "requires_action" } ?? threads.first(where: busy)
        var project = chat
        project.status = first?.status ?? chat.status
        project.last = first?.status == "requires_action" ? first!.last : threads.map(\.last).reduce(chat.last, max)
        return project
    }
    private static func standIn(_ row: CloudSession, _ threads: [CloudSession]) -> CloudSession {
        let newest = threads.max { $0.last < $1.last }!
        let first = threads.first { $0.status == "requires_action" } ?? threads.first { !busy($0) && asks($0) } ?? threads.first(where: busy) ?? newest
        var project = row
        project.status = first.status; project.ending = first.ending; project.asks = first.asks
        project.last = ["running", "pending"].contains(first.status) ? newest.last : first.last
        return project
    }

    /// Projects of which no session is known. The Claude app's sidebar and pages are all there is to go by.
    private func unknown(besides shown: [CloudSession], _ now: Date) -> [(id: String, name: String, opened: Date?, phase: ProjectSign.Phase)] {
        guard latest != nil else { return [] }
        // A session that is still being looked up may be the project's, so a new one waits for that. One that shows already stays until then.
        let unsure = !maybe.isEmpty || _followed.contains { found[$0] == nil && !gone.contains($0) }
        let known = Set(shown.map(Self.id))
        let projects = _projects.compactMap { id, name -> (String, String, Date?, ProjectSign.Phase)? in
            let phase = doing[id]?.phase(now) ?? .unknown, quiet = phase == .unknown || phase == .idle
            guard !known.contains(id), opened[id] != nil || !quiet, !unsure || !quiet || bare.contains(id) else { return nil }
            return (id, name, opened[id], phase)
        }
        bare = Set(projects.map { $0.0 })
        return projects.sorted { $0.0 < $1.0 }
    }

    private func details(_ row: CloudSession, _ now: Date) -> Details {
        var details = Details()
        details.latest = row.detail.flatMap(firstLine); details.branch = row.branch; details.model = modelName(row.model)
        guard let id = row.project else { return details }
        details.project = projectID(id); details.members = Set(rows.filter { $0.project == id }.map(\.id))
        func rank(_ thread: CloudSession) -> Int { thread.status == "requires_action" ? 0 : Self.busy(thread) ? 1 : Self.asks(thread) ? 2 : 3 }
        let threads = rows.filter { $0.project == id && !$0.leads }.sorted { (rank($0), $1.last, $0.id) < (rank($1), $0.last, $1.id) }
        details.threads = threads.map(\.id)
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
        let old = found[id].map { now.timeIntervalSince($0.last) >= Collector.keeps } ?? gone.contains(id)   // not shown, so it is no hurry
        if now.timeIntervalSince(at) >= (old ? Self.rarely : Self.seldom) { return true }
        guard let row = found[id] else { return false }
        return _claudeInFront || Self.busy(row) || Self.asks(row) || now.timeIntervalSince(row.last) < Self.lively
    }

    /// A project's chat is titled: Project coordinator ("Its name").
    private static func name(_ row: CloudSession) -> String {
        let before = "Project coordinator (\"", after = "\")", title = row.title
        guard row.leads, title.hasPrefix(before), title.hasSuffix(after), title.count > before.count + after.count else { return title.isEmpty ? "Cloud session" : title }
        return String(title.dropFirst(before.count).dropLast(after.count))
    }
    /// The name of the project a row stands for. Its chat's title is the latest, so the page only counts until that is known.
    private func title(_ row: CloudSession) -> String {
        guard !row.leads, let project = row.project.flatMap(projectID) else { return Self.name(row) }
        return _projects[project] ?? Self.name(row)
    }
    private static func asks(_ row: CloudSession) -> Bool { ["need_input", "blocked", "waiting"].contains(row.ending) }
    private static func busy(_ row: CloudSession) -> Bool { ["running", "pending", "requires_action"].contains(row.status) }

    private func add(_ project: (id: String, name: String, opened: Date?, phase: ProjectSign.Phase), to batch: inout Batch, _ now: Date) {
        let key = SessionKey(tool: .cloud, id: project.id)
        var events: [SessionEvent] = [], ending: Ending?, alive = false, latest: Date
        func add(_ kind: EventKind, _ source: String, _ at: Date) { events.append(SessionEvent(key: key, at: at, kind: kind, source: source)) }
        func mark(_ at: Date) -> Int64 { Int64(at.timeIntervalSince1970 * 1000) }
        func over(_ at: Date, _ how: Ending?) {
            add(.askClosed(id: "question"), "seen \(mark(at)) answered", at)
            add(.turnEnded(asks: nil), "seen \(mark(at)) over", at); ending = how; latest = at
        }
        latest = now
        switch project.phase {
        case .working(let since):
            alive = true
            add(.askClosed(id: "question"), "seen \(mark(since)) answered", since)
            add(.turnStarted(byUser: false), "seen \(mark(since))", since)
            // A sign of life every ten minutes, so a long turn isn't taken for silence.
            let part = Int(now.timeIntervalSince(since) / 600)
            if part > 0 { add(.turnStarted(byUser: false), "seen \(mark(since)) goes on \(part)", since.addingTimeInterval(Double(part) * 600)) }
        case .asks(let since): add(.askOpened(.endedWithQuestion, id: "question"), "seen \(mark(since)) asks", since); latest = since
        case .finished(let at): over(at, nil)
        case .answered(let at): over(at, .answered)
        case .lost(let at): over(at, .lost)
        case .unread, .idle, .unknown:
            // Nobody saw it work, so all there is to go by is when it was opened.
            latest = project.opened ?? seenFirst[project.id] ?? now; seenFirst[project.id] = latest
            ending = project.phase == .unread ? .unread : project.phase == .idle ? .idle : .unknown
        }
        // Having been opened ends no turn, so that goes once there is more to tell.
        if events.isEmpty { add(.turnEnded(asks: nil), "opened", latest) } else { add(.askClosed(id: "opened"), "opened", Date(timeIntervalSinceReferenceDate: 0)) }
        guard now.timeIntervalSince(latest) < Collector.keeps else { return }
        batch.sessions.append(SessionInfo(key: key, title: project.name, folder: "Claude project", inTerminal: false))
        batch.details[key] = details(ofProject: project.id)
        batch.alive[key] = alive; batch.endings[key] = ending; batch.events += events
    }

    private func details(ofProject id: String) -> Details {
        var details = Details()
        details.project = id; details.parts = doing[id]?.summary.map { [Line(name: "Threads", text: $0)] } ?? []
        return details
    }

    private func batch(now: Date) -> Batch {
        var batch = Batch()
        let rows = shown(now), unread = _followed.filter { found[$0] == nil && !gone.contains($0) }, unknown = unknown(besides: rows, now)
        // Quiet projects the app lists. They get no character for that, but one that has a history, from before a restart, keeps it.
        let there = Set(rows.map(Self.id) + unknown.map(\.id)), quiet = unread.isEmpty ? doing.keys.filter { !there.contains($0) }.sorted() : []
        // One that can't be read now may be any project's, so until then none of them is taken for gone.
        if latest != nil, whole { batch.present = Set((rows.map(Self.id) + unread + (unread.isEmpty ? [] : _projects.keys.sorted()) + unknown.map(\.id) + quiet).map { SessionKey(tool: .cloud, id: $0) }) }
        for project in unknown { add(project, to: &batch, now) }
        quietFrom = quietFrom.filter { quiet.contains($0.key) }
        for id in quiet {
            let key = SessionKey(tool: .cloud, id: id), at = quietFrom[id] ?? doing[id]!.lastSeen; quietFrom[id] = at
            batch.alive[key] = false; batch.details[key] = details(ofProject: id); batch.endings[key] = doing[id]!.phase(now) == .idle ? nil : .answered
            // Whatever it asked before has been answered.
            batch.events.append(SessionEvent(key: key, at: at, kind: .askClosed(id: "question"), source: "quiet \(Int64(at.timeIntervalSince1970 * 1000))"))
        }
        for row in rows where now.timeIntervalSince(row.last) < Collector.keeps {
            let id = Self.id(row), key = SessionKey(tool: .cloud, id: id), mark = Int64(row.last.timeIntervalSince1970 * 1000)
            if moments[id]?.mark != mark { moments[id] = (mark, min(row.last, now)) }
            let last = moments[id]!.at
            func add(_ kind: EventKind, _ source: String, at: Date) { batch.events.append(SessionEvent(key: key, at: at, kind: kind, source: source)) }
            batch.sessions.append(SessionInfo(key: key, title: title(row), folder: row.project == nil ? row.repository ?? "" : "Claude project", inTerminal: false))
            batch.details[key] = details(row, now)
            batch.alive[key] = Self.busy(row)
            batch.endings[key] = row.status == "failed" ? .failed : row.ending == "review_ready" ? .toReview : nil

            // Having been opened ends no turn, so that goes once there is more to tell.
            if key.id != row.id { add(.askClosed(id: "opened"), "opened", at: Date(timeIntervalSinceReferenceDate: 0)) }

            // The same moment always gives the same events, so looking twice changes nothing.
            func settle(_ source: String, at: Date) {
                add(.askClosed(id: "question"), source + " answered", at: at)
                add(.askClosed(id: "prompt"), source + " allowed", at: at)
            }
            switch row.status {
            case "running", "pending":
                let began = turns[id] ?? last, turn = Int64(began.timeIntervalSince1970 * 1000)
                turns[id] = began
                settle("turn \(turn)", at: began)
                add(.turnStarted(byUser: false), "turn \(turn)", at: began)
                // A sign of life every ten minutes, so a long turn isn't taken for silence.
                add(.turnStarted(byUser: false), "turn \(turn) goes on \(Int(last.timeIntervalSince(began) / 600))", at: last)
            case "requires_action":
                turns[id] = nil
                add(.askClosed(id: "question"), "prompt \(mark) answered", at: last)
                add(.askOpened(.permission, id: "prompt"), "prompt \(mark)", at: last)
            default:
                turns[id] = nil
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
