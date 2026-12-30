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
    /// A click opens the list. A right click, or the list's own button, opens the menu.
    var onList: (NSStatusBarButton) -> Void = { _ in }
    var onWindow: () -> Void = {}
    var onLedge: () -> Void = {}
    var onAll: () -> Void = {}
    var anythingUp: () -> Bool = { false }
    var onReopen: () -> Void = {}
    var ledgeShown: () -> Bool = { false }
    var onCloud: () -> Void = {}
    var cloudShown: () -> Bool = { false }
    var finding: () -> Finding = { .off }, onFind: () -> Void = {}
    var onNotify: () -> Void = {}
    var notifies: () -> Bool = { false }
    var onJump: () -> Void = {}
    /// Shortcuts that another app took first.
    var taken: () -> [String] = { [] }
    private let menu = NSMenu()

    override init() {
        super.init()
        menu.delegate = self
        item.button?.imagePosition = .imageLeading
        item.button?.target = self
        item.button?.action = #selector(clicked)
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        show(nil)
    }

    var button: NSStatusBarButton? { item.button }

    @objc private func clicked(_ button: NSStatusBarButton) {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true { showMenu() } else { onList(button) }
    }

    func showMenu() {
        guard let button = item.button else { return }
        menu.popUp(positioning: nil, at: CGPoint(x: 0, y: button.bounds.maxY + 5), in: button)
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
        let taken = taken()
        func shortcut(_ item: NSMenuItem, _ letter: String) {
            guard !taken.contains(letter) else { return }
            item.keyEquivalent = letter.lowercased()
            item.keyEquivalentModifierMask = [.control, .option]
        }
        shortcut(add(menu, "Go to the Longest Wait", longestWaiting(snapshot) == nil ? nil : #selector(jump)), "J")
        if let hidden = snapshot?.hidden, hidden > 0 {
            add(menu, hidden == 1 ? "Bring Back 1 Closed Session" : "Bring Back \(hidden) Closed Sessions", #selector(reopen))
        }
        menu.addItem(.separator())
        shortcut(add(menu, anythingUp() ? "Hide Everything" : "Bring Everything Back", #selector(toggleAll)), "L")
        for letter in taken { add(menu, "Control-Option-\(letter) is taken by another app", nil) }
        add(menu, ledgeShown() ? "Hide Ledge" : "Show Ledge", #selector(toggleLedge))
        add(menu, "Open Window", #selector(openWindow))
        menu.addItem(.separator())
        let notify = add(menu, "Notify When One Needs Me", #selector(toggleNotify))
        notify.state = notifies() ? .on : .off
        notify.toolTip = "A silent notification with the session's name, ten seconds after it starts to wait."
        let cloud = add(menu, "Show Cloud Sessions", #selector(toggleCloud))
        cloud.state = cloudShown() ? .on : .off
        cloud.toolTip = "Asks Claude Code on this Mac for your cloud sessions. It goes online to get them."
        let finding = finding(), find = add(menu, finding == .notAllowed ? "Allow Finding Claude Projects…" : "Find Claude Projects", cloudShown() ? #selector(toggleFind) : nil)
        find.state = finding == .on ? .on : .off
        find.toolTip = cloudShown() ? "Takes a project's name and threads from its page when you open it in the Claude app. macOS asks you to allow this once." : "Show cloud sessions first."
        add(menu, "Open at Login", #selector(toggleLogin)).state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(NSMenuItem(title: "Quit Loose Ends", action: #selector(NSApplication.terminate), keyEquivalent: "q"))
    }

    @discardableResult private func add(_ menu: NSMenu, _ title: some StringProtocol, _ action: Selector?) -> NSMenuItem {
        let item = NSMenuItem(title: String(title), action: action, keyEquivalent: "")
        item.target = self
        menu.addItem(item)
        return item
    }

    @objc private func jump() { onJump() }
    @objc private func toggleNotify() { onNotify() }
    @objc private func reopen() { onReopen() }
    @objc private func toggleAll() { onAll() }
    @objc private func toggleLedge() { onLedge() }
    @objc private func toggleCloud() { onCloud() }
    @objc private func toggleFind() { onFind() }
    @objc private func openWindow() { onWindow() }
    @objc private func toggleLogin() {
        let service = SMAppService.mainApp
        do { if service.status == .enabled { try service.unregister() } else { try service.register() } } catch { NSApp.presentError(error) }
    }
}
