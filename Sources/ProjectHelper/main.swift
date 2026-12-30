// Loose Ends Projects: when a Claude project is open in the Claude app, writes down its address, title and links to its threads.
// It is an app of its own because macOS gives the Accessibility permission to one exact app. Any change here makes macOS ask again.
// It looks at the Claude app only, only while that is in front, reads no messages, controls nothing and sends nothing.
import AppKit
import ApplicationServices

struct Page: Encodable, Equatable { var allowed = true, url: String?, title: String?, links: [String] = [] }

let owner = "local.loose-ends", claude = "com.anthropic.claudefordesktop"
let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Loose Ends"), file = folder.appendingPathComponent("project.json")

func save(_ page: Page) {
    guard let data = try? JSONEncoder().encode(page) else { return }
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try? data.write(to: file, options: .atomic)
    try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
}
func runs(_ id: String) -> [NSRunningApplication] { NSRunningApplication.runningApplications(withBundleIdentifier: id) }

guard !runs(owner).isEmpty, runs(Bundle.main.bundleIdentifier ?? "").allSatisfy({ $0 == .current }) else { exit(0) }
guard AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": CommandLine.arguments.contains("ask")] as CFDictionary) else {
    save(Page(allowed: false)); exit(0)   // Loose Ends starts it again; a program only learns of a new permission when it starts
}

func get(_ element: AXUIElement, _ name: String) -> AnyObject? {
    var value: CFTypeRef?
    return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
}
func children(_ element: AXUIElement) -> [AXUIElement] { get(element, kAXChildrenAttribute) as? [AXUIElement] ?? [] }
func role(_ element: AXUIElement) -> String { get(element, kAXRoleAttribute) as? String ?? "" }
func address(_ element: AXUIElement) -> URL? { get(element, "AXURL") as? URL }

/// The app's own page: the first one from claude.ai, not one that is shown inside it.
func page(in element: AXUIElement, depth: Int = 0) -> AXUIElement? {
    let role = role(element)
    if role == "AXWebArea" { return address(element)?.host == "claude.ai" ? element : nil }
    guard depth < 25, role != "AXMenuBar" else { return nil }
    for child in children(element) { if let found = page(in: child, depth: depth + 1) { return found } }
    return nil
}
/// Links on claude.ai that lead to the project or to a session, and no text.
func links(in page: AXUIElement) -> [String] {
    var found: [String] = [], seen = 0
    func walk(_ element: AXUIElement) {
        guard seen < 8000 else { return }
        seen += 1
        let role = role(element)
        if role == "AXWebArea", seen > 1 { return }
        if role == "AXLink" {
            if let url = address(element), url.host == "claude.ai", case let text = url.absoluteString, text.contains("/project/chan_") || text.contains("session_01") || text.contains("cse_01"), !found.contains(text) { found.append(text) }
            return
        }
        children(element).forEach(walk)
    }
    walk(page)
    return found
}

var last = Page(), candidate = "", read = Date.distantPast, woken: pid_t = 0
func look() {
    guard !runs(owner).isEmpty else { exit(0) }
    guard let front = NSWorkspace.shared.frontmostApplication, front.bundleIdentifier == claude else { return }
    let app = AXUIElementCreateApplication(front.processIdentifier)
    AXUIElementSetMessagingTimeout(app, 1)
    guard let page = page(in: app) else {
        // An app made with Electron describes its page only once it is asked to.
        if woken != front.processIdentifier { woken = front.processIdentifier; AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue) }
        return
    }
    guard let url = address(page)?.absoluteString, url.contains("/project/chan_"), let title = get(page, kAXTitleAttribute) as? String else { candidate = ""; return }
    // The title follows the address with a delay, so both have to be the same twice in a row.
    defer { candidate = url + title }
    guard candidate == url + title, last.url != url || last.title != title || Date().timeIntervalSince(read) > 30 else { return }
    read = Date()
    let now = Page(url: url, title: title, links: links(in: page))
    if now != last { last = now; save(now) }
}

save(Page())
let timer = Timer(timeInterval: 2, repeats: true) { _ in look() }
timer.tolerance = 0.5
RunLoop.main.add(timer, forMode: .common)
RunLoop.main.run()
