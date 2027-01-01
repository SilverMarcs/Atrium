import AppKit
import Foundation
import OSLog

/// An agent's Agent Client Protocol server, run as Diffs’ child: JSON-RPC, one
/// message per line, over its standard input and output. One process serves
/// every session, and it goes when Diffs does, as its input closes. It also
/// rests: unused for a while, it's stopped to free its memory, and starts
/// again when it's next needed. An agent's connection adds what its server
/// needs beyond ACP by overriding `arguments()`, `answered(_:)` and `ended()`.
@MainActor
class ACPConnection {
    /// The agent's name, as messages show it.
    let agent: String
    /// The command that runs the agent's CLI.
    let command: String
    /// Where the server runs. It reports this folder for sessions that never
    /// said where theirs run, so it's one of Diffs’ own, which no chat uses.
    let folder: URL

    /// The agent's notifications, such as `session/update`.
    var onNotification: ((_ method: String, _ params: [String: Any]) -> Void)?
    /// The agent's requests of Diffs, each answered once with `respond`.
    var onRequest: ((_ request: ACPRequest) -> Void)?
    /// The process ended, with every request it hadn't answered.
    var onClose: (() -> Void)?
    /// Whether nothing the server runs, such as a turn or a background command, would end with it.
    var canRest: (() async -> Bool)?
    private(set) var isRunning = false
    /// The last `initialize` reply.
    private(set) var initializeResult: [String: Any] = [:]
    /// When the server was stopped for going unused, until it starts again.
    private(set) var restingSince: Date?
    private var lastUsed = ContinuousClock.now
    private var resting: Task<Void, Never>?
    private static let restDelay = Duration.seconds(5 * 60)

    private var process: Process?
    var serverPID: pid_t? { isRunning ? process?.processIdentifier : nil }
    private var input: FileHandle?
    private var starting: Task<Void, Error>?
    private var reading: Task<Void, Never>?
    private var nextID = 0
    private var pending: [Int: CheckedContinuation<Reply, Error>] = [:]

    /// Replies stay on the main actor, including across continuation delivery.
    @MainActor
    private final class Reply {
        let result: [String: Any]
        init(_ result: [String: Any]) { self.result = result }
    }

    init(agent: String, command: String, folder: URL) {
        self.agent = agent
        self.command = command
        self.folder = folder
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.stop() }
        }
    }

    /// The arguments that run the server, asked each time it starts.
    func arguments() -> [String] { ["acp"] }

    /// A request the server answered, for what the answer tells beyond its result.
    func answered(_ method: String) {}

    /// The server ended, for what went with it.
    func ended() {}

    /// Starts the server and introduces Diffs, unless it's running.
    func start() async throws {
        try Task.checkCancellation()
        lastUsed = .now
        if let starting { return try await starting.value }
        if isRunning { return }
        let task = Task { try await launch() }
        starting = task
        defer { starting = nil }
        try await task.value
    }

    private func launch() async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let process = IntegrationProcess.make(command, arguments: arguments(), directory: folder.filePath)
        let input = Pipe()
        // A write after the server quits fails rather than raising SIGPIPE.
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        let output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { [weak self] process in
            Task { @MainActor [weak self] in self?.ended(process) }
        }
        try process.run()
        self.process = process
        self.input = input.fileHandleForWriting
        isRunning = true
        restingSince = nil
        let lines = output.fileHandleForReading.lines
        reading = Task.detached { [weak self] in
            for await line in lines {
                await self?.receive(line)
            }
        }
        do {
            initializeResult = try await request("initialize", [
                "protocolVersion": 1,
                "clientCapabilities": ["elicitation": ["form": [String: Any]()]],
                "clientInfo": ["name": "Diffs", "version": Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1"],
            ], timeout: .seconds(30))
        } catch {
            stop()
            throw error
        }
        restWhenUnused()
    }

    private func restWhenUnused() {
        resting = Task { [weak self] in
            while let self, !Task.isCancelled {
                let used = lastUsed
                try? await Task.sleep(until: used + Self.restDelay)
                guard !Task.isCancelled else { return }
                guard lastUsed == used else { continue }
                // Used again while this was checked, it stays.
                guard pending.isEmpty, await canRest?() == true, lastUsed == used, pending.isEmpty, !Task.isCancelled else {
                    if lastUsed == used { lastUsed = .now }
                    continue
                }
                restingSince = .now
                end()
                return
            }
        }
    }

    /// Sends a request and returns its result, or throws the error the agent
    /// answered with. A turn's prompt has no timeout: it lasts the turn.
    @discardableResult
    func request(_ method: String, _ params: [String: Any], timeout: Duration? = .seconds(60)) async throws -> [String: Any] {
        guard let input, isRunning else { throw IntegrationError(message: "\(agent) isn’t running.") }
        lastUsed = .now
        nextID += 1
        let id = nextID
        let line = try Self.line(["jsonrpc": "2.0", "id": id, "method": method, "params": params])
        let agent = agent
        let deadline = timeout.map { timeout in
            Task { [weak self] in
                try await Task.sleep(for: timeout)
                self?.finish(id, with: .failure(IntegrationError(message: "\(agent) didn’t answer in time.")))
            }
        }
        defer { deadline?.cancel() }
        let reply: Reply = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                pending[id] = continuation
                do {
                    try input.write(contentsOf: line)
                } catch {
                    finish(id, with: .failure(error))
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.finish(id, with: .failure(CancellationError())) }
        }
        answered(method)
        return reply.result
    }

    func notify(_ method: String, _ params: [String: Any]) {
        guard let line = try? Self.line(["jsonrpc": "2.0", "method": method, "params": params]) else { return }
        try? input?.write(contentsOf: line)
    }

    /// Answers one of the agent's requests.
    func respond(to request: ACPRequest, with result: [String: Any]) {
        reply(to: request, ["result": result])
    }

    /// Answers a request Diffs doesn't take, such as reading a file for the agent.
    func refuse(_ request: ACPRequest) {
        reply(to: request, ["error": ["code": -32601, "message": "Diffs doesn’t handle \(request.method)."]])
    }

    private func reply(to request: ACPRequest, _ body: [String: Any]) {
        guard let id = try? JSONSerialization.jsonObject(with: request.id, options: .fragmentsAllowed) else { return }
        var message = body
        message["jsonrpc"] = "2.0"
        message["id"] = id
        guard let line = try? Self.line(message) else { return }
        try? input?.write(contentsOf: line)
    }

    /// Ends the server, which drops every session it has open.
    func stop() {
        restingSince = nil
        end()
    }

    private func end() {
        guard let process else { return }
        try? input?.close()
        if process.isRunning { process.terminate() }
        ended(process)
    }

    private func ended(_ ended: Process) {
        guard process === ended else { return }
        process = nil
        input = nil
        isRunning = false
        initializeResult = [:]
        resting?.cancel()
        resting = nil
        reading?.cancel()
        reading = nil
        self.ended()
        let waiting = pending
        pending.removeAll()
        for continuation in waiting.values {
            continuation.resume(throwing: IntegrationError(message: "\(agent) stopped. Check that \(command) is installed and signed in."))
        }
        onClose?()
    }

    private func finish(_ id: Int, with result: Result<[String: Any], Error>) {
        lastUsed = .now
        pending.removeValue(forKey: id)?.resume(with: result.map(Reply.init))
    }

    private func receive(_ data: Data) {
        guard let message = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return }
        lastUsed = .now
        let method = message["method"] as? String
        if let method, let id = message["id"] {
            guard let encoded = try? JSONSerialization.data(withJSONObject: id, options: .fragmentsAllowed) else { return }
            onRequest?(ACPRequest(id: encoded, method: method, params: message["params"] as? [String: Any] ?? [:]))
        } else if let method {
            onNotification?(method, message["params"] as? [String: Any] ?? [:])
        } else if let id = message["id"] as? Int {
            if let error = message["error"] as? [String: Any] {
                let text = error["message"] as? String ?? "\(agent) refused the request."
                Logger(subsystem: "Diffs", category: agent).error("Request \(id) failed: \(text, privacy: .public)")
                finish(id, with: .failure(ACPError(code: error["code"] as? Int, message: text)))
            } else {
                finish(id, with: .success(message["result"] as? [String: Any] ?? [:]))
            }
        }
    }

    private static func line(_ message: [String: Any]) throws -> Data {
        var data = try JSONSerialization.data(withJSONObject: message)
        data.append(10)
        return data
    }
}

/// A request the agent made of Diffs, kept until it's answered.
struct ACPRequest {
    /// The JSON-RPC ID, as the agent sent it: a string or a number.
    let id: Data
    let method: String
    let params: [String: Any]
}

struct ACPError: LocalizedError {
    let code: Int?
    let message: String
    var errorDescription: String? { message }
    var isAuthenticationRequired: Bool {
        code == 401 || message.localizedStandardContains("authentication required")
            || message.localizedStandardContains("not logged in")
    }
}
