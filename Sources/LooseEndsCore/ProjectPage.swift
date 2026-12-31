import Foundation

/// A Claude project someone has open in the Claude app.
public struct OpenProject: Equatable, Sendable {
    var id: String, name: String?, sessions: [String]
    /// When it was last seen open.
    var at = Date.distantPast
}

/// What the helper wrote down (Sources/ProjectHelper): whether macOS lets it look, and the address, title and links of the project that is open.
struct ProjectPage: Decodable {
    var allowed: Bool, url: String?, title: String?, links: [String]?

    var project: OpenProject? {
        guard let url, let match = url.wholeMatch(of: #/https://claude\.ai/(?:epitaxy|code)/project/(chan_[A-Za-z0-9]+)(?:[?#].*)?/#) else { return nil }
        let after = " - Claude Code", title = title ?? ""
        let name = title.hasSuffix(after) ? title.dropLast(after.count).trimmingCharacters(in: .whitespaces) : ""
        return OpenProject(id: String(match.1), name: name.isEmpty ? nil : name, sessions: cloudSessionIDs(in: ([url] + (links ?? [])).joined(separator: " ")))
    }
}

/// What the helper wrote down about the sidebar, and about the threads on the open project's page.
private struct ProjectList: Decodable { var states: [String: String], url: String?, groups: [String: Int]? }

/// Reads the helper's files. Use it from one queue.
public final class ProjectPages: @unchecked Sendable {
    private let file: URL
    private var last: Data?
    public init(file: URL) { self.file = file }

    /// The project that was opened since the last call.
    func next() -> OpenProject? {
        guard let data = try? Data(contentsOf: file), data != last else { return nil }
        last = data
        var project = (try? JSONDecoder().decode(ProjectPage.self, from: data))?.project
        project?.at = (try? FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date) ?? .now
        return project
    }
    /// What the Claude app showed of its projects when they were last in sight.
    func signs() -> ProjectSigns? {
        let list = file.deletingLastPathComponent().appendingPathComponent("projects.json")
        guard let data = try? Data(contentsOf: list), let found = try? JSONDecoder().decode(ProjectList.self, from: data),
              let at = try? FileManager.default.attributesOfItem(atPath: list.path)[.modificationDate] as? Date else { return nil }
        let open = ProjectPage(allowed: true, url: found.url, title: nil, links: nil).project?.id, groups = found.groups ?? [:]
        return ProjectSigns(states: found.states, open: open, threads: open == nil || groups.isEmpty ? nil : groups, at: at)
    }
    /// Whether macOS lets the helper look, as far as is known.
    public static func allowed(_ file: URL) -> Bool? {
        (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(ProjectPage.self, from: $0) }?.allowed
    }
}
