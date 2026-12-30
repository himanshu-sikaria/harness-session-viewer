import AppKit
import LooseEndsCore

let claudeApp = "com.anthropic.claudefordesktop"

enum Opening: Equatable {
    /// `otherwise` is for a Mac without the app that the link belongs to.
    case link(URL, otherwise: URL? = nil)
    case app(bundleID: String), terminal(pid: Int32?)
}

/// What Claude's own files say about where a session lives. Read when you click, never written.
struct ClaudeSessions {
    let home: URL

    func live(_ id: String) -> (desktopID: String?, pid: Int32?)? {
        for file in files(in: home.appendingPathComponent(".claude/sessions")) where file.pathExtension == "json" {
            guard let json = read(file), json["sessionId"] as? String == id else { continue }
            return (json["hostSessionId"] as? String, (json["pid"] as? NSNumber)?.int32Value)
        }
        return nil
    }

    /// The desktop app's own record, for a session whose process has stopped.
    func recorded(_ id: String) -> String? {
        let root = home.appendingPathComponent("Library/Application Support/Claude/claude-code-sessions")
        for file in files(in: root).flatMap(files).flatMap(files) where file.lastPathComponent.hasPrefix("local_") && file.pathExtension == "json" {
            if let json = read(file), json["cliSessionId"] as? String == id { return json["sessionId"] as? String }
        }
        return nil
    }

    private func files(in folder: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
    }
    private func read(_ file: URL) -> [String: Any]? {
        (try? Data(contentsOf: file)).flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
    }
}

func projectPage(_ id: String) -> Opening {
    .link(URL(string: "claude://code/project/\(id)")!, otherwise: URL(string: "https://claude.ai/code/project/\(id)")!)
}

func opening(for info: SessionInfo, project: String? = nil, claude: ClaudeSessions) -> Opening {
    // Anything else could add to the link, so such an id only brings the app forward.
    func safe(_ id: String) -> Bool { id.range(of: "^[A-Za-z0-9_-]+$", options: .regularExpression) != nil }
    let id = info.key.id
    switch info.key.tool {
    case .claude:
        let live = claude.live(id)
        if info.inTerminal { return .terminal(pid: live?.pid) }
        // Not claude://resume: that one imports a copy.
        if let desktop = live?.desktopID ?? claude.recorded(id), desktop.hasPrefix("local_"), safe(desktop) {
            return .link(URL(string: "claude://code/continue?session=\(desktop)")!)
        }
        return .app(bundleID: claudeApp)
    case .cloud:
        guard id.hasPrefix("session_"), safe(id) else { return .app(bundleID: claudeApp) }
        if let project, project.hasPrefix("chan_"), safe(project) {
            return projectPage(project)
        }
        return .link(URL(string: "claude://code/\(id)")!, otherwise: URL(string: "https://claude.ai/code/\(id)")!)
    case .codex:
        if info.inTerminal { return .terminal(pid: nil) }
        return safe(id) ? .link(URL(string: "codex://threads/\(id)")!) : .app(bundleID: "com.openai.codex")
    case .antigravity:
        return .app(bundleID: "com.google.antigravity")
    }
}

@MainActor func open(_ opening: Opening) {
    let workspace = NSWorkspace.shared
    func forward(_ url: URL?) {
        guard let url else { return NSSound.beep() }
        workspace.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }
    switch opening {
    case .link(let url, let otherwise):
        let known = otherwise == nil || workspace.urlForApplication(toOpen: url) != nil
        if !workspace.open(known ? url : otherwise!) { NSSound.beep() }
    case .app(let bundleID): forward(workspace.urlForApplication(withBundleIdentifier: bundleID))
    case .terminal(let pid):
        // The terminal is whichever app the session's process was started from.
        var next = pid
        for _ in 0..<12 {
            guard let id = next, id > 1 else { break }
            if let app = NSRunningApplication(processIdentifier: id), app.activationPolicy == .regular { return forward(app.bundleURL) }
            next = parent(of: id)
        }
        let known = ["com.googlecode.iterm2", "com.mitchellh.ghostty", "dev.warp.Warp-Stable", "net.kovidgoyal.kitty", "com.apple.Terminal", "com.microsoft.VSCode"]
        forward(known.lazy.compactMap { NSRunningApplication.runningApplications(withBundleIdentifier: $0).first?.bundleURL }.first)
    }
}

private func parent(of pid: Int32) -> Int32? {
    var info = proc_bsdinfo(), size = Int32(MemoryLayout<proc_bsdinfo>.size)
    size = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size)
    return size > 0 ? Int32(info.pbi_ppid) : nil
}
