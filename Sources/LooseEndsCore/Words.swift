import Foundation

/// "claude-opus-5-6" as people say it: Opus 5.6. Another maker's name stays as it is.
func modelName(_ id: String?) -> String? {
    guard let id, !id.isEmpty, !id.hasPrefix("<") else { return nil }
    let parts = id.prefix { $0 != "[" }.split(separator: "-")
    guard parts.first == "claude", let family = parts.dropFirst().first(where: { Int($0) == nil }) else { return id }
    let version = parts.filter { Int($0) != nil && $0.count < 3 }   // a longer number is a date
    return ([family.prefix(1).uppercased() + family.dropFirst()] + (version.isEmpty ? [] : [version.joined(separator: ".")])).joined(separator: " ")
}

/// The first line of a message that says something, without its Markdown.
func firstLine(_ text: String) -> String? {
    var inCode = false
    for line in text.split(whereSeparator: \.isNewline) {
        let bare = line.trimmingCharacters(in: .whitespaces)
        if bare.hasPrefix("```") { inCode.toggle(); continue }
        if inCode || bare.hasPrefix("|") { continue }
        let plain = bare.replacing(#/^(?:[#>*+-]+\s+)+/#, with: "").replacing(#/\[([^\]]+)\]\([^)]*\)/#) { $0.1 }
            .replacing("**", with: "").replacing("`", with: "").trimmingCharacters(in: .whitespaces)
        if plain.contains(where: { $0.isLetter || $0.isNumber }) { return String(plain.prefix(240)) }
    }
    return nil
}

/// A project's id as its address has it: the same number, in base 58, always 22 characters long.
func projectID(_ uuid: String) -> String? {
    guard let id = UUID(uuidString: uuid) else { return nil }
    let letters = Array("123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz")
    var number = withUnsafeBytes(of: id.uuid) { $0.map(Int.init) }, text: [Character] = []
    for _ in 0..<22 {
        var rest = 0
        for i in number.indices { (number[i], rest) = (rest * 256 + number[i]).quotientAndRemainder(dividingBy: 58) }
        text.append(letters[rest])
    }
    return "chan_01" + String(text.reversed())
}
