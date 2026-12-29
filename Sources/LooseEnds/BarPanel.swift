import AppKit

/// The list that drops down from the menu bar. Its page is made the first time you open it.
@MainActor final class BarPanel: NSObject, NSPopoverDelegate {
    private static let width: CGFloat = 420
    private let popover = NSPopover()
    private var page: Page?
    private var monitors: [Any] = []
    var onMessage: (PageMessage) -> Void = { _ in }
    /// Asked for just before it opens, so it never starts with old news.
    var snapshot: () -> String? = { nil }
    var isShown: Bool { popover.isShown }

    override init() {
        super.init()
        popover.behavior = .applicationDefined   // closing by itself would undo the click on the menu bar icon that closes it
        popover.delegate = self
        popover.contentSize = CGSize(width: Self.width, height: 300)
    }

    func toggle(under button: NSStatusBarButton) {
        guard !popover.isShown else { return close() }
        let page = page ?? make()
        if let json = snapshot() { page.send("snapshot", json) }
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        // Takes the keyboard without bringing the app's window forward.
        page.view.window?.makeKey()
        page.view.window?.makeFirstResponder(page.view)
        watch(button)
    }

    func close() { popover.close() }

    func update(_ json: String) { if popover.isShown { page?.send("snapshot", json) } }

    private func make() -> Page {
        let page = Page("panel.html", transparent: true), controller = NSViewController()
        controller.view = page.view
        popover.contentViewController = controller
        page.onMessage = { [weak self] message in
            if case .size(let height) = message { self?.fit(height) } else { self?.onMessage(message) }
        }
        self.page = page
        return page
    }

    private func fit(_ height: Double) {
        let most = (NSScreen.screens.first?.visibleFrame.height ?? 800) * 0.9
        popover.contentSize = CGSize(width: Self.width, height: min(height, most))
    }

    /// Escape and a click anywhere else close it.
    private func watch(_ button: NSStatusBarButton) {
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown]
        monitors = [
            NSEvent.addGlobalMonitorForEvents(matching: clicks) { [weak self] _ in MainActor.assumeIsolated { self?.close() } },
            NSEvent.addLocalMonitorForEvents(matching: clicks) { [weak self, weak button] event in
                MainActor.assumeIsolated {
                    if event.window !== self?.page?.view.window, event.window !== button?.window { self?.close() }
                }
                return event
            },
            NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard event.keyCode == 53 else { return event }
                MainActor.assumeIsolated { self?.close() }
                return nil
            },
        ].compactMap { $0 }
    }

    func popoverDidClose(_ notification: Notification) {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
    }
}
