import Foundation

/// The local T3 client has a scoped bearer and the host-only services below.
@MainActor
final class T3LocalClient {
    let server: T3Server
    private let bundle: Bundle
    private var web: T3WebClient?

    init(home: URL, environment: [String: String], bundle: Bundle = .main) {
        self.bundle = bundle
        server = T3Server(home: home, environment: environment, bundle: bundle)
    }

    func start(upgrade: Bool = false, status: @escaping @MainActor (String) -> Void, output: @escaping @MainActor (String) -> Void,
               failed: @escaping @MainActor (String) -> Void) async throws {
        let connection = try await server.start(upgrade: upgrade, status: status)
        try Task.checkCancellation()
        let files = HostFiles(home: server.home)
        try await files.installRunner()
        web = try T3WebClient(bundle: bundle, origin: connection.origin, environmentID: connection.environmentId,
            options: ["version": connection.version, "bearer": connection.token,
                      "label": "Diffs", "deviceType": "desktop"],
            service: { _, _ in throw CocoaError(.featureUnsupported) },
            output: output, failed: failed)
    }

    func send(_ json: String) { web?.send(json) }

    func stop() async {
        web?.stop()
        web = nil
        await server.stop()
    }
}

/// Install the script T3 uses to run project commands.
private actor HostFiles {
    let home: URL

    init(home: URL) {
        self.home = home
    }

    // T3 advertises its configuration directory to every connected client.
    func installRunner() throws {
        try write(Self.runner, to: home.appending(path: "userdata/diffs-run-command"), mode: 0o700)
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
