import Foundation

/// The Claude app's own log names a cloud session when you open it there. Claude's list leaves projects out,
/// so this is how a new one is noticed. Only the ids are taken from it. Use it from one queue.
final class ClaudeAppLog: @unchecked Sendable {
    private let file: URL
    private var cursor: UInt64 = 0
    private let format: DateFormatter

    init(home: URL) {
        file = home.appendingPathComponent("Library/Logs/Claude/main.log")
        format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX"); format.dateFormat = "yyyy-MM-dd HH:mm:ss"
    }

    /// The sessions named since the last call and not before `since`, the latest one last.
    func sessions(since: Date) -> [String] {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return [] }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd() else { return [] }
        if size < cursor { cursor = 0 }   // the app began a new log
        guard size > cursor, (try? handle.seek(toOffset: cursor)) != nil, let data = try? handle.read(upToCount: Int(size - cursor)),
              let end = data.lastIndex(of: Self.newline) else { return [] }
        cursor += UInt64(end + 1)

        let first = format.string(from: since)   // written the same way, so earlier also means smaller
        var ids: [String] = []
        var place = data.startIndex
        while let hit = data.range(of: Self.mark, in: place..<end) {
            let start = data[..<hit.lowerBound].lastIndex(of: Self.newline).map { $0 + 1 } ?? data.startIndex
            place = data[hit.upperBound...].firstIndex(of: Self.newline) ?? end
            let line = String(decoding: data[start..<place], as: UTF8.self)
            guard line.first?.isNumber == true, line.prefix(first.count) >= first else { continue }
            for id in cloudSessionIDs(in: line) { ids.removeAll { $0 == id }; ids.append(id) }
        }
        return ids
    }

    private static let newline = UInt8(ascii: "\n")
    /// How every id of a cloud session goes on, whether it is written as session_… or cse_….
    private static let mark = Data("_01".utf8)
}
