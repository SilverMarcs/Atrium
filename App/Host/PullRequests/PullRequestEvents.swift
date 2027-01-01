import Foundation

/// One GitHub Event Stream per PR. Let gh authenticate both requests so the
/// host never has to handle a token. Older gh versions also support 'api'.
@MainActor
enum PullRequestEvents {
    enum Failure: Error { case unavailable }

    private static let events = ["state.changed", "head.changed", "review.submitted", "merge_conflict", "check_suite.status.changed"]

    /// Repeating the same subscription request reconnects to the existing
    /// subscription, or creates a new one after its 24-hour expiry.
    static func listen(to url: URL, connected: () -> Void, changed: () -> Void) async throws {
        let arguments = ["api", "--include", "-X", "POST", "/event-subscriptions", "-f", "resource_url=\(url.absoluteString)"]
            + events.flatMap { ["-f", "event_types[]=com.github.pull_request.\($0).v1"] }
        let response = try await IntegrationProcess.run("gh", arguments: arguments, acceptedExitCodes: [0, 1])
        let status = String(decoding: response.prefix(while: { $0 != 10 }), as: UTF8.self)
        if status.contains(" 403 ") || status.contains(" 422 ") { throw Failure.unavailable }
        guard let body = response.firstIndex(of: UInt8(ascii: "{")) else { throw CocoaError(.coderValueNotFound) }
        let subscription = try JSONDecoder().decode(Subscription.self, from: response[body...])
        let path = "/event-subscriptions/\(subscription.id)"
        defer {
            // A 200 means the subscription was already in use by another listener.
            if status.contains(" 201 ") {
                Task { _ = try? await IntegrationProcess.run("gh", arguments: ["api", "-X", "DELETE", path]) }
            }
        }
        try Task.checkCancellation()
        let process = IntegrationProcess.make("gh", arguments: ["api", "--include", "-H", "Accept: text/event-stream", path + "/events"])
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        try await withTaskCancellationHandler {
            var deadline = timeout(process)
            defer {
                deadline.cancel()
                if process.isRunning { process.terminate() }
            }
            for await data in output.fileHandleForReading.lines {
                let line = String(decoding: data, as: UTF8.self)
                try Task.checkCancellation()
                deadline.cancel()
                deadline = timeout(process)
                if line.hasPrefix("HTTP/"), line.contains(" 403 ") { throw Failure.unavailable }
                if line.lowercased().hasPrefix("content-type: text/event-stream") {
                    // GitHub has no replay. Catch up once the stream is open.
                    connected()
                } else if line.hasPrefix("event:"), line.contains("com.github.pull_request.") {
                    changed()
                }
            }
        } onCancel: {
            if process.isRunning { process.terminate() }
        }
    }

    private struct Subscription: Decodable { let id: String }

    /// GitHub sends a heartbeat at least every 15 seconds, even on quiet PRs.
    private static func timeout(_ process: Process) -> Task<Void, Never> {
        Task {
            try? await Task.sleep(for: .seconds(60))
            if !Task.isCancelled, process.isRunning { process.terminate() }
        }
    }
}
