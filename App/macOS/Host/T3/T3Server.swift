import CryptoKit
import Darwin
import Foundation

struct T3Connection: Sendable {
    let origin: URL
    let environmentId: String
    let version: String
    let token: String
}

/// Owns one local client session. A server started outside Diffs survives disconnects and shutdown.
@MainActor
final class T3Server {
    private let home: URL
    private let environment: [String: String]
    private let bundle: Bundle
    private var startup: Task<T3Connection, Error>?
    private var shutdown: Task<Void, Never>?
    private var child: Process?
    private var executable: URL?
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

    func start(status: @escaping @MainActor (String) -> Void) async throws -> T3Connection {
        guard shutdown == nil else { throw CancellationError() }
        let task = startup ?? Task { try await connect(status: status) }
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
            guard let child, child.isRunning else { return }
            child.terminate()
            for _ in 0..<80 where child.isRunning { try? await Task.sleep(for: .milliseconds(100)) }
            if child.isRunning { kill(child.processIdentifier, SIGKILL) }
        }
        shutdown = task
        await task.value
    }

    private struct Record: Decodable {
        let origin: URL
        let serverVersion: String
        let pid: Int32
        let port: UInt16
    }

    private func running() -> Record? {
        let file = home.appending(path: "userdata/server-runtime.json")
        guard let data = try? Data(contentsOf: file),
              let record = try? JSONDecoder().decode(Record.self, from: data),
              record.origin.absoluteString == "http://127.0.0.1:\(record.port)",
              record.pid > 0, kill(record.pid, 0) == 0,
              child == nil || child?.processIdentifier == record.pid else { return nil }
        return record
    }

    // T3 rejects port 0. Concurrent launches with separate data directories can
    // both choose its default port before either has bound it.
    private func availablePort() throws -> UInt16 {
        let socket = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard socket >= 0 else { throw Failure("Could not open a local socket for T3 Code.") }
        defer { close(socket) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = INADDR_LOOPBACK.bigEndian
        var size = socklen_t(address.sin_len)
        let bound = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(socket, $0, size) == 0 && getsockname(socket, $0, &size) == 0
            }
        }
        guard bound else { throw Failure("Could not select a local port for T3 Code.") }
        return UInt16(bigEndian: address.sin_port)
    }

    private func connect(status: @MainActor (String) -> Void) async throws -> T3Connection {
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
        executable = cli
        try Task.checkCancellation()
        status("Connecting to T3 Code…")
        if running() == nil {
            let server = Process()
            server.executableURL = cli
            server.environment = environment
            server.currentDirectoryURL = home
            server.arguments = ["serve", "--host", "127.0.0.1", "--port", String(try availablePort()), "--base-dir", home.path]
            server.standardInput = FileHandle.nullDevice
            server.standardOutput = FileHandle.nullDevice
            server.standardError = FileHandle.nullDevice
            try server.run()
            child = server
            for _ in 0..<300 {
                if !server.isRunning || running() != nil { break }
                try await Task.sleep(for: .milliseconds(100))
            }
        }
        guard let record = running() else {
            throw Failure("T3 Code could not start. Check its logs in \(home.path)/userdata/logs.")
        }
        guard record.serverVersion == release.version else {
            throw Failure("Diffs needs T3 Code \(release.version). This server is running \(record.serverVersion).")
        }
        let id = try String(contentsOf: home.appending(path: "userdata/environment-id"), encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        struct Session: Decodable { let token, sessionId: String }
        let session: Session = try await command([
            "auth", "session", "issue", "--label", "Diffs", "--ttl", "1d", "--scope", "settings:write",
        ] + Self.scopes)
        sessionID = session.sessionId
        try Task.checkCancellation()
        return T3Connection(origin: record.origin, environmentId: id, version: record.serverVersion, token: session.token)
    }

    private func command<T: Decodable>(_ args: [String]) async throws -> T {
        guard let executable, shutdown == nil else { throw CancellationError() }
        let data = try await Self.run(executable, args + ["--base-dir", home.path, "--json"], environment)
        return try JSONDecoder().decode(T.self, from: data)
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

    /// Each device exchanges a fresh bootstrap grant. The local session stays on this Mac.
    func pairCompanion(name: String) async throws -> (token: String, id: String) {
        guard let origin = try await startup?.value.origin, shutdown == nil else { throw CancellationError() }
        struct Grant: Decodable { let credential: String }
        let grant: Grant = try await command(["auth", "pairing", "create", "--ttl", "60s"] + Self.scopes)
        var form = URLComponents()
        form.queryItems = [
            URLQueryItem(name: "grant_type", value: "urn:ietf:params:oauth:grant-type:token-exchange"),
            URLQueryItem(name: "subject_token", value: grant.credential),
            URLQueryItem(name: "subject_token_type", value: "urn:t3:params:oauth:token-type:environment-bootstrap"),
            URLQueryItem(name: "requested_token_type", value: "urn:ietf:params:oauth:token-type:access_token"),
            URLQueryItem(name: "client_label", value: "Diffs " + name.prefix(48)),
        ]
        var exchange = URLRequest(url: origin.appending(path: "oauth/token"), timeoutInterval: 10)
        exchange.httpMethod = "POST"
        exchange.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        exchange.httpBody = form.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B").data(using: .utf8)
        struct Token: Decodable { let access_token: String }
        let token: Token = try await paired(exchange)
        var request = URLRequest(url: origin.appending(path: "api/auth/session"), timeoutInterval: 10)
        request.setValue("Bearer " + token.access_token, forHTTPHeaderField: "Authorization")
        struct Session: Decodable { let authenticated: Bool; let sessionId: String? }
        let session: Session = try await paired(request)
        guard session.authenticated, let id = session.sessionId else { throw Failure("T3 pairing expired.") }
        return (token.access_token, id)
    }

    private func paired<T: Decodable>(_ request: URLRequest) async throws -> T {
        let (data, response) = try await Self.loopback.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw Failure("T3 refused the pairing request.")
        }
        return try JSONDecoder().decode(T.self, from: data)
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
        _ executable: URL, _ args: [String], _ environment: [String: String], timeout: Int = 30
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
                    process.standardError = FileHandle.nullDevice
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
