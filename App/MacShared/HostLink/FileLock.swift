import Foundation

/// A lock on a file that one process holds at a time, let go however the
/// process ends.
nonisolated final class FileLock {
    private let file: URL
    private var descriptor: Int32 = -1

    init(_ file: URL) {
        self.file = file
    }

    /// Takes the lock if nobody has it.
    func take() -> Bool { lock(LOCK_EX | LOCK_NB) }

    /// Takes the lock, once whoever has it lets go.
    func wait() { _ = lock(LOCK_EX) }

    func release() {
        guard descriptor >= 0 else { return }
        close(descriptor)
        descriptor = -1
    }

    private func lock(_ operation: Int32) -> Bool {
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Not inherited: a command the host starts would keep the lock past the host.
        let descriptor = open(file.path(percentEncoded: false), O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { return false }
        guard flock(descriptor, operation) == 0 else {
            close(descriptor)
            return false
        }
        self.descriptor = descriptor
        return true
    }
}
