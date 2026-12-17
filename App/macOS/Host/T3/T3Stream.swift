import SwiftUI
import WebKit

/// A tab owns the remote session. Its viewer can come and go as the inspector
/// moves between the side of the chat and the main stage.
@MainActor @Observable
final class T3Stream {
    let backend: T3Backend
    let threadID: String
    var target: [String: String] = [:]
    var failure: String?
    var needsControl = false
    var opening = false
    private var closed = false
    @ObservationIgnored weak var view: WKWebView?

    init(_ backend: T3Backend, _ threadID: String) {
        self.backend = backend
        self.threadID = threadID
    }

    func request<T: Decodable>(_ method: String, _ fields: [String: String]) async -> T? {
        failure = nil
        switch await backend.send([method: fields]) {
        case .page(let json):
            do { return try JSONDecoder().decode(T.self, from: Data(json.utf8)) }
            catch { failure = error.localizedDescription }
        case .failed(let message): failure = message
        default: failure = "Unexpected response from T3 Code."
        }
        return nil
    }

    func navigate(_ url: URL) async {
        if target["tabId"] != nil {
            command(["type": "navigate", "url": url.absoluteString])
        } else if !opening {
            opening = true
            defer { opening = false }
            if let tab: T3Preview = await request("preview.open", ["threadId": threadID, "url": url.absoluteString, "runtime": "server"]) {
                attach(["threadId": threadID, "tabId": tab.tabId])
            }
        }
    }

    func attach(_ target: [String: String]) {
        self.target = target
        // The user may have closed this tab while T3 was opening it.
        if closed { close() }
    }

    func command(_ input: Any) {
        let name = target["tabId"] == nil ? "T3DeviceStream" : "T3PreviewStream"
        Task { _ = try? await view?.callAsyncJavaScript("\(name).command(input)", arguments: ["input": input], in: nil, contentWorld: .page) }
    }

    func close() {
        closed = true
        guard !target.isEmpty else { return }
        var fields = target
        fields["platform"] = nil
        let method = fields["tabId"] != nil ? "preview.close" : "device.close"
        target = [:]
        Task { [backend] in _ = await backend.send([method: fields]) }
    }
}

struct T3StreamView: View {
    let stream: T3Stream
    @State private var loadID = UUID()
    @State private var html: String?
    @State private var loading = true

    var body: some View {
        ZStack {
            if let html, let origin = stream.backend.origin {
                Viewer(html: html, origin: origin, stream: stream, receive: receive).id(loadID)
            }
            if let error = stream.failure {
                VStack {
                    Text(error).multilineTextAlignment(.center).textSelection(.enabled)
                    Button("Reconnect") { reconnect() }
                    T3WorkspaceButton(backend: stream.backend)
                }
                .padding()
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
            } else if loading {
                ProgressView()
            } else if stream.needsControl {
                Button("Take Control") { stream.command(["type": "takeControl"]) }
                    .padding().frame(maxHeight: .infinity, alignment: .top)
            }
        }
        .task(id: loadID) {
            guard !stream.target.isEmpty else { return }
            stream.failure = nil
            let reply = await stream.backend.send(["viewer": stream.target])
            guard !Task.isCancelled else { return }
            if case .page(let document) = reply { html = document }
            if case .failed(let error) = reply { stream.failure = error }
        }
    }

    private func reconnect() {
        html = nil
        loading = true
        loadID = UUID()
    }

    private func receive(_ event: [String: Any]) {
        switch event["type"] as? String {
        case "control":
            stream.needsControl = event["controller"] as? String != "you" && event["canOperate"] as? Bool == true
        case "unauthorized", "retry": reconnect()
        case "gone": stream.failure = "This tab has closed."
        case "hostSetup": stream.failure = "Finish browser setup in T3 Code."
        case "status":
            switch event["status"] as? String {
            case "streaming": loading = false; stream.failure = nil
            case "error": stream.failure = event["detail"] as? String ?? "Couldn’t start the stream."
            default: loading = true
            }
        default: break
        }
    }

    private struct Viewer: NSViewRepresentable {
        let html: String
        let origin: URL
        let stream: T3Stream
        let receive: ([String: Any]) -> Void

        func makeCoordinator() -> Events { Events(receive) }

        func makeNSView(context: Context) -> WKWebView {
            let config = WKWebViewConfiguration()
            config.websiteDataStore = .nonPersistent()
            let scripts = config.userContentController
            scripts.add(context.coordinator, name: "viewer")
            let bridge = "window.ReactNativeWebView=window.webkit.messageHandlers.viewer"
            scripts.addUserScript(WKUserScript(source: bridge, injectionTime: .atDocumentStart, forMainFrameOnly: true))
            let view = WKWebView(frame: .zero, configuration: config)
            stream.view = view
            view.loadHTMLString(html, baseURL: origin)
            return view
        }
        func updateNSView(_ view: WKWebView, context: Context) {}
        static func dismantleNSView(_ view: WKWebView, coordinator: Events) {
            view.configuration.userContentController.removeScriptMessageHandler(forName: "viewer")
            view.loadHTMLString("", baseURL: nil)
        }

        final class Events: NSObject, WKScriptMessageHandler {
            let receive: ([String: Any]) -> Void
            init(_ receive: @escaping ([String: Any]) -> Void) { self.receive = receive }
            func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
                guard let body = message.body as? String,
                      let event = try? JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any] else { return }
                receive(event)
            }
        }
    }
}
