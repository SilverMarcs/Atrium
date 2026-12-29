import Foundation
import UniformTypeIdentifiers

/// Verify the task scope before any lookup, including cache hits.
@MainActor
final class MediaService {
    private let integrations: AgentIntegrationStore
    private let previews = HostMediaCache(budget: 32 * 1024 * 1024)

    init(integrations: AgentIntegrationStore) {
        self.integrations = integrations
    }

    func page(_ key: String, inTask taskID: String) async -> HostReply {
        guard let thread = integrations.thread(taskID) else { return .failed(message: "This task no longer exists.") }
        let media = integrations.media
        media.restore(thread)
        guard media.shows(page: key, in: taskID), let html = ChatPages.html(forKey: key) else {
            return .failed(message: "That page is no longer available.")
        }
        return .page(html: html)
    }

    func image(_ path: String, maxPixelSize: Int, inTask taskID: String, pageKey: String? = nil) async -> HostReply {
        guard let thread = integrations.thread(taskID) else { return .failed(message: "This task no longer exists.") }
        integrations.media.restore(thread)
        let resolved = TranscriptMedia.resolve(path, in: thread.directory)
        let file: String
        let allowed: Bool
        if let pageKey {
            file = PageImageScope.canonicalPath(resolved)
            allowed = integrations.media.shows(image: file, onPage: pageKey, in: taskID)
        } else {
            file = resolved
            allowed = integrations.media.shows(image: file, in: taskID)
        }
        guard allowed else {
            return .failed(message: "That image isn’t part of this chat.")
        }
        // A video shows as a frame of it until it plays.
        let isVideo = MediaPlayback(path: file) == .video
        let url = URL(filePath: file)
        guard let stamp = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]),
              let date = stamp.contentModificationDate else { return .failed(message: "That file is no longer available.") }
        let key = "\(maxPixelSize)/\(date.timeIntervalSinceReferenceDate)/\(stamp.fileSize ?? 0)/\(file)"
        let display = await previews.value(for: key) {
            isVideo
                ? await TranscriptImage.poster(ofVideoAt: url, maxPixelSize: maxPixelSize)
                : await TranscriptImage.display(at: url, maxPixelSize: maxPixelSize)
        }
        guard let data = display else {
            return .failed(message: "That image is no longer available.")
        }
        return .image(data: data)
    }

    /// Part of an original media file the task's transcript shows, read as it is now.
    func mediaRange(_ path: String, offset: Int64, length: Int, inTask taskID: String) async -> HostReply {
        guard let thread = integrations.thread(taskID) else { return .failed(message: "This task no longer exists.") }
        integrations.media.restore(thread)
        let file = TranscriptMedia.resolve(path, in: thread.directory)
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
        guard let thread = integrations.thread(taskID) else { return .failed(message: "This task no longer exists.") }
        guard let original = await integrations.promptImage(index, of: messageID, in: thread),
              let data = await TranscriptImage.display(original, maxPixelSize: maxPixelSize) else {
            return .failed(message: "That image is no longer available.")
        }
        return .image(data: data)
    }
}
