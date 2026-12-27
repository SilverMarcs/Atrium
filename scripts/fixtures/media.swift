import Foundation

@main
enum MediaTests {
    static func main() async throws {
        try replies()
        try await playback()
        try await transfers()
        print("Media tests passed")
    }

    private static func replies() throws {
        let bytes = Data(repeating: 0xff, count: HostProtocol.maxMediaRangeBytes)
        let reply = HostReply.mediaRange(data: bytes, totalLength: 5_000_000_000, contentType: "public.mpeg-4")
        let frame = ServerFrame.reply(id: 42, reply: reply)
        for binary in [true, false] {
            let payload = try HostCodec.encode(frame, binary: binary)
            if binary { precondition(payload.count < bytes.count + 1024) }
            else { precondition(payload.first == UInt8(ascii: "{")) }
            guard case .reply(42, .mediaRange(let data, 5_000_000_000, "public.mpeg-4")) =
                    try HostCodec.decode(ServerFrame.self, from: payload, binary: binary) else { fatalError("Missing media reply") }
            precondition(data == bytes)
        }
    }

    private static func playback() async throws {
        let file = File()
        let buffer = MediaBuffer { try await file.fetch($0, $1) }
        async let probe = buffer.read(from: 0, to: 2)
        async let overlap = buffer.read(from: 1, to: 5)
        let (header, slice) = try await (probe, overlap)
        let reads = await file.offsets
        precondition(reads == [0])
        precondition(header.data == Data([0, 1]) && slice.data == Data([1, 2, 3, 4]))

        let end = header.totalLength
        let tail = try await buffer.read(from: end - 3, to: .max)
        precondition(tail.data.count == 3)
        let eof = try await buffer.read(from: end, to: .max)
        precondition(eof.data.isEmpty)
        let start = try await buffer.read(from: 0, to: .max)
        let size = Int64(start.data.count)
        let boundary = try await buffer.read(from: size - 2, to: size + 2)
        precondition(boundary.data == start.data.suffix(2))
        let next = try await buffer.read(from: size, to: size + 2)
        precondition(next.data == Data([0, 1]))
        let offsets = await file.offsets
        precondition(offsets.count == 3 && Set(offsets).count == 3)

        // A long read starts two more blocks, reused as playback advances.
        _ = try await buffer.read(from: 2 * size, to: .max)
        for _ in 0..<100 where await file.offsets.count < 6 {
            try await Task.sleep(for: .milliseconds(10))
        }
        let pipeline = await file.offsets
        precondition(pipeline.suffix(3).sorted() == [2 * size, 3 * size, 4 * size])
        _ = try await buffer.read(from: 3 * size, to: 5 * size)
        let reused = await file.offsets
        precondition(reused == pipeline)

        let interrupted = File(failOnceAt: 3 * size)
        let retry = MediaBuffer { try await interrupted.fetch($0, $1) }
        _ = try await retry.read(from: 0, to: 2)
        _ = try await retry.read(from: 2 * size, to: .max)
        for _ in 0..<100 where await interrupted.offsets.count < 4 {
            try await Task.sleep(for: .milliseconds(10))
        }
        let attempts = await interrupted.offsets
        precondition(attempts.contains(3 * size))
        let recovered = try await retry.read(from: 3 * size, to: 3 * size + 2)
        precondition(recovered.data == Data([0, 1]))
        let retried = await interrupted.offsets
        precondition(retried.filter { $0 == 3 * size }.count == 2)

        let truncated = MediaBuffer { _, _ in
            MediaRange(data: Data(), totalLength: 256, contentType: "public.mpeg-4")
        }
        do {
            _ = try await truncated.read(from: 0, to: 10)
            fatalError("Accepted a truncated block")
        } catch URLError.badServerResponse {}
    }

    private actor File {
        var offsets: [Int64] = []
        var failOnceAt: Int64?
        init(failOnceAt: Int64? = nil) { self.failOnceAt = failOnceAt }

        func fetch(_ offset: Int64, _ length: Int) throws -> MediaRange {
            offsets.append(offset)
            if offset == failOnceAt {
                failOnceAt = nil
                throw URLError(.networkConnectionLost)
            }
            let total: Int64 = 5_000_000_123
            let count = min(length, Int(total - offset))
            let data = Data((0..<count).map { UInt8(truncatingIfNeeded: $0) })
            return MediaRange(data: data, totalLength: total, contentType: "public.mpeg-4")
        }
    }
}
