import SwiftUI

enum LivePreviewSource: String, CaseIterable {
    case browser = "Browser"
    case simulator = "Simulator"

    var symbol: String { self == .browser ? "globe" : "iphone" }
}

/// The chat owns its tabs and devices. Leaving this screen detaches only the viewer.
struct LivePreviewScreen: View {
    let host: HostClient
    let taskID: String
    let source: LivePreviewSource
    @Environment(\.scenePhase) private var phase

    var body: some View {
        Group {
            if !host.isConnected {
                ProgressView("Waiting for Mac…")
            } else if phase != .background {
                switch source {
                case .browser: BrowserPreview(host: host, taskID: taskID)
                case .simulator: SimulatorPreview(host: host, taskID: taskID)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle("")
        .toolbar(.visible, for: .navigationBar)
        .background {
            if source == .simulator {
                SimulatorNavigationGuard().frame(width: 0, height: 0)
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .task { await host.follow(.transcript(taskID: taskID)) }
    }
}

private struct BrowserPreview: View {
    let host: HostClient
    let taskID: String
    @State private var selection: BrowserTab?
    @State private var address = ""
    @FocusState private var isSearching: Bool
    @State private var addressSelection: TextSelection?
    private var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }
    @AppStorage("liveTools.browser.layout") private var layout = LiveBrowserLayout.automatic

    private var tabs: [BrowserTab] { host.browsers.tabs(for: taskID)?.tabs ?? [] }
    private var current: BrowserTab? {
        if let selection, tabs.contains(where: { $0 === selection }) { return selection }
        return tabs.first
    }

    var body: some View {
        Group {
            if let tab = current, !tab.stream.target.isEmpty {
                T3StreamView(stream: tab.stream) {
                    tab.setViewport(layout.device)
                }
                .id(ObjectIdentifier(tab))
            } else if current?.stream.opening == true {
                ProgressView()
            } else if let error = current?.stream.failure {
                ContentUnavailableView("Couldn’t Open Page", systemImage: "globe", description: Text(error))
            } else {
                Color.clear
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onChange(of: current?.url, initial: true) {
            if !isSearching { address = displayedAddress }
        }
        .onChange(of: isSearching) {
            address = isSearching ? current?.url?.absoluteString ?? "" : displayedAddress
            addressSelection = isSearching ? TextSelection(range: address.startIndex..<address.endIndex) : nil
        }
        .onChange(of: layout) { current?.setViewport(layout.device) }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { browserLayoutMenu }
            if let tab = current, !isSearching && (tab.canGoBack || tab.canGoForward) {
                ToolbarItemGroup(placement: isPad ? .topBarLeading : .bottomBar) {
                    if tab.canGoBack {
                        Button("Previous Page", systemImage: "chevron.left") {
                            tab.stream.command(["type": "history", "delta": -1] as [String: Any])
                        }
                    }
                    if tab.canGoForward {
                        Button("Next Page", systemImage: "chevron.right") {
                            tab.stream.command(["type": "history", "delta": 1] as [String: Any])
                        }
                    }
                }
                if !isPad { ToolbarSpacer(.fixed, placement: .bottomBar) }
            }
            ToolbarItem(placement: isPad ? .principal : .bottomBar) { addressField }
                .sharedBackgroundVisibility(.hidden)
            if !isPad { ToolbarSpacer(.fixed, placement: .bottomBar) }
            ToolbarItem(placement: isPad ? .topBarTrailing : .bottomBar) {
                if isSearching {
                    Button("Cancel", systemImage: "xmark") { isSearching = false }
                } else {
                    tabMenu
                }
            }
        }
    }

    private var addressField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Search or enter address", text: $address, selection: $addressSelection)
                .textFieldStyle(.plain)
                .focused($isSearching)
                .keyboardType(.webSearch)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.go)
                .onSubmit {
                    guard let url = BrowserTab.url(fromTyped: address) else { return }
                    let tab = current ?? host.browsers.newTab(for: taskID, on: host)
                    selection = tab
                    tab.open(url)
                    isSearching = false
                }
            if isSearching && !address.isEmpty {
                Button("Clear", systemImage: "xmark.circle.fill") { address = "" }
                    .labelStyle(.iconOnly)
                    .foregroundStyle(.secondary)
                    .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, minHeight: ComposerBarLayout.restingRowHeight)
        .contentShape(.capsule)
        .onTapGesture { isSearching = true }
        .glassEffect(.regular, in: .capsule)
    }

    private var tabMenu: some View {
        Menu("Tabs", systemImage: "square.on.square") {
            if let tab = current {
                Picker("Tabs", selection: Binding(get: { tab.id }, set: { id in
                    selection = tabs.first { $0.id == id }
                })) {
                    ForEach(tabs) { page in
                        Text(page.title.isEmpty ? page.url?.absoluteString ?? "New Tab" : page.title).tag(page.id)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
                Section {
                    Button("Reload", systemImage: "arrow.clockwise") { tab.stream.command(["type": "reload"]) }
                        .disabled(tab.stream.target.isEmpty)
                    Button("Close Tab", role: .destructive) {
                        host.browsers.tabs(for: taskID)?.close(tab)
                        selection = tabs.last
                    }
                }
            }
            Section {
                Button("New Tab") {
                    selection = host.browsers.newTab(for: taskID, on: host)
                    isSearching = true
                }
            }
        }
        .labelStyle(.iconOnly)
        .menuOrder(.fixed)
    }

    private var displayedAddress: String {
        guard let url = current?.url else { return "" }
        guard var host = url.host() else { return url.isFileURL ? url.lastPathComponent : url.absoluteString }
        if host.hasPrefix("www.") { host.removeFirst(4) }
        if let port = url.port { host += ":\(port)" }
        return host
    }

    private var browserLayoutMenu: some View {
        Menu {
            Picker("Page Layout", selection: $layout) {
                ForEach(LiveBrowserLayout.allCases) { layout in Text(layout.title).tag(layout) }
            }
            .pickerStyle(.inline)
        } label: {
            Label("Page Layout", systemImage: layout.symbol)
        }
        .labelStyle(.iconOnly)
        .menuOrder(.fixed)
    }
}

private enum LiveBrowserLayout: String, CaseIterable, Identifiable {
    case automatic, phone, tablet, desktop
    var id: Self { self }
    var title: String {
        switch self { case .automatic: "Automatic"; case .phone: "iPhone"; case .tablet: "iPad"; case .desktop: "Desktop" }
    }
    var symbol: String {
        switch self {
        case .automatic: UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone"
        case .phone: "iphone"
        case .tablet: "ipad"
        case .desktop: "desktopcomputer"
        }
    }
    var device: BrowserTab.Device? {
        switch self {
        case .automatic: nil
        case .phone: .iPhone
        case .tablet: .iPad
        case .desktop: .desktop
        }
    }
}

private struct SimulatorPreview: View {
    let host: HostClient
    let taskID: String
    @State private var selection: String?
    @State private var refreshing = false
    @State private var opening = false
    @State private var failure: String?

    private var sessions: [T3DeviceSession] {
        host.devices?.sessions.filter { $0.threadId == taskID } ?? []
    }

    private var current: T3DeviceSession? {
        return sessions.first { T3Device.key($0.hostId, $0.deviceId) == selection } ?? sessions.first
    }

    var body: some View {
        Group {
            if opening {
                ProgressView("Opening Simulator…")
            } else if let current {
                DeviceViewer(host: host, session: current)
                    .id(current)
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Menu("Simulators", systemImage: "iphone") {
                                ForEach(available, id: \.key) { device in
                                    deviceButton(device)
                                }
                                Section {
                                    Button("Refresh Simulators", systemImage: "arrow.clockwise") {
                                        Task { await refresh() }
                                    }
                                    Button("Close", role: .destructive) {
                                        let stream = T3Stream(host, taskID)
                                        stream.attach(current)
                                        stream.close()
                                    }
                                }
                            }
                            .labelStyle(.iconOnly)
                            .menuOrder(.fixed)
                        }
                        ToolbarSpacer(.fixed, placement: .topBarTrailing)
                    }
            } else {
                picker
            }
        }
        .task { await refresh() }
        .alert("Simulator Unavailable", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(failure ?? "") }
    }

    private var available: [T3Device] {
        host.devices?.devices.filter { !$0.physical } ?? []
    }

    private func deviceButton(_ device: T3Device) -> some View {
        let session = host.devices?.sessions.first { $0.hostId == device.hostId && $0.deviceId == device.id }
        let busy = session != nil && session?.threadId != taskID
        return Button {
            if let session { select(session) }
            else { Task { await open(device) } }
        } label: {
            Label {
                VStack(alignment: .leading) {
                    Text(device.name)
                    Text(busy ? "In use by another chat" : "\(device.version) · \(device.booted ? "Running" : "Shut Down")")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } icon: { Image(systemName: session != nil && session == current ? "checkmark" : device.symbol) }
        }
        .disabled(busy)
    }

    @ViewBuilder private var picker: some View {
        if host.devices == nil && refreshing {
            ProgressView("Finding Simulators…")
        } else if available.isEmpty {
            ContentUnavailableView {
                Label("No Simulators", systemImage: "iphone.slash")
            } description: {
                Text(host.devices?.hostStatusDetail ?? "Check device setup in T3 Code on \(host.name).")
            } actions: {
                Button("Refresh") { Task { await refresh() } }
            }
        } else {
            List(available, id: \.key) { device in
                deviceButton(device)
            }
            .refreshable { await refresh() }
        }
    }

    private func select(_ session: T3DeviceSession) {
        selection = T3Device.key(session.hostId, session.deviceId)
    }

    private func refresh() async {
        let stream = T3Stream(host, taskID)
        refreshing = true
        defer { refreshing = false }
        await stream.refreshDevices()
        failure = stream.failure
    }

    private func open(_ device: T3Device) async {
        opening = true
        defer { opening = false }
        let stream = T3Stream(host, taskID)
        if let session = await stream.open(device) { select(session) }
        failure = stream.failure
    }
}

private struct DeviceViewer: View {
    @State private var stream: T3Stream

    init(host: HostClient, session: T3DeviceSession) {
        let stream = T3Stream(host, session.threadId)
        stream.attach(session)
        _stream = State(initialValue: stream)
    }

    var body: some View {
        T3StreamView(stream: stream)
            .aspectRatio(screenRatio, contentMode: .fit)
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button("Home", systemImage: "house") {
                        stream.command(["type": "button", "button": "home"])
                    }
                    Button("Rotate", systemImage: "rotate.right") {
                        stream.command(["type": "rotate", "clockwise": true] as [String: Any])
                    }
                }
            }
    }

    private var screenRatio: CGFloat? {
        guard let screen = stream.screen, screen.width > 0, screen.height > 0 else { return nil }
        return screen.quarterTurns.isMultiple(of: 2)
            ? screen.width / screen.height : screen.height / screen.width
    }
}
