import Foundation
import Synchronization

extension FileHandle {
    /// The lines a pipe delivers, without their line endings, until its writer closes it.
    /// `bytes.lines` reads every handle on one serial queue, so a long-lived pipe
    /// with nothing to say holds up the others; this reads each on its own.
    nonisolated var lines: AsyncStream<Data> {
        let pending = LineBuffer()
        return AsyncStream { continuation in
            continuation.onTermination = { [weak self] _ in self?.readabilityHandler = nil }
            // Foundation calls the handler serially; an empty read is the end.
            readabilityHandler = { handle in
                let chunk = handle.availableData
                pending.data.withLock { buffer in
                    guard !chunk.isEmpty else {
                        // The last line may end without a newline.
                        if !buffer.isEmpty { continuation.yield(Self.line(buffer[...])) }
                        handle.readabilityHandler = nil
                        continuation.finish()
                        return
                    }
                    buffer.append(chunk)
                    while let end = buffer.firstIndex(of: 10) {
                        continuation.yield(Self.line(buffer[buffer.startIndex..<end]))
                        buffer.removeSubrange(buffer.startIndex...end)
                    }
                }
            }
        }
    }
}

extension FileHandle {
    /// A line without the carriage return of a CRLF ending.
    fileprivate nonisolated static func line(_ bytes: Data.SubSequence) -> Data {
        Data(bytes.last == 13 ? bytes.dropLast() : bytes)
    }
}

private nonisolated final class LineBuffer: Sendable {
    let data = Mutex(Data())
}
