import Foundation

nonisolated extension WireWorkspace {
    var access: WorkspaceAccess { WorkspaceAccess(folders: folders) }
}

enum WorkspaceService {
    /// The folders' paths as the host spells them, each once in the order
    /// given, or nil when one isn't a folder.
    static func folders(_ paths: [String]) -> [String]? {
        var folders: [String] = []
        for path in paths {
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue else { return nil }
            let folder = URL(filePath: path, directoryHint: .isDirectory).standardizedFileURL.resolvingSymlinksInPath().filePath
            if !folders.contains(folder) { folders.append(folder) }
        }
        return folders
    }
}
