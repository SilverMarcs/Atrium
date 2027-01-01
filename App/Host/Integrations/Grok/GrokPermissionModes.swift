import Foundation

/// The permission mode of each Grok chat. Grok takes a session's mode when it
/// opens it but doesn't say which it has, so Diffs keeps them.
@MainActor
final class GrokPermissionModes {
    private let file: URL
    private var modes: [String: PermissionMode]

    init(file: URL = HostStorage.directory.appending(path: "grok-permission-modes.json")) {
        self.file = file
        modes = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([String: PermissionMode].self, from: $0) } ?? [:]
    }

    subscript(sessionID: String) -> PermissionMode? {
        get { modes[sessionID] }
        set {
            guard modes[sessionID] != newValue else { return }
            modes[sessionID] = newValue
            if let data = try? JSONEncoder().encode(modes) { try? data.write(to: file, options: .atomic) }
        }
    }
}
