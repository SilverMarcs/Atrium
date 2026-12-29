import WebKit

/// A private, disposable rendering of an agent's draft. It has no chat, file or browser access.
@MainActor
final class ChatPagePreview: NSObject, WKNavigationDelegate {
    @concurrent
    private static func document(at url: URL) async throws -> String {
        let html = try String(contentsOf: url, encoding: .utf8)
        let symbols = ChatPageSymbols.inlined(in: html)
        let policy = """
            <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; img-src data: blob:; font-src data:; base-uri 'none'; form-action 'none'">
            """
        let head = await ChatPageScripts.standaloneHead(title: "", symbols: symbols)
        return ChatPageScripts.standardsMode(html, head: policy + head)
    }

    static func render(_ url: URL, width: Int, appearance: String?) async throws -> ToolServer.Reply {
        let html = try await document(at: url)
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: width, height: 600), configuration: configuration)
        let delegate = ChatPagePreview()
        view.navigationDelegate = delegate
        defer {
            view.stopLoading()
            withExtendedLifetime(delegate) {}
        }
        if let appearance { view.appearance = NSAppearance(named: appearance == "dark" ? .darkAqua : .aqua) }
        view.loadHTMLString(html, baseURL: nil)
        for _ in 0..<100 where view.isLoading { try await Task.sleep(for: .milliseconds(50)) }
        guard !view.isLoading else { throw ToolServer.Failure("Page preview timed out.") }
        let measure = "[\(ChatPageScripts.contentHeight), document.documentElement.scrollWidth]"
        guard let size = try await view.evaluateJavaScript(measure) as? [Int], size.count == 2 else {
            throw ToolServer.Failure("Couldn't measure the page.")
        }
        let height = min(max(size[0], 80), 2000)
        view.setFrameSize(NSSize(width: width, height: height))
        let options = WKSnapshotConfiguration()
        options.snapshotWidth = NSNumber(value: Double(width) / (NSScreen.main?.backingScaleFactor ?? 1))
        let image = try await view.takeSnapshot(configuration: options)
        guard let data = image.tiffRepresentation,
              let png = NSBitmapImageRep(data: data)?.representation(using: .png, properties: [:]) else {
            throw ToolServer.Failure("Couldn't capture the page.")
        }
        let crop = size[0] > height ? " Screenshot shows the first \(height)px." : ""
        return .init(text: "Width \(width)px, content height \(size[0])px, horizontal overflow \(max(0, size[1] - width))px.\(crop)", png: png)
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        action.request.url?.absoluteString == "about:blank" ? .allow : .cancel
    }
}
