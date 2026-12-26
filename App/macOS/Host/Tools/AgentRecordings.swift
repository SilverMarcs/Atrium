import CoreGraphics
import AVFoundation

/// What the browser and simulator tools share about the files they make for
/// agents: how long a recording may run, where files go, and what a record
/// tool says about its movie.
enum AgentRecordings {
    static let limitMinutes = 2
    static var limit: Duration { .seconds(limitMinutes * 60) }

    /// A new file in a folder of the system's temporary folder, beside the agent's downloads.
    static func temporaryFile(in folder: String, extension pathExtension: String) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: folder, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appending(path: "\(UUID().uuidString.prefix(8)).\(pathExtension)")
    }

    /// Saves a screenshot where the agent can show it in its reply.
    static func save(_ png: Data, in folder: String) throws -> URL {
        let file = try temporaryFile(in: folder, extension: "png")
        try png.write(to: file)
        return file
    }

    /// Where the movie is, how long it runs and how big it is.
    static func summary(of movie: URL) async -> String {
        let seconds = (try? await AVURLAsset(url: movie).load(.duration)).map(\.seconds) ?? 0
        let bytes = (try? movie.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        let size = ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
        return "Saved \(movie.path(percentEncoded: false)) (\(Int(seconds.rounded())) s, \(size))."
    }
}

/// A silent H.264 recording of a tab, fit within 720p, including across rotations.
final class ScreenRecording {
    private static let interval: Duration = .milliseconds(100)

    let file: URL
    private let writer: AVAssetWriter
    private let input: AVAssetWriterInput
    private let adaptor: AVAssetWriterInputPixelBufferAdaptor
    private let size: CGSize
    private var firstFrame: ContinuousClock.Instant?
    private var lastTime = CMTime.zero
    private var capturing: Task<Void, Never>?
    private var finishing: Task<URL?, Never>?

    /// Whether it's still taking frames.
    var isRecording: Bool { finishing == nil }

    init(file: URL, points: CGSize, limit: Duration?, active: @escaping () -> Bool,
         snapshot: @escaping (CGSize) async -> CGImage?) throws {
        self.file = file
        size = Self.frameSize(for: points)
        writer = try AVAssetWriter(outputURL: file, fileType: .mp4)
        // The index goes first, so chats can play it while it streams.
        writer.shouldOptimizeForNetworkUse = true
        input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: size.width,
            AVVideoHeightKey: size.height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: 1_500_000,
                AVVideoMaxKeyFrameIntervalKey: 50,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
            ],
        ])
        input.expectsMediaDataInRealTime = true
        adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: size.width,
            kCVPixelBufferHeightKey as String: size.height,
        ])
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        writer.startSession(atSourceTime: .zero)
        capturing = Task { [weak self] in
            let clock = ContinuousClock()
            let start = clock.now
            var next = start
            while !Task.isCancelled, active(), limit.map({ clock.now - start < $0 }) ?? true, let self {
                if let image = await snapshot(self.size) { self.append(image) }
                next = max(next + Self.interval, clock.now)
                try? await Task.sleep(until: next, clock: clock)
            }
            // Ran out of time rather than stopped.
            if !Task.isCancelled { Task { await self?.stop() } }
        }
    }

    /// Stops taking frames and finishes the movie; nil when it holds none.
    /// Stopping again returns the same movie.
    @discardableResult
    func stop() async -> URL? {
        if let finishing { return await finishing.value }
        let task = Task { () -> URL? in
            capturing?.cancel()
            await capturing?.value
            guard firstFrame != nil else {
                writer.cancelWriting()
                return nil
            }
            input.markAsFinished()
            // The last frame stays up for one interval.
            writer.endSession(atSourceTime: lastTime + CMTime(value: 1, timescale: 10))
            await withCheckedContinuation { done in writer.finishWriting { done.resume() } }
            return writer.status == .completed ? file : nil
        }
        finishing = task
        return await task.value
    }

    /// The video's size: the page at two pixels per point, fit within 720p
    /// the way it's turned, in even pixels as H.264 wants.
    private static func frameSize(for points: CGSize) -> CGSize {
        let width = max(points.width, 100) * 2, height = max(points.height, 100) * 2
        let scale = min(1, 1280 / max(width, height), 720 / min(width, height))
        return CGSize(width: (width * scale / 2).rounded() * 2, height: (height * scale / 2).rounded() * 2)
    }

    /// Adds a frame, fit inside the video with black around it if the page
    /// has since changed shape. Frames go by when the encoder is behind.
    private func append(_ image: CGImage) {
        let now = ContinuousClock.now
        let elapsed = now - (firstFrame ?? now)
        let time = CMTime(seconds: elapsed / .seconds(1), preferredTimescale: 600)
        guard input.isReadyForMoreMediaData, firstFrame == nil || time > lastTime, let pool = adaptor.pixelBufferPool else { return }
        var buffer: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess, let buffer else { return }
        CVPixelBufferLockBaseAddress(buffer, [])
        let context = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: Int(size.width), height: Int(size.height),
                                bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        if let context {
            context.setFillColor(.black)
            context.fill(CGRect(origin: .zero, size: size))
            let scale = min(size.width / CGFloat(image.width), size.height / CGFloat(image.height))
            let drawn = CGSize(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: (size.width - drawn.width) / 2, y: (size.height - drawn.height) / 2,
                                           width: drawn.width, height: drawn.height))
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        guard context != nil, adaptor.append(buffer, withPresentationTime: time) else { return }
        if firstFrame == nil { firstFrame = now }
        lastTime = time
    }
}
