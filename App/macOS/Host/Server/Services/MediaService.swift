import Foundation
import UniformTypeIdentifiers

enum MediaService {
    static func image(_ url: URL, maxPixelSize: Int) async -> HostReply {
        // A video shows as a frame of it until it plays.
        let isVideo = MediaPlayback(path: url.filePath) == .video
        let display = isVideo
            ? await TranscriptImage.poster(ofVideoAt: url, maxPixelSize: maxPixelSize)
            : await TranscriptImage.display(at: url, maxPixelSize: maxPixelSize)
        guard let data = display else {
            return .failed(message: "That image is no longer available.")
        }
        return .image(data: data)
    }

    static func range(_ url: URL, offset: Int64, length: Int) async -> HostReply {
        guard MediaPlayback(path: url.filePath) != nil else { return .failed(message: "That file doesn’t play.") }
        guard let range = await Self.read(url, offset: offset, length: min(length, HostProtocol.maxMediaRangeBytes)) else {
            return .failed(message: "That recording is no longer available.")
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
}
