import SwiftUI

/// A page's address, Safari-like, which takes another address or words to
/// search the web for, with reload after it.
struct BrowserAddressBar: View {
    let browser: BrowserTab
    let focusTrigger: Int
    @State private var address = ""
    @State private var isEditing = false

    var body: some View {
        SearchBar(text: $address, placeholder: "Search or enter address", focusTrigger: focusTrigger, clears: false,
                  // On the toolbar item's own glass, without a second capsule on it.
                  filled: false,
                  // A point bigger than the inspector's search fields.
                  font: .callout,
                  onEditingChange: { isEditing = $0 }, onSubmit: { browser.open(typed: address) }) {
            EmptyView()
        } trailing: {
            // Reload becomes Stop while the page loads.
            if browser.isLoading {
                BrowserBarButton(title: "Stop", symbol: "xmark") { browser.stream.command(["type": "stopLoading"]) }
            } else {
                BrowserBarButton(title: "Reload", symbol: "arrow.clockwise") { browser.stream.command(["type": "reload"]) }
            }
        }
        // Room inside the capsule's curved ends, which looks the same at
        // both: the reload symbol's frame already holds some of its own.
        .padding(.leading, 5)
        .padding(.trailing, 2.5)
        .onChange(of: browser.url, initial: true) { updateAddress() }
        .onChange(of: isEditing) { updateAddress() }
    }

    private func updateAddress() {
        if !isEditing { address = browser.url?.absoluteString ?? "" }
    }
}

private struct BrowserBarButton: View {
    let title: String
    let symbol: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .resizable()
                .scaledToFit()
                .frame(width: 13, height: 13)
                .foregroundStyle(.secondary)
                .frame(width: 16)
        }
        .buttonStyle(.plain)
        .help(title)
    }
}

/// The sizes pages can lay out at, for a size menu: where the page shows,
/// or a device's, upright or turned.
struct BrowserSizeOptions: View {
    let browser: BrowserTab

    var body: some View {
        Picker("Size", selection: Binding {
            browser.device
        } set: { device in
            browser.setViewport(device)
        }) {
            Label("Fit", systemImage: "rectangle.dashed").tag(BrowserTab.Device?.none)
            ForEach(BrowserTab.Device.allCases) { device in
                Label("\(device.title) (\(Int(device.size.width))×\(Int(device.size.height)))",
                      systemImage: device.symbol)
                    .tag(Optional(device))
            }
        }
        .pickerStyle(.inline)
        Toggle("Landscape", systemImage: "rotate.right", isOn: Binding {
            browser.landscape
        } set: { landscape in
            browser.setViewport(browser.device, landscape: landscape)
        })
        .disabled(browser.device == nil)
    }
}

extension BrowserTab {
    /// What its tab says: the page's title, else where it is.
    var tabTitle: String {
        if !title.isEmpty { return title }
        return url?.host() ?? url?.lastPathComponent ?? "New Tab"
    }

    /// Its tab in a row of capsules.
    var capsuleTab: CapsuleTab<ObjectIdentifier> {
        CapsuleTab(id: ObjectIdentifier(self), title: tabTitle,
                   icon: Image(systemName: "globe"),
                   help: url?.absoluteString ?? "New Tab",
                   status: isLoading ? .loading : .none)
    }
}
