import Foundation
import os

/// Where the recordings agents show with `show_media` live for a day, for
/// every device to play. Clients play whatever source it gives: a path on
/// this Mac, which they stream from the host, or a web URL, so moving them to
/// a file host such as R2 changes only this.
protocol MediaHosting: Sendable {
    /// Takes a copy of an audio or video file and returns the source a
    /// Markdown image names it by.
    func publish(_ file: URL) async throws -> String
}

/// Keeps the copies on this Mac, in Atrium's own folder, and deletes each a
/// day after it was made.
nonisolated struct MacMediaHosting: MediaHosting {
    static let lifetime: TimeInterval = 24 * 60 * 60
    private static let logger = Logger(subsystem: "com.SilverMarcs.Atrium", category: "MediaHosting")

    var directory = HostStorage.directory.appending(path: "Media", directoryHint: .isDirectory)

    @concurrent
    func publish(_ file: URL) async throws -> String {
        // Each copy gets its own folder, so it keeps its file name and its age is the folder's.
        let folder = directory.appending(path: UUID().uuidString.lowercased(), directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let copy = folder.appending(path: file.lastPathComponent)
        do {
            // A clone on APFS, so it takes no time or space until the original changes.
            try FileManager.default.copyItem(at: file, to: copy)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
        return copy.path(percentEncoded: false)
    }

    /// Deletes the copies made more than a day ago.
    private func removeExpired() {
        let manager = FileManager.default
        guard let folders = try? manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.creationDateKey]) else { return }
        let cutoff = Date.now.addingTimeInterval(-Self.lifetime)
        for folder in folders {
            guard let created = try? folder.resourceValues(forKeys: [.creationDateKey]).creationDate, created < cutoff else { continue }
            do { try manager.removeItem(at: folder) }
            catch { Self.logger.error("Couldn’t remove an expired recording: \(error.localizedDescription, privacy: .public)") }
        }
    }

    /// Deletes expired copies now and every hour while Atrium runs.
    func removeExpiredHourly() {
        Task.detached(priority: .utility) {
            while !Task.isCancelled {
                removeExpired()
                try? await Task.sleep(for: .seconds(60 * 60))
            }
        }
    }
}
