import SwiftUI

/// A simulator in a tab: live in its bezel, which the user can use like
/// Simulator, with its controls right below it. The chat's agent opens one
/// with T3's device tools; a tab opened from the + picks one.
struct SimulatorTabView: View {
    let tab: SimulatorTab
    @AppStorage(SimulatorTabView.bezelKey) private var showsBezel = true

    static let bezelKey = "simulator.showsBezel"

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .alert(tab.problem?.title ?? "", isPresented: Binding { tab.problem != nil } set: { if !$0 { tab.problem = nil } }) {
                Button("OK") { tab.problem = nil }
            } message: {
                Text(tab.problem?.message ?? "")
            }
            // What the picker lists, and whether the device still runs.
            .task { await tab.refresh() }
    }

    @ViewBuilder
    private var content: some View {
        if tab.device != nil {
            SimulatorDeviceView(tab: tab, showsBezel: showsBezel)
        } else if tab.host.devices?.onboardingCompleted == false {
            ContentUnavailableView {
                Label("Set Up Simulators", systemImage: NewTabKind.simulator.systemImage)
            } description: {
                Text("Turn on devices in T3 Code to use simulators here.")
            } actions: {
                StreamSetup(host: tab.host)
            }
        } else {
            ContentUnavailableView {
                Label("No Simulator", systemImage: NewTabKind.simulator.systemImage)
            } description: {
                if let message = tab.stream.failure ?? tab.host.devices?.hostStatusDetail {
                    Text(message).textSelection(.enabled)
                }
            } actions: {
                SimulatorPicker(tab: tab) {
                    Text("Choose Simulator")
                }
                .fixedSize()
            }
        }
    }
}

// MARK: - Device

/// The device at the tab's zoom, fitted to the room there is or scrolling
/// when it's bigger, with the controls right below it, the two kept
/// together in the middle.
private struct SimulatorDeviceView: View {
    let tab: SimulatorTab
    let showsBezel: Bool
    @State private var pinchedFrom: CGFloat?

    /// The room left around the device.
    private static let margin: CGFloat = 12
    private static let controlsHeight: CGFloat = 60

    var body: some View {
        GeometryReader { area in
            let size = turned(upright)
            let room = CGSize(width: area.size.width, height: area.size.height - Self.controlsHeight)
            let scale = scale(for: size, in: room)
            let height = size.height * scale + Self.margin * 2
            VStack(spacing: 0) {
                ScrollView([.horizontal, .vertical]) {
                    device(scale)
                        .padding(Self.margin)
                        .frame(minWidth: room.width, minHeight: min(height, max(room.height, 0)))
                        .contentShape(Rectangle())
                        .gesture(zoomGesture)
                }
                .scrollBounceBehavior(.basedOnSize, axes: [.horizontal, .vertical])
                .defaultScrollAnchor(.center)
                .frame(height: min(height, max(room.height, 0)))
                SimulatorControls(tab: tab)
                    .frame(height: Self.controlsHeight)
            }
            .frame(width: area.size.width, height: area.size.height)
            .onChange(of: scale, initial: true) { tab.shownScale = scale }
        }
    }

    // MARK: - Size

    private var chrome: SimulatorChrome { tab.chrome }
    private var quarterTurns: Int { tab.stream.screen?.quarterTurns ?? 0 }
    private var upright: CGSize { showsBezel ? chrome.size : chrome.screen.size }

    private func turned(_ size: CGSize) -> CGSize {
        quarterTurns % 2 == 0 ? size : CGSize(width: size.height, height: size.width)
    }

    private func scale(for size: CGSize, in room: CGSize) -> CGFloat {
        switch tab.zoom {
        case .scale(let scale): scale
        case .fit: SimulatorTab.clamp(min((room.width - Self.margin * 2) / size.width, (room.height - Self.margin * 2) / size.height))
        }
    }

    /// Pinching off the screen zooms the view.
    private var zoomGesture: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                let start = pinchedFrom ?? tab.shownScale
                pinchedFrom = start
                tab.zoom = .scale(SimulatorTab.clamp(start * value.magnification))
            }
            .onEnded { _ in pinchedFrom = nil }
    }

    // MARK: - Drawing

    private func device(_ scale: CGFloat) -> some View {
        let size = turned(upright)
        return ZStack {
            if showsBezel {
                art(scale) { part(chrome.bodyImage, in: chrome.body, scale) }
                    .allowsHitTesting(false)
                    .background { art(scale) { buttons(onTop: false, scale) } }
            }
            screen(scale)
            if showsBezel {
                art(scale) { buttons(onTop: true, scale) }
            }
        }
        .frame(width: size.width * scale, height: size.height * scale)
        .opacity(tab.isStreaming ? 1 : 0.35)
        .overlay { if !tab.isStreaming { SimulatorPowerView(tab: tab) } }
    }

    /// Something drawn upright, turned the way the device is.
    private func art(_ scale: CGFloat, @ViewBuilder _ content: () -> some View) -> some View {
        ZStack(content: content)
            .frame(width: upright.width * scale, height: upright.height * scale)
            .rotationEffect(.degrees(Double(quarterTurns) * 90))
    }

    @ViewBuilder
    private func part(_ image: NSImage?, in rect: CGRect, _ scale: CGFloat) -> some View {
        if let image {
            Image(nsImage: image)
                .resizable()
                .frame(width: rect.width * scale, height: rect.height * scale)
                .position(x: rect.midX * scale, y: rect.midY * scale)
        }
    }

    /// The side buttons, which press the device's own.
    private func buttons(onTop: Bool, _ scale: CGFloat) -> some View {
        ForEach(chrome.buttons.filter { $0.onTop == onTop }, id: \.name) { button in
            part(button.image, in: button.frame, scale)
                .modifier(SimulatorBezelButton(tab: tab, button: button))
                .allowsHitTesting(tab.isStreaming)
        }
    }

    private func screen(_ scale: CGFloat) -> some View {
        let rect = chrome.screen
        let size = turned(rect.size)
        return ZStack {
            Color.black
            if tab.isStreaming {
                T3StreamView(stream: tab.stream).id(ObjectIdentifier(tab.stream))
            }
        }
        .frame(width: size.width * scale, height: size.height * scale)
        .mask {
            Group {
                if let mask = chrome.screenMask {
                    Image(nsImage: mask).resizable()
                } else {
                    RoundedRectangle(cornerRadius: chrome.screenCornerRadius * scale)
                }
            }
            .frame(width: rect.width * scale, height: rect.height * scale)
            .rotationEffect(.degrees(Double(quarterTurns) * 90))
        }
        .offset(screenOffset(scale))
    }

    /// How far the screen's middle is from the bezel's, which its buttons can push off center.
    private func screenOffset(_ scale: CGFloat) -> CGSize {
        guard showsBezel else { return .zero }
        let x = (chrome.screen.midX - chrome.size.width / 2) * scale
        let y = (chrome.screen.midY - chrome.size.height / 2) * scale
        return switch quarterTurns {
        case 1: CGSize(width: -y, height: x)
        case 2: CGSize(width: -x, height: -y)
        case 3: CGSize(width: y, height: -x)
        default: CGSize(width: x, height: y)
        }
    }
}

/// Holds one of the device's buttons down for as long as the user does.
private struct SimulatorBezelButton: ViewModifier {
    let tab: SimulatorTab
    let button: SimulatorChrome.Button
    @GestureState private var isPressed = false

    func body(content: Content) -> some View {
        content
            .brightness(isPressed ? -0.2 : 0)
            .gesture(DragGesture(minimumDistance: 0).updating($isPressed) { _, isPressed, _ in isPressed = true })
            .onChange(of: isPressed) { tab.press(button, down: isPressed) }
    }
}

/// What a device that isn't showing is up to, with a button to boot it.
private struct SimulatorPowerView: View {
    let tab: SimulatorTab

    var body: some View {
        if let device = tab.device {
            ContentUnavailableView {
                Label(device.name, systemImage: device.symbol)
            } description: {
                Text(!tab.isChangingPower ? "\(device.version) · \(device.booted ? "Booted" : "Shut Down")"
                     : device.booted ? "Connecting…" : "Starting…")
            } actions: {
                if tab.isChangingPower {
                    ProgressView().controlSize(.small)
                } else {
                    Button(device.booted ? "Open" : "Boot", action: tab.open)
                }
            }
        }
    }
}

// MARK: - Controls

/// The device's own controls below it, grouped as Device Hub groups them:
/// Home and a screenshot; rotation and a foldable's poses; then the rest in
/// a menu. How big it shows is up in the toolbar.
private struct SimulatorControls: View {
    let tab: SimulatorTab
    @State private var isSavingScreenshot = false

    var body: some View {
        let isReady = tab.isStreaming && tab.stream.screen != nil
        GlassEffectContainer {
            HStack(spacing: 8) {
                group {
                    control("Home (⇧⌘H)", "house") { tab.press("home") }
                    control("Save Screenshot to Desktop", "camera.viewfinder") { saveScreenshot() }
                        .disabled(isSavingScreenshot)
                }
                .disabled(!isReady)
                if tab.device?.platform == "ios" {
                    group {
                        // Device Hub's rotate symbol turns clockwise: this one mirrored.
                        control("Rotate (⌘→)", "rectangle.portrait.rotate", mirrored: true) { tab.rotate(clockwise: true) }
                        if let foldPose = tab.foldPose {
                            Divider()
                                .frame(height: 18)
                                .padding(.horizontal, 4)
                            ForEach(SimulatorTab.FoldPose.allCases, id: \.self) { pose in
                                control(pose.title, pose.symbol, tint: foldPose == pose ? .accentColor : nil) { tab.fold(to: pose) }
                            }
                        }
                    }
                    .disabled(!isReady)
                }
                // Boots it, among the rest, so it's there while it's shut down too.
                group {
                    SimulatorMoreMenu(tab: tab, isReady: isReady)
                }
            }
        }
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
        .accessibilityLabel(title)
    }

    private func saveScreenshot() {
        isSavingScreenshot = true
        Task {
            await tab.saveScreenshot()
            isSavingScreenshot = false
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
            .scaleEffect(x: mirrored ? -1 : 1)
            .frame(width: 34, height: 30)
            .contentShape(Rectangle())
    }
}

/// The simulator's settings and less used buttons, in an island of its own after its controls.
private struct SimulatorMoreMenu: View {
    let tab: SimulatorTab
    let isReady: Bool
    @AppStorage(SimulatorTabView.bezelKey) private var showsBezel = true
    @State private var appearance: String?
    @State private var askingForURL = false
    @State private var url = ""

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
        .task(id: isReady ? tab.device?.key : nil) {
            appearance = isReady ? await tab.appearance() : nil
        }
        .alert("Open URL", isPresented: $askingForURL) {
            TextField("https://… or myapp://", text: $url)
            Button("Open") { Task { await tab.open(url: url) } }
            Button("Cancel", role: .cancel) {}
        }
    }

    @ViewBuilder
    private var menu: some View {
        Group {
            Picker("Appearance", selection: Binding {
                appearance ?? "light"
            } set: { value in
                appearance = value
                Task {
                    await tab.setAppearance(value)
                    appearance = await tab.appearance()
                }
            }) {
                Label("Light", systemImage: "sun.max").tag("light")
                Label("Dark", systemImage: "moon").tag("dark")
            }
            .pickerStyle(.inline)

            if tab.device?.platform == "ios" {
                Button("Rotate Left", systemImage: "rotate.left") { tab.rotate(clockwise: false) }
                Button("Rotate Right", systemImage: "rotate.right") { tab.rotate(clockwise: true) }
            }
            Button("Open URL…", systemImage: "link") { askingForURL = true }

            Section("Buttons") {
                Button("Side Button", systemImage: "lock") { tab.press("power") }
                if tab.device?.platform == "ios" {
                    Button("Siri", systemImage: "waveform") { tab.press("siri") }
                    Button("Volume Up", systemImage: "speaker.plus") { tab.press("volumeUp") }
                    Button("Volume Down", systemImage: "speaker.minus") { tab.press("volumeDown") }
                }
            }
        }
        .disabled(!isReady)
        .labelStyle(.titleAndIcon)

        Section {
            Toggle("Show Bezel", systemImage: "iphone", isOn: $showsBezel)
            if tab.isStreaming {
                Button("Shut Down", systemImage: "power", action: tab.shutDown)
            } else {
                Button(tab.device?.booted == true ? "Open" : "Boot", systemImage: "power", action: tab.open)
                    .disabled(tab.isChangingPower)
            }
        }
        .labelStyle(.titleAndIcon)
    }
}

// MARK: - Picker

/// A menu of T3's simulators, booted first, that shows the chosen one in the tab.
private struct SimulatorPicker<Title: View>: View {
    let tab: SimulatorTab
    @ViewBuilder let label: Title
    @Environment(AppModel.self) private var app

    var body: some View {
        let devices = tab.host.devices?.devices ?? []
        let booted = devices.filter(\.booted)
        // In the list's order, iPhones' runtimes first.
        let others = Dictionary(grouping: devices.filter { !$0.booted }, by: \.version)
        let versions = devices.map(\.version).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        Menu {
            if devices.isEmpty {
                Text("No Simulators")
            }
            if !booted.isEmpty {
                Section("Booted") { rows(booted) }
            }
            ForEach(versions, id: \.self) { version in
                if let devices = others[version] {
                    Section(version) { rows(devices) }
                }
            }
        } label: {
            label
        }
    }

    private func rows(_ devices: [T3Device]) -> some View {
        ForEach(devices, id: \.key) { device in
            Toggle(isOn: Binding {
                tab.device?.key == device.key
            } set: { _ in
                app.show(device, in: tab)
            }) {
                Label(device.booted ? "\(device.name) (\(device.version))" : device.name, systemImage: device.symbol)
            }
        }
    }
}

/// Which simulator the tab shows, in the toolbar in the title's place.
struct SimulatorToolbarPicker: View {
    let tab: SimulatorTab

    var body: some View {
        let device = tab.device
        SimulatorPicker(tab: tab) {
            Label {
                HStack(spacing: 5) {
                    Text(device?.name ?? "Choose Simulator")
                    if let version = device?.version {
                        Text(version).foregroundStyle(.secondary)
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
