import AppKit
import AVFoundation
import CoreImage
import UniformTypeIdentifiers

/// One simulator as Diffs shows and drives it: its screen, its input, its
/// bezel and which way it's turned. Every chat showing the same simulator
/// shares one session.
@MainActor
@Observable
final class SimulatorSession {
    let udid: String
    private(set) var device: SimulatorDevice
    /// How far the device is turned clockwise, in quarter turns.
    private(set) var quarterTurns = 0 {
        didSet { if quarterTurns != oldValue, !isAdoptingTurns { onTurn?(quarterTurns) } }
    }
    /// Diffs turned it, which its other half needs to know: the device doesn't say.
    @ObservationIgnored var onTurn: ((Int) -> Void)?
    @ObservationIgnored private var isAdoptingTurns = false
    @ObservationIgnored var straightens = false
    /// A foldable shows its inner screen, lit while it's open, rather than its cover.
    private(set) var showsInnerScreen = false
    /// Whether Diffs is booting or shutting it down.
    private(set) var isChangingPower = false
    /// Booted, but iOS is still bringing up its home screen, which takes
    /// a while after CoreSimulator calls it booted and ignores touches meanwhile.
    private(set) var isStarting = false
    private(set) var isOpening = false
    @ObservationIgnored private var starting: Task<Void, Never>?
    @ObservationIgnored let screen: SimulatorScreen
    @ObservationIgnored let input: any DeviceInput
    var appleInput: SimulatorInput? { input as? SimulatorInput }
    var android: AndroidEmulator? { input as? AndroidEmulator }
    @ObservationIgnored let chrome: SimulatorChrome
    /// A foldable's bezel around its inner screen, when Xcode has one.
    @ObservationIgnored let innerChrome: SimulatorChrome?
    /// CoreSimulator's `SimDevice`, which the screen, input and accessibility reads go through.
    @ObservationIgnored nonisolated(unsafe) let simDevice: NSObject?
    @ObservationIgnored private var notificationID: UInt?
    /// The elements the agent's latest snapshot named, by ref, in points.
    @ObservationIgnored var lastOutline: Outline?
    /// When an agent last used it, which keeps it open for a while when no chat shows it.
    @ObservationIgnored var lastAgentUse = Date.distantPast

    init(android device: SimulatorDevice) {
        udid = device.udid
        self.device = device
        simDevice = nil
        let emulator = AndroidEmulator()
        input = emulator
        screen = SimulatorScreen(android: emulator)
        chrome = .plain(screen: screen.pointSize)
        innerChrome = nil
        screen.attach(device.connection)
    }

    func updateAndroid(_ updated: SimulatorDevice) {
        guard !isChangingPower, updated != device else { return }
        device = updated
        lastOutline = nil
        screen.attach(device.connection)
        if !isBooted, isRecording { Task { await stopRecording() } }
    }

    init(apple: SimulatorKit.AppleDevice) {
        let simDevice = apple.handle
        let device = apple.device
        udid = device.udid
        self.device = device
        self.simDevice = simDevice
        screen = SimulatorScreen(device: simDevice)
        let appleInput = SimulatorInput(device: simDevice)
        input = appleInput
        chrome = SimulatorChrome.load(for: simDevice, screen: screen.pointSize)
        innerChrome = device.isFoldable ? SimulatorChrome.loadInner(for: simDevice) : nil
        screen.onInnerScreenChange = { [weak self] inner in
            guard let self else { return }
            lastOutline = nil
            appleInput.touchScreen = screen.touchScreenID
            showsInnerScreen = inner
        }
        watchState()
        if device.state == .booting { followStartUp() }
    }

    isolated deinit {
        unwatchState()
        recording?.interrupt()
        // Whatever uses the simulator next expects it upright.
        if quarterTurns != 0, straightens {
            appleInput?.rotate(to: .portrait)
            onTurn?(0)
        }
    }

    var isBooted: Bool { device.state == .booted }

    // MARK: - Power

    func boot() async throws {
        guard device.state == .shutdown else { return }
        isChangingPower = true
        defer { isChangingPower = false }
        if device.isAndroid {
            guard let sdk = AndroidSDK.installed else { throw SimulatorError("Install the Android SDK first.") }
            device.state = .booting
            do {
                let connection = try await sdk.boot(device.name)
                device = SimulatorDevice(avd: device.name, connection: connection)
                screen.attach(connection)
            } catch {
                device.state = .shutdown
                throw error
            }
            return
        }
        try await SimulatorKit.simctl(["boot", udid])
        refreshState()
    }

    func shutDown() async throws {
        guard device.state == .booted else { return }
        isChangingPower = true
        defer { isChangingPower = false }
        if let connection = device.connection {
            if isRecording { await stopRecording() }
            await android?.restoreAutoRotation()?.value
            try await connection.shutdown(avd: device.name)
            screen.attach(nil)
            device = SimulatorDevice(avd: device.name, connection: nil)
            lastOutline = nil
            return
        }
        try await SimulatorKit.simctl(["shutdown", udid])
        refreshState()
    }

    /// Follows the simulator booting and shutting down, whoever does it.
    private func watchState() {
        let selector = NSSelectorFromString("registerNotificationHandlerOnQueue:handler:")
        guard let simDevice, simDevice.responds(to: selector) else { return }
        let handler: @convention(block) (NSDictionary?) -> Void = { [weak self] info in
            guard info?["notification"] as? String == "device_state" else { return }
            MainActor.assumeIsolated { self?.refreshState() }
        }
        typealias Register = @convention(c) (AnyObject, Selector, AnyObject, AnyObject) -> UInt
        notificationID = unsafeBitCast(simDevice.method(for: selector), to: Register.self)(
            simDevice, selector, DispatchQueue.main, handler as AnyObject)
    }

    private func unwatchState() {
        let selector = NSSelectorFromString("unregisterNotificationHandler:error:")
        guard let notificationID, let simDevice, simDevice.responds(to: selector) else { return }
        typealias Unregister = @convention(c) (AnyObject, Selector, UInt, AutoreleasingUnsafeMutablePointer<NSError?>) -> ObjCBool
        var error: NSError?
        _ = unsafeBitCast(simDevice.method(for: selector), to: Unregister.self)(simDevice, selector, notificationID, &error)
    }

    private func refreshState() {
        guard let simDevice, let updated = SimulatorDevice(device: simDevice) else { return }
        if updated.state != .booted {
            quarterTurns = 0
            if isRecording { Task { await stopRecording() } }
        }
        if updated.state == .booting || (updated.state == .booted && device.state != .booted && !isStarting) {
            followStartUp()
        } else if updated.state != .booted, updated.state != .booting {
            starting?.cancel()
            isStarting = false
        }
        device = updated
    }

    /// Marks the simulator as starting until its screen has drawn the home
    /// screen and gone still: a burst of frames, then a quiet moment.
    private func followStartUp() {
        guard starting == nil else { return }
        isStarting = true
        appleInput?.prepare()
        starting = Task { [weak self] in
            let deadline = ContinuousClock.now + .seconds(30)
            while let self, !Task.isCancelled, ContinuousClock.now < deadline {
                if device.state == .booted {
                    screen.watch()
                    if screen.changes >= 30 {
                        await screen.waitUntilStill(quiet: .seconds(2), timeout: .seconds(15))
                        break
                    }
                }
                try? await Task.sleep(for: .milliseconds(250))
            }
            self?.isStarting = false
            self?.starting = nil
        }
    }

    // MARK: - Controls

    /// Turns the device a quarter turn, as Simulator's Rotate Left and Right do.
    func rotate(clockwise: Bool) {
        lastOutline = nil
        if let android { return android.rotate(clockwise: clockwise) }
        quarterTurns = (quarterTurns + (clockwise ? 1 : 3)) % 4
        appleInput?.rotate(to: orientation)
    }

    /// Takes in a turn the device has already made.
    func adopt(quarterTurns: Int) {
        guard quarterTurns != self.quarterTurns, android == nil else { return }
        isAdoptingTurns = true
        defer { isAdoptingTurns = false }
        self.quarterTurns = quarterTurns
        lastOutline = nil
    }

    private var orientation: SimulatorInput.Orientation {
        switch quarterTurns {
        case 1: .landscapeLeft
        case 2: .upsideDown
        case 3: .landscapeRight
        default: .portrait
        }
    }

    /// How a foldable device is folded, as Device Hub's poses set its hinge.
    enum FoldPose: CaseIterable {
        case closed, open

        var degrees: Double { self == .closed ? 0 : 180 }
        var title: String { self == .closed ? "Close" : "Open" }
        var symbol: String { self == .closed ? "iphone.duo" : "iphone.duo.open.landscape" }
    }

    /// How a foldable is folded, going by which of its screens is lit.
    var foldPose: FoldPose? {
        guard device.isFoldable else { return nil }
        return showsInnerScreen ? .open : .closed
    }

    /// Folds a foldable device. The screen it lights shows once it draws.
    func fold(to pose: FoldPose) {
        guard device.isFoldable else { return }
        screen.watch()
        appleInput?.setHinge(degrees: pose.degrees)
    }

    /// The bezel around the screen that shows: a foldable's inner screen has its own.
    var shownChrome: SimulatorChrome {
        if android != nil { return .plain(screen: screen.pointSize) }
        return showsInnerScreen ? innerChrome ?? .plain(screen: screen.pointSize) : chrome
    }

    /// How far the screen as stored is drawn turned clockwise, in quarter
    /// turns: the device's turn, and one more for a foldable's inner screen.
    var screenTurns: Int { (quarterTurns + (showsInnerScreen ? 1 : 0)) % 4 }

    /// The screen's size in points as it's turned now.
    var turnedPointSize: CGSize {
        let size = screen.pointSize
        return screenTurns % 2 == 0 ? size : CGSize(width: size.height, height: size.width)
    }

    /// A point on the screen as it's turned now, in points, as the simulator's
    /// upright screen takes it: a fraction of its width and height.
    func screenFraction(ofPoint point: CGPoint) -> CGPoint {
        let size = turnedPointSize
        return uprightFraction(ofTurned: CGPoint(x: point.x / size.width, y: point.y / size.height))
    }

    /// Undoes the turn: a fraction of the turned screen to one of the upright screen.
    private func uprightFraction(ofTurned point: CGPoint) -> CGPoint {
        switch screenTurns {
        case 1: CGPoint(x: point.y, y: 1 - point.x)
        case 2: CGPoint(x: 1 - point.x, y: 1 - point.y)
        case 3: CGPoint(x: 1 - point.y, y: point.x)
        default: point
        }
    }

    /// The upright screen edge that's at the bottom as the device is turned,
    /// where swiping up goes home.
    var bottomEdge: SimulatorInput.Edge {
        switch screenTurns {
        case 1: .right
        case 2: .top
        case 3: .left
        default: .bottom
        }
    }

    /// Copies the Mac's clipboard text into the simulator's, for pasting there.
    func pasteMacClipboard() async {
        guard let text = NSPasteboard.general.string(forType: .string) else { return }
        if let android {
            try? android.paste(text)
            return
        }
        _ = try? await SimulatorKit.simctl(["pbcopy", udid], input: Data(text.utf8))
    }

    /// Light or dark, as the simulator is set.
    func appearance() async -> String? {
        if let connection = device.connection {
            let night = try? await connection.shell("cmd", "uimode", "night")
            return night?.hasSuffix("yes") == true ? "dark" : "light"
        }
        return try? await SimulatorKit.simctl(["ui", udid, "appearance"])
    }

    func setAppearance(_ appearance: String) async throws {
        if let connection = device.connection {
            _ = try await connection.shell("cmd", "uimode", "night", appearance == "dark" ? "yes" : "no")
            return
        }
        try await SimulatorKit.simctl(["ui", udid, "appearance", appearance])
    }

    func open(url: String) async throws {
        isOpening = true
        defer { isOpening = false }
        if let connection = device.connection {
            let result = try await connection.shell("am", "start", "-a", "android.intent.action.VIEW", "-d", url)
            if result.contains("Error:") { throw SimulatorError(result) }
        } else {
            try await SimulatorKit.simctl(["openurl", udid, url])
        }
        await screen.waitUntilStill(minimum: .seconds(1))
    }

    func launch(bundleID: String) async throws {
        isOpening = true
        defer { isOpening = false }
        if let connection = device.connection {
            let result = try await connection.shell("am", "start", "-a", "android.intent.action.MAIN", "-c",
                                                    "android.intent.category.LAUNCHER", "-p", bundleID)
            if result.contains("Error:") { throw SimulatorError(result) }
        } else {
            try await SimulatorKit.simctl(["launch", udid, bundleID])
        }
        await screen.waitUntilStill(minimum: .seconds(1))
    }

    // MARK: - Recording

    /// Whether the screen is being recorded to a movie.
    var isRecording: Bool { recording != nil || androidRecording != nil }
    private var androidRecording: ScreenRecording?
    /// The chat whose agent is recording, or nil while the user is.
    private(set) var recordingChat: String?
    @ObservationIgnored private var recordingFile: URL?
    @ObservationIgnored private var recordingLimit: Task<Void, Never>?
    private var recording: Process?
    @ObservationIgnored private var recordingViewer: UUID?

    /// Records the screen to a movie until `stopRecording`, as `simctl io recordVideo` does,
    /// and returns where the movie lands: the user's on the Desktop; an agent's
    /// in a temporary folder, scaled down for chats, stopping by itself after
    /// `AgentRecordings.limit`.
    @discardableResult
    func startRecording(for chat: String? = nil) throws -> URL {
        guard !isRecording, isBooted else { throw SimulatorError("\(device.name) is \(isBooted ? "already being recorded" : "shut down").") }
        if android != nil {
            let file = chat == nil
                ? Self.desktopFile("Simulator Recording", device: device.name, extension: "mp4")
                : try AgentRecordings.temporaryFile(in: "Diffs Simulator Recordings", extension: "mp4")
            let viewer = screen.addViewer {}
            defer { if androidRecording == nil { screen.removeViewer(viewer) } }
            androidRecording = try ScreenRecording(file: file, points: turnedPointSize, limit: nil,
                active: { [weak self] in self != nil }) { [weak screen] _ in await screen?.image() }
            recordingViewer = viewer
            beginRecording(for: chat)
            return file
        }
        let file = chat == nil
            ? Self.desktopFile("Simulator Recording", device: device.name, extension: "mov")
            : try AgentRecordings.temporaryFile(in: "Diffs Simulator Recordings", extension: "mov")
        let process = SimulatorKit.simctlProcess(["io", udid, "recordVideo", "--codec=h264", "--force", file.path(percentEncoded: false)])
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, recording === process else { return }
                recording = nil
                recordingChat = nil
                recordingLimit?.cancel()
            }
        }
        try process.run()
        recording = process
        recordingFile = file
        beginRecording(for: chat)
        return chat == nil ? file : Self.chatMovie(for: file)
    }

    private func beginRecording(for chat: String?) {
        recordingChat = chat
        guard chat != nil else { return }
        recordingLimit = Task { [weak self] in
            guard (try? await Task.sleep(for: AgentRecordings.limit)) != nil else { return }
            await self?.stopRecording()
        }
    }

    /// Stops recording; the movie is written once `simctl` finishes it. An
    /// agent's is then scaled down to a 720p MP4 for chats.
    @discardableResult
    func stopRecording() async -> URL? {
        if let androidRecording {
            self.androidRecording = nil
            recordingChat = nil
            recordingLimit?.cancel()
            if let recordingViewer { screen.removeViewer(recordingViewer) }
            recordingViewer = nil
            return await androidRecording.stop()
        }
        guard let process = recording, let file = recordingFile else { return nil }
        let isAgents = recordingChat != nil
        recording = nil
        recordingChat = nil
        recordingLimit?.cancel()
        // simctl writes the movie out when it's interrupted, as by Control-C.
        process.interrupt()
        await Task.detached { process.waitUntilExit() }.value
        return isAgents ? await Self.scaledForChats(file) : file
    }

    /// Where an agent's movie lands once scaled down.
    private static func chatMovie(for file: URL) -> URL {
        file.deletingPathExtension().appendingPathExtension("mp4")
    }

    /// The movie as an MP4 at most 720p, replacing it; nil when it can't be read.
    private static func scaledForChats(_ movie: URL) async -> URL? {
        let scaled = chatMovie(for: movie)
        guard let export = AVAssetExportSession(asset: AVURLAsset(url: movie), presetName: AVAssetExportPreset1280x720) else { return nil }
        export.shouldOptimizeForNetworkUse = true
        defer { try? FileManager.default.removeItem(at: movie) }
        do { try await export.export(to: scaled, as: .mp4) } catch { return nil }
        return scaled
    }

    /// A file on the Desktop named as Simulator names its screenshots.
    static func desktopFile(_ kind: String, device: String, extension pathExtension: String) -> URL {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        let desktop = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Desktop")
        return desktop.appending(path: "\(kind) - \(device) - \(formatter.string(from: .now)).\(pathExtension)")
    }

    // MARK: - Screenshots

    /// The screen as it looks now, turned the way the device is, as PNG.
    /// `points` sizes it in points rather than the screen's pixels.
    func screenshot(points: Bool = false) async throws -> Data {
        guard isBooted else { throw SimulatorError("\(device.name) is shut down; boot it first.") }
        guard var image = await screen.image() else { throw SimulatorError("\(device.name) has drawn nothing yet.") }
        if screenTurns != 0 { image = Self.turned(image, quarterTurns: screenTurns) ?? image }
        if points { image = Self.scaled(image, to: turnedPointSize) ?? image }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            throw SimulatorError("Couldn't make the screenshot.")
        }
        CGImageDestinationAddImage(destination, image, nil)
        CGImageDestinationFinalize(destination)
        return data as Data
    }

    private static func turned(_ image: CGImage, quarterTurns: Int) -> CGImage? {
        let swap = quarterTurns % 2 == 1
        let width = swap ? image.height : image.width
        let height = swap ? image.width : image.height
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue) else { return nil }
        // Core Graphics turns counterclockwise for positive angles, with y up.
        context.translateBy(x: CGFloat(width) / 2, y: CGFloat(height) / 2)
        context.rotate(by: -CGFloat(quarterTurns) * .pi / 2)
        context.draw(image, in: CGRect(x: -CGFloat(image.width) / 2, y: -CGFloat(image.height) / 2,
                                       width: CGFloat(image.width), height: CGFloat(image.height)))
        return context.makeImage()
    }

    private static func scaled(_ image: CGImage, to size: CGSize) -> CGImage? {
        let width = Int(size.width.rounded()), height = Int(size.height.rounded())
        guard image.width != width || image.height != height else { return image }
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }
}
