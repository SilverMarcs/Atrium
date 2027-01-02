import Foundation
import os

/// Where the recordings agents show with `show_media` live for a week, for
/// every device to play. Clients play whatever source it gives: a path on
/// this Mac, which they stream from the host, or a web URL, so moving them to
/// a file host such as R2 changes only this.
protocol MediaHosting: Sendable {
    /// Takes a copy of a PDF, audio or video file and returns the source a
    /// Markdown image names it by.
    func publish(_ file: URL) async throws -> String
}

/// Keeps the copies on this Mac, with the other media chats show, and deletes
/// everything there a week after it was made.
nonisolated struct MacMediaHosting: MediaHosting {
    static let lifetime: TimeInterval = 7 * 24 * 60 * 60
    private static let logger = Logger(subsystem: "Diffs", category: "MediaHosting")

    var directory = HostStorage.media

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

    /// Deletes the media made more than a week ago, and prompts' files, each
    /// in its folder inside one that stays.
    private func removeExpired() {
        removeExpired(in: directory, except: PromptReference.filesFolder)
        removeExpired(in: directory.appending(path: PromptReference.filesFolder, directoryHint: .isDirectory))
    }

    private func removeExpired(in folder: URL, except kept: String? = nil) {
        let manager = FileManager.default
        guard let items = try? manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.creationDateKey]) else { return }
        let cutoff = Date.now.addingTimeInterval(-Self.lifetime)
        for item in items where item.lastPathComponent != kept {
            guard let created = try? item.resourceValues(forKeys: [.creationDateKey]).creationDate, created < cutoff else { continue }
            do { try manager.removeItem(at: item) }
            catch { Self.logger.error("Couldn’t remove an expired media file: \(error.localizedDescription, privacy: .public)") }
        }
    }

    /// Deletes expired media now and every hour while Diffs runs.
    func removeExpiredHourly() {
        Task.detached(priority: .utility) {
            while !Task.isCancelled {
                removeExpired()
                try? await Task.sleep(for: .seconds(60 * 60))
            }
        }
    }
}
