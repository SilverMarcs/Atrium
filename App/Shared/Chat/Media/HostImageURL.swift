import Foundation

/// An image, video or recording on a host as a URL in Diffs’ own scheme, so
/// SwiftMediaViewer loads and plays it through that host's connection,
/// wherever the host is.
nonisolated struct HostImageURL: Hashable, Sendable {
    static let scheme = "diffs-image"

    enum Image: Hashable, Sendable {
        /// A file an agent showed, by the path it wrote, for the host to resolve.
        /// Its size in pixels tells it from another written there since.
        case file(path: String, size: CGSize?)
        /// One a prompt attached, as it was sent, by the prompt's message ID
        /// and the image's place among its images.
        case prompt(messageID: String, index: Int)
    }

    let hostID: String
    let taskID: String
    let image: Image

    init(hostID: String, taskID: String, image: Image) {
        self.hostID = hostID
        self.taskID = taskID
        self.image = image
    }

    init?(_ url: URL) {
        guard url.scheme == Self.scheme, let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let items = components.queryItems else { return nil }
        let value = { name in items.first { $0.name == name }?.value }
        guard let hostID = value("host"), let taskID = value("task") else { return nil }
        switch components.host {
        case "image":
            guard let path = value("path") else { return nil }
            self.init(hostID: hostID, taskID: taskID, image: .file(path: path, size: MediaPlayback.size(fromTitle: value("size"))))
        case "prompt":
            guard let messageID = value("message"), let index = value("index").flatMap(Int.init) else { return nil }
            self.init(hostID: hostID, taskID: taskID, image: .prompt(messageID: messageID, index: index))
        default:
            return nil
        }
    }

    var url: URL? {
        var components = URLComponents()
        components.scheme = Self.scheme
        let task = [URLQueryItem(name: "host", value: hostID), URLQueryItem(name: "task", value: taskID)]
        switch image {
        case .file(let path, let size):
            components.host = "image"
            // Names the file for an app it's dragged to.
            components.path = "/" + URL(filePath: path).lastPathComponent
            components.queryItems = task + [URLQueryItem(name: "path", value: path)]
                + (size.map { [URLQueryItem(name: "size", value: MediaPlayback.title(for: $0))] } ?? [])
        case .prompt(let messageID, let index):
            components.host = "prompt"
            components.queryItems = task + [URLQueryItem(name: "message", value: messageID), URLQueryItem(name: "index", value: String(index))]
        }
        return components.url
    }
}
