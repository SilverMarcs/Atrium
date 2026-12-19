import AppKit
import WebKit

// Exercise both Diffs WebKit paths in a disposable T3 home.
func output(_ line: String) {
    FileHandle.standardOutput.write(Data((line + "\n").utf8))
}

func emit(_ event: [String: Any]) {
    let data = try! JSONSerialization.data(withJSONObject: event)
    output(String(decoding: data, as: UTF8.self))
}

var companion: T3WebClient?

func handle(_ line: String, client: T3LocalClient) async throws {
    struct Input: Decodable {
        struct Request: Decodable {
            let pair: Bool?
            let pairDevice: URL?
            let sessions: Bool?
            let sharedClient: [String: String]?
            let revoke: String?
        }
        let id: String
        let request: Request
    }
    let input = try JSONDecoder().decode(Input.self, from: Data(line.utf8))
    if input.request.pair == true {
        let link = try await client.server.pair()
        emit(["id": input.id, "reply": ["paired": ["token": link.absoluteString]]])
    } else if let endpoint = input.request.pairDevice {
        let code = try await client.server.pairingCode(for: endpoint)
        let link = PairingLink(hostID: "test-id", origin: URL(string: "https://test.t3coderelay.com")!,
                               secret: code, hostName: "M & M’s Mac", hostIcon: .macMini, pushKey: "a_-b")
        guard let url = link.url, url.path == "/pair", url.query == nil, url.fragment?.hasPrefix("token=") == true,
              let parsed = PairingLink(url: url), parsed == link,
              PairingLink(url: URL(string: "https://test.t3coderelay.com/pair#token=plain")!)?.secret == "plain",
              PairingLink(url: URL(string: "t3code://pair?pairingUrl=https%3A%2F%2Ftest.t3coderelay.com%2Fpair%23token%3Dwrapped")!)?.secret == "wrapped",
              PairingLink(url: URL(string: "https://app.t3.codes/pair?host=https%3A%2F%2Ftest.t3coderelay.com#token=hosted")!)?.secret == "hosted",
              PairingLink(url: URL(string: "https://app.t3.codes/pair?host=https%3A%2F%2Fexample.com#token=invalid")!) == nil,
              PairingLink(url: URL(string: url.absoluteString.replacingOccurrences(of: ".t3coderelay.com", with: ".example.com"))!) == nil
        else { fatalError("Could not validate the T3 pairing URL.") }
        emit(["id": input.id, "reply": ["pairingCode": parsed.secret]])
    } else if let options = input.request.sharedClient {
        if let origin = options["origin"].flatMap(URL.init(string:)), let id = options["environmentId"] {
            let bundle = Bundle(url: client.server.home.appending(path: "Resources"))!
            companion = try T3WebClient(bundle: bundle, origin: origin, environmentID: id, options: options,
                service: { method, _ in
                    guard method == "saveCredential" else { throw CocoaError(.featureUnsupported) }
                    return ""
                }, output: { json in
                    guard let event = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any] else { return }
                    if let failure = event["failure"] { emit(["failure": failure]) }
                    if let source = event["origin"], event["snapshot"] != nil {
                        emit(["id": input.id, "reply": ["source": source]])
                    }
                }, failed: { emit(["failure": $0]) })
        } else {
            companion?.stop()
            companion = nil
            emit(["id": input.id, "reply": ["done": true]])
        }
    } else if input.request.sessions == true {
        let devices = try await client.server.devices()
        let list = devices.map { ["sessionId": $0.id, "label": $0.label] }
        emit(["id": input.id, "reply": ["sessions": list]])
    } else if let id = input.request.revoke {
        try await client.server.revoke(id)
        emit(["id": input.id, "reply": ["done": [:]]])
    } else {
        client.send(line)
    }
}

func checkUpgradeGate() {
    for status in ["idle", "completed", "running", "waiting", "queued", "unknown"] {
        let json = #"{"threads":[],"archivedThreads":[{"status":"\#(status)"}]}"#
        let shell = try! JSONDecoder().decode(T3Server.Shell.self, from: Data(json.utf8))
        precondition(shell.idle == (status == "idle" || status == "completed"))
    }
    for field in [#""activeRunId":"a""#, #""runningSubagentCount":1"#, #""pendingBackgroundTasks":[{}]"#] {
        let json = #"{"threads":[{"status":"completed",\#(field)}],"archivedThreads":[]}"#
        let shell = try! JSONDecoder().decode(T3Server.Shell.self, from: Data(json.utf8))
        precondition(!shell.idle)
    }
}

checkUpgradeGate()
checkConversationStore()
let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
Task {
    let home = URL(filePath: FileManager.default.currentDirectoryPath)
    let resources = Bundle(url: home.appending(path: "Resources"))!
    if CommandLine.arguments.contains("--companion") {
        do {
            var lines = FileHandle.standardInput.bytes.lines.makeAsyncIterator()
            guard let setup = try await lines.next() else { exit(1) }
            var options = try JSONDecoder().decode([String: String].self, from: Data(setup.utf8))
            guard let origin = options["origin"].flatMap(URL.init(string:)), let id = options["environmentId"],
                  let type = options["deviceType"], ["mobile", "desktop"].contains(type) else { exit(1) }
            // This fixture uses a private file in place of a signed app's Keychain.
            let credential = home.appending(path: "test-credential-" + type)
            if options["pairingCode"] == nil {
                options["saved"] = try String(contentsOf: credential, encoding: .utf8)
            }
            let page = try T3WebClient(bundle: resources, origin: origin, environmentID: id, options: options,
                service: { method, value in
                    switch method {
                    case "saveCredential":
                        guard let value else { throw CocoaError(.fileWriteUnknown) }
                        try Data(value.utf8).write(to: credential, options: .atomic)
                    case "disconnected": emit(["failure": "disconnected"])
                    default: throw CocoaError(.featureUnsupported)
                    }
                    return ""
                }, output: output, failed: { emit(["failure": $0]) })
            while let line = try await lines.next() { page.send(line) }
            page.stop()
            exit(0)
        } catch {
            emit(["failure": error.localizedDescription])
            exit(1)
        }
    }
    let client = T3LocalClient(home: home, environment: ProcessInfo.processInfo.environment, bundle: resources)
    do {
        if CommandLine.arguments.contains("--cli") {
            let cli = try await client.server.prepareCLI { _ in }
            output(cli.url.path)
            exit(0)
        }
        try await checkPromptStash(home: home, resources: resources)
        try await client.start(
            status: { emit(["status": $0]) },
            output: output,
            failed: { emit(["failure": $0]) }
        )
        // Repeat with the real client loaded, including isolation from the host channel.
        for _ in 0..<200 where T3WebClient.stashEngine == nil {
            try await Task.sleep(for: .milliseconds(25))
        }
        guard let engine = T3WebClient.stashEngine else { throw CocoaError(.fileReadUnknown) }
        try await checkPromptStash(home: home.appending(path: "connected"), resources: resources)
        let isolated = try await engine.callAsyncJavaScript(
            "return typeof editStash === 'undefined' && typeof channels === 'object'", contentWorld: .page)
        precondition(isolated as? Bool == true)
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
