import AppKit
import LooseEndsCore
import UserNotifications

/// Where Control-Option-J goes. The snapshot lists the longest wait first.
func longestWaiting(_ snapshot: Snapshot?) -> SessionKey? { snapshot?.sessions.first { $0.state == .needsYou }?.key }

/// The Claude app is where a cloud session gets its answer, so the list is looked at more often while one is red.
func cloudWaits(_ snapshot: Snapshot) -> Bool { snapshot.sessions.contains { $0.tool == .cloud && $0.state == .needsYou } }

/// Pressing Control-Option-J again within a minute goes on to the next one that waits.
struct Jumps {
    private var last: (key: SessionKey, at: Date)?
    mutating func next(_ snapshot: Snapshot?, now: Date = Date()) -> SessionKey? {
        let waiting = (snapshot?.sessions ?? []).filter { $0.state == .needsYou }.map(\.key)
        var index = 0
        if let last, now.timeIntervalSince(last.at) < 60, let before = waiting.firstIndex(of: last.key) { index = (before + 1) % waiting.count }
        guard waiting.indices.contains(index) else { return nil }
        last = (waiting[index], now)
        return waiting[index]
    }
}

/// Which questions are news. One that you answer within ten seconds isn't, and neither is one from before the app started.
struct News {
    private let started: Date
    private var told: [SessionKey: Date] = [:]   // the wait last announced, kept so that it isn't announced again
    private var open: Set<SessionKey> = []

    init(started: Date = Date()) { self.started = started }

    mutating func arrived(_ snapshot: Snapshot) -> [Row] {
        let rows = snapshot.sessions.filter {
            $0.state == .needsYou && $0.since > started && snapshot.now.timeIntervalSince($0.since) >= 10 && told[$0.key] != $0.since
        }
        for row in rows { told[row.key] = row.since; open.insert(row.key) }
        return rows
    }

    /// Announced earlier, and no longer waiting.
    mutating func settled(_ snapshot: Snapshot) -> [SessionKey] {
        let gone = open.subtracting(snapshot.sessions.filter { $0.state == .needsYou }.map(\.key))
        open.subtract(gone)
        return Array(gone)
    }
}

/// Tells you through the Mac's own notifications. Silent, and off until you turn it on.
@MainActor final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    private var news = News()
    private(set) var on = false
    var onOpen: (SessionKey) -> Void = { _ in }

    /// Asks macOS for permission the first time. Returns whether notifications can appear.
    func turn(on wanted: Bool) async -> Bool {
        guard wanted else { on = false; return false }
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        on = (try? await center.requestAuthorization(options: [.alert])) ?? false
        return on
    }

    func update(_ snapshot: Snapshot, looking: Bool) {
        let arrived = news.arrived(snapshot), settled = news.settled(snapshot)   // kept up to date while off, so turning it on starts fresh
        guard on else { return }
        let center = UNUserNotificationCenter.current()
        if !settled.isEmpty { center.removeDeliveredNotifications(withIdentifiers: settled.map(Self.name)) }
        guard !looking else { return }
        for row in arrived {
            let content = UNMutableNotificationContent()
            content.title = "\(row.toolName) needs you"
            content.body = row.title
            content.userInfo = ["tool": row.tool.rawValue, "id": row.id]
            center.add(UNNotificationRequest(identifier: Self.name(row.key), content: content, trigger: nil))
        }
    }

    private static func name(_ key: SessionKey) -> String { key.tool.rawValue + key.id }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let info = response.notification.request.content.userInfo
        guard let tool = (info["tool"] as? String).flatMap(Tool.init(rawValue:)), let id = info["id"] as? String else { return }
        await MainActor.run { onOpen(SessionKey(tool: tool, id: id)) }
    }
}
