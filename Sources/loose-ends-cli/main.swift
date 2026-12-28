import Foundation
import LooseEndsCore

// Prints to the screen only. Nothing here is saved.

let usage = """
    loose-ends-cli now               each session, its state and for how long
    loose-ends-cli waits --days 3    every red mark, numbered, with the end of its question
    loose-ends-cli counts --days 3   the same red marks as numbers only
    """

let arguments = Array(CommandLine.arguments.dropFirst())
let command = arguments.first ?? ""
let days = arguments.firstIndex(of: "--days").flatMap { arguments.dropFirst($0 + 1).first }.flatMap(Int.init) ?? 3
guard ["now", "waits", "counts"].contains(command), days > 0 else { print(usage); exit(command.isEmpty ? 0 : 64) }

let home = FileManager.default.homeDirectoryForCurrentUser
let now = Date()
// Whole days, so a wait keeps its number however late in the day you run this.
let since = command == "now" ? now.addingTimeInterval(-86400)
    : Calendar.current.date(byAdding: .day, value: -days, to: Calendar.current.startOfDay(for: now))!

struct Line { let info: SessionInfo; let timeline: Timeline; let asked: [Asked] }
var lines: [Line] = []
for reader in [ClaudeReader(home: home), CodexReader(home: home), AntigravityReader(home: home)] as [SessionReader] {
    do {
        let batch = try reader.read(since: since, cursors: [:], now: now)
        let events = Dictionary(grouping: batch.events, by: \.key)
        for info in batch.sessions {
            let line = timeline(events[info.key] ?? [], notNow: [], alive: batch.alive[info.key], now: now)
            if !line.spans.isEmpty { lines.append(Line(info: info, timeline: line, asked: batch.questions[info.key] ?? [])) }
        }
    } catch {
        print("Can't read \(reader.tool.name) right now")
    }
}

/// Titles and questions come from agents, so drop anything a terminal would act on.
func plain(_ text: String) -> String {
    String(String.UnicodeScalarView(text.unicodeScalars.map { CharacterSet.controlCharacters.contains($0) ? " " : $0 }))
}
func span(_ seconds: TimeInterval) -> String {
    let minutes = Int(seconds / 60)
    return minutes < 60 ? "\(minutes) min" : "\(minutes / 60) h \(minutes % 60) min"
}
func pad(_ text: String, _ width: Int) -> String { text.count >= width ? String(text.prefix(width)) : text + String(repeating: " ", count: width - text.count) }

let kinds: [AskKind: String] = [.question: "question", .plan: "plan", .permission: "permission", .endedWithQuestion: "final text", .box: "next-step box"]

if command == "now" {
    let names: [State: String] = [.needsYou: "Needs you", .working: "Working", .yourTurn: "Your turn", .closed: "Closed"]
    let order: [State] = [.needsYou, .working, .yourTurn, .closed]
    for state in order {
        for line in lines.filter({ $0.timeline.state == state }).sorted(by: { $0.timeline.since < $1.timeline.since }) {
            let helpers = line.timeline.helpers.filter { $0.end == nil }.count
            print(pad(names[state]!, 11), pad(span(now.timeIntervalSince(line.timeline.since)), 12), pad(line.info.key.tool.name, 12),
                  plain(line.info.title), helpers > 0 && state == .working ? "(\(helpers) helpers)" : "")
        }
    }
} else {
    struct Red { let line: Line; let span: Span; let end: Date }
    let reds = lines.flatMap { line in line.timeline.spans.filter { $0.state == .needsYou }.map { Red(line: line, span: $0, end: $0.end ?? now) } }
        .sorted { $0.span.start < $1.span.start }
    if command == "waits" {
        let format = DateFormatter()
        format.dateFormat = "EEE d MMM, h:mm a"
        for (i, red) in reds.enumerated() {
            let text = red.line.asked.last { $0.at == red.span.start }?.text ?? ""
            print("\(i + 1).", format.string(from: red.span.start), "|", red.line.info.key.tool.name, "|", kinds[red.span.ask ?? .question]!, "|",
                  red.span.end == nil ? "still waiting, \(span(red.end.timeIntervalSince(red.span.start)))" : "waited \(span(red.end.timeIntervalSince(red.span.start)))")
            print("   ", plain(red.line.info.title))
            print("   ", plain(String(text.suffix(120))), "\n")
        }
    }
    let groups = Dictionary(grouping: reds) { "\($0.line.info.key.tool.name), \(kinds[$0.span.ask ?? .question]!)" }
    for (name, group) in groups.sorted(by: { $0.key < $1.key }) {
        let waits = group.map { $0.end.timeIntervalSince($0.span.start) }.sorted()
        print(pad(name, 28), pad("\(group.count)", 5), "median \(span(waits[waits.count / 2])), over 15 min: \(waits.filter { $0 > 900 }.count)")
    }
    print("\(reds.count) red marks in \(lines.count) sessions")
}

