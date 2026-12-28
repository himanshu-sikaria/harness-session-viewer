import Foundation

/// Reads the end of a log that is still being written, one JSON object per line.
public struct LogTail {
    /// No cursor: reads backwards in blocks until a whole block is older than `since`.
    /// With one: reads forwards from it. An unfinished last line is left for next time.
    /// `slim` cuts each row down as soon as it is parsed, since one row can hold megabytes of tool output.
    public static func rows(_ url: URL, from cursor: Int64?, since: Date, slim: Slim = { $0 }) throws -> (rows: [[String: Any]], cursor: Int64) {
        try rows(url, from: cursor, since: since, block: 1 << 20, slim: slim)
    }

    public typealias Slim = ([String: Any]) -> [String: Any]?

    static func rows(_ url: URL, from cursor: Int64?, since: Date, block: Int, slim: Slim = { $0 }) throws -> (rows: [[String: Any]], cursor: Int64) {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let size = Int64(try handle.seekToEnd())
        guard let cursor, cursor <= size else { return try backwards(handle, size: size, since: since, block: block, slim: slim) }
        try handle.seek(toOffset: UInt64(cursor))
        let data = try handle.read(upToCount: Int(size - cursor)) ?? Data()
        guard let end = data.lastIndex(of: newline) else { return ([], cursor) }
        return (parse(data[...end], slim: slim), cursor + Int64(end - data.startIndex) + 1)
    }

    @discardableResult
    private static func backwards(_ handle: FileHandle, size: Int64, since: Date, block: Int, slim: Slim = { $0 },
                                  onTime: (Date) -> Void = { _ in }) throws -> (rows: [[String: Any]], cursor: Int64) {
        var position = size
        var carry = Data()          // the end of a line whose start hasn't been read yet
        var blocks: [[[String: Any]]] = []
        var cursor: Int64?
        var reachedSince = false
        func step() throws {
            let start = max(0, position - Int64(block))
            try handle.seek(toOffset: UInt64(start))
            var data = try handle.read(upToCount: Int(position - start)) ?? Data()
            data.append(carry)
            position = start
            if cursor == nil {
                guard let end = data.lastIndex(of: newline) else { carry = data; return }
                cursor = start + Int64(end) + 1
                data = Data(data[...end])
            }
            var whole = data[...]
            if start > 0 {
                guard let first = data.firstIndex(of: newline) else { carry = data; return }
                carry = Data(data[...first])
                whole = data[(first + 1)...]
            }
            guard !whole.isEmpty else { return }
            var newest: Date?
            let kept = parse(whole) { row in
                if let at = time(row) {
                    newest = max(newest ?? at, at)
                    onTime(at)
                    if at < since { return nil }
                }
                return slim(row)
            }
            blocks.append(kept)
            if let newest, newest < since { reachedSince = true }
        }
        while position > 0, !reachedSince { try autoreleasepool { try step() } }
        return (blocks.reversed().flatMap { $0 }, cursor ?? 0)
    }

    private static let newline = UInt8(ascii: "\n")

    static func parse(_ data: Data, slim: Slim) -> [[String: Any]] {
        data.split(separator: newline).compactMap { line in
            autoreleasepool { (try? JSONSerialization.jsonObject(with: line) as? [String: Any]).flatMap(slim) }
        }
    }
}

func time(_ row: [String: Any]) -> Date? { (row["timestamp"] as? String).flatMap(parseTime) }

/// "2026-01-01T10:00:00.123Z". Hand-written because a day of logs holds tens of thousands of these.
func parseTime(_ text: String) -> Date? {
    let c = Array(text.utf8)
    guard c.count >= 20, c.last == UInt8(ascii: "Z") else { return nil }
    func number(_ from: Int, _ count: Int) -> Int? {
        var value = 0
        for i in from..<(from + count) {
            guard c[i] >= 48, c[i] <= 57 else { return nil }
            value = value * 10 + Int(c[i] - 48)
        }
        return value
    }
    guard let year = number(0, 4), let month = number(5, 2), let day = number(8, 2),
          let hour = number(11, 2), let minute = number(14, 2), let second = number(17, 2) else { return nil }
    // Days since 1970, counting years from March so a leap day comes last.
    let y = month > 2 ? year : year - 1
    let era = y / 400, yearOfEra = y - era * 400
    let dayOfYear = (153 * (month > 2 ? month - 3 : month + 9) + 2) / 5 + day - 1
    let days = era * 146_097 + yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear - 719_468
    var fraction = 0.0
    if c[19] == UInt8(ascii: "."), c.count > 21 {
        guard let digits = number(20, c.count - 21) else { return nil }
        fraction = Double(digits) / pow(10, Double(c.count - 21))
    }
    return Date(timeIntervalSince1970: Double(days * 86400 + hour * 3600 + minute * 60 + second) + fraction)
}

extension LogTail {
    /// When the last timed row was written.
    static func lastTime(_ url: URL) throws -> Date? {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let size = Int64(try handle.seekToEnd())
        var last: Date?
        try backwards(handle, size: size, since: .distantFuture, block: 1 << 16, onTime: { last = max(last ?? $0, $0) })
        return last
    }
}
