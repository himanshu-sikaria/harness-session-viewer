import AppKit
import LooseEndsCore

/// One line for each followed session, with its name so you can tell which to delete.
func followedText(_ ids: [String], _ names: [String: String]) -> String {
    ids.map { id in "\(id)  \(names[id] ?? "(not found)")\n" }.joined()
}

/// Claude's list of cloud sessions leaves projects out, so you say which ones to follow.
/// Returns the sessions to follow from now on, or nothing if you cancelled.
@MainActor func askWhatToFollow(_ ids: [String], _ names: [String: String]) -> [String]? {
    let question = "What are the Claude Code session IDs (they start with session_ or cse_) of this project conversation and of each of its threads?"
    let alert = NSAlert()
    alert.messageText = "Follow a Claude project"
    alert.informativeText = "Ask this in the project's chat, and paste the whole answer below:\n\n\(question)\n\nYou see one character for the project, not its threads. It works for as long as any thread listed here does, so add new threads the same way. To stop following one, delete its line."
    alert.addButton(withTitle: "Follow")
    alert.addButton(withTitle: "Cancel")
    alert.addButton(withTitle: "Copy the Question")

    let scroll = NSTextView.scrollableTextView(), text = scroll.documentView as! NSTextView
    scroll.frame = CGRect(x: 0, y: 0, width: 440, height: 130)
    scroll.borderType = .bezelBorder
    text.isRichText = false
    text.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
    text.string = followedText(ids, names)
    text.setSelectedRange(NSRange(location: (text.string as NSString).length, length: 0))
    alert.accessoryView = scroll
    alert.window.initialFirstResponder = text

    NSApp.activate()
    while true {
        switch alert.runModal() {
        case .alertFirstButtonReturn: return cloudSessionIDs(in: text.string)
        case .alertThirdButtonReturn:
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(question, forType: .string)
        default: return nil
        }
    }
}
