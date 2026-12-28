import Foundation
import LooseEndsCore

/// Turns the collector's changes into snapshots, at most one a second.
final class Feed: @unchecked Sendable {
    let collector: Collector
    private var last = Date.distantPast   // both touched only on the collector's queue
    private var pending = false

    init(store: URL, home: URL) throws {
        collector = Collector(readers: [ClaudeReader(home: home), CodexReader(home: home), AntigravityReader(home: home)], store: try Store(url: store))
    }

    func start(_ show: @escaping @MainActor (Snapshot) -> Void) {
        collector.start { [weak self] in self?.changed(show) }
    }

    private func changed(_ show: @escaping @MainActor (Snapshot) -> Void) {
        guard !pending else { return }
        pending = true
        collector.later(max(0, 1 + last.timeIntervalSinceNow)) { [weak self] in
            guard let self else { return }
            pending = false
            last = Date()
            guard let snapshot = try? collector.snapshot() else { return }
            Task { @MainActor in show(snapshot) }
        }
    }
}
