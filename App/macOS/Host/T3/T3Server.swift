import CryptoKit
import Darwin
import Foundation

struct T3Connection: Sendable {
    let origin: URL
    let environmentId: String
    let version: String
    let token: String
}

/// A scoped client of the per-user T3 service. Only the login session belongs to Diffs.
@MainActor
final class T3Server {
    private(set) var home: URL
    private(set) var environment: [String: String]
    private let bundle: Bundle
    private var startup: Task<T3Connection, Error>?
    private var shutdown: Task<Void, Never>?
    private(set) var executable: URL?
    private var sessionID: String?

    private static let scopes = [
        "orchestration:read", "orchestration:operate", "preview:operate",
        "terminal:read", "terminal:operate", "filesystem:read", "filesystem:write", "source-control:write",
    ].flatMap { ["--scope", $0] }

    static let loopback: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 30
        return URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
    }()

    init(home: URL, environment: [String: String], bundle: Bundle = .main) {
        self.home = home
        self.bundle = bundle
        var env = environment
        env["T3CODE_HOME"] = home.path
        env["T3CODE_TELEMETRY_ENABLED"] = "false"
        self.environment = env
    }

    func start(upgrade: Bool = false, status: @escaping @MainActor (String) -> Void) async throws -> T3Connection {
        guard shutdown == nil else { throw CancellationError() }
        let task = startup ?? Task { try await connect(upgrade: upgrade, status: status) }
        startup = task
        do {
            return try await withTaskCancellationHandler {
                try await task.value
            } onCancel: {
                task.cancel()
            }
        } catch {
            await stop()
            throw error
        }
    }

    func stop() async {
        if let shutdown { return await shutdown.value }
        startup?.cancel()
        let task = Task {
            // Let an in-flight session issue finish so it can be revoked.
            _ = try? await startup?.value
            if let sessionID { try? await revoke(sessionID) }
        }
        shutdown = task
        await task.value
    }

    private struct Record: Decodable {
        let origin: URL
        let serverVersion: String
        let serviceManaged: Bool?
        let pid: Int32
        let port: UInt16
    }

    private func running() -> Record? {
        let file = home.appending(path: "userdata/server-runtime.json")
        guard let data = try? Data(contentsOf: file),
              let record = try? JSONDecoder().decode(Record.self, from: data),
              record.origin.absoluteString == "http://127.0.0.1:\(record.port)",
              record.pid > 0, kill(record.pid, 0) == 0 else { return nil }
        return record
    }

    struct UpgradeAvailable: LocalizedError {
        let version: String
        var errorDescription: String? {
            "This version of Diffs needs T3 \(version). Finish terminal work before updating. T3 will restart and disconnect paired devices briefly."
        }
    }

    // Use the running server's protocol to check work, even when our client
    // cannot connect. Unknown states or a failed read must prevent a restart.
    struct Shell: Decodable {
        struct Thread: Decodable {
            let status: String
            let activeRunId: String?
            let runningSubagentCount: Int?
            let pendingBackgroundTasks: [BackgroundTask]?
            struct BackgroundTask: Decodable {}
            var idle: Bool {
                ["idle", "completed", "interrupted", "failed", "cancelled", "rolled_back"].contains(status)
                    && activeRunId == nil && (runningSubagentCount ?? 0) == 0 && pendingBackgroundTasks?.isEmpty != false
            }
        }
        let threads, archivedThreads: [Thread]
        var idle: Bool { threads.allSatisfy(\.idle) && archivedThreads.allSatisfy(\.idle) }
    }

    private func checkIdle(_ connection: T3Connection, protocolVersion: Int) async throws {
        var request = URLRequest(url: connection.origin.appending(path: "api/orchestration/shell"))
        request.setValue("Bearer " + connection.token, forHTTPHeaderField: "Authorization")
        request.setValue(String(protocolVersion), forHTTPHeaderField: "x-t3-orchestration-protocol")
        let (data, response) = try await Self.loopback.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let shell = try? JSONDecoder().decode(Shell.self, from: data) else {
            throw Failure("Could not check T3 activity. The service was left running.")
        }
        guard shell.idle else {
            throw Failure("T3 is still working. Try again after all active and queued turns finish.")
        }
        try Task.checkCancellation()
    }

    private struct Setup: Decodable {
        struct Service: Decodable {
            let installed: Bool
            let otherBaseDir: String?
        }
        let service: Service
    }

    func checkConnectSetup() async throws {
        guard running()?.serviceManaged == true else {
            throw Failure("Enable Connect in the T3 installation running this environment.")
        }
        guard let connection = try await startup?.value else { throw CancellationError() }
        try await checkIdle(connection, protocolVersion: t3OrchestrationProtocol)
    }

    func restartForConnect() async throws {
        guard let executable, let pid = running()?.pid else { throw CancellationError() }
        try await checkConnectSetup()
        guard running()?.pid == pid else { throw CancellationError() }
        _ = try await Self.run(executable, ["service", "restart", "--base-dir", home.path], environment, timeout: 120)
        try await waitForService(replacing: pid)
    }

    private func waitForService(replacing pid: Int32? = nil) async throws {
        for _ in 0..<300 {
            if let record = running(), record.pid != pid { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw Failure("T3 did not start. Check the service logs in \(home.path)/userdata/logs.")
    }

    func prepareCLI(status: @MainActor (String) -> Void) async throws -> (url: URL, version: String) {
        guard let manifest = bundle.url(forResource: "T3Release", withExtension: "json") else {
            throw Failure("The T3 release manifest is missing from this build.")
        }
        let release = try JSONDecoder().decode(Release.self, from: Data(contentsOf: manifest))
        let folder = home.appending(path: "runtime/\(release.version)")
        let cli = folder.appending(path: "t3")
        if !FileManager.default.isExecutableFile(atPath: cli.path) {
            status("Downloading T3 Code \(release.version)…")
            try await release.install(in: folder)
        }
        return (cli, release.version)
    }

    private func connect(upgrade: Bool, status: @MainActor (String) -> Void) async throws -> T3Connection {
        let (cli, version) = try await prepareCLI(status: status)
        executable = cli
        try Task.checkCancellation()
        status("Connecting to T3 Code…")
        // T3 has one launch agent per user. Never reconcile a live server:
        // even an install can restart it when the CLI version changes.
        let originalHome = home
        if running() == nil {
            let setup: Setup = try await command(["status"])
            if let other = setup.service.otherBaseDir {
                guard !FileManager.default.fileExists(atPath: home.appending(path: "userdata/environment-id").path) else {
                    throw Failure("T3 already serves \(other). Your separate Diffs data remains at \(home.path). Choose which home to serve in T3 before continuing.")
                }
                home = URL(filePath: other, directoryHint: .isDirectory)
                environment["T3CODE_HOME"] = other
            } else if !setup.service.installed && running() == nil {
                status("Installing the T3 background service…")
                _ = try await Self.run(cli, ["service", "install", "--base-dir", home.path], environment, timeout: 120)
            }
            try await waitForService()
        }
        guard let record = running() else {
            throw Failure("T3 Code could not start. Check its logs in \(home.path)/userdata/logs.")
        }
        let id = try String(contentsOf: home.appending(path: "userdata/environment-id"), encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        struct Session: Decodable { let token, sessionId: String }
        let session: Session = try await command([
            "auth", "session", "issue", "--label", "Diffs", "--ttl", "1d", "--scope", "settings:write", "--scope", "access:read", "--scope", "access:write", "--scope", "relay:read",
        ] + Self.scopes)
        sessionID = session.sessionId
        try Task.checkCancellation()
        let connection = T3Connection(origin: record.origin, environmentId: id, version: record.serverVersion, token: session.token)
        guard record.serverVersion != version else { return connection }

        struct Descriptor: Decodable { let environmentId: String; let orchestrationProtocolVersion: Int }
        let (data, _) = try await Self.loopback.data(from: record.origin.appending(path: ".well-known/t3/environment"))
        let descriptor = try JSONDecoder().decode(Descriptor.self, from: data)
        guard descriptor.environmentId == id else { throw Failure("T3 environment changed. Reconnect to continue.") }
        let current = descriptor.orchestrationProtocolVersion
        guard current != t3OrchestrationProtocol else { return connection }
        guard record.serviceManaged == true, home == originalHome,
              version.compare(record.serverVersion, options: .numeric) == .orderedDescending else {
            throw Failure("This T3 installation runs \(record.serverVersion). Connect with a compatible Diffs release or update T3 separately when work finishes.")
        }
        try await checkIdle(connection, protocolVersion: current)
        guard upgrade else { throw UpgradeAvailable(version: version) }
        try await revoke(session.sessionId)
        sessionID = nil
        try Task.checkCancellation()
        guard running()?.pid == record.pid else { throw Failure("T3 changed. Reconnect to continue.") }
        status("Updating T3 Code…")
        _ = try await Self.run(cli, ["service", "install", "--base-dir", home.path], environment, timeout: 120)
        try await waitForService(replacing: record.pid)
        return try await connect(upgrade: false, status: status)
    }

    func command<T: Decodable>(_ args: [String]) async throws -> T {
        guard let executable, shutdown == nil else { throw CancellationError() }
        // T3 can log warnings about other executables on PATH to stdout before its JSON.
        let data = try await Self.run(executable, args + ["--base-dir", home.path, "--json", "--log-level", "error"], environment)
        return try JSONDecoder().decode(T.self, from: data)
    }

    struct Device: Decodable, Identifiable {
        struct Client: Decodable {
            let label: String?
            let deviceType: String?
        }
        let sessionId: String
        let client: Client?
        let expiresAt: String
        var id: String { sessionId }
        var label: String { client?.label ?? "" }
        var current: Bool {
            guard label.hasPrefix("Diffs ") else { return false }
            let format = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
            let expiry = (try? Date(expiresAt, strategy: format)) ?? (try? Date(expiresAt, strategy: .iso8601))
            return (expiry ?? .distantPast) > Date.now
        }
    }

    func devices() async throws -> [Device] {
        let list: [Device] = try await command(["auth", "session", "list"])
        return list.filter(\.current)
    }

    func revoke(_ id: String) async throws {
        guard let executable else { throw CancellationError() }
        _ = try await Self.run(executable, ["auth", "session", "revoke", id, "--base-dir", home.path], environment, timeout: 5)
    }

    func pair() async throws -> URL {
        guard let origin = try await startup?.value.origin else { throw CancellationError() }
        struct Link: Decodable { let pairUrl: URL }
        let link: Link = try await command(["auth", "pairing", "create", "--ttl", "60s", "--base-url", origin.absoluteString])
        let url = link.pairUrl
        guard url.scheme == origin.scheme, url.host == origin.host, url.port == origin.port,
              url.user == nil, url.password == nil else { throw Failure("Invalid T3 pairing link.") }
        return url
    }

    func pairingCode(for endpoint: URL) async throws -> String {
        struct Grant: Decodable { let credential: String }
        let grant: Grant = try await command(["auth", "pairing", "create", "--ttl", "5m",
                                              "--base-url", endpoint.absoluteString] + Self.scopes)
        return grant.credential
    }

    func tunnel() async throws -> (url: URL, status: String)? {
        guard let local = try await startup?.value, shutdown == nil else { return nil }
        var request = URLRequest(url: local.origin.appending(path: "api/connect/link-state"))
        request.setValue("Bearer " + local.token, forHTTPHeaderField: "Authorization")
        struct Link: Decodable {
            let linked: Bool
            let linkRevoked: Bool?
            let tunnelHostname: String?
            struct Reachability: Decodable {
                let status: String
                let reason: String?
            }
            let reachability: Reachability?
        }
        let (data, response) = try await Self.loopback.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        let state = try JSONDecoder().decode(Link.self, from: data)
        guard state.linked, state.linkRevoked != true, let host = state.tunnelHostname,
              host.hasSuffix(".t3coderelay.com"), let url = URL(string: "https://" + host),
              url.host == host else { return nil }
        let status = state.reachability?.status == "reachable"
            ? "Connected" : (state.reachability?.reason ?? "Waiting for T3 to verify the address…")
        return (url, status)
    }

    func unlink() async throws -> String? {
        guard let executable else { throw CancellationError() }
        let response = try await Self.run(executable, ["connect", "unlink", "--base-dir", home.path],
                                          environment, includeWarnings: true)
        let output = String(decoding: response, as: UTF8.self)
        if output.contains("could not stop its tunnel") || output.contains("may still be running") {
            throw Failure("T3 couldn’t stop the running tunnel. Restart the Mac server and check T3 Connect.")
        }
        if output.contains("Could not revoke") || output.contains("was not revoked") {
            return "The local tunnel stopped. Remove this Mac from T3 Connect in your T3 account to finish unlinking."
        }
        return nil
    }

    private nonisolated struct Release: Decodable, Sendable {
        let version, darwinArm64SHA256: String

        @concurrent func install(in folder: URL) async throws {
            #if arch(arm64)
            let path = "pingdotgg/t3code/releases/download/v\(version)/t3-\(version)-darwin-arm64.tar.gz"
            let url = URL(string: "https://github.com/" + path)!
            let (archive, response) = try await URLSession.shared.download(for: URLRequest(url: url, timeoutInterval: 300))
            let files = FileManager.default
            defer { try? files.removeItem(at: archive) }
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw Failure("Could not download T3 Code.") }
            let hash = SHA256.hash(data: try Data(contentsOf: archive, options: .mappedIfSafe))
            guard hash.map({ String(format: "%02x", $0) }).joined() == darwinArm64SHA256 else {
                throw Failure("T3 Code download checksum mismatch.")
            }
            try Task.checkCancellation()
            let staging = folder.deletingLastPathComponent().appending(path: UUID().uuidString)
            try files.createDirectory(at: staging, withIntermediateDirectories: true)
            defer { try? files.removeItem(at: staging) }
            _ = try await run(URL(filePath: "/usr/bin/tar"), [
                "-xzf", archive.path, "--strip-components=1", "-C", staging.path,
            ], [:], timeout: 120)
            try files.moveItem(at: staging, to: folder)
            #else
            throw Failure("T3 Code requires an Apple silicon Mac.")
            #endif
        }
    }

    private nonisolated struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    /// Drain CLI output off the main actor. Never include credentials or pairing URLs in errors.
    private nonisolated static func run(
        _ executable: URL, _ args: [String], _ environment: [String: String], timeout: Int = 30, includeWarnings: Bool = false
    ) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let process = Process()
                    let pipe = Pipe()
                    process.executableURL = executable
                    process.arguments = args
                    process.environment = environment
                    process.standardInput = FileHandle.nullDevice
                    process.standardOutput = pipe
                    process.standardError = includeWarnings ? pipe : FileHandle.nullDevice
                    try process.run()
                    let deadline = DispatchWorkItem {
                        if process.isRunning { kill(process.processIdentifier, SIGKILL) }
                    }
                    DispatchQueue.global().asyncAfter(deadline: .now() + .seconds(timeout), execute: deadline)
                    defer { deadline.cancel() }
                    let data = try pipe.fileHandleForReading.readToEnd()
                    process.waitUntilExit()
                    guard process.terminationStatus == 0 else {
                        throw Failure("Couldn’t run \(executable.lastPathComponent) \(args.prefix(2).joined(separator: " ")).")
                    }
                    continuation.resume(returning: data ?? Data())
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private nonisolated final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
            completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
}
