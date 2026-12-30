import Foundation

/// One of the demo's sample projects: a repository that only exists in memory.
struct DemoProject {
    /// What happened to a file, by its whole text before and after.
    struct Change {
        var path: String
        var old: String?
        var new: String?

        fileprivate func file(in root: URL) -> GitChangedFile {
            GitChangedFile(fileURL: root.appending(path: path), repositoryRelativePath: path,
                           kind: old == nil ? .added : new == nil ? .deleted : .modified, lines: DemoDiff(from: old, to: new).lineCounts)
        }

        fileprivate var patch: String { DemoDiff(from: old, to: new).patch(of: path) }
    }

    struct Commit {
        var entry: GitLogEntry
        var changes: [Change]

        init(_ subject: String, by author: String, hoursAgo: Double, changes: [Change]) {
            let hash = String(UUID().uuidString.filter(\.isHexDigit).lowercased().prefix(12))
            entry = GitLogEntry(hash: hash, shortHash: String(hash.prefix(7)), author: author,
                                date: .now.addingTimeInterval(-hoursAgo * 3_600), subject: subject)
            self.changes = changes
        }
    }

    let id = UUID()
    var name: String
    var type: ProjectType
    var branch = "main"
    /// The text of every file nobody has changes in, by path.
    var files: [String: String]
    /// What isn't committed yet.
    var changes: [Change] = []
    /// Newest first.
    var commits: [Commit]
    /// What the project's pull request changes, on a branch of its own.
    var pullRequestChanges: [Change] = []
    var commands: [WireCommand] = []
    private var staged: Set<String> = []

    init(name: String, type: ProjectType, branch: String = "main", files: [String: String], changes: [Change] = [], commits: [Commit],
         pullRequestChanges: [Change] = [], commands: [WireCommand]) {
        (self.name, self.type, self.branch) = (name, type, branch)
        (self.files, self.changes, self.commits) = (files, changes, commits)
        (self.pullRequestChanges, self.commands) = (pullRequestChanges, commands)
    }

    static let home = "/Users/demo"

    var path: String { "\(Self.home)/\(name)" }
    var root: URL { URL(filePath: path, directoryHint: .isDirectory) }

    var workspace: WireWorkspace {
        WireWorkspace(id: id, name: name, directory: "~/\(name)", folders: [path], projectType: type.rawValue,
                      projectIcon: type.iconName, scratchpad: [], runningCommandCount: commands.count(where: \.isRunning))
    }

    // MARK: - Git

    var status: GitRepositoryStatus {
        let stagedFiles = changes.filter { staged.contains($0.path) }.map { $0.file(in: root) }
        let unstagedFiles = changes.filter { !staged.contains($0.path) }.map { $0.file(in: root) }
        return GitRepositoryStatus(
            repositoryRootURL: root, branchName: branch, localBranches: Set(["main", branch]).sorted(),
            worktrees: [GitWorktreeInfo(path: root, branch: branch, head: commits.first?.entry.hash, isMain: true, isCurrent: true)],
            stagedFiles: stagedFiles, unstagedFiles: unstagedFiles,
            stagedLines: Self.lines(of: stagedFiles), unstagedLines: Self.lines(of: unstagedFiles),
            unpushedCommits: [], remoteAheadCount: 0, upstreamBranch: "origin/\(branch)", projectFolder: path)
    }

    static func lines(of files: [GitChangedFile]) -> GitLineCounts {
        files.compactMap(\.lines).reduce(into: GitLineCounts()) { $0.added += $1.added; $0.removed += $1.removed }
    }

    var pullRequestFiles: [GitChangedFile] { pullRequestChanges.map { $0.file(in: root) } }

    /// Nil for what the demo doesn't do.
    mutating func perform(_ operation: GitOperation) -> GitReply? {
        switch operation {
        case .stage(let paths): staged.formUnion(paths)
        case .unstage(let paths): staged.subtract(paths)
        case .commit(let message):
            let committed = changes.filter { staged.contains($0.path) }
            commits.insert(Commit(message, by: "You", hoursAgo: 0, changes: committed), at: 0)
            for change in committed { files[change.path] = change.new }
            changes.removeAll { staged.contains($0.path) }
            staged = []
        case .fetch, .fetchIfStale: break
        case .hasUncommittedChanges: return .flag(!changes.isEmpty)
        case .log(let limit): return .log(commits.prefix(limit).map(\.entry))
        case .branches:
            return .branches(GitBranchListing(
                branches: status.localBranches.map { GitBranchInfo(name: $0, isCurrent: $0 == branch, upstream: "origin/\($0)") },
                worktrees: status.worktrees, mergeTarget: "main"))
        case .commitFiles(let hash): return .files(changes(in: .commit(hash: hash)).map { $0.file(in: root) })
        case .compare(let base, let head):
            let stage = GitDiffStage.comparison(mergeBase: "main", head: head)
            return .comparison(GitComparison(base: base ?? "main", baseRef: "refs/heads/main", mergeBase: "main", commitCount: head == nil ? 0 : 1,
                                             files: changes(in: stage).map { $0.file(in: root) }))
        case .diff(let reference):
            return .diff(hunks: changes(in: reference.stage).first { $0.path == reference.repositoryRelativePath }?.patch ?? "")
        case .gutterDiff(let url):
            return .gutter(staged: "", unstaged: changes.first { "\(path)/\($0.path)" == url.filePath }?.patch ?? "")
        default: return nil
        }
        return .done
    }

    private func changes(in stage: GitDiffStage) -> [Change] {
        switch stage {
        case .staged, .unstaged, .comparison(_, nil): changes
        case .commit(let hash): commits.first { $0.entry.hash == hash }?.changes ?? []
        case .comparison: pullRequestChanges
        }
    }

    // MARK: - Files

    /// Every file as it is now, by path.
    private var texts: [String: String] {
        changes.reduce(into: files) { $0[$1.path] = $1.new }
    }

    /// Nil for what the demo doesn't do.
    func perform(_ request: FileRequest) -> FileReply? {
        switch request {
        case .list(let folder): return .entries(entries(in: folder))
        case .find(_, let query):
            return .found(texts.keys.filter { $0.localizedCaseInsensitiveContains(query) }.sorted(), isTruncated: false)
        case .search(_, let query):
            return .matches(texts.sorted { $0.key < $1.key }.compactMap { matches(of: query, in: $0.value, at: $0.key) }, isTruncated: false)
        case .read(let path):
            guard let text = texts.first(where: { "\(self.path)/\($0.key)" == path })?.value else { return .notFound }
            return .preview(.text(text))
        case .resolveLink(let link, _):
            let parts = link.split(separator: ":")
            guard let name = parts.first, let file = texts.keys.first(where: { $0.hasSuffix(name) }) else { return .notFound }
            return .location(path: "\(path)/\(file)", line: parts.dropFirst().first.flatMap { Int($0) })
        default: return nil
        }
    }

    func entries(in folder: String) -> [FileEntry] {
        let prefix = folder + "/"
        let found = texts.keys.compactMap { file -> FileEntry? in
            let full = "\(path)/\(file)"
            guard full.hasPrefix(prefix) else { return nil }
            let parts = full.dropFirst(prefix.count).split(separator: "/")
            return FileEntry(name: String(parts[0]), path: prefix + parts[0], isDirectory: parts.count > 1)
        }
        return Set(found).sorted(by: FileEntry.precedes)
    }

    private func matches(of query: String, in text: String, at file: String) -> FileSearchResult? {
        let found = text.components(separatedBy: "\n").enumerated().compactMap { index, line -> FileSearchMatch? in
            guard let range = line.range(of: query, options: .caseInsensitive) else { return nil }
            let start = line.distance(from: line.startIndex, to: range.lowerBound)
            return FileSearchMatch(lineNumber: index + 1, line: line, columns: start..<(start + query.count))
        }
        return found.isEmpty ? nil : FileSearchResult(path: "\(path)/\(file)", relativePath: file, matches: found)
    }
}

/// The lines two versions of a sample file share and don't, as Git would show them.
private struct DemoDiff {
    /// Each line after its mark in a patch: a space, `-` or `+`.
    private var lines: [(mark: Character, text: String)] = []

    init(from old: String?, to new: String?) {
        let old = Self.split(old), new = Self.split(new)
        var removed: Set<Int> = [], added: Set<Int> = []
        for change in new.difference(from: old) {
            switch change {
            case .remove(let offset, _, _): removed.insert(offset)
            case .insert(let offset, _, _): added.insert(offset)
            }
        }
        var oldLine = 0, newLine = 0
        while oldLine < old.count || newLine < new.count {
            if removed.contains(oldLine) {
                lines.append(("-", old[oldLine]))
                oldLine += 1
            } else if added.contains(newLine) {
                lines.append(("+", new[newLine]))
                newLine += 1
            } else {
                lines.append((" ", old[oldLine]))
                oldLine += 1
                newLine += 1
            }
        }
    }

    private static func split(_ text: String?) -> [String] { text?.components(separatedBy: "\n") ?? [] }

    var lineCounts: GitLineCounts {
        GitLineCounts(added: lines.count { $0.mark == "+" }, removed: lines.count { $0.mark == "-" })
    }

    func patch(of path: String) -> String {
        var patch = "diff --git a/\(path) b/\(path)\n--- a/\(path)\n+++ b/\(path)"
        let changed = lines.indices.filter { lines[$0].mark != " " }
        guard !changed.isEmpty else { return "" }
        // Changes with their context lines in common share a hunk.
        var hunks: [Range<Int>] = []
        for index in changed {
            let around = max(0, index - 3)..<min(lines.count, index + 4)
            if let last = hunks.last, around.lowerBound <= last.upperBound {
                hunks[hunks.count - 1] = last.lowerBound..<around.upperBound
            } else {
                hunks.append(around)
            }
        }
        for hunk in hunks {
            let before = lines[..<hunk.lowerBound], inside = lines[hunk]
            let old = (start: before.count { $0.mark != "+" } + 1, count: inside.count { $0.mark != "+" })
            let new = (start: before.count { $0.mark != "-" } + 1, count: inside.count { $0.mark != "-" })
            patch += "\n@@ -\(old.count == 0 ? 0 : old.start),\(old.count) +\(new.count == 0 ? 0 : new.start),\(new.count) @@"
            for line in inside { patch += "\n\(line.mark)\(line.text)" }
        }
        return patch
    }
}
