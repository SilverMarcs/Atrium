import AppKit
import CoreImage
import CoreVideo
import IOSurface

/// A simulator's picture, as surfaces the app displays directly. Apple
/// simulators share their framebuffer through SimulatorKit. Android supplies
/// decoded video frames.
///
/// Framebuffer discovery and selection follow serve-sim's FrameCapture
/// (https://github.com/EvanBacon/serve-sim, Apache-2.0), without its encoders.
@MainActor
final class SimulatorScreen {
    /// The surface the screen draws into, once it has one.
    private(set) var surface: IOSurface?
    /// The screen's size in pixels, which the device type gives before any
    /// frame: a foldable's inner screen's once it shows that one.
    private(set) var nativeSize: CGSize
    /// The device type's main screen: a foldable's cover.
    private let mainSize: CGSize
    private let isFoldable: Bool
    /// A foldable shows its inner screen while open. Its framebuffer is
    /// stored turned a quarter turn counterclockwise.
    private(set) var showsInnerScreen = false
    /// A foldable's lit screen changed, inner or not.
    var onInnerScreenChange: ((Bool) -> Void)?
    private var litCheck: Task<Void, Never>?
    /// Points per pixel row, such as 3 on most iPhones.
    private let scale: CGFloat
    private let android: AndroidEmulator?
    /// Android's latest frame, whose surface the decoder reuses once nothing holds it.
    private(set) var frameBuffer: CVPixelBuffer?

    private let device: NSObject?
    private var descriptors: [NSObject] = []
    private var callbackIDs: [ObjectIdentifier: UUID] = [:]
    private var viewers: [UUID: () -> Void] = [:]
    private var settle: Task<Void, Never>?
    /// When the simulator last drew.
    private var lastFrame = ContinuousClock.now
    private var lastSeed: UInt32 = 0
    /// How many times the picture has changed while followed.
    private(set) var changes = 0
    /// Wires the framebuffer again while no frame has come, which happens
    /// right after boot, when the display ports appear late.
    private var rewire: Task<Void, Never>?
    /// Stops reading the screen a while after a screenshot, when nothing shows it.
    private var idleStop: Task<Void, Never>?

    init(device: NSObject) {
        self.device = device
        android = nil
        let type = device.value(forKey: "deviceType") as? NSObject
        mainSize = Self.mainScreenSize(of: type) ?? CGSize(width: 1170, height: 2532)
        isFoldable = SimulatorDevice.isFoldable(type)
        nativeSize = mainSize
        scale = (type?.value(forKey: "mainScreenScale") as? NSNumber).map { CGFloat($0.floatValue) } ?? 3
    }

    init(android: AndroidEmulator) {
        self.android = android
        device = nil
        isFoldable = false
        mainSize = android.pixels
        nativeSize = mainSize
        scale = 1
        android.onFrame = { [weak self] buffer in
            guard let self, let shared = CVPixelBufferGetIOSurface(buffer) else { return }
            frameBuffer = buffer
            surface = unsafeBitCast(shared.takeUnretainedValue(), to: IOSurface.self)
            nativeSize = CGSize(width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer))
            changes += 1
            lastFrame = .now
            for onFrame in viewers.values { onFrame() }
        }
    }

    isolated deinit {
        stop()
        idleStop?.cancel()
    }

    /// The screen's size in points, upright.
    var pointSize: CGSize { android?.pointSize ?? CGSize(width: nativeSize.width / scale, height: nativeSize.height / scale) }

    /// The same of a foldable's cover, whichever of its screens shows.
    var mainPointSize: CGSize { CGSize(width: mainSize.width / scale, height: mainSize.height / scale) }

    var isRunning: Bool { android?.stream != nil || !descriptors.isEmpty }

    /// Calls `onFrame` on the main thread each time the screen changes, until
    /// `removeViewer` with the returned ID.
    func addViewer(_ onFrame: @escaping () -> Void) -> UUID {
        let id = UUID()
        viewers[id] = onFrame
        idleStop?.cancel()
        start()
        if surface != nil { onFrame() }
        return id
    }

    func removeViewer(_ id: UUID) {
        viewers[id] = nil
        guard viewers.isEmpty else { return }
        if android == nil { stop() } else { stopWhenIdle() }
    }

    func attach(_ connection: AndroidConnection?) {
        guard let android, android.device != connection else { return }
        stop()
        android.attach(connection)
        if !viewers.isEmpty { start() }
    }

    /// The screen as it is now, upright as the simulator draws it, waiting a
    /// moment for a first frame when nothing was showing it.
    func image() async -> CGImage? {
        let wasRunning = isRunning
        start()
        for _ in 0..<20 where surface == nil {
            try? await Task.sleep(for: .milliseconds(50))
            if android == nil { resolveSurface() }
        }
        if !wasRunning, viewers.isEmpty { stopWhenIdle() }
        guard let surface else { return nil }
        let image = CIImage(ioSurface: unsafeBitCast(surface, to: IOSurfaceRef.self))
        return Self.imageContext.createCGImage(image, from: image.extent)
    }

    /// Starts following the screen ahead of an action, so `waitUntilStill`
    /// sees every frame it sets off.
    func watch() {
        if !isRunning {
            start()
            lastFrame = .now
        }
        if viewers.isEmpty { stopWhenIdle() }
    }

    /// Waits until the simulator stops drawing for a moment, as it does
    /// once an animation, a keyboard or a load ends, or until `timeout`.
    func waitUntilStill(minimum: Duration = .milliseconds(350), quiet: Duration = .milliseconds(300), timeout: Duration = .seconds(4)) async {
        let wasRunning = isRunning
        start()
        // Frames only count once they're being watched, so the wait starts now.
        if !wasRunning { lastFrame = .now }
        let deadline = ContinuousClock.now + timeout
        // A stationary screen before a launch transition or debounced search
        // starts isn't the end of that transition.
        try? await Task.sleep(for: max(quiet, minimum))
        // Android sends repeated video frames even when idle. UI Automator
        // waits for the interface to settle before reading its hierarchy.
        while android == nil, !Task.isCancelled, ContinuousClock.now < deadline, ContinuousClock.now - lastFrame < quiet {
            try? await Task.sleep(for: .milliseconds(50))
        }
        if !wasRunning, viewers.isEmpty { stopWhenIdle() }
    }

    // MARK: - Framebuffer

    private func start() {
        if let android { android.prepare(); return }
        guard descriptors.isEmpty else { return }
        wire()
        rewire?.cancel()
        rewire = Task { [weak self] in
            for _ in 0..<10 {
                try? await Task.sleep(for: .seconds(1))
                guard let self, !Task.isCancelled, isRunning else { return }
                if surface != nil { return }
                wire()
            }
        }
    }

    private func stop() {
        android?.disconnect()
        frameBuffer = nil
        rewire?.cancel()
        rewire = nil
        unregister()
        descriptors = []
        surface = nil
        settle?.cancel()
        litCheck?.cancel()
        litCheck = nil
    }

    private func stopWhenIdle() {
        idleStop?.cancel()
        idleStop = Task { [weak self] in
            repeat {
                guard (try? await Task.sleep(for: .seconds(30))) != nil else { return }
            } while self?.android?.connecting == true
            guard let self, viewers.isEmpty else { return }
            stop()
        }
    }

    /// Registers for frames on every display port. Registering is what makes
    /// SimulatorKit connect a port's surface, so before it there's none to read.
    private func wire() {
        unregister()
        guard let device, let io = device.perform(NSSelectorFromString("io"))?.takeUnretainedValue() as? NSObject else { return }
        io.perform(NSSelectorFromString("updateIOPorts"))
        let ports = io.value(forKey: "deviceIOPorts") as? [NSObject] ?? []
        descriptors = ports.compactMap { port in
            guard port.responds(to: NSSelectorFromString("portIdentifier")),
                  let identifier = port.perform(NSSelectorFromString("portIdentifier"))?.takeUnretainedValue(),
                  "\(identifier)" == "com.apple.framebuffer.display",
                  let descriptor = port.perform(NSSelectorFromString("descriptor"))?.takeUnretainedValue() as? NSObject,
                  descriptor.responds(to: NSSelectorFromString("framebufferSurface"))
            else { return nil }
            return descriptor
        }
        for descriptor in descriptors {
            let id = UUID()
            callbackIDs[ObjectIdentifier(descriptor)] = id
            let frame: @convention(block) () -> Void = { [weak self] in
                MainActor.assumeIsolated { self?.frameArrived() }
            }
            let surfacesChanged: @convention(block) () -> Void = { [weak self] in
                MainActor.assumeIsolated {
                    self?.resolveSurface()
                    self?.frameArrived()
                }
            }
            let propertiesChanged: @convention(block) () -> Void = {}
            (descriptor as AnyObject).registerScreenCallbacks(
                uuid: id, callbackQueue: .main, frameCallback: frame,
                surfacesChangedCallback: surfacesChanged, propertiesChangedCallback: propertiesChanged
            )
        }
        resolveSurface()
        frameArrived()
    }

    private func unregister() {
        let selector = NSSelectorFromString("unregisterScreenCallbacksWithUUID:")
        for descriptor in descriptors {
            if let id = callbackIDs[ObjectIdentifier(descriptor)], descriptor.responds(to: selector) {
                descriptor.perform(selector, with: id)
            }
        }
        callbackIDs = [:]
    }

    /// Picks the port drawing the device's own screen: Xcode 27 can also
    /// show a much larger presentation surface while Device Hub resizes, so
    /// the device type's native size wins over the largest. A foldable shows
    /// whichever of its two screens is lit.
    private func resolveSurface() {
        if isFoldable, let inner = innerScreen, let cover = descriptor(named: Self.coverName) {
            let shown = showsInnerScreen ? inner : cover
            surface = Self.surface(of: shown)
            if let surface { nativeSize = CGSize(width: IOSurfaceGetWidth(surface), height: IOSurfaceGetHeight(surface)) }
            return
        }
        let surfaces = descriptors.compactMap(Self.surface(of:))
        let native = surfaces.first { surface in
            let size = CGSize(width: IOSurfaceGetWidth(surface), height: IOSurfaceGetHeight(surface))
            return size == mainSize || size == CGSize(width: mainSize.height, height: mainSize.width)
        }
        surface = native ?? surfaces.max { IOSurfaceGetWidth($0) * IOSurfaceGetHeight($0) < IOSurfaceGetWidth($1) * IOSurfaceGetHeight($1) }
    }

    private func frameArrived() {
        if surface == nil { resolveSurface() }
        guard let surface else { return }
        // The simulator calls back for frames that change nothing too.
        let seed = IOSurfaceGetSeed(surface)
        if seed != lastSeed {
            lastSeed = seed
            lastFrame = .now
            changes += 1
        }
        for onFrame in viewers.values { onFrame() }
        // A frame can be announced before its pixels land, and the last one
        // of a change has no frame after it, so each change redraws once more.
        settle?.cancel()
        settle = Task { [weak self] in
            guard (try? await Task.sleep(for: .milliseconds(80))) != nil, let self else { return }
            for onFrame in viewers.values { onFrame() }
        }
        checkLitScreen()
    }

    // MARK: - Foldables

    private static let coverName = "primary"
    /// A foldable's inner screen's name among its displays.
    static let innerName = "primary-1"

    /// A foldable's inner screen, which other devices don't have.
    private var innerScreen: NSObject? { descriptor(named: Self.innerName) }

    /// The screen ID touches go to: the shown screen's, which is 0 but for a
    /// foldable's inner screen.
    var touchScreenID: UInt64 {
        let selector = NSSelectorFromString("screenID")
        guard showsInnerScreen,
              let properties = innerScreen?.perform(NSSelectorFromString("screenProperties"))?.takeUnretainedValue() as? NSObject,
              properties.responds(to: selector) else { return 0 }
        typealias GetID = @convention(c) (AnyObject, Selector) -> UInt32
        return UInt64(unsafeBitCast(properties.method(for: selector), to: GetID.self)(properties, selector))
    }

    private func descriptor(named name: String) -> NSObject? {
        descriptors.first { descriptor in
            let properties = descriptor.perform(NSSelectorFromString("screenProperties"))?.takeUnretainedValue() as? NSObject
            return properties.map { $0.responds(to: NSSelectorFromString("deviceName")) } == true
                && properties?.perform(NSSelectorFromString("deviceName"))?.takeUnretainedValue() as? String == name
        }
    }

    private static func surface(of descriptor: NSObject) -> IOSurface? {
        guard let object = descriptor.perform(NSSelectorFromString("framebufferSurface"))?.takeUnretainedValue() else { return nil }
        return unsafeBitCast(object, to: IOSurface.self)
    }

    /// Shows whichever of a foldable's screens is lit, a moment after either
    /// draws. The one that's off is black: its backlight state never changes.
    private func checkLitScreen() {
        guard isFoldable, litCheck == nil else { return }
        litCheck = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard let self, !Task.isCancelled else { return }
            litCheck = nil
            guard let inner = innerScreen.flatMap(Self.surface(of:)),
                  let cover = descriptor(named: Self.coverName).flatMap(Self.surface(of:)) else { return }
            let innerLit = Self.isLit(inner), coverLit = Self.isLit(cover)
            // While both draw, the fold is still moving.
            guard innerLit != coverLit, innerLit != showsInnerScreen else { return }
            showsInnerScreen = innerLit
            resolveSurface()
            onInnerScreenChange?(innerLit)
            for onFrame in viewers.values { onFrame() }
        }
    }

    private static let imageContext = CIContext(options: [.cacheIntermediates: false])

    /// Whether any pixel of a screen is brighter than black.
    private static func isLit(_ surface: IOSurface) -> Bool {
        let image = CIImage(ioSurface: unsafeBitCast(surface, to: IOSurfaceRef.self))
        let brightest = image.applyingFilter("CIAreaMaximum", parameters: [kCIInputExtentKey: CIVector(cgRect: image.extent)])
        var pixel = [UInt8](repeating: 0, count: 4)
        imageContext.render(brightest, toBitmap: &pixel, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                          format: .RGBA8, colorSpace: nil)
        return pixel[0] > 8 || pixel[1] > 8 || pixel[2] > 8
    }

    /// `SimDeviceType.mainScreenSize`: the screen's pixels, returned as a
    /// struct, so it's called through its implementation.
    private static func mainScreenSize(of type: NSObject?) -> CGSize? {
        let selector = NSSelectorFromString("mainScreenSize")
        guard let type, type.responds(to: selector) else { return nil }
        typealias GetSize = @convention(c) (AnyObject, Selector) -> CGSize
        let size = unsafeBitCast(type.method(for: selector), to: GetSize.self)(type, selector)
        guard size.width > 0, size.height > 0, size.width.isFinite, size.height.isFinite else { return nil }
        return CGSize(width: size.width.rounded(), height: size.height.rounded())
    }
}

/// SimulatorKit's framebuffer descriptor, for the callback registration
/// that takes blocks.
@objc private protocol FramebufferDescriptor {
    @objc(registerScreenCallbacksWithUUID:callbackQueue:frameCallback:surfacesChangedCallback:propertiesChangedCallback:)
    func registerScreenCallbacks(
        uuid: UUID,
        callbackQueue: DispatchQueue,
        frameCallback: @convention(block) @escaping () -> Void,
        surfacesChangedCallback: @convention(block) @escaping () -> Void,
        propertiesChangedCallback: @convention(block) @escaping () -> Void
    )
}
