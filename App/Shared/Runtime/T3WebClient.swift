import WebKit

/// One headless, nonpersistent WebKit context per T3 environment. Only Swift
/// can reach the network. The host's optional services never receive a URL.
@MainActor
final class T3WebClient: NSObject, WKScriptMessageHandler, WKScriptMessageHandlerWithReply, WKNavigationDelegate {
    struct Host {
        let origin: URL
        let version: String
        let service: (String, String?) async throws -> String
    }

    private let web: WKWebView
    private let host: Host?
    private let transport: (Data) -> Void
    private let output: (String) -> Void
    private var failed: ((String) -> Void)?

    init(bundle: Bundle = .main, host: Host? = nil, transport: @escaping (Data) -> Void,
         output: @escaping (String) -> Void, failed: @escaping (String) -> Void) throws {
        guard let url = bundle.url(forResource: "T3Runtime", withExtension: "js") else {
            throw CocoaError(.fileNoSuchFile)
        }
        let source = try String(contentsOf: url, encoding: .utf8)
        self.host = host
        self.transport = transport
        self.output = output
        self.failed = failed
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.preferences.inactiveSchedulingPolicy = .none
        let scripts = config.userContentController
        scripts.addUserScript(WKUserScript(source: source, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        web = WKWebView(frame: .zero, configuration: config)
        super.init()
        scripts.add(self, name: "client")
        scripts.add(self, name: "transport")
        if host != nil { scripts.addScriptMessageHandler(self, contentWorld: .page, name: "host") }
        web.navigationDelegate = self
        web.loadHTMLString("<meta http-equiv='Content-Security-Policy' content=\"default-src 'none'\">", baseURL: nil)
    }

    func stop() {
        failed = nil
        web.navigationDelegate = nil
        web.configuration.userContentController.removeAllScriptMessageHandlers()
        web.stopLoading()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        let boot = """
        const { client, transport, host } = window.webkit.messageHandlers;
        window.receive = DiffsRuntime.client(
            json => client.postMessage(json),
            packet => transport.postMessage(packet),
            host && { origin, version, service: (method, value = '') => host.postMessage({ method, value }) }
        );
        """
        run(boot, ["origin": host?.origin.absoluteString ?? "", "version": host?.version ?? ""])
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        failed?("T3 client stopped.")
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        failed?(error.localizedDescription)
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard failed != nil else { return }
        if message.name == "client", let json = message.body as? String {
            output(json)
        } else if let packet = message.body as? [String: String] {
            if let version = packet["open"] { transport(T3Frame.encode(T3Frame.open, version)) }
            else if let text = packet["frame"] { transport(T3Frame.encode(T3Frame.text, text)) }
            else if let http = packet["http"] { transport(T3Frame.encode(T3Frame.http, http)) }
            else { failed?("Invalid T3 frame.") }
        } else {
            failed?("Invalid T3 message.")
        }
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage,
                               replyHandler: @escaping @MainActor (Any?, String?) -> Void) {
        guard failed != nil, let host, message.name == "host",
              let request = message.body as? [String: String], let method = request["method"] else {
            replyHandler(nil, "Invalid T3 host request.")
            return
        }
        Task {
            do { replyHandler(try await host.service(method, request["value"]), nil) }
            catch { replyHandler(nil, error.localizedDescription) }
        }
    }

    func receive(_ packet: Data) {
        guard let text = String(data: packet.dropFirst(), encoding: .utf8) else {
            failed?("Invalid T3 message.")
            return
        }
        let key = packet.first == T3Frame.open ? "open" : packet.first == T3Frame.http ? "http" : "frame"
        run("window.receive(input);", ["input": [key: text]])
    }

    func send(_ json: String) {
        run("window.receive(JSON.parse(json));", ["json": json])
    }

    private func run(_ script: String, _ arguments: [String: Any]) {
        guard failed != nil else { return }
        web.callAsyncJavaScript(script, arguments: arguments, in: nil, in: .page) { [weak self] result in
            if case .failure(let error) = result { self?.failed?(error.localizedDescription) }
        }
    }
}
