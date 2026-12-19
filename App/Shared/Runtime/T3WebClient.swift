import Network
import WebKit

/// A channel in the app's single, nonpersistent T3 client. The channel ID
/// distinguishes a new pairing from the existing session it may replace.
@MainActor
final class T3WebClient {
    fileprivate let id = UUID().uuidString
    fileprivate let configuration: [String: String]
    fileprivate let service: (String, String?) async throws -> String
    fileprivate let output: (String) -> Void
    fileprivate var failed: ((String) -> Void)?
    private let runtime: T3WebRuntime

    init(bundle: Bundle = .main, origin: URL, environmentID: String, options: [String: String],
         service: @escaping (String, String?) async throws -> String,
         output: @escaping (String) -> Void, failed: @escaping (String) -> Void) throws {
        guard let host = origin.host, origin.user == nil, origin.password == nil,
              origin.query == nil, origin.fragment == nil, origin.path.isEmpty || origin.path == "/",
              (origin.scheme == "https" && host.hasSuffix(".t3coderelay.com") && origin.port == nil)
                || (origin.scheme == "http" && host == "127.0.0.1")
        else { throw URLError(.badURL) }
        let endpoint = origin.scheme! + "://" + host + (origin.port.map { ":\($0)" } ?? "")
        configuration = options.merging(["origin": endpoint, "environmentId": environmentID]) { _, new in new }
        self.service = { method, value in
            if method == "deviceStream" || method == "previewStream" {
                let name = method == "deviceStream" ? "T3DeviceStream" : "T3PreviewStream"
                guard let url = bundle.url(forResource: name, withExtension: "js") else { throw CocoaError(.fileNoSuchFile) }
                return try String(contentsOf: url, encoding: .utf8)
            }
            return try await service(method, value)
        }
        self.output = output
        self.failed = failed
        runtime = try T3WebRuntime.current ?? T3WebRuntime(bundle: bundle)
        runtime.attach(self)
    }

    func stop() {
        failed = nil
        runtime.detach(id)
    }

    func send(_ json: String) {
        runtime.run("channels.get(id)?.(JSON.parse(json))", ["id": id, "json": json])
    }

    func retry() { runtime.run("channels.get(id)?.notify('application-active')", ["id": id]) }

    /// Borrow the engine without keeping a disconnected client alive.
    static var stashEngine: WKWebView? {
        guard let runtime = T3WebRuntime.current, runtime.loaded else { return nil }
        return runtime.web
    }

    static func resume() { T3WebRuntime.current?.notify("application-active-probe") }
}

@MainActor
private final class T3WebRuntime: NSObject, WKScriptMessageHandler, WKScriptMessageHandlerWithReply, WKNavigationDelegate {
    static weak var current: T3WebRuntime?
    let web: WKWebView
    private let monitor = NWPathMonitor()
    private var network = "unknown"
    private var clients = [String: T3WebClient]()
    private(set) var loaded = false

    init(bundle: Bundle) throws {
        guard let url = bundle.url(forResource: "T3Runtime", withExtension: "js") else {
            throw CocoaError(.fileNoSuchFile)
        }
        let source = try String(contentsOf: url, encoding: .utf8)
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.preferences.inactiveSchedulingPolicy = .none
        let scripts = config.userContentController
        scripts.addUserScript(WKUserScript(source: source + "\nwindow.channels = new Map();", injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        web = WKWebView(frame: .zero, configuration: config)
        super.init()
        Self.current = self
        scripts.add(self, name: "client")
        scripts.addScriptMessageHandler(self, contentWorld: .page, name: "host")
        web.navigationDelegate = self
        // access.ts also confines each channel to its own exact HTTP and socket origins.
        let endpoints = "http://127.0.0.1:* ws://127.0.0.1:* https://*.t3coderelay.com wss://*.t3coderelay.com"
        let policy = "default-src 'none'; connect-src \(endpoints); base-uri 'none'; form-action 'none'"
        web.loadHTMLString("<meta http-equiv='Content-Security-Policy' content=\"\(policy)\">",
                           baseURL: URL(string: "http://127.0.0.1"))
        monitor.pathUpdateHandler = { [weak self] path in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.network = path.status == .satisfied ? "online" : "offline"
                self.notify(self.network)
            }
        }
        monitor.start(queue: .main)
    }

    func attach(_ client: T3WebClient) {
        clients[client.id] = client
        if loaded { open(client) }
    }

    private func open(_ client: T3WebClient) {
        let boot = """
        const { client, host } = window.webkit.messageHandlers;
        channels.set(id, DiffsRuntime.client(
            json => client.postMessage({id, json}), options,
            (method, value = '') => host.postMessage({id, method, value})
        ));
        """
        var options = client.configuration
        if options["bearer"] == nil { options["network"] = network }
        run(boot, ["id": client.id, "options": options])
    }

    func detach(_ id: String) {
        guard clients.removeValue(forKey: id) != nil else { return }
        if !clients.isEmpty {
            if loaded { run("channels.get(id)?.stop(); channels.delete(id)", ["id": id]) }
            return
        }
        if Self.current === self { Self.current = nil }
        monitor.cancel()
        web.navigationDelegate = nil
        web.configuration.userContentController.removeAllScriptMessageHandlers()
        web.stopLoading()
    }

    func notify(_ reason: String) {
        guard loaded else { return }
        run("for (const channel of channels.values()) channel.notify(reason)", ["reason": reason])
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        loaded = true
        for client in clients.values { open(client) }
    }

    private func fail(_ message: String) {
        if Self.current === self { Self.current = nil }
        for client in clients.values { client.failed?(message) }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { fail("T3 client stopped.") }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        fail(error.localizedDescription)
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: String], let id = body["id"], let json = body["json"] else { return }
        clients[id]?.output(json)
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage,
                               replyHandler: @escaping @MainActor (Any?, String?) -> Void) {
        guard let request = message.body as? [String: String], let method = request["method"],
              let id = request["id"], let client = clients[id] else {
            replyHandler(nil, "Invalid T3 service request.")
            return
        }
        Task {
            guard client.failed != nil else { replyHandler(nil, "Disconnected."); return }
            do { replyHandler(try await client.service(method, request["value"]), nil) }
            catch { replyHandler(nil, error.localizedDescription) }
        }
    }

    func run(_ script: String, _ arguments: [String: Any]) {
        web.callAsyncJavaScript(script, arguments: arguments, in: nil, in: .page) { [weak self] result in
            if case .failure = result, let id = arguments["id"] as? String {
                self?.clients[id]?.failed?("T3 client failed to process a request.")
            }
        }
    }
}
