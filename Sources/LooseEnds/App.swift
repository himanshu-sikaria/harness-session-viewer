import AppKit
import LooseEndsCore

@main @MainActor final class App: NSObject, NSApplicationDelegate {
    private static let shared = App()
    static func main() {
        let app = NSApplication.shared
        app.delegate = shared
        app.run()
    }

    private let home = FileManager.default.homeDirectoryForCurrentUser
    private var feed: Feed?
    private var window: MainWindow!
    private var ledge: LedgePanel!
    private var bar: MenuBar!
    private var hotKey: HotKey!
    private var snapshot: Snapshot?
    private var hideAll = HideAll()

    func applicationDidFinishLaunching(_ notification: Notification) {
        // A second copy would draw a second strip and answer the same shortcut.
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "").filter { $0 != .current }
        if let other = others.first {
            other.activate()
            return NSApp.terminate(nil)
        }
        // At login only the strip and the menu bar appear. The window shows session names, so it waits to be asked for.
        let launch = NSAppleEventManager.shared().currentAppleEvent?.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue
        let atLogin = launch == OSType(keyAELaunchedAsLogInItem)
        let settings = UserDefaults.standard
        settings.register(defaults: ["ledge": true, "view": "threads"])
        NSApp.mainMenu = Self.menu()

        window = MainWindow()
        window.page.send("view", settings.string(forKey: "view") == "rooms" ? "\"rooms\"" : "\"threads\"")
        window.page.onMessage = { [weak self] in self?.handle($0) }
        window.onFront = { [weak self] front in self?.ledge.change { $0.windowInFront = front; if front { $0.hidden = false } } }
        window.onVisible = { [weak self] in if $0 { self?.sendWindow() } }
        ledge = LedgePanel()
        sendPlaces()
        ledge.page.onMessage = { [weak self] in self?.handle($0) }
        hotKey = HotKey { [weak self] in self?.toggleAll() }
        bar = MenuBar()
        bar.onOpen = { [weak self] in self?.open($0) }
        bar.onWindow = { [weak self] in self?.showWindow() }
        bar.onAll = { [weak self] in self?.toggleAll() }
        bar.anythingUp = { [weak self] in self.map { $0.ledge.state.shows || $0.window.place != .closed } ?? false }
        bar.onLedge = { [weak self] in self?.toggleLedge() }
        bar.ledgeShown = { [weak self] in self?.ledge.state.shows ?? false }
        bar.onReopen = { [weak self] in self?.feed?.collector.reopenAll() }
        bar.shortcutWorks = { [weak self] in self?.hotKey.works ?? false }
        ledge.change { $0.on = settings.bool(forKey: "ledge") }
        if !atLogin { window.show() }

        do {
            let folder = home.appendingPathComponent("Library/Application Support/Loose Ends")
            feed = try Feed(store: folder.appendingPathComponent("store.sqlite"), home: home)
            feed?.start { [weak self] in self?.show($0) }
        } catch {
            NSApp.presentError(error)
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        showWindow()
        return false
    }
    func applicationWillTerminate(_ notification: Notification) { feed?.collector.stop() }

    private func show(_ snapshot: Snapshot) {
        self.snapshot = snapshot
        bar.update(snapshot)
        if let json = try? snapshot.light.json() { ledge.page.send("snapshot", json) }
        if window.isVisible { sendWindow() }
    }
    private func sendWindow() {
        if let json = try? snapshot?.json() { window.page.send("snapshot", json) }
    }

    private func handle(_ message: PageMessage) {
        switch message {
        case .open(let key): open(key)
        case .notNow(let key): if known(key) != nil { feed?.collector.notNow(key) }
        // Closed as of what you were looking at, so a question that came in just now still shows.
        case .close(let key): if known(key) != nil, let seen = snapshot?.now { feed?.collector.close(key, at: seen) }
        case .place(let key, let x): if known(key) != nil { keepPlace(key, x) }
        case .view(let name): UserDefaults.standard.set(name, forKey: "view")
        case .hits(let rects): ledge.setHits(rects)
        case .ready: break
        }
    }
    /// Where you dragged each character. Sessions that are gone are dropped here.
    private func keepPlace(_ key: SessionKey, _ x: Double) {
        let here = Set((snapshot?.sessions ?? []).map { $0.tool.rawValue + $0.id })
        var places = (UserDefaults.standard.dictionary(forKey: "places") as? [String: Double] ?? [:]).filter { here.contains($0.key) }
        places[key.tool.rawValue + key.id] = x
        UserDefaults.standard.set(places, forKey: "places")
        sendPlaces()
    }
    private func sendPlaces() {
        let places = UserDefaults.standard.dictionary(forKey: "places") as? [String: Double] ?? [:]
        if let json = try? JSONEncoder().encode(places) { ledge.page.send("places", String(decoding: json, as: UTF8.self)) }
    }
    private func known(_ key: SessionKey) -> Row? { snapshot?.sessions.first { $0.key == key } }
    private func open(_ key: SessionKey) {
        guard let row = known(key) else { return }
        LooseEnds.open(opening(for: SessionInfo(key: key, title: row.title, folder: "", inTerminal: row.inTerminal), claude: ClaudeSessions(home: home)))
    }
    /// Coming to the front ends the hiding. macOS may not let the window come to the front, and then the strip is still needed.
    private func showWindow() {
        window.show()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [self] in
            if window.place != .closed { ledge.change { $0.hidden = false } }
        }
    }
    private func toggleAll() {
        switch hideAll.press(stripShows: ledge.state.shows, window: window.place) {
        case .hide:
            ledge.change { $0.hidden = true }
            // Hiding the app, not just the window, hands the keyboard back to the app you were in.
            if window.place != .closed { NSApp.hide(nil) }
        case .bringBack(.front):
            showWindow()
        case .bringBack(.behind):
            NSApp.unhideWithoutActivation()
            ledge.change { $0.hidden = false }
        case .bringBack(.closed):
            ledge.change { $0.hidden = false; $0.on = true }
            UserDefaults.standard.set(true, forKey: "ledge")
        }
    }
    private func toggleLedge() {
        ledge.change { $0.toggle() }
        UserDefaults.standard.set(ledge.state.on, forKey: "ledge")
    }

    private static func menu() -> NSMenu {
        let main = NSMenu()
        func add(_ title: String, _ items: [NSMenuItem]) {
            let holder = NSMenuItem(), menu = NSMenu(title: title)
            menu.items = items
            holder.submenu = menu
            main.addItem(holder)
        }
        add("Loose Ends", [NSMenuItem(title: "Hide Loose Ends", action: #selector(NSApplication.hide), keyEquivalent: "h"), .separator(),
                           NSMenuItem(title: "Quit Loose Ends", action: #selector(NSApplication.terminate), keyEquivalent: "q")])
        add("Edit", [NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")])
        add("Window", [NSMenuItem(title: "Minimize", action: #selector(NSWindow.performMiniaturize), keyEquivalent: "m"),
                       NSMenuItem(title: "Close", action: #selector(NSWindow.performClose), keyEquivalent: "w")])
        return main
    }
}
