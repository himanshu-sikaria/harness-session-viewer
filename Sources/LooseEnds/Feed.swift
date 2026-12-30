import Foundation
import LooseEndsCore

/// Turns the collector's changes into snapshots, at most one a second.
final class Feed: @unchecked Sendable {
    let collector: Collector
    private var last = -1.0   // seconds since the Mac started, because the clock can be set back. Both touched only on the collector's queue.
    private var pending = false

    private let cloudReader: CloudReader

    init(store: URL, home: URL, cloud: Bool, followed: [String]) throws {
        cloudReader = CloudReader(home: home)
        collector = Collector(readers: [ClaudeReader(home: home), cloudReader, CodexReader(home: home), AntigravityReader(home: home)], store: try Store(url: store))
        cloudReader.onNew = { [weak collector] in collector?.readNow(.cloud) }
        cloudReader.followed = followed
        show(cloud: cloud)
    }

    /// While this is off, nothing in the app goes online.
    func show(cloud: Bool) {
        cloudReader.on = cloud
        collector.show(.cloud, cloud)
    }

    var followedNames: [String: String] { cloudReader.names }
    func follow(_ ids: [String]) { cloudReader.followed = ids }
    func cloud(waits: Bool) { cloudReader.waits = waits }
    func claude(inFront: Bool) { cloudReader.claudeInFront = inFront }

    func stop() {
        cloudReader.on = false
        collector.stop()
    }

    func start(_ show: @escaping @MainActor (Snapshot) -> Void) {
        collector.start { [weak self] in self?.changed(show) }
    }

    private func changed(_ show: @escaping @MainActor (Snapshot) -> Void) {
        guard !pending else { return }
        pending = true
        collector.later(max(0, 1 + last - ProcessInfo.processInfo.systemUptime)) { [weak self] in
            guard let self else { return }
            pending = false
            last = ProcessInfo.processInfo.systemUptime
            guard let snapshot = try? collector.snapshot() else { return }
            Task { @MainActor in show(snapshot) }
        }
    }
}
