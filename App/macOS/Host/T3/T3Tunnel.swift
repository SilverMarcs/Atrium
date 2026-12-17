import Foundation

/// Each WebKit client has its own T3 bearer and RPC socket. Only the loopback server
/// selected by the host can receive the bearer. Assets use signed URLs.
@MainActor
final class T3Tunnel {
    private let origin: URL
    private let token: String
    private let environmentID: String
    private let local: Bool
    private let send: (Data) -> Void
    private let close: () -> Void
    private var protocolVersion: String?
    private var socket: URLSessionWebSocketTask?
    private var requests: [String: Task<Void, Never>] = [:]
    private var read: Task<Void, Never>?
    private var write: Task<Void, Never>?
    private let outgoing = AsyncStream<String>.makeStream(bufferingPolicy: .bufferingOldest(256))

    init(origin: URL, token: String, environmentID: String, channel: any HostChannel) {
        self.origin = origin
        self.token = token
        self.environmentID = environmentID
        local = false
        send = { [weak channel] in channel?.send($0) }
        close = { [weak channel] in channel?.close() }
    }

    init(connection: T3Connection, send: @escaping (Data) -> Void, close: @escaping () -> Void) {
        origin = connection.origin
        token = connection.token
        environmentID = connection.environmentId
        local = true
        self.send = send
        self.close = close
    }

    /// The native viewer receives a short-lived ticket, never the RPC bearer.
    func mediaTicket() async throws -> String {
        struct Ticket: Decodable { let ticket: String }
        guard local, let protocolVersion, socket != nil else { throw URLError(.notConnectedToInternet) }
        var request = URLRequest(url: origin.appending(path: "api/auth/websocket-ticket/media"), timeoutInterval: 8)
        request.httpMethod = "POST"
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.setValue(protocolVersion, forHTTPHeaderField: "x-t3-orchestration-protocol")
        let (data, response) = try await T3Server.loopback.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw URLError(.userAuthenticationRequired)
        }
        return try JSONDecoder().decode(Ticket.self, from: data).ticket
    }

    static func valid(origin: URL, token: String, sessionID: String) async -> Bool? {
        struct Status: Decodable {
            let authenticated: Bool
            let sessionId: String?
        }
        var request = URLRequest(url: origin.appending(path: "api/auth/session"))
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        guard let (data, _) = try? await T3Server.loopback.data(for: request),
              let status = try? JSONDecoder().decode(Status.self, from: data) else { return nil }
        return status.authenticated && status.sessionId == sessionID
    }

    private struct Request: Decodable {
        let id: String
        let method: String
        let path: String
        let contentType: String?
        let body: Data?
    }

    private struct Response: Encodable {
        let id: String
        var status = 0
        var contentType: String?
        var body: Data?
    }

    /// T3 requests a bounded snapshot, an older page or the work behind a single fold.
    /// Keep the original encoded query so opaque cursors round-trip unchanged.
    static func allowsThreadRead(_ resource: Substring, _ items: [URLQueryItem]?) -> Bool {
        guard resource == "history" || resource == "bounded", let items else { return false }
        var keys = Set<String>()
        for item in items {
            guard keys.insert(item.name).inserted, let value = item.value, !value.isEmpty else { return false }
            switch item.name {
            case "cursor", "throughEntryId": break
            case "view": guard value == "work" else { return false }
            case "compactTurnItems", "pruneOffWindowMessages":
                guard resource == "bounded", value == "1" else { return false }
            case "dedupeBodies", "compactIds", "compactItemBodies", "deferWork", "deferTurns":
                guard value == "1" else { return false }
            default: return false
            }
        }
        if resource == "bounded" {
            return keys.isDisjoint(with: ["cursor", "throughEntryId", "view"])
        }
        guard keys.contains("cursor") else { return false }
        if keys.contains("view") {
            return keys.contains("throughEntryId") && keys.isDisjoint(with: ["deferWork", "deferTurns"])
        }
        return !keys.contains("throughEntryId")
    }

    /// Never accept an origin, credentials or arbitrary headers from a peer.
    /// Rebuild each allowed route against loopback, keeping signed URLs anonymous.
    private func scoped(_ input: Request) -> URLRequest? {
        guard let protocolVersion, input.path.utf8.count <= 16384,
              let route = URLComponents(string: input.path), route.scheme == nil, route.host == nil,
              route.fragment == nil, route.path.hasPrefix("/api/") else { return nil }
        let parts = route.path.split(separator: "/", omittingEmptySubsequences: false)
        guard !parts.contains("."), !parts.contains(".."), !route.path.contains("\\") else { return nil }
        guard var endpoint = URLComponents(url: origin, resolvingAgainstBaseURL: false) else { return nil }
        endpoint.path = route.path
        var signed = false
        var timeout: TimeInterval = 30
        switch (input.method, input.contentType, input.body) {
        case ("GET", nil, nil):
            if parts.count == 6, route.path.hasPrefix("/api/orchestration/threads/"),
               !parts[4].isEmpty, Self.allowsThreadRead(parts[5], route.queryItems) {
                endpoint.percentEncodedQuery = route.percentEncodedQuery
            } else if parts.count == 5, route.path.hasPrefix("/api/assets/"),
                      !parts[3].isEmpty, !parts[4].isEmpty, route.query == nil {
                signed = true
            } else {
                // T3 checks its own grants before Git writes. The bearer below
                // belongs to this channel and stays on the host.
                guard input.path == "/api/voice/cloud/keys" || input.path == "/api/auth/session" else { return nil }
            }
        case ("POST", let type?, let data?) where !data.isEmpty:
            switch (input.path, type) {
            case ("/api/pull-requests/diff", "application/json") where data.count <= 65536:
                break
            case ("/api/voice/cloud/openai/transcribe", "application/octet-stream")
                where data.count <= 5 * 60 * 32000 + 65536:
                timeout = 130
            default:
                guard input.path.utf8.count <= 4096,
                      input.path.wholeMatch(of: #/\/api/attachments/upload/([A-Za-z0-9_.-]+)/#) != nil,
                      ["image/jpeg", "image/png", "image/webp", "image/gif"].contains(type),
                      data.count <= T3ComposerDefaults.imageMaxBytes else { return nil }
                signed = true
            }
        default:
            return nil
        }
        guard let url = endpoint.url else { return nil }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = input.method
        request.httpBody = input.body
        request.setValue(input.contentType, forHTTPHeaderField: "Content-Type")
        if !signed {
            request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
            request.setValue(protocolVersion, forHTTPHeaderField: "x-t3-orchestration-protocol")
        }
        return request
    }

    private func http(_ packet: Data) {
        guard socket != nil, let input = try? HostCodec.decode(Request.self, from: packet.dropFirst()),
              UUID(uuidString: input.id) != nil, requests[input.id] == nil else {
            close()
            return
        }
        let id = input.id
        guard requests.count < 32, let request = scoped(input) else {
            respond(Response(id: id))
            return
        }
        requests[id] = Task { [weak self, local] in
            var reply = Response(id: id)
            // Only remote replies have to fit in an encrypted channel frame.
            let limit = request.url?.path.hasPrefix("/api/assets/") == true
                ? Int(HostProtocol.maxPreviewImageBytes) : HostProtocol.maxMessageBytes / 2
            if let (bytes, response) = try? await T3Server.loopback.data(for: request),
               let http = response as? HTTPURLResponse, local || bytes.count <= limit,
               (200..<300).contains(http.statusCode) || (400..<600).contains(http.statusCode) {
                reply.status = http.statusCode
                reply.contentType = http.mimeType
                // Keep typed T3 errors for the client without forwarding server headers.
                if !bytes.isEmpty, http.statusCode < 300 || http.mimeType == "application/json" {
                    reply.body = bytes
                }
            }
            if Task.isCancelled { return }
            self?.requests[id] = nil
            self?.respond(reply)
        }
    }

    private func respond(_ reply: Response) {
        guard let body = try? HostCodec.encode(reply) else { close(); return }
        var packet = Data([T3Frame.http])
        packet.append(body)
        send(packet)
    }

    func receive(_ packet: Data) {
        if packet.first == T3Frame.http { http(packet); return }
        guard let payload = String(data: packet.dropFirst(), encoding: .utf8) else {
            close()
            return
        }
        if packet.first == T3Frame.open {
            guard socket == nil, !payload.isEmpty, payload.utf8.count < 64,
                  var url = URLComponents(url: origin, resolvingAgainstBaseURL: false) else {
                close()
                return
            }
            protocolVersion = payload
            url.scheme = "ws"
            url.path = "/ws"
            url.queryItems = [
                URLQueryItem(name: "orchestrationProtocol", value: payload),
                URLQueryItem(name: "frameParts", value: "1"),
                URLQueryItem(name: "ackWindow", value: "4"),
            ]
            guard let target = url.url else { close(); return }
            var request = URLRequest(url: target)
            request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
            open(request)
        } else if socket == nil {
            close()
        } else if case .dropped = outgoing.continuation.yield(payload) {
            close()
        }
    }

    private func open(_ request: URLRequest) {
        let socket = T3Server.loopback.webSocketTask(with: request)
        socket.maximumMessageSize = HostProtocol.maxMessageBytes - 1
        self.socket = socket
        socket.resume()
        write = Task { [weak self, stream = outgoing.stream] in
            do {
                for await text in stream { try await socket.send(.string(text)) }
            } catch {
                if !Task.isCancelled { self?.close() }
            }
        }
        read = Task { [weak self] in
            do {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                    socket.sendPing { error in
                        if let error { continuation.resume(throwing: error) }
                        else { continuation.resume() }
                    }
                }
                guard !Task.isCancelled else { return }
                if let self { send(T3Frame.encode(T3Frame.open, environmentID)) }
                while !Task.isCancelled {
                    let message = try await socket.receive()
                    guard case .string(let text) = message else { throw URLError(.cannotDecodeContentData) }
                    self?.send(T3Frame.encode(T3Frame.text, text))
                }
            } catch {
                if !Task.isCancelled { self?.close() }
            }
        }
    }

    func stop() {
        for task in requests.values { task.cancel() }
        requests.removeAll()
        outgoing.continuation.finish()
        read?.cancel()
        write?.cancel()
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
    }
}
