import Foundation
import ImageIO

extension MediaTests {
    @MainActor
    static func transfers() async throws {
        let destination = URL(filePath: CommandLine.arguments[0]).deletingLastPathComponent()
            .appending(component: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: destination) }

        let source = Original()
        var progress: [Double] = []
        try await MediaFile.copyOriginal(to: destination) { offset, length in
            try await source.fetch(offset, length)
        } progress: { fraction in
            progress.append(fraction)
        }
        let saved = try Data(contentsOf: destination)
        precondition(saved == source.bytes)
        precondition(progress.last == 1 && zip(progress, progress.dropFirst()).allSatisfy(<))

        enum Failure: CaseIterable { case truncated, changed, cancelled }
        for failure in Failure.allCases {
            try FileManager.default.removeItem(at: destination)
            let task = Task {
                try await MediaFile.copyOriginal(to: destination) { offset, length in
                    let total = failure == .changed && offset > 0 ? 5_100_000 : 5_000_000
                    let count = failure == .truncated ? length - 1 : length
                    return MediaRange(data: Data(count: count), totalLength: Int64(total), contentType: "public.mpeg-4")
                } progress: { _ in
                    if failure == .cancelled { withUnsafeCurrentTask { $0?.cancel() } }
                }
            }
            do {
                try await task.value
                fatalError("Saved despite \(failure) transfer")
            } catch SaveError.incomplete {
                precondition(failure != .cancelled)
            } catch is CancellationError {
                precondition(failure == .cancelled)
            }
        }

        // Pad a small PNG so that the two originals cannot fit a legacy JSON reply.
        let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")!
        let large = png + Data(count: 6 * 1024 * 1024)
        let single = await TranscriptImage.comparison(old: nil, new: large)
        precondition(single.old == nil && single.new == large)
        let pair = await TranscriptImage.comparison(old: large, new: large)
        for image in [pair.old, pair.new] {
            guard let image, image.count <= HostProtocol.maxPreviewImageBytes / 2,
                  let source = CGImageSourceCreateWithData(image as CFData, nil),
                  CGImageSourceCreateImageAtIndex(source, 0, nil) != nil else { fatalError("Missing preview") }
        }
    }

    private actor Original {
        let bytes = (0..<9).reduce(into: Data()) { result, i in
            result.append(Data(repeating: UInt8(i), count: i == 8 ? 13 : 512 * 1024))
        }
        private var reads = 0

        func fetch(_ offset: Int64, _ length: Int) async throws -> MediaRange {
            reads += 1
            // Hold the second block until the next two have arrived.
            if offset == length {
                for _ in 0..<100 where reads < 4 { try await Task.sleep(for: .milliseconds(10)) }
                precondition(reads == 4)
            }
            let start = Int(offset)
            let data = bytes.subdata(in: start..<(start + length))
            return MediaRange(data: data, totalLength: Int64(bytes.count), contentType: "public.mpeg-4")
        }
    }
}
