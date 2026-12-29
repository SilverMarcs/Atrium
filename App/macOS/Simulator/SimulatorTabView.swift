import SwiftUI

/// A simulator in a tab of the chat area: live in its bezel, which the user
/// can use like Simulator, with its controls right below it. The chat's
/// agent opens one with `simulator_open`; a tab opened from the + picks one.
struct SimulatorTabView: View {
    let tab: SimulatorTab
    @Environment(AppModel.self) private var app
    @AppStorage(SimulatorTabView.bezelKey) private var showsBezel = true
    @State private var problem: SimulatorProblem?

    static let bezelKey = "simulator.showsBezel"

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .alert(problem?.title ?? "", isPresented: Binding { problem != nil } set: { if !$0 { problem = nil } }) {
                Button("OK") { problem = nil }
            } message: {
                Text(problem?.message ?? "")
            }
            // Keeps the picker's list and the simulator's state current while the tab shows.
            .task(id: tab.udid) {
                while !Task.isCancelled {
                    await app.simulators.refreshDevices()
                    if !Task.isCancelled, let udid = tab.udid, tab.session == nil {
                        _ = await app.simulators.session(udid: udid)
                    }
                    try? await Task.sleep(for: .seconds(3))
                }
            }
    }

    @ViewBuilder
    private var content: some View {
        if !app.simulators.isAvailable {
            ContentUnavailableView("No Simulator Tools", systemImage: "xmark.octagon",
                                   description: Text("Install Xcode or the Android SDK to use simulators here."))
        } else if let session = tab.session {
            // The controls sit right below the device, the two kept together in the middle.
            VStack(spacing: 0) {
                screen(session)
                SimulatorControls(tab: tab, session: session) { problem = SimulatorProblem($0, $1) }
            }
        } else {
            ContentUnavailableView {
                Label("No Simulator", systemImage: NewTabKind.simulator.systemImage)
            } description: {
                if let problem = app.simulators.androidProblem {
                    Text(problem)
                } else if AndroidSDK.installed != nil, !app.simulators.devices.contains(where: \.isAndroid) {
                    Text("For Android, create a virtual device in Android Studio’s Device Manager.")
                }
            } actions: {
                SimulatorPicker(tab: tab) {
                    Text("Choose Simulator")
                }
                .fixedSize()
            }
        }
    }

    private func screen(_ session: SimulatorSession) -> some View {
        SimulatorZoomView(tab: tab, session: session, showsBezel: showsBezel)
            .opacity(session.isBooted ? 1 : 0.35)
            .overlay(alignment: .bottom) {
                if session.isBooted, session.isStarting || session.isOpening || session.android?.connecting == true {
                    Label {
                        Text(session.android?.connecting == true ? "Connecting to Android…" : session.isStarting ? "iOS is starting…" : "Opening app…")
                    } icon: {
                        ProgressView().controlSize(.mini)
                    }
                    .font(.caption)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .glassEffect(.regular, in: Capsule())
                    .padding(.bottom, 16)
                    .allowsHitTesting(false)
                    .transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.2), value: session.isStarting || session.isOpening)
            // Over the device, so it takes no more room than the device does.
            .overlay {
                if let android = session.android, let error = android.problem {
                    ContentUnavailableView {
                        Label("Android Connection", systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(error)
                    } actions: {
                        Button("Retry") {
                            android.disconnect()
                            android.prepare()
                        }
                    }
                } else if !session.isBooted {
                    ContentUnavailableView {
                        Label(session.device.name, systemImage: session.device.symbol)
                    } description: {
                        Text(session.device.state == .booting || session.isChangingPower
                             ? "Starting…" : "\(session.device.runtime) · \(session.device.state.title)")
                    } actions: {
                        if session.device.state == .shutdown {
                            Button("Boot") {
                                Task {
                                    do { try await session.boot() } catch { problem = SimulatorProblem("Couldn't Boot", error) }
                                }
                            }
                            .disabled(session.isChangingPower)
                        } else {
                            ProgressView().controlSize(.small)
                        }
                    }
                }
            }
    }
}

// MARK: - Problems

/// Something the user asked of the simulator that failed, for an alert.
struct SimulatorProblem {
    let title: String
    let message: String

    init(_ title: String, _ error: any Error) {
        self.title = title
        message = error.localizedDescription
    }
}

// MARK: - Controls

/// The device's own controls along the bottom, grouped as Device Hub groups
/// them: Home, a screenshot and a screen recording; rotation and a
/// foldable's poses; then the rest in a menu. How big it shows is up in
/// the toolbar.
struct SimulatorControls: View {
    let tab: SimulatorTab
    let session: SimulatorSession
    let report: (String, any Error) -> Void
    @Environment(AppModel.self) private var app

    /// The chat's agent records in the host, and the user here.
    private var isAgentRecording: Bool { app.simulators.isAgentRecording(session.udid) }
    private var isRecording: Bool { session.isRecording || isAgentRecording }

    var body: some View {
        GlassEffectContainer {
            HStack(spacing: 8) {
                group {
                    if let android = session.android {
                        control("Back", "chevron.left") { tab.userActs { android.navigate(.back) } }
                    }
                    control("Home (⇧⌘H)", "house") { tab.userActs { session.input.press(.home) } }
                    if let android = session.android {
                        control("Recents", "square.on.square") { tab.userActs { android.navigate(.recents) } }
                        divider
                    }
                    control("Save Screenshot to Desktop", "camera.viewfinder") { saveScreenshot() }
                    control(!isRecording ? "Record Screen" : isAgentRecording ? "Stop the Agent's Recording" : "Stop Recording and Save to Desktop",
                            isRecording ? "stop.circle.fill" : "record.circle", tint: isRecording ? .red : nil) {
                        toggleRecording()
                    }
                }
                .disabled(!session.isBooted)
                group {
                    // Device Hub's rotate symbol turns clockwise: this one mirrored.
                    control("Rotate (⌘→)", "rectangle.portrait.rotate", mirrored: true) {
                        tab.userActs { session.rotate(clockwise: true) }
                    }
                    if session.device.isFoldable {
                        divider
                        ForEach(SimulatorSession.FoldPose.allCases, id: \.self) { pose in
                            control(pose.title, pose.symbol, tint: session.foldPose == pose ? .accentColor : nil) {
                                tab.userActs { session.fold(to: pose) }
                            }
                        }
                    }
                }
                .disabled(!session.isBooted)
                // Boots it, among the rest, so it's there while it's shut down too.
                group {
                    SimulatorMoreMenu(tab: tab, report: report)
                }
            }
        }
        .frame(height: 60)
        .animation(.easeOut(duration: 0.2), value: isRecording)
    }

    private var divider: some View {
        Divider()
            .frame(height: 18)
            .padding(.horizontal, 4)
    }

    private func group(@ViewBuilder _ controls: () -> some View) -> some View {
        HStack(spacing: 2) { controls() }
            .padding(.horizontal, 5)
            .padding(.vertical, 3)
            .glassEffect(.regular, in: Capsule())
    }

    private func control(_ title: String, _ symbol: String, tint: Color? = nil, mirrored: Bool = false,
                         action: @escaping () -> Void) -> some View {
        Button(action: action) {
            SimulatorControlSymbol(symbol: symbol, tint: tint, mirrored: mirrored)
        }
        .buttonStyle(.plain)
        .help(title)
    }

    private func saveScreenshot() {
        Task {
            do {
                let png = try await session.screenshot()
                try png.write(to: SimulatorSession.desktopFile("Simulator Screenshot", device: session.device.name, extension: "png"))
            } catch {
                report("Couldn't Save the Screenshot", error)
            }
        }
    }

    private func toggleRecording() {
        if isAgentRecording { return app.simulators.stopAgentRecording(session.udid) }
        guard !session.isRecording else {
            Task { await session.stopRecording() }
            return
        }
        do { try session.startRecording() } catch { report("Couldn't Record", error) }
    }
}

/// A control's symbol, one size for all, so the islands line up.
private struct SimulatorControlSymbol: View {
    let symbol: String
    var tint: Color?
    var mirrored = false

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 15))
            .foregroundStyle(tint.map { AnyShapeStyle($0) } ?? AnyShapeStyle(.primary))
            .contentTransition(.symbolEffect(.replace))
            .scaleEffect(x: mirrored ? -1 : 1)
            .frame(width: 34, height: 30)
            .contentShape(Rectangle())
    }
}

// MARK: - Picker

/// A menu of Apple simulators and Android emulators, booted first, that shows the chosen one in the tab.
struct SimulatorPicker<Title: View>: View {
    let tab: SimulatorTab
    @ViewBuilder let label: Title
    @Environment(AppModel.self) private var app

    var body: some View {
        let devices = app.simulators.devices
        let booted = devices.filter { $0.state == .booted }
        let others = devices.filter { $0.state != .booted }
        Menu {
            if devices.isEmpty {
                Text("No Simulators")
            }
            if !booted.isEmpty {
                Section("Booted") { rows(booted) }
            }
            ForEach(Self.groups(others), id: \.runtime) { group in
                Section(group.runtime) { rows(group.devices) }
            }
        } label: {
            label
        }
    }

    private func rows(_ devices: [SimulatorDevice]) -> some View {
        ForEach(devices) { device in
            Toggle(isOn: Binding {
                tab.udid == device.udid
            } set: { _ in
                app.show(simulator: device.udid, in: tab)
            }) {
                Label {
                    Text(device.state == .booted ? "\(device.name) (\(device.runtime))" : device.name)
                } icon: {
                    Image(systemName: device.symbol)
                }
            }
        }
    }

    private static func groups(_ devices: [SimulatorDevice]) -> [(runtime: String, devices: [SimulatorDevice])] {
        var order: [String] = []
        var byRuntime: [String: [SimulatorDevice]] = [:]
        for device in devices {
            if byRuntime[device.runtime] == nil { order.append(device.runtime) }
            byRuntime[device.runtime, default: []].append(device)
        }
        // In the list's order, iPhones' runtimes first.
        return order.map { ($0, byRuntime[$0] ?? []) }
    }
}

// MARK: - Toolbar

/// Which simulator the tab shows, in the toolbar in the title's place.
struct SimulatorToolbarPicker: View {
    let tab: SimulatorTab

    var body: some View {
        let device = tab.device
        SimulatorPicker(tab: tab) {
            Label {
                HStack(spacing: 5) {
                    Text(device?.name ?? "Choose Simulator")
                    if let runtime = device?.runtime {
                        Text(runtime).foregroundStyle(.secondary)
                    }
                }
                .lineLimit(1)
            } icon: {
                Image(systemName: device?.symbol ?? NewTabKind.simulator.systemImage)
            }
            .labelStyle(.titleAndIcon)
            .padding(.horizontal, 6)
        }
        .help("Choose Simulator")
    }
}

/// The simulator's settings and less used buttons, in an island of its own after its controls.
struct SimulatorMoreMenu: View {
    let tab: SimulatorTab
    let report: (String, any Error) -> Void
    @AppStorage(SimulatorTabView.bezelKey) private var showsBezel = true
    @State private var appearance: String?
    @State private var askingForURL = false
    @State private var url = ""

    private var session: SimulatorSession? { tab.session }
    private var booted: Bool { session?.isBooted == true }

    var body: some View {
        Menu {
            menu
        } label: {
            SimulatorControlSymbol(symbol: "ellipsis")
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .help("More")
        .disabled(session == nil)
        .task(id: session.map { "\($0.udid)\($0.isBooted)" }) {
            appearance = booted ? await session?.appearance() : nil
        }
        .alert("Open URL", isPresented: $askingForURL) {
            TextField("https://… or myapp://", text: $url)
            Button("Open") { act("Couldn't Open the URL") { try await session?.open(url: url) } }
            Button("Cancel", role: .cancel) {}
        }
    }

    @ViewBuilder
    private var menu: some View {
        Group {
            Picker("Appearance", selection: Binding {
                appearance ?? "light"
            } set: { value in
                tab.userActs {
                    appearance = value
                    run("Couldn't Change the Appearance") { try await session?.setAppearance(value) }
                }
            }) {
                Label("Light", systemImage: "sun.max").tag("light")
                Label("Dark", systemImage: "moon").tag("dark")
            }
            .pickerStyle(.inline)

            Button("Rotate Left", systemImage: "rotate.left") { tab.userActs { session?.rotate(clockwise: false) } }
            Button("Rotate Right", systemImage: "rotate.right") { tab.userActs { session?.rotate(clockwise: true) } }
            Button("Open URL…", systemImage: "link") { askingForURL = true }
            Button("Paste Mac Clipboard", systemImage: "doc.on.clipboard") {
                tab.userActs { Task { await session?.pasteMacClipboard() } }
            }

            Section("Buttons") {
                Button("Side Button", systemImage: "lock") { tab.userActs { session?.input.press(.lock) } }
                if session?.android == nil {
                    Button("Siri", systemImage: "waveform") { tab.userActs { session?.input.press(.siri) } }
                }
                Button("Volume Up", systemImage: "speaker.plus") { tab.userActs { session?.input.press(.volumeUp) } }
                Button("Volume Down", systemImage: "speaker.minus") { tab.userActs { session?.input.press(.volumeDown) } }
            }
        }
        .disabled(!booted)
        .labelStyle(.titleAndIcon)

        Section {
            Toggle("Show Bezel", systemImage: "iphone", isOn: $showsBezel)
            if let session {
                if session.isBooted {
                    Button("Shut Down", systemImage: "power") { act("Couldn't Shut Down") { try await session.shutDown() } }
                } else if session.device.state == .shutdown {
                    Button("Boot", systemImage: "power") { run("Couldn't Boot") { try await session.boot() } }
                }
            }
        }
        .labelStyle(.titleAndIcon)
    }

    private func run(_ title: String, _ work: @escaping () async throws -> Void) {
        Task {
            do { try await work() } catch { report(title, error) }
        }
    }

    /// Runs what the user asked of the simulator, once they take it from the agent if it's using it.
    private func act(_ title: String, _ work: @escaping () async throws -> Void) {
        tab.userActs { run(title, work) }
    }
}
