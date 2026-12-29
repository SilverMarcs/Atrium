import AppKit
import OSLog
@preconcurrency import ScreenCaptureKit

/// A page's live picture for the app showing it: ScreenCaptureKit captures
/// the page's own window in this process, which needs no permission, whenever
/// it draws. Frames stay on the graphics card and go to the app as surfaces.
@MainActor
final class BrowserMirror {
    /// A picture, which the capture draws into again once `taken` is called.
    struct Frame: Sendable {
        let surface: IOSurface
        let taken: @Sendable () -> Void
    }

    private let window: NSWindow
    private let output: Output
    private var stream: SCStream?
    private var size = CGSize.zero
    private var scale = 1.0
    private var starting: Task<Void, Never>?
    private var needsRestart = false
    private var isStopped = false
    private let logger = Logger(subsystem: "Diffs", category: "Browser")

    init(window: NSWindow, onFrame: @escaping @MainActor (Frame) -> Void) {
        self.window = window
        output = Output(onFrame: onFrame)
        output.onStop = { [weak self] in self?.streamStopped() }
    }

    /// Captures the window at a size in points, on a display of a scale.
    func show(size: CGSize, scale: Double) {
        guard size != self.size || scale != self.scale || (stream == nil && starting == nil) else { return }
        (self.size, self.scale) = (size, scale)
        apply()
    }

    func stop() {
        isStopped = true
        let stream = stream
        self.stream = nil
        Task { try? await stream?.stopCapture() }
    }

    /// One change at a time; the latest size wins.
    private func apply() {
        guard starting == nil else { return needsRestart = true }
        starting = Task {
            repeat {
                needsRestart = false
                await update()
            } while needsRestart && !isStopped
            starting = nil
        }
    }

    private func update() async {
        let configuration = configuration
        do {
            if let stream { return try await stream.updateConfiguration(configuration) }
            // Lists this process's own windows alone, which is always allowed.
            let content = try await SCShareableContent.currentProcess
            guard !isStopped else { return }
            guard let captured = content.windows.first(where: { $0.windowID == CGWindowID(window.windowNumber) }) else {
                throw CocoaError(.featureUnsupported)
            }
            let stream = SCStream(filter: SCContentFilter(desktopIndependentWindow: captured), configuration: configuration, delegate: output)
            try stream.addStreamOutput(output, type: .screen, sampleHandlerQueue: output.queue)
            try await stream.startCapture()
            guard !isStopped else { return try await stream.stopCapture() }
            self.stream = stream
        } catch {
            logger.error("Couldn't capture a page: \(error.localizedDescription, privacy: .public)")
            stream = nil
            guard !isStopped else { return }
            // As while the display sleeps.
            try? await Task.sleep(for: .seconds(1))
            needsRestart = true
        }
    }

    private var configuration: SCStreamConfiguration {
        let configuration = SCStreamConfiguration()
        configuration.width = max(Int((size.width * scale).rounded()), 2)
        configuration.height = max(Int((size.height * scale).rounded()), 2)
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        configuration.colorSpaceName = CGColorSpace.displayP3
        configuration.showsCursor = false
        configuration.ignoreShadowsSingleWindow = true
        configuration.shouldBeOpaque = false
        configuration.backgroundColor = .clear
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        configuration.queueDepth = 6
        return configuration
    }

    private func streamStopped() {
        guard !isStopped, stream != nil else { return }
        stream = nil
        apply()
    }

    /// Takes frames on a queue of its own, holding each until the app has shown
    /// the next, and keeping only the newest while the app is behind.
    private nonisolated final class Output: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
        let queue = DispatchQueue(label: "Diffs browser frames", qos: .userInteractive)
        private let onFrame: @MainActor (Frame) -> Void
        @MainActor var onStop: () -> Void = {}
        /// Only on `queue`.
        private var untaken = 0
        private var waiting: CMSampleBuffer?

        init(onFrame: @escaping @MainActor (Frame) -> Void) {
            self.onFrame = onFrame
        }

        func stream(_ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of type: SCStreamOutputType) {
            guard type == .screen,
                  let attachments = CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
                  let status = attachments.first?[.status] as? Int, status == SCFrameStatus.complete.rawValue else { return }
            waiting = buffer
            send()
        }

        func stream(_ stream: SCStream, didStopWithError error: any Error) {
            DispatchQueue.main.async { MainActor.assumeIsolated { self.onStop() } }
        }

        private func send() {
            guard untaken < 3, let buffer = waiting, let image = buffer.imageBuffer,
                  let surface = CVPixelBufferGetIOSurface(image)?.takeUnretainedValue() else { return }
            waiting = nil
            untaken += 1
            nonisolated(unsafe) let held = buffer
            let frame = Frame(surface: surface as IOSurface) { [weak self] in
                self?.queue.async {
                    withExtendedLifetime(held) {}
                    guard let self else { return }
                    self.untaken -= 1
                    self.send()
                }
            }
            DispatchQueue.main.async { MainActor.assumeIsolated { self.onFrame(frame) } }
        }
    }
}
