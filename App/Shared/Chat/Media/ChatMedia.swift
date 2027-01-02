import Foundation
import SwiftMediaViewer
import SwiftUI

/// A conversation's task on its host, which the pages and images its agent
/// showed load from.
nonisolated struct ChatMedia: Equatable, Sendable {
    let host: HostClient
    let taskID: String
    /// The absolute path of the folder the task runs in, which paths the agent wrote are relative to.
    let directory: String
    var sizes: [String: CGSize] = [:]

    func page(_ page: TranscriptPage) async -> String? {
        guard let key = page.key else { return nil }
        return await host.page(taskID: taskID, key: key)
    }

    /// A file on the host, scaled to fit `maxPixelSize`.
    func image(atPath path: String, maxPixelSize: Int, pageKey: String? = nil) async -> Data? {
        await host.image(taskID: taskID, path: path, maxPixelSize: maxPixelSize, pageKey: pageKey, size: sizes[path])
    }

    /// An image on the host as a URL, for views that load images by URL.
    @MainActor func url(of image: HostImageURL.Image) -> URL? {
        HostImageURL(hostID: host.id, taskID: taskID, image: image).url
    }

    static func == (lhs: ChatMedia, rhs: ChatMedia) -> Bool {
        lhs.host === rhs.host && lhs.taskID == rhs.taskID && lhs.directory == rhs.directory && lhs.sizes == rhs.sizes
    }
}

extension MediaSource {
    /// The image as a URL, for views that load images by URL: as it is from
    /// the web, or in `HostImageURL`'s scheme from the task's host.
    @MainActor func url(in media: ChatMedia?) -> URL? {
        switch self {
        case .web(let url): url
        case .host(let path): media?.url(of: .file(path: path, size: media?.sizes[path]))
        }
    }

    /// Resolve a Markdown embed to a photo, video, recording or PDF.
    /// A host file needs the connection for the task that showed it.
    @MainActor func media(titled title: String, size: CGSize?, pdf: PDFMetadata? = nil, in media: ChatMedia?) -> SMVMedia? {
        guard let url = url(in: media) else { return nil }
        if isPDF {
            var document = SMVMedia(url, kind: .pdf, title: title)
            if case .host = self { document.posterURL = url }
            document.pageCount = pdf?.pages
            document.byteCount = pdf?.bytes
            return document
        }
        let kind: SMVMedia.Kind = switch playback {
        case .video: .video
        case .audio: .audio
        case nil: .image
        }
        // The host draws a frame of its own videos. One on the web is read here.
        let hasPoster = if case .host = self { kind == .video } else { false }
        let size = if let size { Optional(size) } else if case .host(let path) = self { media?.sizes[path] } else { CGSize?.none }
        return SMVMedia(url, kind: kind, title: title, pixelSize: size, posterURL: hasPoster ? url : nil)
    }

    /// The file's name, as its player titles it.
    nonisolated var fileName: String {
        switch self {
        case .web(let url): url.lastPathComponent.removingPercentEncoding ?? url.lastPathComponent
        case .host(let path): URL(filePath: path).lastPathComponent
        }
    }

    /// The image this names, the one way pages and Markdown load one: from
    /// the web as it is, or from the task's host scaled to fit `maxPixelSize`.
    /// Without a task, host paths don't load.
    nonisolated func imageData(from media: ChatMedia?, maxPixelSize: Int) async -> Data? {
        switch self {
        case .web(let url):
            guard let (data, response) = try? await URLSession.shared.data(from: url) else { return nil }
            if let response = response as? HTTPURLResponse, !(200..<300).contains(response.statusCode) { return nil }
            return data
        case .host(let path):
            return await media?.image(atPath: path, maxPixelSize: maxPixelSize)
        }
    }
}

extension EnvironmentValues {
    @Entry var chatMedia: ChatMedia?
}
