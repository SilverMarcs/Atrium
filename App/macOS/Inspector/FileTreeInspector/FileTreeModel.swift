import Foundation
import Observation

/// The Files tab's tree: every project folder at its top, through the
/// checkout shown for it. Folders load from the host one level at a time as
/// they're expanded, and stay current while shown. Searching by name or
/// showing only changed files shows a tree of just those, in every project
/// folder, built from the host's matches and Git status.
@MainActor
@Observable
final class FileTreeModel {
    unowned let project: Project
    var selectedID: String?
    var pendingRevealID: String?
    var expandedIDs: Set<String> = []
    var savedExpandedIDs: Set<String>?
    /// The project folders closed at the top of the tree; the others are open.
    var collapsedRoots: Set<String> = []
    var searchFocusTrigger = 0
    var renamingID: String?
    var searchText = ""
    var showChangedOnly = false
    private(set) var submittedSearchText = ""
    private(set) var isSearching = false
    private(set) var isTruncated = false
    /// Paths of files whose names match, in every project folder.
    private var foundPaths: Set<String>?

    @ObservationIgnored private var findTask: Task<Void, Never>?
    @ObservationIgnored private var follows: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var statusCache: (repositories: [GitRepositoryStatus], statuses: [String: GitChangeKind])?
    @ObservationIgnored private var filterCache: (inputs: FilterInputs, nodes: [String: [FileNode]])?

    /// What the trees a filter shows are built from.
    private struct FilterInputs: Equatable {
        let foundPaths: Set<String>?
        let repositories: [GitRepositoryStatus]?
        let rootPaths: [String]
    }

    init(project: Project) {
        self.project = project
    }

    var hasActiveFilter: Bool { !submittedSearchText.isEmpty || showChangedOnly }

    /// The project's folders, at the top of the tree.
    var roots: [ProjectFolder] { project.scope.folders }

    /// Where each project folder's files are: the checkout shown for it.
    var rootPaths: [String] { roots.map(\.root.filePath) }

    /// Opens or closes a folder's row, a project folder's at the top too.
    func setExpanded(_ expanded: Bool, _ row: FileTreeRow) {
        if row.folder != nil {
            if expanded { collapsedRoots.remove(row.id) } else { collapsedRoots.insert(row.id) }
        } else if expanded {
            expandedIDs.insert(row.id)
        } else {
            expandedIDs.remove(row.id)
        }
    }

    /// Each open project folder and every expanded folder below it, which the host keeps current.
    var shownFolders: Set<String> {
        var folders: Set<String> = []
        for root in rootPaths where !collapsedRoots.contains(root) {
            folders.insert(root)
            folders.formUnion(expandedIDs.filter { $0.hasPrefix(root + "/") })
        }
        return folders
    }

    /// Follows the folders shown by the tree or its navigation menu.
    func follow(_ folders: Set<String>) {
        for (path, task) in follows where !folders.contains(path) {
            task.cancel()
            follows[path] = nil
        }
        for path in folders where follows[path] == nil {
            let topic = HostTopic.directory(workspaceID: project.workspaceID, path: path)
            follows[path] = Task { [host = project.host] in await host.follow(topic) }
        }
    }

    /// A folder's entries once its host has sent them.
    func entries(in path: String) -> [FileEntry]? {
        project.host.directories[.directory(workspaceID: project.workspaceID, path: path)]
    }

    /// The rows the tree shows, depth first, each project folder and then
    /// each expanded folder's contents right after it. One flat list rather
    /// than nested disclosure groups: SwiftUI's outline list traps when an
    /// expanded subtree changes as a folder above it collapses, and folders
    /// here change all the time.
    func rows(showsHidden: Bool) -> [FileTreeRow] {
        var rows: [FileTreeRow] = []
        var seen: Set<String> = []
        func append(_ entry: FileEntry, depth: Int) -> Bool {
            guard seen.insert(entry.id).inserted else { return false }
            let isExpanded = entry.isDirectory && expandedIDs.contains(entry.id)
            rows.append(FileTreeRow(entry: entry, depth: depth, isExpanded: isExpanded))
            return isExpanded
        }
        func appendNodes(_ nodes: [FileNode], depth: Int) {
            for node in nodes where append(node.entry, depth: depth) {
                appendNodes(node.children ?? [], depth: depth + 1)
            }
        }
        func appendFolder(_ path: String, depth: Int) {
            for entry in entries(in: path) ?? [] where showsHidden || !entry.isHidden {
                if append(entry, depth: depth), entry.path.hasPrefix(path + "/") {
                    appendFolder(entry.path, depth: depth + 1)
                }
            }
        }
        let filtered = filteredNodes
        for folder in roots {
            let root = folder.root.filePath
            let nodes = filtered?[root]
            // A filter shows only the project folders with something to show.
            if filtered != nil, nodes?.isEmpty != false { continue }
            guard seen.insert(root).inserted else { continue }
            let isExpanded = !collapsedRoots.contains(root)
            let entry = FileEntry(name: folder.name, path: root, isDirectory: true)
            rows.append(FileTreeRow(entry: entry, depth: 0, isExpanded: isExpanded, folder: folder))
            guard isExpanded else { continue }
            if let nodes {
                appendNodes(nodes, depth: 1)
            } else {
                appendFolder(root, depth: 1)
            }
        }
        return rows
    }

    /// The trees a filter shows, by project folder, or nil while browsing folders.
    /// The tree view reads them for its rows and to follow their changes on
    /// every update, so they're built again only when what they're built
    /// from changes: in a repository with thousands of changes, building
    /// them took hundreds of milliseconds on the main thread.
    var filteredNodes: [String: [FileNode]]? {
        guard hasActiveFilter else { return nil }
        // Read as before, so the view depends on the same properties.
        let foundPaths = foundPaths
        let inputs = FilterInputs(foundPaths: submittedSearchText.isEmpty ? nil : foundPaths,
                                  repositories: showChangedOnly ? project.repositories ?? [] : nil,
                                  rootPaths: rootPaths)
        if let filterCache, filterCache.inputs == inputs { return filterCache.nodes }
        var paths: Set<String>?
        if let foundPaths = inputs.foundPaths {
            paths = foundPaths
        }
        if let repositories = inputs.repositories {
            let changed = Set(repositories
                .flatMap { $0.unstagedFiles + $0.stagedFiles }
                .map { $0.fileURL.standardizedFileURL.filePath })
            paths = paths.map { $0.intersection(changed) } ?? changed
        }
        let shown = paths ?? []
        let nodes = Dictionary(inputs.rootPaths.map { root in
            (root, FileNode.tree(of: shown.filter { $0.hasPrefix(root + "/") }, under: root))
        }, uniquingKeysWith: { first, _ in first })
        filterCache = (inputs, nodes)
        return nodes
    }

    /// A file's change, or for a folder the most important change inside it.
    func status(of path: String) -> GitChangeKind? {
        statuses[path]
    }

    /// Changes by path, with each folder taking its contents' most important change.
    private var statuses: [String: GitChangeKind] {
        let repositories = project.repositories ?? []
        if let statusCache, statusCache.repositories == repositories { return statusCache.statuses }
        var statuses: [String: GitChangeKind] = [:]
        for repository in repositories {
            for file in repository.unstagedFiles + repository.stagedFiles {
                var path = file.fileURL.standardizedFileURL.filePath
                statuses[path] = file.kind
                while true {
                    path = path.parentPath
                    guard path.count > 1 else { break }
                    if let existing = statuses[path], existing.priority >= file.kind.priority { continue }
                    statuses[path] = file.kind
                }
            }
        }
        statusCache = (repositories, statuses)
        return statuses
    }

    func submitSearch() {
        submittedSearchText = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        find()
    }

    /// Finds the submitted name again, in every project folder as now shown.
    func find() {
        findTask?.cancel()
        guard !submittedSearchText.isEmpty else {
            foundPaths = nil
            return
        }
        isSearching = true
        let query = submittedSearchText
        let roots = rootPaths
        findTask = Task {
            defer { if !Task.isCancelled { isSearching = false } }
            var found: Set<String> = []
            var isTruncated = false
            for root in roots {
                let reply = try? await project.files(.find(root: root, query: query))
                guard !Task.isCancelled else { return }
                guard case .found(let paths, let truncated) = reply else { continue }
                found.formUnion(paths.map { (root as NSString).appendingPathComponent($0) })
                isTruncated = isTruncated || truncated
            }
            foundPaths = found
            self.isTruncated = isTruncated
        }
    }

    func clearSearch() {
        findTask?.cancel()
        searchText = ""
        submittedSearchText = ""
        foundPaths = nil
        isSearching = false
        isTruncated = false
    }

    /// Expands the folders leading to a file and selects it once its row
    /// loads; nothing for a file in none of the project folders.
    func reveal(_ url: URL) {
        let path = url.filePath
        guard let root = rootPaths.filter({ path.hasPrefix($0 + "/") }).max(by: { $0.count < $1.count }) else { return }
        collapsedRoots.remove(root)
        var parent = (path as NSString).deletingLastPathComponent
        while parent.hasPrefix(root + "/") {
            expandedIDs.insert(parent)
            parent = (parent as NSString).deletingLastPathComponent
        }
        pendingRevealID = path
    }

    // MARK: - Changes, on this Mac's own host only

    func create(in folder: String, isFolder: Bool) async {
        guard case .path(let path) = await perform(.create(inFolder: folder, isFolder: isFolder)) else { return }
        expandedIDs.insert(folder)
        collapsedRoots.remove(folder)
        selectedID = path
        renamingID = path
    }

    func rename(_ path: String, to name: String) async {
        renamingID = nil
        guard case .path(let renamed) = await perform(.rename(path: path, to: name)) else { return }
        selectedID = renamed
    }

    func duplicate(_ path: String) async {
        await perform(.duplicate(path: path))
    }

    func trash(_ path: String) async {
        await perform(.trash(path: path))
    }

    @discardableResult
    private func perform(_ request: FileRequest) async -> FileReply? {
        do {
            return try await project.files(request)
        } catch {
            project.host.actionError = error.localizedDescription
            return nil
        }
    }
}

/// A row of the tree: a file or folder, how deep it sits, and whether it's
/// open. A project folder's row sits at the top, through the checkout shown.
struct FileTreeRow: Identifiable, Equatable {
    let entry: FileEntry
    let depth: Int
    let isExpanded: Bool
    /// The project folder, for its row at the top of the tree.
    var folder: ProjectFolder?

    var id: String { entry.id }
}

/// A file or folder in a filtered tree; folders hold only what leads to matches.
struct FileNode: Identifiable, Hashable {
    let entry: FileEntry
    var children: [FileNode]?

    var id: String { entry.id }

    static func tree(of paths: Set<String>, under root: String) -> [FileNode] {
        var childPaths: [String: Set<String>] = [:]
        for path in paths {
            var child = path
            var parent = path.parentPath
            while parent.count >= root.count {
                childPaths[parent, default: []].insert(child)
                guard parent != root else { break }
                child = parent
                parent = parent.parentPath
            }
        }
        func nodes(in folder: String) -> [FileNode] {
            (childPaths[folder] ?? []).map { path in
                let isDirectory = childPaths[path] != nil
                let entry = FileEntry(name: (path as NSString).lastPathComponent, path: path, isDirectory: isDirectory)
                return FileNode(entry: entry, children: isDirectory ? nodes(in: path) : nil)
            }
            .sorted { FileEntry.precedes($0.entry, $1.entry) }
        }
        return nodes(in: root)
    }
}

private extension String {
    /// `(self as NSString).deletingLastPathComponent`, kept a native string:
    /// walking thousands of changed files' folders through NSString, and then
    /// counting and hashing the bridged results, froze the main thread for
    /// half a second on each Git refresh of a repository with 5,000 changes.
    /// Only an absolute path without empty components or a trailing slash, as
    /// `URL.filePath` spells one, takes the fast way; NSString tidies the rest.
    var parentPath: String {
        let utf8 = self.utf8
        guard utf8.first == UInt8(ascii: "/"), utf8.count > 1, utf8.last != UInt8(ascii: "/"),
              let slash = utf8.lastIndex(of: UInt8(ascii: "/")) else {
            return (self as NSString).deletingLastPathComponent
        }
        if slash == utf8.startIndex { return "/" }
        guard utf8[utf8.index(before: slash)] != UInt8(ascii: "/") else { return (self as NSString).deletingLastPathComponent }
        return String(self[..<slash])
    }
}
