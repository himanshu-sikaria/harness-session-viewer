import Foundation

/// One row of Claude Code's own list of cloud sessions.
public struct CloudSession: Equatable, Sendable {
    let id, title: String
    /// running, pending, requires_action, idle or failed. Any word but the first three counts as idle.
    var status: String
    let active: Bool
    /// "bridge" is a Remote Control session, which runs on someone's computer.
    let kind: String?
    var last: Date
    /// How its last turn ended, and what it asked for.
    var ending, asks: String?
    /// The Claude project it belongs to, and whether it is that project's own chat.
    var project: String? = nil
    var leads = false
    /// What it last did, in a few words.
    var detail: String? = nil
    var repository: String? = nil, branch: String? = nil, model: String? = nil
}

public struct CloudList: Sendable {
    var rows: [CloudSession]
    /// Nothing was left out for length.
    let whole: Bool
    /// Sessions asked for by id that no longer exist.
    var gone: Set<String> = []
    /// Sessions asked for by id that the list itself doesn't have.
    var lookedUp: Set<String> = []
}

public protocol CloudListing: AnyObject, Sendable {
    /// The list, and each of these sessions, which the list may leave out.
    func sessions(also ids: [String]) throws -> CloudList
    func stop()
}

extension CloudListing {
    func sessions() throws -> CloudList { try sessions(also: []) }
}

struct ClaudeProgramError: Error { let reason: String }

/// `claude` has its own sign-in, apart from the Claude app's. This won't pass by itself: someone has to sign in.
struct SignedOut: Error {
    let says = "Claude Code is signed out, so cloud sessions can't be read. To sign in, run claude auth login in Terminal"
}

/// Asks the `claude` program on this Mac for the account's cloud sessions. It uses its own sign-in, which this app never sees.
/// Only the list, and single rows of it, are asked for: no prompt is sent, and no session is started or saved.
/// Use it from one queue.
public final class ClaudeProgram: CloudListing, @unchecked Sendable {
    private let home: URL
    private let places: [URL]
    private let timeout, grace: TimeInterval
    private var process: Process?
    private var input: FileHandle?, output: FileHandle?
    private var unread = Data()
    private var asked = 0

    public convenience init(home: URL) {
        self.init(home: home, places: [".local/bin/claude", ".claude/local/claude"].map(home.appendingPathComponent)
                    + ["/opt/homebrew/bin/claude", "/usr/local/bin/claude"].map(URL.init(fileURLWithPath:)))
    }
    init(home: URL, places: [URL], timeout: TimeInterval = 20, grace: TimeInterval = 5) {
        self.home = home; self.places = places; self.timeout = timeout; self.grace = grace
    }
    deinit { stop() }
    var pid: Int32? { process?.processIdentifier }

    public func sessions(also ids: [String]) throws -> CloudList {
        do {
            let fresh = process?.isRunning != true || asked > 500   // a fresh one now and then, so an updated claude is picked up
            if fresh { try start() }
            var answer: [String: Any]
            do { answer = try ask("list_cloud_sessions") } catch let error as ClaudeProgramError where !fresh && error.reason == "stopped" {
                try start()   // it had stopped since the last look
                answer = try ask("list_cloud_sessions")
            }
            if answer["reason"] as? String == "not_signed_in" { throw SignedOut() }
            guard answer["status"] as? String == "ok", let rows = answer["sessions"] as? [[String: Any]] else {
                throw ClaudeProgramError(reason: "no list")
            }
            var list = CloudList(rows: rows.compactMap(Self.session), whole: answer["truncated"] as? Bool != true)
            for id in ids where !list.rows.contains(where: { $0.id == id }) {
                // One that can't be read now is left out, and the rest still counts.
                do { answer = try ask("get_cloud_session", about: id) } catch let error as ClaudeProgramError where error.reason == "refused" { continue }
                if let row = (answer["session"] as? [String: Any]).flatMap(Self.session) { list.rows.append(row); list.lookedUp.insert(row.id) }
                if answer["reason"] as? String == "not_found" { list.gone.insert(id) }
            }
            return list
        } catch {
            stop()
            throw error
        }
    }

    public func stop() {
        try? input?.close()   // it leaves by itself when its input ends
        process?.terminate()
        if let process { DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + grace) { if process.isRunning { kill(process.processIdentifier, SIGKILL) } } }
        process = nil; input = nil; output = nil
        unread = Data(); asked = 0
    }

    private func start() throws {
        stop()
        guard let program = places.first(where: { FileManager.default.isExecutableFile(atPath: $0.path) }) else {
            throw ClaudeProgramError(reason: "claude isn't installed")
        }
        let process = Process(), into = Pipe(), out = Pipe()
        process.executableURL = program
        process.arguments = ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
                             "--safe-mode", "--no-session-persistence", "--strict-mcp-config", "--tools", ""]
        let mine = ProcessInfo.processInfo.environment
        process.environment = ["HOME": home.path, "PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin", "DISABLE_AUTOUPDATER": "1"]
            .merging(["USER", "LOGNAME", "TMPDIR", "LANG", "SHELL"].compactMap { name in mine[name].map { (name, $0) } }) { $1 }
        process.currentDirectoryURL = FileManager.default.temporaryDirectory
        process.standardInput = into; process.standardOutput = out; process.standardError = FileHandle.nullDevice
        // Writing to a program that has just stopped should be an error, not the end of this app.
        _ = fcntl(into.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        try process.run()
        self.process = process
        input = into.fileHandleForWriting; output = out.fileHandleForReading
        _ = try ask("initialize")
    }

    private func ask(_ what: String, about session: String? = nil) throws -> [String: Any] {
        asked += 1
        let id = "loose-ends-\(asked)", until = Date().addingTimeInterval(timeout)
        let request = ["type": "control_request", "request_id": id, "request": ["subtype": what].merging(session.map { ["session_id": $0] } ?? [:]) { $1 }] as [String: Any]
        guard let input else { throw ClaudeProgramError(reason: "stopped") }
        let text = try JSONSerialization.data(withJSONObject: request, options: .sortedKeys) + Data("\n".utf8)
        do { try input.write(contentsOf: text) } catch { throw ClaudeProgramError(reason: "stopped") }
        while true {
            guard let message = try JSONSerialization.jsonObject(with: line(until: until), options: .fragmentsAllowed) as? [String: Any],
                  message["type"] as? String == "control_response", let response = message["response"] as? [String: Any],
                  response["request_id"] as? String == id else { continue }
            guard response["subtype"] as? String == "success" else { throw ClaudeProgramError(reason: "refused") }
            return response["response"] as? [String: Any] ?? [:]
        }
    }

    private func line(until: Date) throws -> Data {
        while true {
            if let end = unread.firstIndex(of: 10) {
                let line = Data(unread[unread.startIndex..<end])
                unread = Data(unread[unread.index(after: end)...])
                if line.isEmpty { continue }
                return line
            }
            let left = until.timeIntervalSinceNow
            guard left > 0, unread.count < 16_000_000, let descriptor = output?.fileDescriptor else { throw ClaudeProgramError(reason: "no answer") }
            var wait = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
            guard poll(&wait, 1, Int32(left * 1000) + 1) > 0 else { continue }
            var bytes = [UInt8](repeating: 0, count: 65536)
            let count = read(descriptor, &bytes, bytes.count)
            guard count > 0 else { throw ClaudeProgramError(reason: "stopped") }
            unread.append(contentsOf: bytes[0..<count])
        }
    }

    private static func session(_ row: [String: Any]) -> CloudSession? {
        guard let id = row["id"] as? String, !id.isEmpty, let last = (row["last_event_at"] as? String).flatMap(date) else { return nil }
        let summary = row["summary"] as? [String: Any], tags = row["tags"] as? [String] ?? [], made = "config:hearth-made-for-project:"
        return CloudSession(id: id, title: row["title"] as? String ?? "", status: row["status"] as? String ?? "",
                            active: row["lifecycle_status"] as? String != "archived" && row["status"] as? String != "archived",
                            kind: row["environment_kind"] as? String, last: last,
                            ending: summary?["status_category"] as? String,
                            asks: summary?["needs_action"] as? String ?? summary?["status_detail"] as? String,
                            project: tags.first { $0.hasPrefix(made) }.map { String($0.dropFirst(made.count)) }, leads: tags.contains("hearth-overview"),
                            detail: summary?["status_detail"] as? String, repository: (row["repository"] as? [String: Any])?["name"] as? String,
                            branch: row["current_branch"] as? String ?? row["branch"] as? String, model: row["model"] as? String)
    }

    private static func date(_ text: String) -> Date? {
        (try? Date(text, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true))) ?? (try? Date(text, strategy: .iso8601))
    }
}
