import Foundation

extension URL {
    /// Number duplicate downloads the same way for chat pages and recordings.
    nonisolated static func chatDownload(named filename: String) -> URL {
        let original = URL.downloadsDirectory.appending(component: filename)
        let base = original.deletingPathExtension().lastPathComponent
        var url = original
        var number = 2
        while FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) {
            url = URL.downloadsDirectory.appending(component: "\(base) \(number).\(original.pathExtension)")
            number += 1
        }
        return url
    }
}
