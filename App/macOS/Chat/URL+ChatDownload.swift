import Foundation

extension URL {
    /// Number duplicate downloads the same way for chat pages and recordings.
    nonisolated static func chatDownload(named filename: String) -> URL {
        // The user's own, which a sandboxed app has a link to in its container.
        let folder = URL.downloadsDirectory.resolvingSymlinksInPath()
        let original = folder.appending(component: filename)
        let base = original.deletingPathExtension().lastPathComponent
        var url = original
        var number = 2
        while FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) {
            url = folder.appending(component: "\(base) \(number).\(original.pathExtension)")
            number += 1
        }
        return url
    }
}
