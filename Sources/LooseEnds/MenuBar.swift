import AppKit
import LooseEndsCore
import ServiceManagement

/// Shown all day, so it carries counts and minutes, never a session's name.
func barText(_ snapshot: Snapshot) -> String {
    let waiting = snapshot.sessions.filter { $0.state == .needsYou }
    if let longest = waiting.map(\.since).min() {
        return "\(countWord(waiting.count)) \(waiting.count == 1 ? "needs" : "need") you, \(minutesText(snapshot.now.timeIntervalSince(longest)))"
    }
    let working = snapshot.sessions.filter { $0.state == .working }.count
    return working == 0 ? "" : "\(working) working"
}

@MainActor final class MenuBar: NSObject, NSMenuDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private var snapshot: Snapshot?
    var onOpen: (SessionKey) -> Void = { _ in }
    var onWindow: () -> Void = {}
    var onLedge: () -> Void = {}
    var onAll: () -> Void = {}
    var anythingUp: () -> Bool = { false }
    var onReopen: () -> Void = {}
    var ledgeShown: () -> Bool = { false }
    var shortcutWorks: () -> Bool = { true }

    override init() {
        super.init()
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        item.button?.imagePosition = .imageLeading
        show(nil)
    }

    func update(_ snapshot: Snapshot) {
        self.snapshot = snapshot
        show(snapshot)
    }

    private func show(_ snapshot: Snapshot?) {
        let text = snapshot.map(barText) ?? "", waits = snapshot?.sessions.contains { $0.state == .needsYou } ?? false
        guard let button = item.button, button.title != text || button.image == nil || (button.tag == 1) != waits else { return }
        button.tag = waits ? 1 : 0
        button.title = text
        let name = waits ? "exclamationmark.bubble.fill" : "point.topleft.down.to.point.bottomright.curvepath"
        var image = NSImage(systemSymbolName: name, accessibilityDescription: "Loose Ends")
        if waits { image = image?.withSymbolConfiguration(.init(paletteColors: [.systemRed])) }
        image?.isTemplate = !waits
        button.image = image
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let rows = snapshot?.sessions.filter { $0.state != .closed } ?? []
        for row in rows {
            let entry = add(menu, row.title.count > 48 ? row.title.prefix(47) + "…" : row.title, #selector(openSession))
            entry.representedObject = row.key
            let detail = "\(row.toolName). \(row.status)"
            if #available(macOS 14.4, *) { entry.subtitle = detail } else { entry.toolTip = detail }
        }
        if rows.isEmpty { add(menu, "No open sessions", nil) }
        if let hidden = snapshot?.hidden, hidden > 0 {
            add(menu, hidden == 1 ? "Bring Back 1 Closed Session" : "Bring Back \(hidden) Closed Sessions", #selector(reopen))
        }
        for problem in snapshot?.problems ?? [] { add(menu, problem, nil) }
        menu.addItem(.separator())
        let all = add(menu, anythingUp() ? "Hide Everything" : "Bring Everything Back", #selector(toggleAll))
        if shortcutWorks() {
            all.keyEquivalent = "l"
            all.keyEquivalentModifierMask = [.control, .option]
        } else {
            add(menu, "Control-Option-L is taken by another app", nil)
        }
        add(menu, ledgeShown() ? "Hide Ledge" : "Show Ledge", #selector(toggleLedge))
        add(menu, "Open Window", #selector(openWindow))
        menu.addItem(.separator())
        add(menu, "Open at Login", #selector(toggleLogin)).state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(NSMenuItem(title: "Quit Loose Ends", action: #selector(NSApplication.terminate), keyEquivalent: "q"))
    }

    @discardableResult private func add(_ menu: NSMenu, _ title: some StringProtocol, _ action: Selector?) -> NSMenuItem {
        let item = NSMenuItem(title: String(title), action: action, keyEquivalent: "")
        item.target = self
        menu.addItem(item)
        return item
    }

    @objc private func openSession(_ sender: NSMenuItem) { if let key = sender.representedObject as? SessionKey { onOpen(key) } }
    @objc private func reopen() { onReopen() }
    @objc private func toggleAll() { onAll() }
    @objc private func toggleLedge() { onLedge() }
    @objc private func openWindow() { onWindow() }
    @objc private func toggleLogin() {
        let service = SMAppService.mainApp
        do { if service.status == .enabled { try service.unregister() } else { try service.register() } } catch { NSApp.presentError(error) }
    }
}
