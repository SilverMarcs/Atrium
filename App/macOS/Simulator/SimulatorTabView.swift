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
            .task(id: SimulatorNeeded(udid: tab.udid, isReady: app.simulators.isReady, isOpen: tab.simulator != nil)) {
                while app.simulators.isReady, !Task.isCancelled {
                    app.simulators.refresh(opening: tab.udid)
                    if let udid = tab.udid { await app.simulators.loadDrawing(of: udid) }
                    try? await Task.sleep(for: .seconds(3))
                }
            }
    }

    @ViewBuilder
    private var content: some View {
        if app.simulators.needsNewerHost {
            ContentUnavailableView {
                Label("Restart the Background Host", systemImage: "arrow.clockwise.circle")
            } description: {
                Text("Simulators need the version of the background host that came with this update.")
            } actions: {
                Button("Restart…") { app.restartHost() }
            }
        } else if !app.simulators.isAvailable {
            ContentUnavailableView("No Simulator Tools", systemImage: "xmark.octagon",
                                   description: Text("Install Xcode or the Android SDK to use simulators here."))
        } else if let simulator = tab.simulator, let drawing = app.simulators.drawing(of: simulator) {
            // The controls sit right below the device, the two kept together in the middle.
            VStack(spacing: 0) {
                screen(simulator, in: drawing)
                SimulatorControls(tab: tab, simulator: simulator) { problem = SimulatorProblem($0, $1) }
            }
        } else if !app.simulators.isReady || tab.device != nil {
            // On its way from the host.
            ProgressView().controlSize(.small)
        } else {
            ContentUnavailableView {
                Label("No Simulator", systemImage: NewTabKind.simulator.systemImage)
            } description: {
                if let problem = app.simulators.androidProblem {
                    Text(problem)
                } else if app.simulators.hasAndroidSDK, !app.simulators.devices.contains(where: \.isAndroid) {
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

    private func screen(_ simulator: SimulatorState, in drawing: SimulatorDrawing) -> some View {
        SimulatorZoomView(tab: tab, simulator: simulator, drawing: drawing, showsBezel: showsBezel)
            .opacity(simulator.isBooted ? 1 : 0.35)
            .overlay(alignment: .bottom) {
                if simulator.isBooted, simulator.isStarting || simulator.isOpening || simulator.isConnecting {
                    Label {
                        Text(simulator.isConnecting ? "Connecting to Android…" : simulator.isStarting ? "iOS is starting…" : "Opening app…")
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
            .animation(.easeOut(duration: 0.2), value: simulator.isStarting || simulator.isOpening)
            // Over the device, so it takes no more room than the device does.
            .overlay {
                if let error = simulator.problem {
                    ContentUnavailableView {
                        Label("Android Connection", systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(error)
                    } actions: {
                        Button("Retry") { Task { try? await tab.perform(.reconnect) } }
                    }
                } else if !simulator.isBooted {
                    ContentUnavailableView {
                        Label(simulator.device.name, systemImage: simulator.device.symbol)
                    } description: {
                        Text(simulator.device.state == .booting || simulator.isChangingPower
                             ? "Starting…" : "\(simulator.device.runtime) · \(simulator.device.state.title)")
                    } actions: {
                        if simulator.device.state == .shutdown {
                            Button("Boot") {
                                Task {
                                    do { try await tab.perform(.boot) } catch { problem = SimulatorProblem("Couldn't Boot", error) }
                                }
                            }
                            .disabled(simulator.isChangingPower)
                        } else {
                            ProgressView().controlSize(.small)
                        }
                    }
                }
            }
    }
}

/// What the tab still needs from the host, to ask again as soon as it changes.
private struct SimulatorNeeded: Equatable {
    let udid: String?
    let isReady: Bool
    let isOpen: Bool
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
    let simulator: SimulatorState
    let report: (String, any Error) -> Void
    @Environment(AppModel.self) private var app

    private var isRecording: Bool { simulator.isRecording }
    private var isAgentRecording: Bool { app.simulators.isAgentRecording(simulator.device.udid) }

    var body: some View {
        GlassEffectContainer {
            HStack(spacing: 8) {
                group {
                    if simulator.device.isAndroid {
                        control("Back", "chevron.left") { perform(.navigate(.back)) }
                    }
                    control("Home (⇧⌘H)", "house") { tab.userActs { tab.send(.press(.home)) } }
                    if simulator.device.isAndroid {
                        control("Recents", "square.on.square") { perform(.navigate(.recents)) }
                        divider
                    }
                    control("Save Screenshot to Desktop", "camera.viewfinder") { run("Couldn't Save the Screenshot", .saveScreenshot) }
                    control(!isRecording ? "Record Screen" : isAgentRecording ? "Stop the Agent's Recording" : "Stop Recording and Save to Desktop",
                            isRecording ? "stop.circle.fill" : "record.circle", tint: isRecording ? .red : nil) {
                        toggleRecording()
                    }
                }
                .disabled(!simulator.isBooted)
                group {
                    // Device Hub's rotate symbol turns clockwise: this one mirrored.
                    control("Rotate (⌘→)", "rectangle.portrait.rotate", mirrored: true) {
                        perform(.rotate(clockwise: true))
                    }
                    if simulator.device.isFoldable {
                        divider
                        ForEach(SimulatorFoldPose.allCases, id: \.self) { pose in
                            control(pose.title, pose.symbol, tint: simulator.foldPose == pose ? .accentColor : nil) {
                                perform(.fold(pose))
                            }
                        }
                    }
                }
                .disabled(!simulator.isBooted)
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

    private func toggleRecording() {
        if isRecording {
            app.simulators.send(.stopRecording(udid: simulator.device.udid))
        } else {
            run("Couldn't Record", .startRecording)
        }
    }

    /// Does what the user asked of the simulator, once they take it from the agent if it's using it.
    private func perform(_ action: SimulatorAction) {
        tab.userActs { Task { try? await tab.perform(action) } }
    }

    private func run(_ title: String, _ action: SimulatorAction) {
        Task {
            do { try await tab.perform(action) } catch { report(title, error) }
        }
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

    @Environment(AppModel.self) private var app

    private var simulator: SimulatorState? { tab.simulator }
    private var booted: Bool { simulator?.isBooted == true }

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
        .disabled(simulator == nil)
        .task(id: simulator.map { "\($0.device.udid)\($0.isBooted)" }) {
            appearance = if booted, let udid = tab.udid { await app.simulators.appearance(of: udid) } else { nil }
        }
        .alert("Open URL", isPresented: $askingForURL) {
            TextField("https://… or myapp://", text: $url)
            Button("Open") { act("Couldn't Open the URL", .open(url: url)) }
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
                    run("Couldn't Change the Appearance", .setAppearance(value))
                }
            }) {
                Label("Light", systemImage: "sun.max").tag("light")
                Label("Dark", systemImage: "moon").tag("dark")
            }
            .pickerStyle(.inline)

            Button("Rotate Left", systemImage: "rotate.left") { act("Couldn't Rotate", .rotate(clockwise: false)) }
            Button("Rotate Right", systemImage: "rotate.right") { act("Couldn't Rotate", .rotate(clockwise: true)) }
            Button("Open URL…", systemImage: "link") { askingForURL = true }
            Button("Paste Mac Clipboard", systemImage: "doc.on.clipboard") {
                if let text = NSPasteboard.general.string(forType: .string) { act("Couldn't Paste", .setClipboard(text)) }
            }

            Section("Buttons") {
                Button("Side Button", systemImage: "lock") { tab.userActs { tab.send(.press(.lock)) } }
                if simulator?.device.isAndroid == false {
                    Button("Siri", systemImage: "waveform") { tab.userActs { tab.send(.press(.siri)) } }
                }
                Button("Volume Up", systemImage: "speaker.plus") { tab.userActs { tab.send(.press(.volumeUp)) } }
                Button("Volume Down", systemImage: "speaker.minus") { tab.userActs { tab.send(.press(.volumeDown)) } }
            }
        }
        .disabled(!booted)
        .labelStyle(.titleAndIcon)

        Section {
            Toggle("Show Bezel", systemImage: "iphone", isOn: $showsBezel)
            if let simulator {
                if simulator.isBooted {
                    Button("Shut Down", systemImage: "power") { act("Couldn't Shut Down", .shutDown) }
                } else if simulator.device.state == .shutdown {
                    Button("Boot", systemImage: "power") { run("Couldn't Boot", .boot) }
                }
            }
        }
        .labelStyle(.titleAndIcon)
    }

    private func run(_ title: String, _ action: SimulatorAction) {
        Task {
            do { try await tab.perform(action) } catch { report(title, error) }
        }
    }

    /// Runs what the user asked of the simulator, once they take it from the agent if it's using it.
    private func act(_ title: String, _ action: SimulatorAction) {
        tab.userActs { run(title, action) }
    }
}
