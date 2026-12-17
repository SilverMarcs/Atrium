import Foundation

/// Resolves project boundaries for native file access and worktree selection.
/// Repository state and actions come from T3.
nonisolated struct GitCheckout: Equatable, Sendable {
    /// Root of the repository's main checkout — the key the inspector uses for a repository.
    let mainCheckoutURL: URL
    /// Root of the linked worktree containing the folder, or nil when it's the main checkout.
    let linkedWorktreeURL: URL?

    init?(containing directoryURL: URL) {
        let fileManager = FileManager.default
        var candidate = directoryURL.standardizedFileURL.resolvingSymlinksInPath()
        while true {
            let dotGit = candidate.appending(path: ".git")
            var isDirectory: ObjCBool = false
            if fileManager.fileExists(atPath: dotGit.path, isDirectory: &isDirectory) {
                if isDirectory.boolValue {
                    mainCheckoutURL = Self.directoryURL(candidate.path)
                    linkedWorktreeURL = nil
                    return
                }
                // A linked worktree's `.git` file names its admin directory, whose `commondir`
                // leads back to the main `.git`. A submodule's has no `commondir`, so the
                // submodule is a main checkout of its own; bare repositories have no main checkout.
                guard let adminURL = Self.adminDirectory(ofWorktree: candidate) else { return nil }
                guard let commonDir = try? String(contentsOf: adminURL.appending(path: "commondir"), encoding: .utf8)
                    .trimmingCharacters(in: .whitespacesAndNewlines), !commonDir.isEmpty else {
                    mainCheckoutURL = Self.directoryURL(candidate.path)
                    linkedWorktreeURL = nil
                    return
                }
                let commonURL = Self.resolve(commonDir, against: adminURL)
                guard commonURL.lastPathComponent == ".git" else { return nil }
                mainCheckoutURL = Self.directoryURL(commonURL.deletingLastPathComponent().path)
                linkedWorktreeURL = Self.directoryURL(candidate.path)
                return
            }
            guard candidate.pathComponents.count > 1 else { return nil }
            candidate = candidate.deletingLastPathComponent()
        }
    }

    /// The checkout whose top folder this is, main or linked; nil for a
    /// folder inside one or outside any.
    init?(rootedAt directoryURL: URL) {
        guard let checkout = GitCheckout(containing: directoryURL),
              (checkout.linkedWorktreeURL ?? checkout.mainCheckoutURL).filePath
                == directoryURL.standardizedFileURL.resolvingSymlinksInPath().filePath else { return nil }
        self = checkout
    }

    /// The admin directory a linked worktree's `.git` file names.
    private static func adminDirectory(ofWorktree worktree: URL) -> URL? {
        guard let contents = try? String(contentsOf: worktree.appending(path: ".git"), encoding: .utf8),
              let line = contents.split(whereSeparator: \.isNewline).first, line.hasPrefix("gitdir:")
        else { return nil }
        return resolve(line.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespaces), against: worktree)
    }

    private static func resolve(_ path: String, against baseURL: URL) -> URL {
        (path.hasPrefix("/") ? URL(filePath: path) : baseURL.appending(path: path)).standardizedFileURL
    }

    /// Matches how repository roots are spelled elsewhere, so the URLs work as dictionary keys.
    private static func directoryURL(_ path: String) -> URL {
        URL(filePath: path, directoryHint: .isDirectory).standardizedFileURL.resolvingSymlinksInPath()
    }
}
