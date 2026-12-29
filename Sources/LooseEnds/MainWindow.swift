import AppKit

@MainActor final class MainWindow: NSObject, NSWindowDelegate {
    let page = Page("main.html")
    private let window: NSWindow
    var onVisible: (Bool) -> Void = { _ in }
    /// Told when the window comes to the front, and when it stops being there.
    var onFront: (Bool) -> Void = { _ in }
    private(set) var isVisible = false

    override init() {
        window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1280, height: 860), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        super.init()
        window.title = "Loose Ends"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        // The page's --cloth, for the moment before the page is drawn and while the window is resized.
        window.backgroundColor = NSColor(name: nil) { look in
            look.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor(red: 0.129, green: 0.118, blue: 0.141, alpha: 1) : NSColor(red: 0.937, green: 0.914, blue: 0.863, alpha: 1)
        }
        window.contentMinSize = CGSize(width: 560, height: 420)
        window.isReleasedWhenClosed = false
        window.collectionBehavior = .fullScreenPrimary
        window.contentView = page.view
        window.delegate = self
        window.center()
        window.setFrameAutosaveName("Main")
    }

    func show() {
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    var place: WindowPlace {
        guard window.isVisible, !NSApp.isHidden, !window.isMiniaturized else { return .closed }
        return window.isKeyWindow ? .front : .behind
    }

    func windowDidBecomeKey(_ notification: Notification) { onFront(true) }
    func windowDidResignKey(_ notification: Notification) { onFront(false) }

    func windowDidChangeOcclusionState(_ notification: Notification) {
        isVisible = window.occlusionState.contains(.visible)
        page.send("visible", isVisible ? "true" : "false")
        onVisible(isVisible)
    }
}
