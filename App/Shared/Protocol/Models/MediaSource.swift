import CoreGraphics
import Foundation

/// A Markdown attachment resolved on the device or by its host.
nonisolated enum MediaSource: Hashable, Sendable {
    /// An `http`, `https` or `data` URL, which loads as-is.
    case web(URL)
    /// A file on the task's host.
    case host(path: String)

    /// The source a Markdown image names, or nil for one
    /// that can't load, such as an empty source, a fragment, or another scheme.
    init?(_ source: String) {
        let source = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !source.isEmpty, !source.hasPrefix("#"), !source.hasPrefix("?") else { return nil }
        let scheme = source.prefix { $0 != ":" && $0 != "/" }.lowercased()
        if source.dropFirst(scheme.count).hasPrefix(":") {
            switch scheme {
            case "http", "https", "data":
                guard let url = URL(string: source) else { return nil }
                self = .web(url)
            case "file":
                guard let url = URL(string: source), url.isFileURL, !url.path.isEmpty else { return nil }
                self = .host(path: url.path(percentEncoded: false))
            default:
                // A Windows drive letter is a path, not a scheme, but never one on a Mac.
                return nil
            }
        } else if source.hasPrefix("//") {
            guard let url = URL(string: "https:" + source) else { return nil }
            self = .web(url)
        } else {
            self = .host(path: source.removingPercentEncoding ?? source)
        }
    }

    /// Whether this plays rather than shows, as audio or video, by its file extension.
    var playback: MediaPlayback? {
        switch self {
        case .web(let url): MediaPlayback(path: url.path(percentEncoded: false))
        case .host(let path): MediaPlayback(path: path)
        }
    }

}

/// Formats AVFoundation can play from a web URL or a T3 asset.
nonisolated enum MediaPlayback: Sendable, Hashable {
    case video
    case audio

    static let videoExtensions: Set = ["mp4", "m4v", "mov"]
    static let audioExtensions: Set = ["m4a", "mp3", "wav", "aac", "aif", "aiff", "caf", "flac"]

    /// A video's size in pixels from a Markdown image title such as "1280x720",
    /// which lets a reply leave it room before its poster loads.
    static func size(fromTitle title: String?) -> CGSize? {
        guard let parts = title?.split(separator: "x"), parts.count == 2,
              let width = Int(parts[0]), let height = Int(parts[1]), width > 0, height > 0 else { return nil }
        return CGSize(width: width, height: height)
    }

    init?(path: String) {
        let pathExtension = URL(filePath: path).pathExtension.lowercased()
        if Self.videoExtensions.contains(pathExtension) {
            self = .video
        } else if Self.audioExtensions.contains(pathExtension) {
            self = .audio
        } else {
            return nil
        }
    }
}
