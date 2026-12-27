import Foundation

/// Part of an original media file a host sent: the bytes, the whole file's
/// length, and its type as a uniform type identifier.
nonisolated struct MediaRange: Sendable {
    let data: Data
    let totalLength: Int64
    let contentType: String
}

/// Per player. AVFoundation probes the header, often jumps to the file's
/// index at the end, then resumes at an offset it may already have requested.
/// Keep recent blocks (including reads in progress) across those cancellations.
actor MediaBuffer {
    private static let blockSize: Int64 = 256 * 1024
    private let fetch: @Sendable (Int64, Int) async throws -> MediaRange
    private var blocks: [(offset: Int64, id: UUID, read: Task<MediaRange, Error>)] = []
    private var totalLength: Int64?

    init(fetch: @escaping @Sendable (Int64, Int) async throws -> MediaRange) {
        self.fetch = fetch
    }

    /// Returns the part of one block within the requested interval.
    func read(from offset: Int64, to end: Int64) async throws -> MediaRange {
        try Task.checkCancellation()
        guard offset >= 0, end >= offset else { throw URLError(.badURL) }
        let start = offset - offset % Self.blockSize
        let read = block(at: start)
        // Leave room for an index seek after the first block. From the third
        // block on, overlap two more reads to hide network round trips.
        if let totalLength, start >= 2 * Self.blockSize {
            let limit = min(end, totalLength)
            for distance in [Self.blockSize, 2 * Self.blockSize] where distance < limit - start {
                _ = block(at: start + distance)
            }
        }

        let range = try await read.value
        let data = range.data.dropFirst(Int(offset - start)).prefix(Int(end - offset))
        return MediaRange(data: data, totalLength: range.totalLength, contentType: range.contentType)
    }

    private func block(at offset: Int64) -> Task<MediaRange, Error> {
        if let index = blocks.firstIndex(where: { $0.offset == offset }) {
            let block = blocks.remove(at: index)
            blocks.append(block)
            return block.read
        }
        let id = UUID()
        let read = Task {
            do {
                let range = try await fetch(offset, Int(Self.blockSize))
                guard range.totalLength >= 0, totalLength == nil || totalLength == range.totalLength,
                      range.data.count == min(Self.blockSize, max(0, range.totalLength - offset)) else {
                    throw URLError(.badServerResponse)
                }
                totalLength = range.totalLength
                return range
            } catch {
                // A failed prefetch has no waiter. Evict it immediately so a
                // later playback request can try again after a network change.
                blocks.removeAll { $0.id == id }
                throw error
            }
        }
        if blocks.count == 16 { blocks.removeFirst() } // 4 MiB per player
        blocks.append((offset, id, read))
        return read
    }
}
