import AppKit

func catchesClick(at point: CGPoint, hits: [CGRect]) -> Bool { hits.contains { $0.contains(point) } }

func ledgeFrame(visible: CGRect) -> CGRect { CGRect(x: visible.minX, y: visible.minY, width: visible.width, height: 350) }

/// A point on the screen as the page counts it, from its top left. Nil when it's outside the strip.
func pagePoint(_ point: CGPoint, in frame: CGRect) -> CGPoint? {
    frame.contains(point) ? CGPoint(x: point.x - frame.minX, y: frame.maxY - point.y) : nil
}

/// Whether the strip is up. The main window shows the same sessions, so the strip steps aside while that is in front.
struct LedgeState {
    var on = false
    var windowInFront = false
    /// The shortcut has put everything away for now.
    var hidden = false
    var shows: Bool { on && !windowInFront && !hidden }
    /// Always changes what you see, so asking for it over the main window brings it up there too.
    mutating func toggle() {
        on = !shows
        windowInFront = false
        hidden = false
    }
}

enum WindowPlace { case closed, behind, front }

/// Control-Option-L: puts away the strip and the window, then brings back what was there.
struct HideAll {
    enum Act: Equatable { case hide, bringBack(WindowPlace) }
    private var was = WindowPlace.closed

    mutating func press(stripShows: Bool, window: WindowPlace) -> Act {
        if stripShows || window != .closed {
            was = window
            return .hide
        }
        defer { was = .closed }
        return .bringBack(was)
    }
}

private final class StripPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// The strip along the bottom of the screen. Clicks pass through it, except on a character or its card.
@MainActor final class LedgePanel {
    let page = Page("ledge.html", transparent: true)
    private let panel: NSPanel
    private var hits: [CGRect] = []
    private var monitors: [Any] = []
    private var observers: [NSObjectProtocol] = []
    private var lastSent = Date.distantPast
    private(set) var state = LedgeState()

    init() {
        panel = StripPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.title = "Ledge"
        panel.level = .floating
        // Every desktop, but not over a full-screen app.
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.canHide = false   // hiding the window with Command-H leaves the strip up
        panel.isReleasedWhenClosed = false
        panel.ignoresMouseEvents = true
        panel.contentView = page.view
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.fit() } },
            center.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: panel, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.tellVisible() } },
        ]
    }

    func change(_ edit: (inout LedgeState) -> Void) {
        let was = state.shows
        edit(&state)
        guard state.shows != was else { return }
        if state.shows {
            fit()
            panel.orderFrontRegardless()
            watchPointer()
        } else {
            panel.orderOut(nil)
            monitors.forEach(NSEvent.removeMonitor)
            monitors = []
        }
        tellVisible()
    }

    func setHits(_ rects: [CGRect]) {
        hits = rects
        if state.shows { pointerMoved() }
    }

    private func fit() {
        guard let screen = NSScreen.screens.first else { return }
        panel.setFrame(ledgeFrame(visible: screen.visibleFrame), display: true)
    }

    private func tellVisible() { page.send("visible", state.shows && panel.occlusionState.contains(.visible) ? "true" : "false") }

    /// Watching the pointer needs no permission, unlike watching keys.
    private func watchPointer() {
        guard monitors.isEmpty else { return }
        let events: NSEvent.EventTypeMask = .mouseMoved
        monitors = [
            NSEvent.addGlobalMonitorForEvents(matching: events) { [weak self] _ in MainActor.assumeIsolated { self?.pointerMoved() } },
            NSEvent.addLocalMonitorForEvents(matching: events) { [weak self] event in MainActor.assumeIsolated { self?.pointerMoved() }; return event },
        ].compactMap { $0 }
    }

    private func pointerMoved() {
        // While a button is down, a character may be on its way somewhere, or you're dragging something past it.
        guard NSEvent.pressedMouseButtons == 0 else { return }
        let point = pagePoint(NSEvent.mouseLocation, in: panel.frame), was = !panel.ignoresMouseEvents
        let over = point.map { catchesClick(at: $0, hits: hits) } ?? false
        if over != was { panel.ignoresMouseEvents = !over }
        guard over || was else { return }
        guard over != was || lastSent.timeIntervalSinceNow < -0.04 else { return }
        lastSent = Date()
        page.send("pointer", over ? "{\"x\":\(point!.x),\"y\":\(point!.y)}" : "null")
    }
}
