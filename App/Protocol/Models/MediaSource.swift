import CoreGraphics
import Foundation

/// Where an image an agent showed comes from, as written in its Markdown or
/// in a page's HTML. Host paths are fetched with `HostRequest.image`, which
/// resolves them on the host: absolute, `~/`, or relative to the task's directory.
nonisolated enum MediaSource: Hashable, Sendable {
    /// An `http`, `https` or `data` URL, which loads as-is.
    case web(URL)
    /// A file on the task's host.
    case host(path: String)

    /// The source a Markdown image or HTML attribute names, or nil for one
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

    var isPDF: Bool {
        switch self {
        case .web(let url): url.pathExtension.lowercased() == "pdf" && url.scheme != "data"
        case .host(let path): Self.isPDF(path)
        }
    }

    static func isPDF(_ path: String) -> Bool {
        URL(filePath: path).pathExtension.lowercased() == "pdf"
    }

    /// Whether this plays rather than shows, as audio or video, by its file extension.
    var playback: MediaPlayback? {
        switch self {
        case .web(let url): MediaPlayback(path: url.path(percentEncoded: false))
        case .host(let path): MediaPlayback(path: path)
        }
    }

    /// The image sources in Markdown, such as `![chart](</tmp/a b.png>)`, in order.
    /// A path with spaces may also go without angle brackets when its image
    /// ends the line or cell, or comes before another image.
    static func markdownImages(in markdown: String) -> [(source: String, size: CGSize?)] {
        markdown.matches(of: markdownImage).compactMap { match in
            guard let destination = (match.output.1 ?? match.output.3).map(String.init) else { return nil }
            let source = destination.hasPrefix("<") && destination.hasSuffix(">")
                ? String(destination.dropFirst().dropLast()).replacing("\\<", with: "<").replacing("\\>", with: ">")
                : destination
            let title = match.output.2.map { String($0.dropFirst().dropLast()) }
            return (source, MediaPlayback.size(fromTitle: title))
        }
    }

    /// The sources an HTML page loads images from: `src`, `srcset`, `poster`
    /// and CSS `url(…)`, in order. Entities like `&amp;` are decoded.
    static func htmlImages(in html: String) -> [String] {
        htmlImageSources(in: html).map(\.source)
    }

    /// The HTML with each image source `htmlImages(in:)` finds replaced by what
    /// `transform` returns for it, or left as it is for nil. Replacements are
    /// written as they are, so they shouldn't hold quotes, spaces or entities.
    static func replacingHTMLImages(in html: String, _ transform: (String) -> String?) -> String {
        var html = html
        var end = html.endIndex
        // Back to front, so the ranges still ahead stay valid.
        for (range, source) in htmlImageSources(in: html).sorted(by: { $0.range.lowerBound > $1.range.lowerBound }) {
            guard range.upperBound <= end else { continue }
            end = range.lowerBound
            if let replacement = transform(source) { html.replaceSubrange(range, with: replacement) }
        }
        return html
    }

    private static func htmlImageSources(in html: String) -> [(range: Range<String.Index>, source: String)] {
        var sources: [(range: Range<String.Index>, source: String)] = []
        for match in html.matches(of: htmlAttribute) {
            guard let value = match.output.2 ?? match.output.3 else { continue }
            if match.output.1.lowercased() == "srcset" {
                for candidate in value.split(separator: ",") {
                    if let url = candidate.split(whereSeparator: \.isWhitespace).first {
                        sources.append((url.startIndex..<url.endIndex, decodingEntities(String(url))))
                    }
                }
            } else {
                let value = trimmingWhitespace(value)
                sources.append((value.startIndex..<value.endIndex, decodingEntities(String(value))))
            }
        }
        for match in html.matches(of: cssURL) {
            let value = trimmingWhitespace(match.output.1)
            sources.append((value.startIndex..<value.endIndex, String(value)))
        }
        return sources.filter { !$0.source.isEmpty }
    }

    private static func trimmingWhitespace(_ value: Substring) -> Substring {
        let start = value.firstIndex { !$0.isWhitespace } ?? value.endIndex
        let end = value.lastIndex { !$0.isWhitespace }.map(value.index(after:)) ?? start
        return value[start..<max(start, end)]
    }

    /// Writes a host path as a Markdown image destination, safe for spaces and brackets.
    /// The optional title carries pixel dimensions or PDF metadata.
    static func markdownImage(path: String, alt: String = "", size: CGSize? = nil, pdf: PDFMetadata? = nil) -> String {
        let alt = alt.replacing("[", with: "\\[").replacing("]", with: "\\]").replacing("\n", with: " ")
        let destination = path.replacing("<", with: "\\<").replacing(">", with: "\\>").replacing("\n", with: "")
        let metadata = pdf?.title ?? size.map(MediaPlayback.title(for:))
        let title = metadata.map { " \"\($0)\"" } ?? ""
        return "![\(alt)](<\(destination)>\(title))"
    }

    private static func decodingEntities(_ value: String) -> String {
        guard value.contains("&") else { return value }
        return value.replacing("&quot;", with: "\"").replacing("&#39;", with: "'").replacing("&apos;", with: "'")
            .replacing("&lt;", with: "<").replacing("&gt;", with: ">").replacing("&amp;", with: "&")
    }

    // `![alt](destination "title")` as SwiftMarkdownView reads it, which draws
    // the images clients fetch: a destination in angle brackets, or one without
    // spaces whose parentheses balance, with an optional title; or else a path
    // with spaces that ends its line or cell, or comes before another image.
    nonisolated(unsafe) private static let markdownImage = #/
        (?m)
        !\[ (?: [^\]\\] | \\. )* \] \(
        (?:
            \s* ( < (?: [^>\\\n] | \\. )* > | (?: [^\s()\\] | \\. | \( [^\s()]* \) )+ )
            (?: \s+ ( "[^"]*" | '[^']*' ) )? \s* \)
          | \h* ( [^<\s|] [^|\r\n]*? ) \h* \) (?= \h* (?: $ | !\[ | \| ) )
        )
        /#
    nonisolated(unsafe) private static let htmlAttribute = #/(?i)\s(src|srcset|poster)\s*=\s*(?:"([^"]*)"|'([^']*)')/#
    // `url(` that isn't part of a longer name, so script calls like `toDataURL(…)` don't count.
    nonisolated(unsafe) private static let cssURL = #/(?:^|[^\w.$])url\(\s*["']?([^"')]+)["']?\s*\)/#
}

/// The tool includes this in the Markdown title so rendering a document card
/// doesn't require a separate request for its page count or file size.
nonisolated struct PDFMetadata: Sendable, Equatable {
    let pages: Int
    let bytes: Int64

    var title: String { "pdf:\(pages):\(bytes)" }

    static func parse(_ title: String?) -> Self? {
        guard let parts = title?.split(separator: ":", omittingEmptySubsequences: false),
              parts.count == 3, parts[0] == "pdf",
              let pages = Int(parts[1]), pages > 0, let bytes = Int64(parts[2]), bytes > 0 else { return nil }
        return Self(pages: pages, bytes: bytes)
    }
}

/// Audio and video an agent shows the way it shows an image, which clients
/// play: from the web as it is, or streamed from the task's host with
/// `HostRequest.mediaRange`. Only formats every client plays count.
nonisolated enum MediaPlayback: Sendable, Hashable {
    case video
    case audio

    static let videoExtensions: Set = ["mp4", "m4v", "mov"]
    static let audioExtensions: Set = ["m4a", "mp3", "wav", "aac", "aif", "aiff", "caf", "flac"]

    /// The Markdown image title that gives the image or video's size in pixels, such as "1280x720".
    static func title(for size: CGSize) -> String {
        "\(Int(size.width))x\(Int(size.height))"
    }

    /// An image or video's size in pixels from a Markdown image title such as "1280x720",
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
