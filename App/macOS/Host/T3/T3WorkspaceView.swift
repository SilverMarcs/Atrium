import SwiftUI
import WebKit

struct T3WorkspaceButton: View {
    let backend: T3Backend
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Open T3 Code", systemImage: "rectangle.on.rectangle") { openWindow(id: "t3") }
            .disabled(backend.version == nil)
            .help("Open T3 Code on this Mac")
    }
}

struct T3ConnectionView: View {
    let backend: T3Backend

    var body: some View {
        if let message = backend.failure {
            ContentUnavailableView {
                Label("Couldn’t connect to T3 Code", systemImage: "exclamationmark.triangle")
            } description: {
                Text(message).textSelection(.enabled)
            } actions: {
                if backend.upgradeAvailable {
                    Button("Update and Restart T3") { backend.connect(upgrade: true) }
                } else {
                    Button("Try Again") { backend.connect() }
                }
            }
        } else {
            ProgressView(backend.status)
        }
    }
}

/// The upstream interface shares the local server with the native client.
/// Each window pairs independently and keeps its cookies in memory only.
struct T3WorkspaceView: View {
    let backend: T3Backend
    var settingsPage: String?
    @State private var link: URL?
    @State private var error: String?
    @State private var attempt = 0

    var body: some View {
        Group {
            if backend.version == nil {
                T3ConnectionView(backend: backend)
            } else if let link {
                LocalWorkspace(link: link, settingsPage: settingsPage, error: $error).id(link)
            } else if let error {
                VStack {
                    Text(error)
                    Button("Retry") { attempt += 1 }
                }
            } else {
                ProgressView()
            }
        }
        .task(id: PairRequest(version: backend.version, attempt: attempt)) { await pair() }
        // SwiftUI can retain a closed Window. Drop its web client and pair
        // again on reopen so a hidden page doesn't keep following the host.
        .onDisappear { link = nil }
        .onChange(of: error) { if error != nil { link = nil } }
    }

    private struct PairRequest: Equatable {
        let version: String?
        let attempt: Int
    }

    private func pair() async {
        link = nil
        error = nil
        guard let server = backend.server else { return }
        do {
            let url = try await server.pair()
            if !Task.isCancelled { link = url }
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }

    private struct LocalWorkspace: NSViewRepresentable {
        let link: URL
        let settingsPage: String?
        @Binding var error: String?
        @AppStorage(SendMode.key) private var mode = T3ComposerDefaults.followUpBehavior
        @AppStorage(T3ClientPreferences.voiceKey) private var voice = "null"

        @AppStorage(EditorWrapLines.key) private var wrap = EditorWrapLines.default
        @AppStorage(DiffLayout.key) private var layout = DiffLayout.standard
        @AppStorage(ChatFontSize.key) private var size = ChatFontSize.default

        private var preferences: [String: String] {
            ["mode": mode.rawValue, "voice": voice, "wrap": String(wrap),
             "layout": layout == .sideBySide ? "split" : "stacked", "size": String(size)]
        }

        func makeCoordinator() -> Navigation { Navigation(self) }
        func makeNSView(context: Context) -> WKWebView {
            let config = WKWebViewConfiguration()
            config.websiteDataStore = .nonPersistent()
            if let port = link.port {
                T3ClientPreferences(port: port).install(in: config.userContentController, preferences: preferences)
            }
            let view = WKWebView(frame: .zero, configuration: config)
            view.navigationDelegate = context.coordinator
            view.load(URLRequest(url: link))
            return view
        }
        func updateNSView(_ view: WKWebView, context: Context) {
            view.callAsyncJavaScript("window.applyT3Preference?.(preferences)",
                arguments: ["preferences": preferences], in: nil, in: .defaultClient,
                completionHandler: nil)
        }

        final class Navigation: NSObject, WKNavigationDelegate {
            let parent: LocalWorkspace
            private var settingsPage: String?
            init(_ parent: LocalWorkspace) {
                self.parent = parent
                settingsPage = parent.settingsPage
            }

            // Wait until T3's post-pairing reload commits. Never put the
            // single-use credential on the destination URL.
            func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
                guard webView.url?.path == "/", let settingsPage,
                      let url = URL(string: settingsPage, relativeTo: parent.link)?.absoluteURL else { return }
                self.settingsPage = nil
                webView.load(URLRequest(url: url))
            }

            func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
                guard let url = action.request.url else { return .cancel }
                if url.scheme == "http", url.host == "127.0.0.1", url.port == parent.link.port { return .allow }
                if action.navigationType == .linkActivated, url.scheme == "https" { NSWorkspace.shared.open(url) }
                return .cancel
            }

            func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
                if (error as NSError).code != NSURLErrorCancelled { parent.error = error.localizedDescription }
            }
        }
    }
}
