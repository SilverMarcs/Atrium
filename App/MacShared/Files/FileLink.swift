import Foundation

/// Links to files in what agents and commands print.
nonisolated enum FileLink {
    /// The user's own, where a sandboxed app has one inside its container.
    private static let home = getpwuid(getuid()).map { URL(filePath: String(cString: $0.pointee.pw_dir), directoryHint: .isDirectory) }
        ?? .homeDirectory

    /// Resolves a clicked link to a file inside the project, or nil if it isn't
    /// one. Handles `file:` URLs, absolute, `~/`, and relative paths (against
    /// the given folders in order), plus a trailing `:line[:column]` suffix
    /// from compiler-style output. Without `allows`, any file or folder on
    /// this Mac resolves.
    static func resolve(_ link: String, relativeTo roots: [String], allows: ((URL) -> Bool)? = nil) -> (path: String, line: Int?)? {
        let rawPath: String
        if link.hasPrefix("file:") {
            guard let url = URL(string: link), url.isFileURL else { return nil }
            rawPath = url.filePath
        } else if link.contains("://") {
            return nil
        } else {
            rawPath = link.removingPercentEncoding ?? link
        }
        var candidates: [(path: String, line: Int?)] = [(rawPath, nil)]
        if let match = rawPath.wholeMatch(of: /(.+?):(\d+)(?::\d+)?/) {
            candidates.append((String(match.1), Int(match.2)))
        }
        for (path, line) in candidates {
            let resolved: [URL]
            if path.hasPrefix("/") {
                resolved = [URL(filePath: path)]
            } else if path == "~" || path.hasPrefix("~/") {
                resolved = [home.appending(path: String(path.dropFirst(2)))]
            } else {
                resolved = roots.map { URL(filePath: $0, directoryHint: .isDirectory).appending(path: path) }
            }
            for url in resolved.map(\.standardizedFileURL) {
                var isDirectory: ObjCBool = false
                guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else { continue }
                if let allows {
                    guard !isDirectory.boolValue, allows(url) else { continue }
                }
                return (url.filePath, line)
            }
        }
        return nil
    }
}
