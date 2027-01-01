import Foundation
import SwiftMediaViewer

extension HostClient {
    /// Part of an original media file an agent showed in a task's transcript,
    /// by the path it wrote, for streaming it. Never cached.
    func mediaRange(taskID: String, path: String, offset: Int64, length: Int) async throws -> SMVStream.Part {
        let reply = try await requestMedia(.mediaRange(taskID: taskID, path: path, offset: offset, length: length))
        guard case .mediaRange(let data, let totalLength, let contentType) = reply else { throw HostClientError.unexpectedReply }
        return SMVStream.Part(data: data, totalLength: totalLength, contentType: contentType)
    }
}
