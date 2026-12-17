import AppKit

// Exercise the same client as Diffs in a disposable T3 home. Only this test
// executable translates the host's native pairing calls into fixture replies.
func output(_ line: String) {
    FileHandle.standardOutput.write(Data((line + "\n").utf8))
}

func emit(_ event: [String: Any]) {
    let data = try! JSONSerialization.data(withJSONObject: event)
    output(String(decoding: data, as: UTF8.self))
}

func handle(_ line: String, client: T3LocalClient) async throws {
    struct Input: Decodable {
        struct Request: Decodable {
            let pair: Bool?
            let companion: [String: String]?
        }
        let id: String
        let request: Request
    }
    let input = try JSONDecoder().decode(Input.self, from: Data(line.utf8))
    if input.request.pair == true {
        let link = try await client.server.pair()
        emit(["id": input.id, "reply": ["paired": ["token": link.absoluteString]]])
    } else if let device = input.request.companion {
        if let id = device["revoke"] {
            try await client.server.revoke(id)
            emit(["id": input.id, "reply": ["done": [:]]])
        } else {
            let session = try await client.server.pairCompanion(name: device["name"] ?? "")
            emit(["id": input.id, "reply": ["session": ["token": session.token, "id": session.id]]])
        }
    } else {
        client.send(line)
    }
}

// The native tunnel is the sole allowlist for history query parameters.
func checkHistoryQueries() {
    func allows(_ query: String, resource: Substring = "history") -> Bool {
        T3Tunnel.allowsThreadRead(resource, URLComponents(string: "/?" + query)?.queryItems)
    }
    precondition(allows("deferWork=1&compactTurnItems=1&pruneOffWindowMessages=1", resource: "bounded"))
    precondition(!allows("cursor=c", resource: "bounded"))
    precondition(!allows("cursor=c", resource: "transcript"))
    precondition(allows("cursor=page%2B%2F%3D"))
    precondition(allows("cursor=c&deferWork=1&deferTurns=1&dedupeBodies=1&compactIds=1&compactItemBodies=1"))
    precondition(allows("cursor=c&view=work&throughEntryId=tool%2B2"))
    for invalid in ["cursor=", "cursor=a&cursor=b", "view=work", "cursor=c&view=work",
                    "cursor=c&throughEntryId=a", "cursor=c&view=work&throughEntryId=a&deferWork=1",
                    "cursor=c&compactIds=0", "cursor=c&unexpected=1"] {
        precondition(!allows(invalid))
    }
}

checkHistoryQueries()
checkConversationStore()
let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
Task {
    let home = URL(filePath: FileManager.default.currentDirectoryPath)
    let resources = Bundle(url: home.appending(path: "Resources"))!
    if CommandLine.arguments.contains("--companion") {
        do {
            let page = try T3WebClient(bundle: resources, transport: { packet in
                let key = packet.first == T3Frame.open ? "open" : packet.first == T3Frame.http ? "http" : "frame"
                emit([key: String(decoding: packet.dropFirst(), as: UTF8.self)])
            }, output: output, failed: { emit(["failure": $0]) })
            for try await line in FileHandle.standardInput.bytes.lines { page.send(line) }
            page.stop()
            exit(0)
        } catch {
            emit(["failure": error.localizedDescription])
            exit(1)
        }
    }
    let client = T3LocalClient(home: home, environment: ProcessInfo.processInfo.environment, bundle: resources)
    do {
        try await client.start(
            status: { emit(["status": $0]) },
            output: output,
            failed: { emit(["failure": $0]) }
        )
        for try await line in FileHandle.standardInput.bytes.lines {
            try await handle(line, client: client)
        }
        await client.stop()
        exit(0)
    } catch {
        emit(["failure": error.localizedDescription])
        await client.stop()
        exit(1)
    }
}
app.run()
