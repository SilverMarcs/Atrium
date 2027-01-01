import Foundation

/// `agy acp`, Antigravity's Agent Client Protocol server, with the language
/// server it starts, which its log names the port of.
@MainActor
final class AntigravityConnection: ACPConnection {
    private var log: URL?
    private var languageServerPort: Int?

    /// Where the server runs, which no chat uses.
    static let folder = HostStorage.directory.appending(path: "Antigravity", directoryHint: .isDirectory)

    init() {
        super.init(agent: AgentProvider.antigravity.name, command: AgentProvider.antigravity.command, folder: Self.folder)
    }

    override func arguments() -> [String] {
        // Its log names the port of its language server, and goes with it.
        let log = Self.folder.appending(path: "acp-\(UUID().uuidString).log")
        self.log = log
        languageServerPort = nil
        return ["acp", "--log-file", log.filePath]
    }

    /// A successful session RPC has started the language server and restored
    /// sign-in. Remember its port so HTTP calls need no further listing.
    override func answered(_ method: String) {
        if languageServerPort == nil, method.hasPrefix("session/") {
            languageServerPort = loggedLanguageServerPort
        }
    }

    override func ended() {
        if let log { try? FileManager.default.removeItem(at: log) }
        log = nil
        languageServerPort = nil
    }

    // MARK: - Language server

    /// Calls the server's own language server, the local API Antigravity's
    /// terminal app uses for what ACP lacks, such as forking, rewinding,
    /// renaming and deleting conversations. It shares the saved conversations
    /// ACP sessions read, and answers protobuf messages as JSON.
    func languageServer(_ method: String, _ body: [String: Any], timeout: TimeInterval = 60) async throws -> Data {
        try await start()
        try Task.checkCancellation()
        let port: Int
        if let known = languageServerPort {
            port = known
        } else {
            // `initialize` only negotiates ACP. The first session RPC starts
            // the language server and restores sign-in. Listing is read-only.
            _ = try await request("session/list", [:], timeout: .seconds(timeout))
            port = try await readLanguageServerPort()
            languageServerPort = port
        }
        guard let url = URL(string: "http://127.0.0.1:\(port)/exa.language_server_pb.LanguageServerService/\(method)") else {
            throw IntegrationError(message: "Antigravity's language server has no address.")
        }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("1", forHTTPHeaderField: "Connect-Protocol-Version")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await Self.session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            let reply = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            let message = (reply?["message"] as? String).map { $0.replacing(#/\s\(error ID: [0-9a-f]+\)/#, with: "") }
            let isUnauthenticated = (response as? HTTPURLResponse)?.statusCode == 401 || reply?["code"] as? String == "unauthenticated"
            throw ACPError(code: isUnauthenticated ? 401 : nil, message: message ?? "Antigravity refused \(method).")
        }
        return data
    }

    /// A language server call's reply, read as JSON.
    func languageServerReply(_ method: String, _ body: [String: Any], timeout: TimeInterval = 60) async throws -> [String: Any] {
        (try JSONSerialization.jsonObject(with: try await languageServer(method, body, timeout: timeout)) as? [String: Any]) ?? [:]
    }

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.connectionProxyDictionary = [:]
        return URLSession(configuration: configuration)
    }()

    /// The port the server's log says its language server listens on for plain HTTP.
    private var loggedLanguageServerPort: Int? {
        guard let log, let text = try? String(contentsOf: log, encoding: .utf8),
              let match = text.firstMatch(of: /listening on random port at (\d+) for HTTP\n/) else { return nil }
        return Int(match.1)
    }

    private func readLanguageServerPort() async throws -> Int {
        for _ in 0..<50 {
            if let port = loggedLanguageServerPort { return port }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw IntegrationError(message: "Antigravity's language server didn't start. Update agy and try again.")
    }
}

extension AntigravityConnection {
    /// What the server offers a session, its models, modes and the sign-in's
    /// plan, from resuming the newest saved conversation that `open` doesn't
    /// name, which changes nothing in it. Antigravity saves every session it
    /// starts, even one never prompted, so one is started only when there's none.
    func setup(avoiding open: Set<String> = []) async throws -> [String: Any] {
        let saved = try await request("session/list", [:])["sessions"] as? [[String: Any]] ?? []
        for row in saved.prefix(3) {
            guard let id = row["sessionId"] as? String, !open.contains(id), let cwd = row["cwd"] as? String,
                  let reply = try? await request("session/resume", ["sessionId": id, "cwd": cwd, "mcpServers": []]) else { continue }
            _ = try? await request("session/close", ["sessionId": id], timeout: .seconds(10))
            return reply
        }
        let reply = try await request("session/new", ["cwd": Self.folder.filePath, "mcpServers": []])
        if let id = reply["sessionId"] as? String {
            _ = try? await request("session/close", ["sessionId": id], timeout: .seconds(10))
        }
        return reply
    }
}
