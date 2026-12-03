import SwiftUI
import WebKit

/// The inspector's Browser tab: the chat's browser tabs, then an address bar
/// like the other tabs' search bars, over the page of the tab shown, which
/// the user watches and can use too, beside the agent's. Before either has
/// gone anywhere there's only the bar; going somewhere opens a tab. It can
/// also show in the chat area, in the chat's place. There, and in the
/// inspector while there's only one tab, the address bar is the shown tab,
/// with back and forward before the tabs.
struct BrowserInspectorView: View {
    let item: HostTask?
    @Environment(AppModel.self) private var app
    /// Puts the cursor in the address bar of the tab just opened, which in
    /// the chat area is a new bar of its own.
    @State private var focusAddress = 0
    @State private var focusTab: AgentBrowser.ID?

    /// Only chats on this Mac have a browser.
    private var taskID: String? { item.flatMap { $0.host.isLocal ? $0.task.id : nil } }
    private var tabs: BrowserTabs? { taskID.flatMap(app.browsers.tabs(for:)) }
    private var browser: AgentBrowser? { tabs?.selected }

    var body: some View {
        Group {
            if let browser {
                BrowserWebView(browser: browser)
                    // A view of its own for each tab: the one left behind
                    // goes away, which puts its page back in its hidden window.
                    .id(browser.id)
            } else {
                Color.clear
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Only the tab just opened takes the cursor, not one switched to later.
        .onChange(of: browser?.id) { _, shown in
            if shown != focusTab { focusTab = nil }
        }
        .safeAreaBar(edge: .top) {
            Group {
                if let tabs, let taskID {
                    // A lone tab in the inspector merges with the bar as the chat area's tabs do.
                    if app.showsBrowserInChat || tabs.tabs.count == 1 {
                        HStack(spacing: 6) {
                            BrowserNavigationButtons(browser: browser)
                            BrowserTabBar(tabs: tabs, newTab: { newTab(in: taskID) }, inline: true) {
                                // A lone tab isn't picked out from others, so it keeps the track's look.
                                addressBar(showsNavigation: false, filled: tabs.tabs.count > 1)
                            }
                        }
                    } else {
                        VStack(spacing: 8) {
                            BrowserTabBar(tabs: tabs) { newTab(in: taskID) }
                            addressBar(showsNavigation: true)
                        }
                    }
                } else {
                    addressBar(showsNavigation: true)
                }
            }
            // In the inspector, as the file tree places its search bar under
            // the tab picker, with the gap its list leaves above its first
            // row; in the chat area, right under the toolbar.
            .padding(.horizontal, 10)
            .padding(.top, app.showsBrowserInChat ? 0 : 9)
            .padding(.bottom, 8)
        }
    }

    private func addressBar(showsNavigation: Bool, filled: Bool = true) -> some View {
        BrowserAddressBar(browser: browser, inChat: app.showsBrowserInChat, showsNavigation: showsNavigation, filled: filled,
                          focusTrigger: browser?.id == focusTab ? focusAddress : 0) { typed in
            guard let taskID else { return }
            (browser ?? app.browsers.newTab(for: taskID)).open(typed: typed)
        } moveBrowser: {
            app.showBrowser(inChat: !app.showsBrowserInChat)
        }
        .disabled(taskID == nil)
    }

    private func newTab(in taskID: String) {
        focusTab = app.browsers.newTab(for: taskID).id
        focusAddress += 1
    }
}

/// The inspector's search bar holding the page's address, which takes another
/// address or words to search the web for, with back and forward before it
/// and reload, the page's size and moving it to the chat area after.
private struct BrowserAddressBar: View {
    let browser: AgentBrowser?
    let inChat: Bool
    /// Back and forward lead the bar, unless they sit before the tabs.
    let showsNavigation: Bool
    /// Whether the bar has the shown tab's fill, which a lone tab goes without.
    let filled: Bool
    let focusTrigger: Int
    let open: (String) -> Void
    let moveBrowser: () -> Void
    @State private var address = ""
    @State private var isEditing = false

    var body: some View {
        SearchBar(text: $address, placeholder: "Search or enter address", focusTrigger: focusTrigger, clears: false, filled: filled,
                  onEditingChange: { isEditing = $0 }, onSubmit: { open(address) }) {
            ZStack {
                // Holds the bar at the height the other search bars get from
                // their magnifying glass, and room for a tab's close button.
                SearchBarIcon()
                    .hidden()
                if showsNavigation {
                    BrowserNavigationButtons(browser: browser)
                }
            }
            .padding(.trailing, 2)
        } trailing: {
            if browser?.isAgentUsing == true {
                AgentUsingBadge(help: "The agent is using the browser")
            }
            Group {
                // Reload becomes Stop while the page loads.
                if browser?.isLoading == true {
                    BrowserBarButton(title: "Stop", symbol: "xmark") { browser?.webView.stopLoading() }
                } else {
                    BrowserBarButton(title: "Reload", symbol: "arrow.clockwise") { Task { try? await browser?.reload() } }
                }
                if let browser {
                    Menu {
                        BrowserSizeOptions(browser: browser)
                    } label: {
                        BrowserBarSymbol(symbol: browser.viewport?.device?.symbol ?? "iphone")
                    }
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .frame(height: 12)
                    .help("Page Size")
                }
            }
            .disabled(browser == nil)
            BrowserBarButton(title: inChat ? "Show in Inspector" : "Show in Chat Area",
                             symbol: inChat ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                             action: moveBrowser)
        }
        .animation(.easeOut(duration: 0.2), value: browser?.isAgentUsing)
        .showsAddress(of: browser?.url, in: $address, isEditing: isEditing)
    }

}

/// Back and forward through the shown tab's pages.
private struct BrowserNavigationButtons: View {
    let browser: AgentBrowser?

    var body: some View {
        HStack(spacing: 0) {
            BrowserBarButton(title: "Back", symbol: "chevron.left") { Task { try? await browser?.goBack() } }
                .disabled(browser?.canGoBack != true)
            BrowserBarButton(title: "Forward", symbol: "chevron.right") { Task { try? await browser?.goForward() } }
                .disabled(browser?.canGoForward != true)
        }
    }
}

/// The yellow sparkles an inspector bar shows while the chat's agent uses what's below it.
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
            Task { await browser.setViewport(device?.viewport()) }
        }) {
            // Wherever the page shows: the inspector or the chat area.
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
            Task { await browser.setViewport(device.viewport(landscape: landscape)) }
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
