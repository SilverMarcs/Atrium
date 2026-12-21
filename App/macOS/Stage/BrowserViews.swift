import SwiftUI
import WebKit

/// A page's address, Safari-like, which takes another address or words to
/// search the web for, with reload after it.
struct BrowserAddressBar: View {
    let browser: AgentBrowser
    let focusTrigger: Int
    @State private var address = ""
    @State private var isEditing = false

    var body: some View {
        SearchBar(text: $address, placeholder: "Search or enter address", focusTrigger: focusTrigger, clears: false,
                  // On the toolbar item's own glass, without a second capsule on it.
                  filled: false,
                  // A point bigger than the inspector's search fields.
                  font: .callout,
                  onEditingChange: { isEditing = $0 }, onSubmit: { browser.userActs { browser.open(typed: address) } }) {
            EmptyView()
        } trailing: {
            if let simulation = browser.fetchSimulation {
                Image(systemName: "network.slash").foregroundStyle(.orange).help(simulation)
            }
            if browser.isolated {
                Image(systemName: "eyeglasses").help("Isolated session · Temporary website data")
            }
            if browser.isAgentUsing {
                AgentUsingBadge(help: "The agent is using this tab")
            }
            // Reload becomes Stop while the page loads.
            if browser.isLoading {
                BrowserBarButton(title: "Stop", symbol: "xmark") { browser.userActs { browser.webView.stopLoading() } }
            } else {
                BrowserBarButton(title: "Reload", symbol: "arrow.clockwise") { browser.userActs { Task { try? await browser.reload() } } }
            }
        }
        // Room inside the capsule's curved ends, which looks the same at
        // both: the reload symbol's frame already holds some of its own.
        .padding(.leading, 5)
        .padding(.trailing, 2.5)
        .animation(.easeOut(duration: 0.2), value: browser.isAgentUsing)
        .showsAddress(of: browser.url, in: $address, isEditing: isEditing)
    }

}

/// The yellow sparkles a bar shows while the chat's agent uses what it's for.
struct AgentUsingBadge: View {
    let help: String

    var body: some View {
        Image(systemName: "sparkles")
            .resizable()
            .scaledToFit()
            .frame(width: 13, height: 13)
            .foregroundStyle(.yellow)
            .help(help)
            .transition(.opacity)
    }
}

/// One of the address bar's buttons: a symbol held to one small size, so
/// whichever symbol it shows, the bar keeps the search bars' height.
private struct BrowserBarButton: View {
    let title: String
    let symbol: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            BrowserBarSymbol(symbol: symbol)
        }
        .buttonStyle(.plain)
        .help(title)
    }
}

struct BrowserBarSymbol: View {
    let symbol: String

    var body: some View {
        // Scaled into one box, so a tall phone and a wide arrow look the same size.
        Image(systemName: symbol)
            .resizable()
            .scaledToFit()
            .frame(width: 13, height: 13)
            .foregroundStyle(.secondary)
            .frame(width: 16)
    }
}

/// The sizes pages can lay out at, for a size menu: where the page shows,
/// or a device's, upright or turned.
struct BrowserSizeOptions: View {
    let browser: AgentBrowser

    private var device: AgentBrowser.Device? { browser.viewport?.device }

    var body: some View {
        Picker("Size", selection: Binding {
            device
        } set: { device in
            browser.userActs { Task { await browser.setViewport(device?.viewport()) } }
        }) {
            // The chat area's size.
            Label("Fit", systemImage: "rectangle.dashed").tag(AgentBrowser.Device?.none)
            ForEach(AgentBrowser.Device.allCases) { device in
                Label(device.fills ? "\(device.title) (\(Int(device.size.width))+ wide)"
                                       : "\(device.title) (\(Int(device.size.width))×\(Int(device.size.height)))",
                      systemImage: device.symbol)
                    .tag(Optional(device))
            }
        }
        .pickerStyle(.inline)
        // Turns a phone or tablet sideways; a computer fills the view, so there's nothing to turn.
        Toggle("Landscape", systemImage: "rotate.right", isOn: Binding {
            browser.viewport?.landscape ?? false
        } set: { landscape in
            guard let device else { return }
            browser.userActs { Task { await browser.setViewport(device.viewport(landscape: landscape)) } }
        })
        .disabled(device?.fills ?? true)
    }
}

extension View {
    /// Keeps an address field showing the page's address, except while the
    /// user edits it; leaving it without going anywhere shows the address again.
    func showsAddress(of url: URL?, in address: Binding<String>, isEditing: Bool) -> some View {
        onChange(of: url, initial: true) {
            if !isEditing { address.wrappedValue = url?.absoluteString ?? "" }
        }
        .onChange(of: isEditing) {
            if !isEditing { address.wrappedValue = url?.absoluteString ?? "" }
        }
    }
}

/// Shows a chat's own web view, filling the view or in a device's box. The
/// page goes back to its hidden window when this goes away.
struct BrowserWebView: NSViewRepresentable {
    let browser: AgentBrowser

    func makeNSView(context: Context) -> BrowserHostView {
        BrowserHostView()
    }

    func updateNSView(_ host: BrowserHostView, context: Context) {
        _ = browser.viewport
        host.show(browser)
    }
}

extension AgentBrowser {
    /// What its tab says: the page's title, else where it is.
    var tabTitle: String {
        if !title.isEmpty { return title }
        return url?.host() ?? url?.lastPathComponent ?? "New Tab"
    }

    /// Its tab in a row of capsules.
    var capsuleTab: CapsuleTab<ObjectIdentifier> {
        CapsuleTab(id: ObjectIdentifier(self), title: tabTitle,
                   icon: favicon.map { Image(nsImage: $0) } ?? Image(systemName: "globe"),
                   help: url?.absoluteString ?? "New Tab",
                   status: isAgentUsing ? .agentUsing : isLoading ? .loading : .none)
    }
}
