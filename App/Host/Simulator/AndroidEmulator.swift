import CoreGraphics
import CoreVideo
import Foundation
import Observation

/// A session follows its AVD even when it is stopped and booted outside Diffs.
@Observable
final class AndroidEmulator: DeviceInput {
    private(set) var device: AndroidConnection?
    private(set) var connecting = false
    private(set) var problem: String?
    private(set) var pixels = CGSize(width: 1080, height: 2400)
    private(set) var displaySize = CGSize(width: 1080, height: 2400)
    private var density: CGFloat = 3
    var pointSize: CGSize {
        let size = (pixels.width > pixels.height) == (displaySize.width > displaySize.height)
            ? displaySize : CGSize(width: displaySize.height, height: displaySize.width)
        return CGSize(width: size.width / density, height: size.height / density)
    }
    @ObservationIgnored var onFrame: ((CVPixelBuffer) -> Void)?
    @ObservationIgnored private var reader: Task<Void, Never>?
    @ObservationIgnored private(set) var stream: AndroidStream?
    @ObservationIgnored var modifiers: UInt32 = 0
    @ObservationIgnored private var turning: Task<Void, Never>?
    @ObservationIgnored private var autoRotation: (initial: Int, locked: Int)?

    isolated deinit {
        disconnect()
        restoreAutoRotation()
    }

    func attach(_ device: AndroidConnection?) {
        guard device != self.device else { return }
        disconnect()
        restoreAutoRotation()
        self.device = device
    }

    func disconnect() {
        reader?.cancel()
        reader = nil
        stream?.close()
        stream = nil
        connecting = false
        problem = nil
        modifiers = 0
        turning?.cancel()
        turning = nil
    }

    func prepare() {
        guard let device, reader == nil else { return }
        connecting = true
        problem = nil
        let stream = AndroidStream(device: device)
        self.stream = stream
        reader = Task { [weak self, stream] in
            do {
                let deadline = ContinuousClock.now + .seconds(120)
                while try await device.shell("getprop", "sys.boot_completed") != "1" {
                    if ContinuousClock.now >= deadline { throw SimulatorError("Android didn't finish booting.") }
                    try await Task.sleep(for: .milliseconds(500))
                }
                let density = try await device.shell("wm", "density").split(whereSeparator: \.isWhitespace).last
                try Task.checkCancellation()
                let dimensions = try await device.shell("wm", "size").split(whereSeparator: \.isWhitespace).last?
                    .split(separator: "x").compactMap { Double($0) }
                try Task.checkCancellation()
                if let density, let dpi = Double(density), dpi > 0 { self?.density = dpi / 160 }
                if let dimensions, dimensions.count == 2, dimensions.allSatisfy({ $0 > 0 }) {
                    self?.displaySize = CGSize(width: dimensions[0], height: dimensions[1])
                }
                try await stream.run { [weak self, weak stream] buffer in
                    // The decoder never mutates a delivered frame. Retain it until
                    // the main actor has finished displaying it.
                    nonisolated(unsafe) let decoded = buffer
                    Task { @MainActor [weak self, weak stream] in
                        guard let self, let stream, self.stream === stream else { return }
                        let size = CGSize(width: CVPixelBufferGetWidth(decoded), height: CVPixelBufferGetHeight(decoded))
                        if self.pixels != size { self.pixels = size }
                        if self.connecting { self.connecting = false }
                        self.onFrame?(decoded)
                    }
                }
            } catch {
                guard let self, !Task.isCancelled, self.stream === stream else { return }
                problem = error.localizedDescription
                connecting = false
                self.stream = nil
                reader = nil
            }
        }
    }

    func ready() async throws -> AndroidConnection {
        guard let device else { throw SimulatorError("Open the emulator with simulator_open first.") }
        prepare()
        let deadline = ContinuousClock.now + .seconds(135)
        while connecting, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(50)) }
        if connecting { disconnect() }
        guard self.device == device, stream != nil else {
            throw SimulatorError(problem ?? "Android isn't ready. Try simulator_open again.")
        }
        return device
    }

    func rotate(clockwise: Bool) {
        guard let device else { return }
        problem = nil
        let previous = turning
        turning = Task { [weak self] in
            await previous?.value
            do {
                try Task.checkCancellation()
                let mode = try await device.shell("wm", "user-rotation")
                let current = try await device.shell("settings", "get", "system", "user_rotation")
                guard let angle = Int(current) else { throw SimulatorError("Couldn't read the Android rotation.") }
                let turn = (angle + (clockwise ? 3 : 1)) % 4
                try Task.checkCancellation()
                guard let self else { return }
                if mode == "free" { autoRotation = (angle, turn) }
                else if let previous = autoRotation, previous.locked != angle { autoRotation = nil }
                _ = try await device.shell("wm", "user-rotation", "lock", String(turn))
                autoRotation?.locked = turn
                if autoRotation?.initial == turn { await restoreAutoRotation()?.value }
            } catch {
                if !Task.isCancelled { self?.problem = error.localizedDescription }
            }
        }
    }

    /// Only release a lock we set, leaving subsequent changes by the user alone.
    @discardableResult
    func restoreAutoRotation() -> Task<Void, Never>? {
        guard let device, let rotation = autoRotation else { return nil }
        autoRotation = nil
        return Task {
            if (try? await device.shell("wm", "user-rotation")) == "lock \(rotation.locked)" {
                _ = try? await device.shell("wm", "user-rotation", "free")
            }
        }
    }

    func flush() async {
        await turning?.value
        await stream?.flush()
    }
}
