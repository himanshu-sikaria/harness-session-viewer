import CoreServices
import Foundation

extension Tool {
    public var name: String {
        switch self { case .claude: "Claude Code"; case .codex: "Codex"; case .antigravity: "Antigravity" }
    }
}

/// Runs the readers and fills the store. One tool failing leaves the others alone.
/// Everything mutable is touched on `queue`, except what the lock guards.
public final class Collector: @unchecked Sendable {
    /// Four days, so a question from Friday is still there on Monday.
    private static let keeps: TimeInterval = 96 * 3600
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

    private let lock = NSLock()
    private var _stopped = false
    private var stopped: Bool { lock.withLock { _stopped } }
    private var _problems: [Tool: String] = [:]
    private var _questions: [SessionKey: String] = [:]
    private var _alive: [SessionKey: Bool] = [:]

    public convenience init(readers: [SessionReader], store: Store) {
        self.init(readers: readers, store: store, every: 10)
    }

    init(readers: [SessionReader], store: Store, every: TimeInterval, retries: [TimeInterval] = [10, 60]) {
        self.readers = readers
        self.store = store
        self.every = every
        self.retries = retries
    }

    deinit { stopWatching() }

    public var problems: [Tool: String] { lock.withLock { _problems } }
    /// The latest question's words, kept in memory only.
    public func question(for key: SessionKey) -> String? { lock.withLock { _questions[key] } }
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
        for reader in readers where !stopped { read(reader, hours: hours, fresh: true) }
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
        let closed = try store.closed()
        let inputs = try store.sessions().map { info in
            SessionInput(info: info, events: events[info.key] ?? [], notNow: try store.notNow(info.key),
                         alive: alive(for: info.key), question: question(for: info.key), closed: closed[info.key])
        }
        return makeSnapshot(inputs, problems: problems, now: now)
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

    public func later(_ seconds: TimeInterval, _ work: @escaping @Sendable () -> Void) {
        queue.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    private func refresh(_ readers: [SessionReader]) {
        let now = Date()
        let due = readers.filter { (failures[$0.tool]?.next ?? .distantPast) <= now }
        for reader in due { read(reader, hours: 24, fresh: false) }
        if now.timeIntervalSince(pruned) > 3600 {
            try? store.prune(before: now.addingTimeInterval(-Self.keeps))
            pruned = now
        }
        onChange()
    }

    private func read(_ reader: SessionReader, hours: Double, fresh: Bool) {
        let now = Date(), tool = reader.tool
        func attempt() throws -> Batch {
            try reader.read(since: now.addingTimeInterval(-hours * 3600), cursors: fresh ? [:] : cursors[tool] ?? [:], now: now)
        }
        do {
            // A tool that is just opening or closing its database can turn one read away.
            let batch: Batch
            do { batch = try attempt() } catch { Thread.sleep(forTimeInterval: 0.05); batch = try attempt() }
            try store.save(sessions: batch.sessions, events: batch.events, cursors: batch.cursors)
            // Only now is it safe to move on from these rows.
            cursors[tool, default: [:]].merge(batch.cursors) { $1 }
            failures[tool] = nil
            lock.withLock {
                _problems[tool] = nil
                for (key, asked) in batch.questions { _questions[key] = asked.last?.text }
                _alive = _alive.filter { $0.key.tool != tool }.merging(batch.alive) { $1 }
            }
        } catch {
            let count = failures[tool]?.count ?? 0
            failures[tool] = (count + 1, now.addingTimeInterval(retries[min(count, retries.count - 1)]))
            // A tool that isn't installed has none of its folders, and that is no problem.
            let installed = reader.roots.isEmpty || reader.roots.contains { FileManager.default.fileExists(atPath: $0.path) }
            lock.withLock { _problems[tool] = installed ? "Can't read \(tool.name) right now" : nil }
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
        refresh(readers.filter { reader in
            // Events come with links resolved (/private/var), so compare the same way.
            let roots = reader.roots.map { realpath($0.path) }
            return paths.contains { path in roots.contains { path.hasPrefix($0) } }
        })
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
