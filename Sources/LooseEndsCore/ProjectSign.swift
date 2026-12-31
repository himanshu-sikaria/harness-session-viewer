import Foundation

/// What the Claude app shows of its projects, as the helper wrote it down (Sources/ProjectHelper).
struct ProjectSigns: Equatable, Sendable {
    /// What the sidebar says beside each project's name. A project that isn't in sight is missing.
    var states: [String: String]
    /// The project whose page is open, and how many threads that lists under each heading. Nil while it doesn't list them.
    var open: String?, threads: [String: Int]?
    /// When all this was last seen.
    var at: Date
}

/// How a project is doing, going by what the Claude app shows of it.
/// The sidebar speaks for the project's chat only: it goes blank while threads still work. The project's page tells about these, but only while it is open.
struct ProjectSign: Equatable {
    enum Chat { case running, asks, news, quiet }
    enum Phase: Equatable {
        case working(since: Date), asks(since: Date), finished(at: Date)
        /// Its chat is done, and nobody knows about its threads.
        case answered(at: Date)
        /// It worked when it was last in sight.
        case lost(at: Date)
        /// It has something new, or nothing goes on, but nobody saw since when.
        case unread, idle, unknown
    }
    /// The helper writes every minute, so after this long the project is out of sight.
    private static let sight: TimeInterval = 5 * 60
    /// How long threads seen at work are taken to go on once their page is closed. They can end without any sign in the sidebar.
    private static let longest: TimeInterval = 15 * 60

    /// What its chat does, as far as the sidebar has said, and when it last did.
    private var chat: Chat?, seen: Date, label = ""
    /// When the chat last began a run or had something new, and when it was last seen running.
    private var stirred: Date?, ran: Date?
    private var threads: (groups: [String: Int], working: Int, at: Date)?
    private var since: Date?, ended: Date?

    static func == (a: Self, b: Self) -> Bool { a.chat == b.chat && a.label == b.label && a.since == b.since && a.ended == b.ended && a.threads?.groups == b.threads?.groups }

    /// Takes in what was seen at a moment. `label` is nil while the sidebar doesn't show the project, `threads` while its page isn't open.
    static func see(_ sign: inout ProjectSign?, label: String?, threads: [String: Int]?, at: Date) {
        let chat = label.flatMap(Chat.init)
        var new = sign ?? ProjectSign(seen: at)
        guard chat != nil || threads != nil, at >= new.seen else { return }
        let before = new, was = before.phase(at), inSight = at.timeIntervalSince(before.seen) <= sight
        if let chat {
            if chat == .running {
                if before.chat != .running || !inSight { new.stirred = at }
                new.ran = at
            }
            if chat == .news, before.chat == .quiet { new.stirred = at }
            new.chat = chat; new.seen = at; new.label = label ?? ""
        }
        if let threads { new.threads = (threads, threads["Working"] ?? 0, at) }
        let phase = new.phase(at)
        switch (phase, was) {
        case (.working, .working), (.asks, .asks), (.lost, _): break
        case (.working, _), (.asks, _): new.since = at; new.ended = nil
        case (_, .working), (_, .asks): new.ended = at
        case (_, .lost(let last)): new.ended = last
        default: if sign != nil, inSight, chat == .news, before.chat == .quiet { new.ended = at }   // a turn too short to be seen
        }
        sign = new
    }

    private init(seen: Date) { self.seen = seen }
    var lastSeen: Date { max(seen, threads?.at ?? seen) }

    /// Its threads in a few words, such as "2 working, 1 idle", unless its chat has stirred since they were seen.
    var summary: String? {
        guard let threads, threads.at >= stirred ?? .distantPast else {
            return label.wholeMatch(of: #/(\d+) threads? (.+)/#).map { "\($0.1) \($0.2)" }
        }
        let order = ["Waiting on you", "Working"]
        func rank(_ name: String) -> Int { order.firstIndex(of: name) ?? order.count }
        let parts = threads.groups.filter { $0.value > 0 }.sorted { (rank($0.key), $0.key) < (rank($1.key), $1.key) }.map { "\($0.value) \($0.key.lowercased())" }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }

    func phase(_ now: Date) -> Phase {
        if chat == .asks { return .asks(since: since ?? seen) }
        if chat == .running { return now.timeIntervalSince(seen) <= Self.sight ? .working(since: since ?? seen) : .lost(at: seen) }
        // Once the chat has stirred again, an older look at the threads no longer counts. That none works has to be seen after the chat was done, because it starts them.
        if let threads, threads.working > 0, threads.at >= stirred ?? .distantPast { return now.timeIntervalSince(threads.at) <= Self.longest ? .working(since: since ?? threads.at) : .lost(at: threads.at) }
        let none = threads.map { $0.working == 0 && $0.at >= ran ?? .distantPast } ?? false
        if let ended { return none ? .finished(at: ended) : .answered(at: ended) }
        return chat == .news ? .unread : none ? .idle : .unknown
    }
}

extension ProjectSign.Chat {
    /// Seen so far: Running, Unread messages and 1 thread waiting on you. The words for a question are a guess after those the app uses elsewhere.
    init?(_ label: String) {
        let label = label.lowercased()
        if label.isEmpty { self = .quiet }
        else if label.contains(#/\b(running|working)\b/#) { self = .running }
        else if label.contains(#/\bthreads? waiting\b/#) { self = .news }   // it may just be done and unread, which is no question
        else if label.contains(#/\b(needs|waiting|input|permission|approval|question)\b/#) { self = .asks }
        else if label.contains(#/\bunread\b/#) { self = .news }
        else { return nil }
    }
}
