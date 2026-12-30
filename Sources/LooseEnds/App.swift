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
    private var hideKey: HotKey!
    private var jumpKey: HotKey!
    private let panel = BarPanel()
    private let notifier = Notifier()
    private var helper: ProjectHelper!
    private var snapshot: Snapshot?
    private var hideAll = HideAll()
    private var jumps = Jumps()
    private var view = "list"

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
        settings.register(defaults: ["ledge": true, "view": "list", "cloud": false, "notify": false, "findProjects": false])
        NSApp.mainMenu = Self.menu()

        window = MainWindow()
        if let saved = settings.string(forKey: "view"), ["rooms", "threads"].contains(saved) { view = saved }
        window.page.send("view", "\"\(view)\"")
        window.page.onMessage = { [weak self] in self?.handle($0) }
        window.onFront = { [weak self] front in self?.ledge.change { $0.windowInFront = front; if front { $0.hidden = false } } }
        window.onVisible = { [weak self] in if $0 { self?.sendWindow() } }
        ledge = LedgePanel()
        sendPlaces()
        ledge.page.onMessage = { [weak self] in self?.handle($0) }
        hideKey = HotKey(.hideAll) { [weak self] in self?.toggleAll() }
        jumpKey = HotKey(.jump) { [weak self] in self?.jump() }
        panel.onMessage = { [weak self] in self?.handle($0) }
        panel.snapshot = { [weak self] in try? self?.snapshot?.light.json() }
        notifier.onOpen = { [weak self] in self?.open($0) }
        bar = MenuBar()
        bar.onList = { [weak self] in self?.panel.toggle(under: $0) }
        bar.onJump = { [weak self] in self?.jump() }
        bar.notifies = { [weak self] in self?.notifier.on ?? false }
        bar.onNotify = { [weak self] in self.map { $0.notify(!$0.notifier.on, asked: true) } }
        bar.onWindow = { [weak self] in self?.showWindow() }
        bar.onAll = { [weak self] in self?.toggleAll() }
        bar.anythingUp = { [weak self] in self.map { $0.ledge.state.shows || $0.window.place != .closed } ?? false }
        bar.onLedge = { [weak self] in self?.toggleLedge() }
        bar.ledgeShown = { [weak self] in self?.ledge.state.shows ?? false }
        bar.onReopen = { [weak self] in self?.feed?.collector.reopenAll() }
        bar.cloudShown = { UserDefaults.standard.bool(forKey: "cloud") }
        bar.onCloud = { [weak self] in
            let on = !UserDefaults.standard.bool(forKey: "cloud")
            UserDefaults.standard.set(on, forKey: "cloud")
            self?.feed?.show(cloud: on)
            self?.helper.update()
        }
        bar.finding = { [weak self] in self?.helper.finding ?? .off }
        bar.onFind = { [weak self] in self?.helper.press() }
        bar.taken = { [weak self] in [("J", self?.jumpKey), ("L", self?.hideKey)].filter { $0.1?.works == false }.map(\.0) }
        if settings.bool(forKey: "notify") { notify(true, asked: false) }
        ledge.change { $0.on = settings.bool(forKey: "ledge") }
        if !atLogin { window.show() }

        let folder = home.appendingPathComponent("Library/Application Support/Loose Ends"), page = folder.appendingPathComponent("project.json")
        helper = ProjectHelper(file: page)
        do {
            feed = try Feed(store: folder.appendingPathComponent("store.sqlite"), home: home, cloud: settings.bool(forKey: "cloud"),
                            pages: page,
                            followed: settings.stringArray(forKey: "followed") ?? [], projects: settings.dictionary(forKey: "projects") as? [String: String] ?? [:],
                            onFollowed: { UserDefaults.standard.set($0, forKey: "followed") }, onProjects: { UserDefaults.standard.set($0, forKey: "projects") })
            feed?.start { [weak self] in self?.show($0) }
            helper.update()
            feed?.claude(inFront: NSWorkspace.shared.frontmostApplication?.bundleIdentifier == claudeApp)
            NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication, isClaude = app?.bundleIdentifier == claudeApp
                MainActor.assumeIsolated { self?.feed?.claude(inFront: isClaude) }
            }
        } catch {
            NSApp.presentError(error)
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        showWindow()
        return false
    }
    func applicationWillTerminate(_ notification: Notification) { feed?.stop() }

    private func show(_ snapshot: Snapshot) {
        self.snapshot = snapshot
        bar.update(snapshot)
        feed?.cloud(waits: cloudWaits(snapshot))
        if let json = try? snapshot.light.json() { ledge.page.send("snapshot", json); panel.update(json) }
        notifier.update(snapshot, looking: window.place == .front || panel.isShown)
        if window.isVisible { sendWindow() }
    }
    private func sendWindow() {
        // Only Threads draws the history.
        if let json = try? (view == "threads" ? snapshot : snapshot?.light)?.json() { window.page.send("snapshot", json) }
    }

    private func handle(_ message: PageMessage) {
        switch message {
        case .open(let key): panel.close(); open(key)
        case .notNow(let key): if known(key) != nil { feed?.collector.notNow(key) }
        // Closed as of what you were looking at, so a question that came in just now still shows.
        case .close(let key): if known(key) != nil, let seen = snapshot?.now { feed?.collector.close(key, at: seen) }
        case .place(let key, let x): if known(key) != nil { keepPlace(key, x) }
        case .view(let name):
            view = name
            UserDefaults.standard.set(name, forKey: "view")
            sendWindow()
        case .hits(let rects): ledge.setHits(rects)
        case .reopen: feed?.collector.reopenAll()
        case .window: panel.close(); showWindow()
        case .menu: panel.close(); bar.showMenu()
        case .ready, .size: break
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
        let info = SessionInfo(key: key, title: row.title, folder: "", inTerminal: row.inTerminal), project = row.project, sessions = ClaudeSessions(home: home)
        // Finding where a stopped session lives can mean reading many files, so not on the main thread.
        Task {
            let place = await Task.detached(priority: .userInitiated) { opening(for: info, project: project, claude: sessions) }.value
            LooseEnds.open(place)
        }
    }
    /// With nobody waiting there is nowhere to go, so the list opens instead.
    private func jump() {
        if let key = jumps.next(snapshot) { panel.close(); open(key) } else if let button = bar.button { panel.toggle(under: button) }
    }
    private func notify(_ on: Bool, asked: Bool) {
        Task {
            let works = await notifier.turn(on: on)
            if asked { UserDefaults.standard.set(works, forKey: "notify") }
            guard asked, on, !works else { return }
            let alert = NSAlert()
            alert.messageText = "macOS doesn't let Loose Ends show notifications"
            alert.informativeText = "Turn them on in System Settings, under Notifications, and choose this again."
            alert.runModal()
        }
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
        add("Edit", [NSMenuItem(title: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x"),
                     NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c"),
                     NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v"),
                     NSMenuItem(title: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")])
        add("Window", [NSMenuItem(title: "Minimize", action: #selector(NSWindow.performMiniaturize), keyEquivalent: "m"),
                       NSMenuItem(title: "Close", action: #selector(NSWindow.performClose), keyEquivalent: "w")])
        return main
    }
}
