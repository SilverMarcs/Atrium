import Foundation
import SwiftUI

nonisolated struct ChatMedia: Equatable, Sendable {
    let host: HostClient
    let taskID: String
    /// The absolute path of the folder the task runs in, which paths the agent wrote are relative to.
    let directory: String

    /// A file on the host, scaled to fit `maxPixelSize`.
    func image(atPath path: String, maxPixelSize: Int) async -> Data? {
        await host.image(taskID: taskID, path: path, maxPixelSize: maxPixelSize)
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
    func playbackURL(in media: ChatMedia?) async -> URL? {
        switch self {
        case .web(let url): return url
        case .host(let path):
            guard let media else { return nil }
            return await media.host.mediaURL(taskID: media.taskID, path: path)
        }
    }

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
