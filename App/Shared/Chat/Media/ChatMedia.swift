import Foundation
import SwiftUI

/// A conversation's task on its host, which the pages and images its agent
/// showed load from.
nonisolated struct ChatMedia: Equatable, Sendable {
    let host: HostClient
    let taskID: String
    /// The absolute path of the folder the task runs in, which paths the agent wrote are relative to.
    let directory: String

    func page(_ page: TranscriptPage) async -> String? {
        guard let key = page.key else { return nil }
        return await host.page(taskID: taskID, key: key)
    }

    /// A file on the host, scaled to fit `maxPixelSize`.
    func image(atPath path: String, maxPixelSize: Int, pageKey: String? = nil) async -> Data? {
        await host.image(taskID: taskID, path: path, maxPixelSize: maxPixelSize, pageKey: pageKey)
    }

    /// Part of an original media file on the host, for playback or saving.
    func mediaRange(path: String, offset: Int64, length: Int) async throws -> MediaRange {
        try await host.mediaRange(taskID: taskID, path: path, offset: offset, length: length)
    }

    /// An image on the host as a URL, for views that load images by URL.
    @MainActor func url(of image: HostImageURL.Image) -> URL? {
        HostImageURL(hostID: host.id, taskID: taskID, image: image).url
    }

    static func == (lhs: ChatMedia, rhs: ChatMedia) -> Bool {
        lhs.host === rhs.host && lhs.taskID == rhs.taskID && lhs.directory == rhs.directory
    }
}

extension MediaSource {
    /// The image as a URL, for views that load images by URL: as it is from
    /// the web, or in `HostImageURL`'s scheme from the task's host.
    @MainActor func url(in media: ChatMedia?) -> URL? {
        switch self {
        case .web(let url): url
        case .host(let path): media?.url(of: .file(path: path))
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

/// Part of an original media file a host sent: the bytes, the whole file's
/// length, and its type as a uniform type identifier.
nonisolated struct MediaRange: Sendable {
    let data: Data
    let totalLength: Int64
    let contentType: String
}
