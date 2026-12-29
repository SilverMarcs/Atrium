import Foundation

/// Small frames and all legacy JSON frames travel as-is. A leading zero
/// (never a JSON or binary plist prefix) introduces a big-endian byte length
/// and the first block. The ordered channel carries the rest contiguously.
nonisolated struct FramePackets: IteratorProtocol {
    static let blockSize = 1024 * 1024 + 1024 // 1 MiB of media plus its envelope
    private var remaining: Data
    private let binary: Bool
    private var first = true

    init(_ frame: Data, binary: Bool) {
        self.remaining = frame
        self.binary = binary
    }

    mutating func next() -> Data? {
        guard !remaining.isEmpty else { return nil }
        if !binary || remaining.count <= Self.blockSize {
            defer { remaining = Data() }
            return remaining
        }
        let block = remaining.prefix(Self.blockSize)
        defer { remaining = remaining.dropFirst(Self.blockSize) }
        guard first else { return block }
        first = false
        var length = UInt32(remaining.count).bigEndian
        var packet = Data([0])
        withUnsafeBytes(of: &length) { packet.append(contentsOf: $0) }
        packet.append(block)
        return packet
    }
}

/// State is per connection. The length is validated before accumulating,
/// without allocating on the strength of the peer's claimed size.
nonisolated struct FrameBuffer {
    private var partial = Data()
    private var remaining = 0

    mutating func append(_ packet: Data, binary: Bool) throws -> Data? {
        if remaining == 0 {
            guard packet.first == 0 else { return packet }
            guard binary, packet.count == FramePackets.blockSize + 5 else { throw NoiseError.invalidMessage }
            let length = packet.dropFirst().prefix(4).reduce(0) { ($0 << 8) | Int($1) }
            guard length > FramePackets.blockSize, length <= HostProtocol.maxFrameBytes else {
                throw NoiseError.invalidMessage
            }
            partial = Data(packet.dropFirst(5))
            remaining = length - FramePackets.blockSize
            return nil
        }
        guard packet.count == min(remaining, FramePackets.blockSize) else { throw NoiseError.invalidMessage }
        partial.append(packet)
        remaining -= packet.count
        guard remaining == 0 else { return nil }
        defer { partial = Data() }
        return partial
    }
}
