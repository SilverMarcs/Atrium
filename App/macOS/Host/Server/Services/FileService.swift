import AppKit
import Foundation

/// Mac-only edits, binary previews and native link resolution.
enum FileService {
    static func handle(_ request: FileRequest, in workspace: Workspace, isLocal: Bool, t3: T3Backend) async -> HostReply {
        let access = workspace.access
        guard request.paths.allSatisfy(access.allows) else {
            return .failed(message: "That file isn’t part of this project.")
        }
        if request.changesFiles, !isLocal { return .hostOnly }
        do {
            switch request {
            case .list, .find, .search:
                return .unsupported
            case .write:
                return await t3.send(T3Action.files(workspaceID: workspace.id, request: request))
            case .read(let path):
                guard FileTypes.isImage(path) else { return .unsupported }
                return await image(path)
            case .resolveLink(let link, let directory):
                let roots = workspace.folders + (directory.map { [$0] } ?? [])
                guard let location = resolve(link, relativeTo: roots, access: workspace.access) else {
                    return .files(.notFound)
                }
                return .files(.location(path: location.path, line: location.line))
            case .create(let folder, let isFolder):
                let url = availableURL(URL(filePath: folder).appending(path: isFolder ? "New Folder" : "Untitled"))
                if isFolder {
                    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
                } else {
                    // T3's writeFile replaces contents. Creation must fail if a file appeared meanwhile.
                    try Data().write(to: url, options: .withoutOverwriting)
                }
                return .files(.path(url.path))
            case .rename(let path, let name):
                let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
                let source = URL(filePath: path)
                guard !name.isEmpty, !name.contains("/") else { return .files(.path(path)) }
                let destination = source.deletingLastPathComponent().appending(path: name)
                guard destination != source else { return .files(.path(path)) }
                try FileManager.default.moveItem(at: source, to: destination)
                return .files(.path(destination.path))
            case .duplicate(let path):
                let source = URL(filePath: path)
                let destination = availableURL(source)
                try FileManager.default.copyItem(at: source, to: destination)
                return .files(.path(destination.path))
            case .trash(let path):
                try FileManager.default.trashItem(at: URL(filePath: path), resultingItemURL: nil)
                return .files(.done)
            }
        } catch { return .failed(message: error.localizedDescription) }
    }

    // T3 serves text. Only image previews need binary file access on the host.
    @concurrent
    private static func image(_ path: String) async -> HostReply {
        do {
            let size = (try FileManager.default.attributesOfItem(atPath: path)[.size] as? NSNumber)?.int64Value ?? 0
            guard size <= HostProtocol.maxPreviewImageBytes else { return .files(.preview(.tooLarge(bytes: size))) }
            return .files(.preview(.image(try Data(contentsOf: URL(filePath: path)))))
        } catch { return .failed(message: error.localizedDescription) }
    }

    // MARK: - Links

    /// Resolves a clicked link to a file inside the project, or nil if it isn't
    /// one. Handles `file:` URLs, absolute, `~/`, and relative paths (against
    /// the given folders in order), plus a trailing `:line[:column]` suffix
    /// from compiler-style output. Without `access`, any file or folder on
    /// this Mac resolves.
    static func resolve(_ link: String, relativeTo roots: [String], access: WorkspaceAccess?) -> (path: String, line: Int?)? {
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
                resolved = [URL(filePath: (path as NSString).expandingTildeInPath)]
            } else {
                resolved = roots.map { URL(filePath: $0, directoryHint: .isDirectory).appending(path: path) }
            }
            for url in resolved.map(\.standardizedFileURL) {
                var isDirectory: ObjCBool = false
                guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else { continue }
                if let access {
                    guard !isDirectory.boolValue, access.allows(url) else { continue }
                }
                return (url.filePath, line)
            }
        }
        return nil
    }

    private static func availableURL(_ preferred: URL) -> URL {
        let folder = preferred.deletingLastPathComponent()
        let name = preferred.deletingPathExtension().lastPathComponent
        let ext = preferred.pathExtension.isEmpty ? "" : "." + preferred.pathExtension
        var url = preferred
        var suffix = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = folder.appending(path: "\(name) \(suffix)\(ext)")
            suffix += 1
        }
        return url
    }
}

private extension FileRequest {
    /// The paths the request touches, which must all be inside the project.
    var paths: [String] {
        switch self {
        case .list(let path), .read(let path), .write(let path, _), .rename(let path, _),
             .duplicate(let path), .trash(let path):
            [path]
        case .find(let root, _), .search(let root, _):
            [root]
        case .create(let folder, _):
            [folder]
        case .resolveLink(_, let directory):
            directory.map { [$0] } ?? []
        }
    }

    var changesFiles: Bool {
        switch self {
        case .list, .find, .search, .read, .resolveLink: false
        case .write, .create, .rename, .duplicate, .trash: true
        }
    }
}
