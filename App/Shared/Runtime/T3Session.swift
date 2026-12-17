import Foundation

/// Correlate native actions and replies for one WebKit lifetime. Hold requests
/// until T3 supplies the initial snapshot, keeping only the latest activity.
@MainActor
final class T3Session {
    private let input: AsyncStream<String>.Continuation
    private var reader: Task<Void, Never>?
    private var timer: Task<Void, Never>?
    private var ready = false
    private var waiting: [UUID: CheckedContinuation<HostReply, any Error>] = [:]
    private var queued = [String]()
    private var activity: String?
    private let send: (String) -> Void
    private let update: (T3Update) -> Void
    private var failed: ((String) -> Void)?

    init(send: @escaping (String) -> Void, update: @escaping (T3Update) -> Void, failed: @escaping (String) -> Void) {
        self.send = send
        self.update = update
        self.failed = failed
        // One ordered reader per WebKit lifetime. A response must never overtake
        // its snapshot, and a text update must never overtake its first row.
        let (stream, input) = AsyncStream.makeStream(of: String.self)
        self.input = input
        reader = Task.detached(priority: .userInitiated) { [weak self] in
            for await json in stream {
                guard !Task.isCancelled else { return }
                do {
                    let event = try HostCodec.decode(T3Update.self, from: Data(json.utf8))
                    await self?.consume(event)
                } catch {
                    await self?.decodeFailed(error.localizedDescription)
                    return
                }
            }
        }
    }

    deinit {
        input.finish()
        reader?.cancel()
    }

    func awaitSnapshot() {
        guard !ready, failed != nil else { return }
        timer = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(30)) } catch { return }
            self?.failed?("T3 Code did not finish connecting.")
        }
    }

    func stop() {
        failed = nil
        input.finish()
        reader?.cancel()
        timer?.cancel()
        for continuation in waiting.values { continuation.resume(throwing: HostClientError.disconnected) }
        waiting.removeAll()
        queued.removeAll()
        activity = nil
    }

    func receive(_ json: String) {
        input.yield(json)
    }

    private func decodeFailed(_ message: String) {
        failed?("Couldn’t read T3 Code data. " + message)
    }

    private func consume(_ event: T3Update) {
        guard let failed else { return }
        if event.reconnecting == true {
            // A dropped write may already have committed. Never replay it.
            ready = false
            for continuation in waiting.values { continuation.resume(throwing: HostClientError.disconnected) }
            waiting.removeAll()
            queued.removeAll()
        }
        if let error = event.failure { failed(error); return }
        if let id = event.id, let reply = event.reply {
            waiting.removeValue(forKey: id)?.resume(returning: reply)
            return
        }
        if !ready, event.sidebar != nil {
            failed("T3 Code sent a sidebar before its initial snapshot.")
            return
        }
        if !ready, event.snapshot != nil {
            ready = true
            timer?.cancel()
            if let activity { send(activity) }
            activity = nil
            for request in queued { send(request) }
            queued.removeAll()
        }
        update(event)
    }

    func call(_ request: some Encodable, key: UUID? = nil) async throws -> HostReply {
        guard failed != nil else { throw HostClientError.disconnected }
        let id = UUID()
        let data = try HostCodec.encode(T3Request(id: id, key: key, request: request))
        let json = String(decoding: data, as: UTF8.self)
        return try await withCheckedThrowingContinuation { continuation in
            waiting[id] = continuation
            if ready { send(json) } else { queued.append(json) }
        }
    }

    func observe(_ request: some Encodable, latestActivity: Bool = false) throws {
        let json = String(decoding: try HostCodec.encode(["request": request]), as: UTF8.self)
        if ready { send(json) }
        else if latestActivity { activity = json }
        else { queued.append(json) }
    }
}
