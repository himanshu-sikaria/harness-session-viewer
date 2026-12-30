import CoreServices
import Foundation

extension Tool {
    public var name: String {
        switch self { case .claude: "Claude Code"; case .cloud: "Claude cloud"; case .codex: "Codex"; case .antigravity: "Antigravity" }
    }
}

/// Runs the readers and fills the store. One tool failing leaves the others alone.
/// Everything mutable is touched on `queue`, except what the lock guards.
public final class Collector: @unchecked Sendable {
    /// Four days, so a question from Friday is still there on Monday.
    static let keeps: TimeInterval = 96 * 3600
    /// How long a project's session on this Mac may take to turn up in the cloud before it shows by itself.
    private static let unclaimed: TimeInterval = 180
    private let began = Date()
    private let readers: [SessionReader]
    private let store: Store
    private let every: TimeInterval
    private let retries: [TimeInterval]
    private let queue = DispatchQueue(label: "loose-ends.collector", qos: .utility)

    private var onChange: @Sendable () -> Void = {}
    private var cursors: [Tool: [String: Int64]] = [:]
    private var failures: [Tool: (count: Int, next: Date)] = [:]
    private var timer: DispatchSourceTimer?
    private var stream: FSEventStreamRef?
    private var pruned = Date.distantPast
    private var hidden: Set<Tool> = []

    private let lock = NSLock()
    private var _stopped = false
    private var stopped: Bool { lock.withLock { _stopped } }
    private var _problems: [Tool: String] = [:]
    private var _questions: [SessionKey: String] = [:]
    private var _alive: [SessionKey: Bool] = [:]
    private var _progress: [SessionKey: TaskCount] = [:]
    private var _details: [SessionKey: Details] = [:]
    private var _endings: [SessionKey: Ending] = [:]
    private var _present: [Tool: Set<SessionKey>] = [:]

    public convenience init(readers: [SessionReader], store: Store) {
        self.init(readers: readers, store: store, every: 10)
    }

    init(readers: [SessionReader], store: Store, every: TimeInterval, retries: [TimeInterval] = [10, 60]) {
        self.readers = readers
        self.store = store
        self.every = every
        self.retries = retries
        _present = store.present   // so what was gone doesn't come back until a tool has been asked again
    }

    deinit { stopWatching() }

    public var problems: [Tool: String] { lock.withLock { _problems } }
    /// The latest question's words, kept in memory only.
    public func question(for key: SessionKey) -> String? { lock.withLock { _questions[key] } }
    public func progress(for key: SessionKey) -> TaskCount? { lock.withLock { _progress[key] } }
    public func details(for key: SessionKey) -> Details? { lock.withLock { _details[key] } }
    public func alive(for key: SessionKey) -> Bool? { lock.withLock { _alive[key] } }

    /// Loads the last 40 minutes, then the day, then the days before it, in case a question is still open from then.
    /// After that it follows what changes.
    public func start(onChange: @escaping @Sendable () -> Void) {
        queue.async { [self] in
            self.onChange = onChange
            watch()   // before loading, so nothing written meanwhile is missed
            load([40.0 / 60, 24, Self.keeps / 3600])
        }
    }

    /// One pass at a time, with a gap after each so the views can show what it found.
    private func load(_ passes: [Double]) {
        guard !stopped else { return }
        guard let hours = passes.first else { return startTimer() }
        for reader in readers where !stopped && !hidden.contains(reader.tool) { read(reader, hours: hours, fresh: true) }
        onChange()
        queue.asyncAfter(deadline: .now() + 0.05) { [weak self] in self?.load(Array(passes.dropFirst())) }
    }

    private func startTimer() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + every, repeating: every, leeway: .milliseconds(Int(every * 100)))
        timer.setEventHandler { [weak self] in self?.refresh(self?.readers ?? []) }
        timer.resume()
        self.timer = timer
    }

    public func stop() {
        lock.withLock { _stopped = true }
        queue.sync {
            stopWatching()
            onChange = {}
        }
    }

    /// What the store holds now. Call it from `onChange` or `later`, which run on the collector's queue.
    public func snapshot(now: Date = Date()) throws -> Snapshot {
        let events = try store.events(since: now.addingTimeInterval(-Self.keeps))
        let closed = try store.closed(), (present, endings) = lock.withLock { (_present, _endings) }
        let shown = try store.sessions().filter { !hidden.contains($0.key.tool) && present[$0.key.tool]?.contains($0.key) != false }
        // What a project does on this Mac shows on the project. It gets no character of its own, not even until the cloud has told whose it is.
        var here: [SessionKey: [SessionKey]] = [:], hides: Set<SessionKey> = []
        for info in shown where info.key.tool == .claude {
            guard let details = details(for: info.key), details.cloud != nil || details.inProject else { continue }
            if let name = details.cloud, let project = shown.first(where: { $0.key.tool == .cloud && self.details(for: $0.key)?.members.contains(name) == true }) {
                hides.insert(info.key)
                here[project.key, default: []].append(info.key)
            } else if details.inProject, readers.contains(where: { $0.tool == .cloud }), !hidden.contains(.cloud), problems[.cloud] == nil,
                      now.timeIntervalSince(max(began, events[info.key]?.first?.at ?? began)) < Self.unclaimed { hides.insert(info.key) }
        }
        /// A project used to be known by one of its sessions, so what you closed then stays closed.
        func shut(_ key: SessionKey) -> Date? {
            if let at = closed[key] { return at }
            guard let at = details(for: key)?.members.compactMap({ closed[SessionKey(tool: key.tool, id: $0)] }).max() else { return nil }
            try? store.setClosed(key, at: at)   // so the next start knows it before the cloud has answered
            return at
        }
        let inputs = try shown.filter { !hides.contains($0.key) }.map { info in
            var input = SessionInput(info: info, events: events[info.key] ?? [], notNow: try store.notNow(info.key),
                                     alive: alive(for: info.key), question: question(for: info.key), closed: shut(info.key), progress: progress(for: info.key), ending: endings[info.key], details: details(for: info.key))
            // The cloud says how the project is doing, and this Mac's own logs what it is at. The cloud knows only of turns, not of what one left running.
            let mine = here[info.key] ?? [], busy = mine.filter { alive(for: $0) == true }
            for key in mine { input.events += Self.work(events[key] ?? [], alive: busy.contains(key)) }
            if let key = busy.max(by: { events[$0]?.last?.at ?? .distantPast < events[$1]?.last?.at ?? .distantPast }) {   // the one that did something last
                input.alive = true; input.progress = progress(for: key)
                if let more = details(for: key), var all = input.details {
                    all.step = more.step; all.next = more.next; all.latest = more.latest ?? all.latest; all.model = more.model ?? all.model
                    for name in busy.compactMap({ details(for: $0)?.cloud }) {
                        guard let i = all.threads.firstIndex(of: name), all.parts.indices.contains(i) else { continue }
                        let part = all.parts.remove(at: i); all.threads.remove(at: i)
                        all.parts.insert(Line(name: part.name, text: part.text, note: "working"), at: 0); all.threads.insert(name, at: 0)
                    }
                    input.details = all
                }
            }
            return input
        }
        return makeSnapshot(inputs, problems: problems, now: now)
    }

    /// What a session on this Mac did, without its questions and endings: those are for the project to say.
    private static func work(_ events: [SessionEvent], alive: Bool) -> [SessionEvent] {
        let ended = Set(events.compactMap { event -> String? in
            switch event.kind { case .helperEnded(let id), .commandEnded(let id): id; default: nil }
        })
        return events.filter {
            switch $0.kind {
            case .step, .turnStarted(byUser: false), .helperEnded, .commandEnded: true
            case .helperStarted(let id), .commandStarted(let id): alive || ended.contains(id)   // nothing goes on in one that has stopped
            default: false
            }
        }
    }

    public func notNow(_ key: SessionKey) {
        queue.async { [self] in
            try? store.setNotNow(key, at: Date())
            onChange()
        }
    }

    /// Takes a session off the list until something new happens in it. The session itself is left alone.
    public func close(_ key: SessionKey, at: Date) {
        queue.async { [self] in
            try? store.setClosed(key, at: at)
            onChange()
        }
    }

    public func reopenAll() {
        queue.async { [self] in
            try? store.reopenAll()
            onChange()
        }
    }

    /// A hidden tool is neither read nor shown. What the store knows about it stays there.
    public func show(_ tool: Tool, _ on: Bool) {
        queue.async { [self] in
            guard hidden.contains(tool) == on else { return }
            if on { hidden.remove(tool) } else { hidden.insert(tool) }
            failures[tool] = nil
            lock.withLock { _problems[tool] = nil }
            if timer != nil { refresh(on ? readers.filter { $0.tool == tool } : []) }   // before that, loading takes care of it
        }
    }

    /// For a reader that has something new and no files to show it.
    public func readNow(_ tool: Tool) {
        queue.async { [self] in
            failures[tool]?.next = .distantPast
            refresh(readers.filter { $0.tool == tool })
        }
    }

    public func later(_ seconds: TimeInterval, _ work: @escaping @Sendable () -> Void) {
        queue.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    /// `changed`: where in each reader's folders something happened, if that is why we are here.
    private func refresh(_ readers: [SessionReader], changed: [Tool: [URL]]? = nil) {
        let now = Date()
        let due = readers.filter { !hidden.contains($0.tool) && (failures[$0.tool]?.next ?? .distantPast) <= now }
        for reader in due { read(reader, hours: 24, fresh: false, changed: changed?[reader.tool]) }
        if now.timeIntervalSince(pruned) > 3600 {
            try? store.prune(before: now.addingTimeInterval(-Self.keeps))
            pruned = now
        }
        onChange()
    }

    private func read(_ reader: SessionReader, hours: Double, fresh: Bool, changed: [URL]? = nil) {
        let now = Date(), tool = reader.tool
        func attempt() throws -> Batch {
            try reader.read(since: now.addingTimeInterval(-hours * 3600), cursors: fresh ? [:] : cursors[tool] ?? [:], now: now, changed: changed)
        }
        do {
            // A tool that is just opening or closing its database can turn one read away.
            let batch: Batch
            do { batch = try attempt() } catch { Thread.sleep(forTimeInterval: 0.05); batch = try attempt() }
            try store.save(sessions: batch.sessions, events: batch.events)
            // A tool that can't tell what is gone still shows what is there.
            let present = batch.present ?? store.present[tool]?.union(batch.sessions.map(\.key))
            if let present { try store.setPresent(present, for: tool) }
            // Only now is it safe to move on from these rows.
            cursors[tool, default: [:]].merge(batch.cursors) { $1 }
            failures[tool] = nil
            lock.withLock {
                _problems[tool] = nil
                for (key, asked) in batch.questions { _questions[key] = asked.last?.text }
                _progress.merge(batch.progress) { $1 }
                _details.merge(batch.details) { $1 }
                _alive = _alive.filter { $0.key.tool != tool }.merging(batch.alive) { $1 }
                _endings = _endings.filter { $0.key.tool != tool }.merging(batch.endings) { $1 }
                _present[tool] = present
            }
        } catch {
            let count = failures[tool]?.count ?? 0
            failures[tool] = (count + 1, now.addingTimeInterval(retries[min(count, retries.count - 1)]))
            // A tool that isn't installed has none of its folders, and that is no problem.
            let installed = reader.roots.isEmpty || reader.roots.contains { FileManager.default.fileExists(atPath: $0.path) }
            lock.withLock { _problems[tool] = (error as? SignedOut)?.says ?? (installed ? "Can't read \(tool.name) right now" : nil) }
        }
    }

    // MARK: Watching

    private func watch() {
        let paths = readers.flatMap(\.roots).map(\.path)
        guard !paths.isEmpty else { return }
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let changed: FSEventStreamCallback = { _, info, _, paths, _, _ in
            guard let info, let paths = unsafeBitCast(paths, to: NSArray.self) as? [String] else { return }
            Unmanaged<Collector>.fromOpaque(info).takeUnretainedValue().changed(paths)
        }
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes)
        guard let stream = FSEventStreamCreate(nil, changed, &context, paths as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.5, flags) else { return }
        FSEventStreamSetDispatchQueue(stream, queue)
        FSEventStreamStart(stream)
        self.stream = stream
    }

    private func changed(_ paths: [String]) {
        var places: [Tool: [URL]] = [:]
        for reader in readers {
            for root in reader.roots {
                // Events come with links resolved (/private/var), so compare the same way, and pass them on the way the reader knows them.
                let real = realpath(root.path)
                for path in paths where path.hasPrefix(real) { places[reader.tool, default: []].append(URL(fileURLWithPath: root.path + path.dropFirst(real.count))) }
            }
        }
        refresh(readers.filter { places[$0.tool] != nil }, changed: places)
    }

    private func realpath(_ path: String) -> String {
        guard let resolved = Darwin.realpath(path, nil) else { return path }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    private func stopWatching() {
        timer?.cancel()
        timer = nil
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
        stream = nil
    }
}
