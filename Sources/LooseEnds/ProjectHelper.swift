import AppKit
import LooseEndsCore

enum Finding { case off, notAllowed, on }

/// Seconds until the helper is started again if it isn't running. While it may not look, it stops by itself.
func helperWait(allowed: Bool?, sinceAsked: TimeInterval) -> TimeInterval {
    allowed != false ? 15 : sinceAsked < 600 ? 5 : 300
}

/// Claude's list of cloud sessions leaves projects out, so a small helper app reads the name, address and thread links of a project
/// when you open it in the Claude app. macOS ties the permission for that to the exact app, and this one hardly ever changes.
@MainActor final class ProjectHelper {
    private static let id = "local.loose-ends.projects"
    private let file: URL
    private var asked = Date.distantPast, started = Date.distantPast, timer: Timer?
    init(file: URL) { self.file = file }

    private var wanted: Bool { UserDefaults.standard.bool(forKey: "findProjects") && UserDefaults.standard.bool(forKey: "cloud") }
    private var running: [NSRunningApplication] { NSRunningApplication.runningApplications(withBundleIdentifier: Self.id) }
    var finding: Finding { !UserDefaults.standard.bool(forKey: "findProjects") ? .off : ProjectPages.allowed(file) == true ? .on : .notAllowed }

    /// The menu item: turns it on or off, or asks once more while macOS doesn't allow it.
    func press() {
        if finding == .notAllowed { return start(asking: true) }
        UserDefaults.standard.set(finding == .off, forKey: "findProjects")
        update()
    }
    func update() {
        timer?.invalidate(); timer = nil
        guard wanted else { return running.forEach { $0.forceTerminate() } }
        let first = !UserDefaults.standard.bool(forKey: "askedToFind")
        UserDefaults.standard.set(true, forKey: "askedToFind")
        start(asking: first)
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.check() } }
        timer?.tolerance = 2
    }
    private func check() {
        guard Date().timeIntervalSince(started) >= helperWait(allowed: ProjectPages.allowed(file), sinceAsked: Date().timeIntervalSince(asked)) - 1, running.isEmpty else { return }
        start(asking: false)
    }
    private func start(asking: Bool) {
        started = Date(); if asking { asked = started }
        let settings = NSWorkspace.OpenConfiguration()
        settings.activates = false; settings.addsToRecentItems = false; settings.arguments = asking ? ["ask"] : []
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/Loose Ends Projects.app"), configuration: settings)
    }
}
