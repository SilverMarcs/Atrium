import CryptoKit
import Foundation
import Network

@main
@MainActor
enum TransportTests {
    static func main() async throws {
        alarm(45)
        try packets()
        try roundTrips()
        try await exchange(version: 15)
        try await exchange(version: HostProtocol.version)
        try await exchange(version: HostProtocol.version, webSocket: true)
        print("Host transport tests passed")
    }

    static func packets() throws {
        let size = FramePackets.blockSize
        for count in [size - 1, size, size + 1, 2 * size, 2 * size + 1] {
            var bytes = Data(repeating: 15, count: count)
            bytes[count - 1] = 27
            var packets = FramePackets(bytes, binary: true)
            var buffer = FrameBuffer()
            var completed: Data?
            while let packet = packets.next() {
                precondition(packet.count <= size + 5 && completed == nil)
                completed = try buffer.append(packet, binary: true)
            }
            precondition(completed == bytes)
        }

        var packets = FramePackets(Data(repeating: 1, count: size + 1), binary: true)
        let first = packets.next()!
        var buffer = FrameBuffer()
        do {
            _ = try buffer.append(first, binary: false)
            fatalError("Legacy channel accepted fragments")
        } catch NoiseError.invalidMessage {}
        var invalid = first
        invalid[1] = 255
        do {
            _ = try buffer.append(invalid, binary: true)
            fatalError("Accepted oversized length")
        } catch NoiseError.invalidMessage {}
        _ = try buffer.append(first, binary: true)
        do {
            _ = try buffer.append(Data([1, 2]), binary: true)
            fatalError("Accepted wrong final fragment size")
        } catch NoiseError.invalidMessage {}
    }

    static func roundTrips() throws {
        let image = Data(repeating: 255, count: 2048)
        let row = WireTask(id: "task", title: "🎬", provider: .codex, status: .processing, projectName: "Test",
                           path: "/", directory: "/", updatedAt: Date(timeIntervalSince1970: 1_740_000_000.25),
                           hasUnreadResult: true, isSettled: false, supportsDeletion: true, actions: [.interrupt],
                           queuedPrompt: QueuedPrompt(id: UUID(), text: "queued", images: [image]))
        let snapshot = WireTasksSnapshot(tasks: [row], workspaces: [], providers: [], snoozeDuration: .indefinite)
        let messages = [TranscriptMessage(id: "user", role: .user, blocks: [.text("hi", id: "hello")], images: [image]),
                        TranscriptMessage(id: "assistant", role: .assistant, blocks: [.text("ok", id: "ok", phase: .finalAnswer)])]
        let delta = WireTranscriptDelta(from: [], to: messages)
        let update = TranscriptUpdate(subscription: UUID(), base: nil, earlierCount: 1, change: .snapshot(messages))
        for binary in [false, true] {
            func received(_ frame: ServerFrame) throws -> ServerFrame {
                let data = try HostCodec.encode(frame, binary: binary)
                return try HostCodec.decode(ServerFrame.self, from: data, binary: binary)
            }
            guard case .event(.tasks(snapshot)) = try received(.event(.tasks(snapshot))),
                  case .event(.transcriptChanged(_, let copy)) = try received(.event(.transcriptChanged(taskID: "task", delta: delta))),
                  case .event(.transcriptUpdate(_, let page)) = try received(.event(.transcriptUpdate(taskID: "task", update: update))),
                  case .snapshot(messages) = page.change,
                  case .reply(2, .git(.images(nil, image))) = try received(.reply(id: 2, reply: .git(.images(old: nil, new: image))))
            else { fatalError("Frame lost fields") }
            precondition(copy.upserted == messages && page.subscription == update.subscription)
        }
    }

    /// Exercise the actual client and both directions of each encrypted transport.
    static func exchange(version: Int, webSocket: Bool = false) async throws {
        let parameters = webSocket ? WebSocketChannel.parameters() : NWParameters.hostConnection()
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: parameters)
        let key = Curve25519.KeyAgreement.PrivateKey()
        let link = PairingLink(hostID: "test", publicKey: key.publicKey.rawRepresentation, secret: "", hostName: "test")
        let large = Data(repeating: 11, count: HostProtocol.maxMessageBytes + 1)
        let recording = Data(repeating: 13, count: 2 * 1024 * 1024)
        let modern = version >= HostProtocol.binaryFrameVersion
        var server: NoiseChannel<ClientFrame>?
        listener.newConnectionHandler = { connection in
            MainActor.assumeIsolated {
                let inner: any HostChannel = webSocket ? WebSocketChannel(connection: connection) : FramedChannel(connection: connection)
                let channel = NoiseChannel<ClientFrame>(inner: inner,
                    role: .responder(staticKey: key), prologue: PairingLink.prologue(hostID: "test"))
                server = channel
                channel.onReady = { [weak channel] in
                    let hello = HostHello(hostID: "test", hostName: "test", protocolVersion: version, homeDirectory: "/",
                                          dictation: modern ? .ready : nil)
                    channel?.send(ServerFrame.event(.hello(hello)))
                }
                channel.onMessage = { [weak channel] frame in
                    guard let channel else { fatalError() }
                    let reply: HostReply
                    switch frame.request {
                    case .authenticate:
                        precondition(!channel.binary && frame.protocolVersion == HostProtocol.version)
                        reply = .done
                    case .transcribe(let clip):
                        precondition(clip == recording && modern && channel.binary)
                        reply = .transcription("Hello from the host.")
                    case .prompt(_, "test", [large], _):
                        precondition(modern && channel.binary)
                        reply = .done
                    case .image:
                        channel.send(ServerFrame.event(.fileChanged(workspaceID: UUID(), path: "before")))
                        if !modern {
                            let big = TranscriptMessage(id: "1", role: .user, blocks: [], images: [large])
                            let small = TranscriptMessage(id: "2", role: .assistant, blocks: [])
                            let delta = WireTranscriptDelta(from: [big], to: [big, small])
                            channel.send(ServerFrame.event(.transcript(taskID: "t", messages: [big])))
                            channel.send(ServerFrame.event(.transcriptChanged(taskID: "t", delta: delta)))
                            channel.send(ServerFrame.event(.transcript(taskID: "t", messages: [])))
                            channel.send(ServerFrame.event(.transcriptChanged(taskID: "t", delta: delta)))
                        }
                        reply = .image(data: large)
                    case .refreshTasks: reply = .done
                    default: fatalError("Unexpected request")
                    }
                    channel.send(ServerFrame.reply(id: frame.id, reply: reply))
                    if case .image = reply {
                        channel.send(ServerFrame.event(.fileChanged(workspaceID: UUID(), path: "after")))
                    }
                    if modern, frame.protocolVersion != nil { channel.binary = true }
                }
                channel.start()
            }
        }
        await withCheckedContinuation { ready in
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready: ready.resume()
                case .failed(let error): fatalError(error.localizedDescription)
                default: break
                }
            }
            listener.start(queue: .main)
        }
        let port = listener.port!
        let transport: any HostChannel = webSocket
            ? WebSocketChannel(url: URL(string: "ws://127.0.0.1:\(port)/")!)
            : FramedChannel(endpoint: .hostPort(host: "127.0.0.1", port: port))
        let client = RemoteHostConnection(host: PairedHost(link: link), over: transport)
        defer { client.close(); server?.close(); listener.cancel() }
        client.onClose = { reason in fatalError(reason ?? "Disconnected") }
        var dictation: HostDictationState?
        var events: [String] = []
        client.onEvent = { event in
            switch event {
            case .hello(let hello): dictation = hello.dictation
            case .fileChanged(_, let path): events.append(path)
            case .transcriptUnavailable: events.append("unavailable")
            case .transcript: events.append("snapshot")
            case .transcriptChanged: events.append("delta")
            default: break
            }
        }
        await withCheckedContinuation { ready in
            client.onReady = { ready.resume() }
            client.start()
        }
        guard case .done = try await client.request(.authenticate(token: "test", deviceID: UUID()), key: nil) else { fatalError() }
        precondition(dictation == (modern ? .ready : nil))
        if modern {
            let result = try await client.request(.transcribe(audio: recording), key: nil)
            guard case .transcription("Hello from the host.") = result else { fatalError("Lost dictation reply") }
        }
        let upload = HostRequest.prompt(taskID: "t", text: "test", images: [large])
        do {
            guard case .done = try await client.request(upload, key: UUID()), modern else { fatalError() }
        } catch HostClientError.rejected {
            precondition(!modern)
        }
        let response = try await client.request(.image(taskID: "t", path: "image", maxPixelSize: 10), key: nil)
        switch response {
        case .image(large): precondition(modern)
        case .failed: precondition(!modern)
        default: fatalError("Unexpected response")
        }
        guard case .done = try await client.request(.refreshTasks, key: nil) else { fatalError() }
        precondition(events == (modern ? ["before", "after"] : ["before", "unavailable", "snapshot", "delta", "after"]))
    }
}
