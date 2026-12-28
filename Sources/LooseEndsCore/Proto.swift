import Foundation

public enum ProtoValue: Equatable { case int(UInt64), bytes(Data) }

/// Reads Protocol Buffers without knowing the message's shape. The format it is used on is
/// undocumented, so anything that doesn't fit gives nil, never a crash.
public enum Proto {
    /// Every field in order. One that holds bytes is listed as it is, then opened if it reads as a message.
    public static func fields(_ data: Data, maxDepth: Int) -> [(path: [Int], value: ProtoValue)]? {
        guard !data.isEmpty, maxDepth > 0 else { return nil }
        var found: [(path: [Int], value: ProtoValue)] = []
        var i = data.startIndex

        func number() -> UInt64? {
            var value: UInt64 = 0
            for shift in stride(from: UInt64(0), to: 70, by: 7) {
                guard i < data.endIndex else { return nil }
                let byte = data[i]
                i += 1
                value |= UInt64(byte & 127) << shift
                if byte < 128 { return value }
            }
            return nil
        }
        func take(_ count: UInt64) -> Data? {
            guard count <= UInt64(data.endIndex - i) else { return nil }
            defer { i += Int(count) }
            return data[i..<(i + Int(count))]
        }

        while i < data.endIndex {
            guard let tag = number(), tag >> 3 > 0, tag >> 3 < 1 << 29 else { return nil }
            let field = Int(tag >> 3)
            switch tag & 7 {
            case 0:
                guard let value = number() else { return nil }
                found.append(([field], .int(value)))
            case 1, 5:
                guard let bytes = take(tag & 7 == 1 ? 8 : 4) else { return nil }
                found.append(([field], .bytes(bytes)))
            case 2:
                guard let length = number(), let bytes = take(length) else { return nil }
                found.append(([field], .bytes(bytes)))
                for inner in fields(bytes, maxDepth: maxDepth - 1) ?? [] { found.append(([field] + inner.path, inner.value)) }
            default:
                return nil
            }
        }
        return found
    }
}

extension [(path: [Int], value: ProtoValue)] {
    func int(_ path: Int...) -> UInt64? {
        for field in self where field.path == path { if case .int(let value) = field.value { return value } }
        return nil
    }
    func text(_ path: Int...) -> String? {
        for field in self where field.path == path { if case .bytes(let data) = field.value { return String(data: data, encoding: .utf8) } }
        return nil
    }
}
