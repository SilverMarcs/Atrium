import Foundation

/// Connects the shared client to this Mac's T3 server without giving WebKit
/// the local credential, arbitrary filesystem access or a process launcher.
@MainActor
final class T3LocalClient {
    let server: T3Server
    private let bundle: Bundle
    private let files: HostFiles
    private var tunnel: T3Tunnel?
    private var web: T3WebClient?

    init(home: URL, environment: [String: String], bundle: Bundle = .main) {
        self.bundle = bundle
        files = HostFiles(home: home, bundle: bundle)
        server = T3Server(home: home, environment: environment, bundle: bundle)
    }

    func start(status: @escaping @MainActor (String) -> Void, output: @escaping @MainActor (String) -> Void,
               failed: @escaping @MainActor (String) -> Void) async throws {
        let connection = try await server.start(status: status)
        try Task.checkCancellation()
        let socket = T3Tunnel(connection: connection, send: { [weak self] in self?.web?.receive($0) },
                              close: { failed("Disconnected from T3 Code.") })
        tunnel = socket
        let host = T3WebClient.Host(origin: connection.origin, version: connection.version) { [files] method, value in
            if method == "mediaTicket" { return try await socket.mediaTicket() }
            return try await files.perform(method, value: value)
        }
        web = try T3WebClient(bundle: bundle, host: host, transport: socket.receive, output: output, failed: failed)
    }

    func send(_ json: String) { web?.send(json) }

    func stop() async {
        web?.stop()
        web = nil
        tunnel?.stop()
        tunnel = nil
        await server.stop()
    }
}

/// Keep potentially large T3 shell snapshots off the UI thread and serialize writes.
private actor HostFiles {
    let home: URL
    let bundle: Bundle

    init(home: URL, bundle: Bundle) {
        self.home = home
        self.bundle = bundle
    }

    func perform(_ method: String, value: String?) throws -> String {
        let cache = home.appending(path: "caches/diffs-shell.json")
        switch method {
        case "readCache":
            return try String(contentsOf: cache, encoding: .utf8)
        case "writeCache":
            guard let value else { throw CocoaError(.fileWriteUnknown) }
            try FileManager.default.createDirectory(at: cache.deletingLastPathComponent(), withIntermediateDirectories: true)
            try write(value, to: cache, mode: 0o600)
            return ""
        case "installRunner":
            let runner = home.appending(path: "run-command")
            try write(Self.runner, to: runner, mode: 0o700)
            return runner.path
        case "deviceStream", "previewStream":
            let name = method == "deviceStream" ? "T3DeviceStream" : "T3PreviewStream"
            guard let url = bundle.url(forResource: name, withExtension: "js") else { throw CocoaError(.fileNoSuchFile) }
            return try String(contentsOf: url, encoding: .utf8)
        default:
            throw CocoaError(.featureUnsupported)
        }
    }

    private func write(_ text: String, to url: URL, mode: Int) throws {
        let temporary = url.deletingLastPathComponent().appending(path: UUID().uuidString)
        let files = FileManager.default
        guard files.createFile(atPath: temporary.path, contents: Data(text.utf8),
                               attributes: [.posixPermissions: mode]) else { throw CocoaError(.fileWriteUnknown) }
        defer { try? files.removeItem(at: temporary) }
        if rename(temporary.path, url.path) != 0 { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
    }

    // T3 owns the PTY. Its shell override reconstructs one saved command
    // without typing into a shell or leaking the command into the child environment.
    private static let runner = #"""
    #!/bin/zsh -f
    script=""
    for ((i = 0; i < DIFFS_PARTS; i++)); do
      key=DIFFS_SCRIPT_$i
      script+=${(P)key}
      unset "$key"
    done
    unset DIFFS_PARTS T3CODE_TERMINAL_SHELL
    exec "${SHELL:-/bin/zsh}" -lic "$script"

    """#
}
