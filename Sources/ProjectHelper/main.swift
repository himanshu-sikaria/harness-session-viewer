// Loose Ends Projects: writes down what the Claude app shows of its projects.
// - While a project is open in front of you: its address, its title and the links to its threads.
// - While the Claude app runs: the word its sidebar has beside the projects you have opened, such as "Running",
//   and how many threads the open project's page lists under each heading, such as "Working".
// It is an app of its own because macOS gives the Accessibility permission to one exact app. Any change here makes macOS ask again.
// It looks at the Claude app only, keeps no messages, controls nothing and sends nothing.
import AppKit
import ApplicationServices

struct Page: Encodable, Equatable { var allowed = true, url: String?, title: String?, links: [String] = [] }
struct List: Encodable, Equatable { var states: [String: String] = [:], url: String?, groups: [String: Int] = [:] }

let owner = "local.loose-ends", claude = "com.anthropic.claudefordesktop"
let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Loose Ends"), file = folder.appendingPathComponent("project.json"), listFile = folder.appendingPathComponent("projects.json")

func save(_ what: some Encodable, to file: URL = file) {
    guard let data = try? JSONEncoder().encode(what) else { return }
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
func kind(_ element: AXUIElement) -> String { get(element, kAXRoleAttribute) as? String ?? "" }
func address(_ element: AXUIElement) -> URL? { get(element, "AXURL") as? URL }

/// The app's own page: the first one from claude.ai, not one that is shown inside it.
func page(in element: AXUIElement, depth: Int = 0) -> AXUIElement? {
    let role = kind(element)
    if role == "AXWebArea" { return address(element)?.host == "claude.ai" ? element : nil }
    guard depth < 25, role != "AXMenuBar" else { return nil }
    for child in children(element) { if let found = page(in: child, depth: depth + 1) { return found } }
    return nil
}
/// The app's pages. An app lists only its windows on the desktop you are looking at, but it names its main window wherever that is.
func pages(of app: AXUIElement) -> [AXUIElement] {
    var found: [AXUIElement] = page(in: app).map { [$0] } ?? []
    if let main = get(app, kAXMainWindowAttribute), CFGetTypeID(main) == AXUIElementGetTypeID(), let other = page(in: main as! AXUIElement), !found.contains(where: { CFEqual($0, other) }) { found.append(other) }
    return found
}
/// Links on claude.ai that lead to the project or to a session, and no text.
func links(in page: AXUIElement) -> [String] {
    var found: [String] = [], seen = 0
    func walk(_ element: AXUIElement) {
        guard seen < 8000 else { return }
        seen += 1
        let role = kind(element)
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

/// What the sidebar says beside each of the projects in `names`, and the thread groups on the open project's page. Nil if none of it is in sight.
func list(in page: AXUIElement, names: Set<String>) -> List? {
    var found = List(), seen = 0
    if let url = address(page)?.absoluteString, url.contains("/project/chan_") { found.url = url }
    func walk(_ element: AXUIElement) {
        guard seen < 8000 else { return }
        seen += 1
        let role = kind(element)
        switch role {
        case "AXWebArea" where seen > 1, "AXLink", "AXStaticText", "AXTextArea": return
        case "AXButton":
            // Projects are buttons in the sidebar, sessions are links. Its label is the name, and then the state if there is one.
            guard (get(element, "AXDOMClassList") as? [String])?.contains("sb-row-main") == true, let label = get(element, kAXTitleAttribute) as? String else { return }
            let name = names.contains(label) ? label : names.filter { label.hasPrefix($0 + ", ") }.max { $0.count < $1.count }
            if let name, found.states[name] ?? "" == "" { found.states[name] = String(label.dropFirst(name.count + 2)) }
        case "AXHeading" where found.url != nil:
            // A group's heading is a button to fold it. One in a message isn't, so that is passed over unread.
            guard children(element).contains(where: { kind($0) == "AXButton" }), let label = get(element, kAXTitleAttribute) as? String,
                  let match = label.wholeMatch(of: #/(\p{L}[\p{L} ]{0,23}) · (\d{1,4})/#) else { return }
            found.groups[String(match.1)] = Int(match.2)
        default: children(element).forEach(walk)
        }
    }
    walk(page)
    return found.states.isEmpty && found.groups.isEmpty ? nil : found
}

var last = Page(), candidate = "", read = Date.distantPast, woken: pid_t = 0
var lastList = List(), listed = Date.distantPast, ticks = 0
func look() {
    guard !runs(owner).isEmpty else { exit(0) }
    guard let running = runs(claude).first else { return }
    let front = NSWorkspace.shared.frontmostApplication?.processIdentifier == running.processIdentifier
    ticks += 1
    guard front || ticks % 3 == 0 else { return }
    let app = AXUIElementCreateApplication(running.processIdentifier)
    AXUIElementSetMessagingTimeout(app, 1)
    let pages = pages(of: app)
    guard let page = pages.first else {
        // An app made with Electron describes its page only once it is asked to.
        if woken != running.processIdentifier { woken = running.processIdentifier; AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue) }
        return
    }
    if ticks % 3 == 0 {
        // Loose Ends keeps the names of the projects you have opened in its settings.
        let names = (UserDefaults(suiteName: owner)?.dictionary(forKey: "projects") as? [String: String] ?? [:]).values.filter { !$0.isEmpty }
        // Written once a minute even if nothing changed, so Loose Ends knows that it is still so.
        var seen: List?
        for page in pages where seen == nil { seen = list(in: page, names: Set(names)) }
        if let now = seen, now != lastList || Date().timeIntervalSince(listed) > 60 { lastList = now; listed = Date(); save(now, to: listFile) }
    }
    guard front else { return }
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
