import LooseEndsCore
import WebKit

/// The only things a page can ask for.
enum PageMessage: Equatable {
    case ready, open(SessionKey), notNow(SessionKey), close(SessionKey), place(SessionKey, Double), view(String), hits([CGRect])
    /// From the list and the menu bar's panel.
    case reopen, window, menu, size(Double)

    init?(_ body: Any) {
        guard let body = body as? [String: Any], let type = body["type"] as? String else { return nil }
        var key: SessionKey? {
            guard let tool = (body["tool"] as? String).flatMap(Tool.init(rawValue:)), let id = body["id"] as? String else { return nil }
            return SessionKey(tool: tool, id: id)
        }
        switch type {
        case "ready": self = .ready
        case "reopen": self = .reopen
        case "window": self = .window
        case "menu": self = .menu
        case "size": guard let h = (body["h"] as? NSNumber)?.doubleValue, (1...20_000).contains(h) else { return nil }; self = .size(h)
        case "open": guard let key else { return nil }; self = .open(key)
        case "notNow": guard let key else { return nil }; self = .notNow(key)
        case "close": guard let key else { return nil }; self = .close(key)
        case "place": guard let key, let x = (body["x"] as? NSNumber)?.doubleValue, (0...1).contains(x) else { return nil }; self = .place(key, x)
        case "view": guard let name = body["name"] as? String, ["list", "threads", "rooms"].contains(name) else { return nil }; self = .view(name)
        case "hits":
            guard let rects = body["rects"] as? [[String: Any]] else { return nil }
            self = .hits(rects.compactMap { r in
                let n = ["x", "y", "w", "h"].compactMap { (r[$0] as? NSNumber)?.doubleValue }
                return n.count == 4 ? CGRect(x: n[0], y: n[1], width: n[2], height: n[3]) : nil
            })
        default: return nil
        }
    }
}

private let pageTypes = ["html": "text/html", "js": "text/javascript", "css": "text/css"]

/// A page's file, only ever one directly inside the app's Web folder.
func pageFile(_ url: URL, in web: URL) -> URL? {
    let parts = url.pathComponents.filter { $0 != "/" }
    guard parts.count == 1, let name = parts.first, !name.contains(".."), pageTypes[(name as NSString).pathExtension] != nil else { return nil }
    return web.appendingPathComponent(name)
}

private final class PageFiles: NSObject, WKURLSchemeHandler {
    let web = Bundle.main.resourceURL!.appendingPathComponent("Web")
    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let url = task.request.url, let file = pageFile(url, in: web), let data = try? Data(contentsOf: file) else {
            return task.didFailWithError(URLError(.fileDoesNotExist))
        }
        let headers = ["Content-Type": pageTypes[file.pathExtension]! + "; charset=utf-8", "Content-Security-Policy": "default-src 'self'; object-src 'none'; base-uri 'none'"]
        task.didReceive(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: headers)!)
        task.didReceive(data)
        task.didFinish()
    }
    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}
}

/// Takes the first click even when the app isn't in front.
final class PageView: WKWebView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// One web view showing one of the app's own pages, with a narrow way in and out.
@MainActor final class Page: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
    let view: PageView
    var onMessage: (PageMessage) -> Void = { _ in }
    private let address: URL
    private var latest: [String: String] = [:]
    private var ready = false

    init(_ name: String, transparent: Bool = false) {
        address = URL(string: "looseends://app/\(name)")!
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.preferences.tabFocusesLinks = true   // Tab reaches every button
        configuration.setURLSchemeHandler(PageFiles(), forURLScheme: "looseends")
        view = PageView(frame: .zero, configuration: configuration)
        super.init()
        if transparent { view.setValue(false, forKey: "drawsBackground") }
        view.navigationDelegate = self
        configuration.userContentController.add(self, name: "looseEnds")
        view.load(URLRequest(url: address))
    }

    /// `json` goes in as an argument, so nothing in it can run as code.
    func send(_ kind: String, _ json: String) {
        latest[kind] = json
        if ready { deliver(kind, json) }
    }

    private func deliver(_ kind: String, _ json: String) {
        view.callAsyncJavaScript("LooseEnds.receive(kind, JSON.parse(json))", arguments: ["kind": kind, "json": json], in: nil, in: .page)
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame, let message = PageMessage(message.body) else { return }
        guard message == .ready else { return onMessage(message) }
        ready = true
        for kind in ["view", "visible", "places", "snapshot"] { if let json = latest[kind] { deliver(kind, json) } }
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        action.request.url == address ? .allow : .cancel
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        ready = false
        view.load(URLRequest(url: address))
    }
}
