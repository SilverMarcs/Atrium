import Foundation

/// A new checkout named from the first prompt, before the session binds to its path.
@MainActor
struct AgentWorktree {
    let name: String

    /// Claude can reuse a checkout or reset its branch when given an existing
    /// name, so check both even when the provider creates the worktree itself.
    func availableName(in repository: URL, under root: URL, branchPrefix: String = "") async throws -> String {
        let taken = try await GitRepository.shared.worktreeBranchNames(at: repository)
        let base = Self.slug(name)
        var suffix = 1
        while true {
            let name = suffix == 1 ? base : "\(base)-\(suffix)"
            suffix += 1
            guard !taken.contains(branchPrefix + name),
                  !FileManager.default.fileExists(atPath: root.appending(path: name).path) else { continue }
            return name
        }
    }

    private static func slug(_ title: String) -> String {
        let text = title.folding(options: [.diacriticInsensitive, .widthInsensitive], locale: nil).lowercased()
        let words = text.split { !$0.isASCII || (!$0.isLetter && !$0.isNumber) }
        let name = words.joined(separator: "-").prefix(60).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return name.isEmpty ? "task" : name
    }

    func make(of directory: String, in home: URL) async throws -> URL {
        let repository = URL(filePath: directory, directoryHint: .isDirectory)
        let root = home.appending(path: "worktrees", directoryHint: .isDirectory)
        let name = try await availableName(in: repository, under: root)
        let bucket = root.appending(path: name, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: bucket, withIntermediateDirectories: false)
        let worktree = bucket.appending(path: repository.lastPathComponent, directoryHint: .isDirectory)
        do {
            try await GitRepository.shared.addWorktree(at: worktree, branch: name, from: repository)
        } catch {
            // Only remove an empty directory we reserved.
            rmdir(bucket.path)
            throw error
        }
        return worktree
    }

    /// Removes a worktree `make` made, and its branch, for a chat that didn't start.
    static func remove(_ worktree: URL, of directory: String) async {
        if (try? await GitRepository.shared.deleteWorktree(at: worktree, in: URL(filePath: directory, directoryHint: .isDirectory))) != nil {
            rmdir(worktree.deletingLastPathComponent().path)
        }
    }
}
