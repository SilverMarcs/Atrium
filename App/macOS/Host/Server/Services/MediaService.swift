import Foundation
import UniformTypeIdentifiers

/// Serves the pages and images agents show in a task's chat, and the images
/// its prompts attached. Pages come from memory, images from disk and prompts'
/// images from their agent's conversation, as they are now; nothing is copied.
///
/// A client may fetch only what the task's transcript shows. What isn't known
/// yet, as after Diffs restarts while a client still shows the chat, is looked
/// for again after reading the transcript once more.
@MainActor
final class MediaService {
    private let integrations: AgentIntegrationStore
    /// Transcripts being read again, so requests for a chat's media share one read.
    private var rereads: [String: Task<Void, Never>] = [:]

    init(integrations: AgentIntegrationStore) {
        self.integrations = integrations
    }

    func page(_ key: String, inTask taskID: String) async -> HostReply {
        guard let thread = integrations.threads.first(where: { $0.id == taskID }) else {
            return .failed(message: "This task no longer exists.")
        }
        let media = integrations.media
        let cached = { media.shows(page: key, in: taskID) ? ChatPages.html(forKey: key) : nil }
        if cached() == nil { await reread(thread) }
        guard let html = cached() else { return .failed(message: "That page is no longer available.") }
        return .page(html: html)
    }

    func image(_ path: String, maxPixelSize: Int, inTask taskID: String, pageKey: String? = nil) async -> HostReply {
        guard let thread = integrations.threads.first(where: { $0.id == taskID }) else {
            return .failed(message: "This task no longer exists.")
        }
        let resolved = TranscriptMedia.resolve(path, in: thread.directory)
        let file: String
        let allowed: Bool
        if let pageKey {
            if !integrations.media.shows(page: pageKey, in: taskID) { await reread(thread) }
            file = PageImageScope.canonicalPath(resolved)
            allowed = integrations.media.shows(image: file, onPage: pageKey, in: taskID)
        } else {
            file = resolved
            if !integrations.media.shows(image: file, in: taskID) { await reread(thread) }
            allowed = integrations.media.shows(image: file, in: taskID)
        }
        guard allowed else {
            return .failed(message: "That image isn’t part of this chat.")
        }
        // A video shows as a frame of it until it plays.
        let isVideo = MediaPlayback(path: file) == .video
        let display = isVideo
            ? await TranscriptImage.poster(ofVideoAt: URL(filePath: file), maxPixelSize: maxPixelSize)
            : await TranscriptImage.display(at: URL(filePath: file), maxPixelSize: maxPixelSize)
        guard let data = display else {
            return .failed(message: "That image is no longer available.")
        }
        return .image(data: data)
    }

    /// Part of an original media file the task's transcript shows, read as it is now.
    func mediaRange(_ path: String, offset: Int64, length: Int, inTask taskID: String) async -> HostReply {
        guard let thread = integrations.threads.first(where: { $0.id == taskID }) else {
            return .failed(message: "This task no longer exists.")
        }
        let file = TranscriptMedia.resolve(path, in: thread.directory)
        if !integrations.media.shows(image: file, in: taskID) { await reread(thread) }
        guard integrations.media.shows(image: file, in: taskID) else {
            return .failed(message: "That file isn’t part of this chat.")
        }
        let url = URL(filePath: file)
        if MediaPlayback(path: file) == nil {
            guard await TranscriptImage.isImage(at: url) else {
                return .failed(message: "That image is no longer available.")
            }
        }
        guard let range = await Self.read(url, offset: offset, length: min(length, HostProtocol.maxMediaRangeBytes)) else {
            return .failed(message: "That file is no longer available.")
        }
        return range
    }

    @concurrent
    private static func read(_ url: URL, offset: Int64, length: Int) async -> HostReply? {
        guard offset >= 0, length >= 0, let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let total = try? handle.seekToEnd() else { return nil }
        let start = min(UInt64(offset), total)
        guard (try? handle.seek(toOffset: start)) != nil, let data = try? handle.read(upToCount: length) ?? Data() else { return nil }
        let type = UTType(filenameExtension: url.pathExtension) ?? .audiovisualContent
        return .mediaRange(data: data, totalLength: Int64(total), contentType: type.identifier)
    }

    func promptImage(_ index: Int, of messageID: String, maxPixelSize: Int, inTask taskID: String) async -> HostReply {
        guard let thread = integrations.threads.first(where: { $0.id == taskID }) else {
            return .failed(message: "This task no longer exists.")
        }
        guard let original = await integrations.promptImage(index, of: messageID, in: thread),
              let data = await TranscriptImage.display(original, maxPixelSize: maxPixelSize) else {
            return .failed(message: "That image is no longer available.")
        }
        return .image(data: data)
    }

    /// Reads the task's transcript again, which records what it shows.
    private func reread(_ thread: AgentThread) async {
        let task = rereads[thread.id] ?? Task { [integrations] in
            _ = try? await integrations.transcript(for: thread)
        }
        rereads[thread.id] = task
        await task.value
        if rereads[thread.id] == task { rereads[thread.id] = nil }
    }
}
