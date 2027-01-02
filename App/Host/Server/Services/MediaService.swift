import Foundation
import UniformTypeIdentifiers

/// Verify the task scope before any lookup, including cache hits.
@MainActor
final class MediaService {
    private let integrations: AgentIntegrationStore
    private let documents = PDFValidation()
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
        // Serve posters and PDF covers through the same thumbnail cache.
        let isVideo = MediaPlayback(path: file) == .video
        let url = URL(filePath: file)
        guard let stamp = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]),
              let date = stamp.contentModificationDate else { return .failed(message: "That file is no longer available.") }
        let key = "\(maxPixelSize)/\(date.timeIntervalSinceReferenceDate)/\(stamp.fileSize ?? 0)/\(file)"
        let display = await previews.value(for: key) {
            if MediaSource.isPDF(file) {
                return await TranscriptImage.cover(ofPDFAt: url, maxPixelSize: maxPixelSize)
            }
            return isVideo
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
        if MediaSource.isPDF(file) {
            guard await documents.accepts(url) else {
                return .failed(message: "That PDF is no longer available.")
            }
        } else if MediaPlayback(path: file) == nil {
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

/// A large PDF arrives in many ranges. Recheck the file on each request but
/// only parse its page tree again when the file changes. The task scope is
/// checked by MediaService before consulting this cache.
private actor PDFValidation {
    private var last: (url: URL, modified: Date, bytes: Int, identifier: AnyHashable)?

    func accepts(_ url: URL) async -> Bool {
        guard let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey, .fileResourceIdentifierKey]),
              info.isRegularFile == true, let date = info.contentModificationDate, let bytes = info.fileSize else { return false }
        let identifier = info.fileResourceIdentifier as? AnyHashable
        if let last, last.url == url, last.modified == date, last.bytes == bytes, last.identifier == identifier { return true }
        guard await TranscriptImage.pdfMetadata(at: url) != nil else { return false }
        if let identifier { last = (url, date, bytes, identifier) }
        return true
    }
}
