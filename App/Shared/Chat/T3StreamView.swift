import SwiftUI
import WebKit

#if os(macOS)
struct StreamSetup: View {
    let host: HostClient?
    @Environment(AppModel.self) private var app

    var body: some View {
        if host?.isLocal == true {
            T3WorkspaceButton(backend: app.t3)
        } else if let host {
            Text("Check T3 Code on \(host.name).").foregroundStyle(.secondary)
        }
    }
}
#endif

struct T3StreamView: View {
    let stream: T3Stream
    var onStreaming: (() -> Void)? = nil
    @State private var loadID = UUID()
    @State private var document: (html: String, origin: URL)?
    @State private var loading = true

    var body: some View {
        ZStack {
            if let document {
                Viewer(html: document.html, origin: document.origin, stream: stream, receive: receive).id(loadID)
            }
            if let error = stream.failure {
                VStack {
                    Text(error).multilineTextAlignment(.center).textSelection(.enabled)
                    Button("Reconnect") { reconnect() }
                    #if os(macOS)
                    StreamSetup(host: stream.host)
                    #endif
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
            let reply = await stream.send("viewer", stream.target)
            guard !Task.isCancelled else { return }
            switch reply {
            case .page(let html, let origin?): document = (html, origin)
            case .failed(let error): stream.failure = error
            default: stream.failure = "T3 Code did not return a viewer."
            }
        }
    }

    private func reconnect() {
        document = nil
        loading = true
        loadID = UUID()
    }

    private func receive(_ event: [String: Any]) {
        switch event["type"] as? String {
        case "control":
            stream.needsControl = event["controller"] as? String != "you" && event["canOperate"] as? Bool == true
        case "unauthorized", "retry": reconnect()
        case "screen": stream.show(event)
        case "gone": stream.failure = "This tab has closed."
        case "hostSetup": stream.failure = "Finish browser setup in T3 Code."
        case "status":
            switch event["status"] as? String {
            case "streaming":
                if loading { onStreaming?() }
                loading = false
                stream.failure = nil
            case "error": stream.failure = event["detail"] as? String ?? "Couldn’t start the stream."
            default: loading = true
            }
        default: break
        }
    }

    #if os(macOS)
    private typealias Representable = NSViewRepresentable
    #else
    private typealias Representable = UIViewRepresentable
    #endif

    private struct Viewer: Representable {
        let html: String
        let origin: URL
        let stream: T3Stream
        let receive: ([String: Any]) -> Void

        func makeCoordinator() -> Events { Events(receive) }

        #if os(macOS)
        func makeNSView(context: Context) -> WKWebView { makeViewer(context) }
        func updateNSView(_ view: WKWebView, context: Context) {}
        static func dismantleNSView(_ view: WKWebView, coordinator: Events) { detach(view) }
        #else
        func makeUIView(context: Context) -> WKWebView { makeViewer(context) }
        func updateUIView(_ view: WKWebView, context: Context) {}
        static func dismantleUIView(_ view: WKWebView, coordinator: Events) { detach(view) }
        #endif

        private func makeViewer(_ context: Context) -> WKWebView {
            let config = WKWebViewConfiguration()
            config.websiteDataStore = .nonPersistent()
            let scripts = config.userContentController
            scripts.add(context.coordinator, name: "viewer")
            let bridge = "window.ReactNativeWebView=window.webkit.messageHandlers.viewer"
            scripts.addUserScript(WKUserScript(source: bridge, injectionTime: .atDocumentStart, forMainFrameOnly: true))
            #if os(iOS)
            config.allowsInlineMediaPlayback = true
            config.mediaTypesRequiringUserActionForPlayback = []
            #endif
            let view = WKWebView(frame: .zero, configuration: config)
            #if os(iOS)
            view.scrollView.contentInsetAdjustmentBehavior = .never
            view.scrollView.isScrollEnabled = false
            #endif
            stream.view = view
            view.loadHTMLString(html, baseURL: origin)
            return view
        }
        private static func detach(_ view: WKWebView) {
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
