import AppKit
import Observation

/// The T3 CLI owns Connect credentials, tunnel installation and link state.
@MainActor @Observable
final class T3Connect {
    private struct Status: Decodable { let desired: Bool; let revoked: Bool }
    private let backend: T3Backend
    private(set) var enabled = false
    private(set) var busy = false
    private(set) var status = "Waiting for T3 Code…"
    private(set) var signIn: URL?
    private(set) var endpoint: URL?
    private(set) var pairingURL: URL?
    private(set) var devices: [T3Server.Device] = []
    var error: String?
    @ObservationIgnored private var activity: NSObjectProtocol?
    @ObservationIgnored private var monitor: Task<Void, Never>?
    @ObservationIgnored private var setup: Task<Void, Never>?
    @ObservationIgnored private var invalidation: Task<Void, Never>?

    init(backend: T3Backend) { self.backend = backend }

    func start() {
        monitor?.cancel()
        monitor = Task { [weak self, backend] in
            for await server in Observations({ backend.server }) {
                guard let self else { return }
                endpoint = nil
                pairingURL = nil
                guard let server else { status = "Waiting for T3 Code…"; continue }
                do {
                    let state: Status = try await server.command(["connect", "status"])
                    guard backend.server === server, !Task.isCancelled, !busy else { continue }
                    setEnabled(state.desired && !state.revoked)
                    if state.revoked { status = "Link revoked. Turn on remote access to reconnect."; continue }
                    guard enabled else { status = "Off"; continue }
                    await awaitTunnel(server)
                } catch {
                    if backend.server === server { status = "Could not read T3 Connect status." }
                }
            }
        }
    }

    private func setEnabled(_ value: Bool) {
        enabled = value
        if value, activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(options: .idleSystemSleepDisabled,
                                                             reason: "T3 Connect remote access")
        } else if !value, let activity {
            ProcessInfo.processInfo.endActivity(activity)
            self.activity = nil
        }
    }

    private func awaitTunnel(_ server: T3Server) async {
        status = "Connecting…"
        for attempt in 0..<60 {
            guard enabled, backend.server === server, !Task.isCancelled else { return }
            if await updateTunnel(server) {
                await refreshDevices()
                return
            }
            if attempt == 15 { status = "Waiting for T3 to publish the address…" }
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
        }
        status = "Tunnel unavailable. Check T3 Connect on this Mac."
    }

    private func updateTunnel(_ server: T3Server) async -> Bool {
        let tunnel = try? await server.tunnel()
        guard enabled, backend.server === server, !Task.isCancelled, !busy else { return false }
        if endpoint != tunnel?.url { pairingURL = nil }
        endpoint = tunnel?.url
        status = tunnel?.status ?? "Waiting for T3 to publish the address…"
        return endpoint != nil
    }

    func setRemote(_ value: Bool) {
        guard !busy, let server = backend.server else { return }
        busy = true
        error = nil
        status = value ? "Setting up T3 Connect…" : "Disconnecting…"
        setup = Task {
            defer { busy = false; signIn = nil; setup = nil }
            do {
                if value {
                    guard server.managesProcess else {
                        throw ConnectError("Enable T3 Connect on the server that started this environment.")
                    }
                    guard case .done = await backend.send(T3Action.requireDeviceApproval) else {
                        throw ConnectError("T3 could not enable device approval.")
                    }
                    try Task.checkCancellation()
                    try await server.link { url in
                        self.signIn = url
                        self.status = "Finish signing in to T3 in your browser."
                        NSWorkspace.shared.open(url)
                    }
                    setEnabled(true)
                    status = "Restarting T3 Code…"
                    backend.restart()
                } else {
                    error = try await server.unlink()
                    setEnabled(false)
                    endpoint = nil
                    devices = []
                    pairingURL = nil
                    status = "Off"
                }
            } catch {
                status = enabled ? "Check T3 Connect" : "Off"
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }

    func cancel() { setup?.cancel() }

    func pair(name: String, icon: HostIcon) {
        guard let server = backend.server, let endpoint, let id = backend.environmentID else { return }
        error = nil
        invalidation?.cancel()
        pairingURL = nil
        invalidation = Task {
            do {
                let code = try await server.pairingCode(for: endpoint)
                guard !Task.isCancelled, self.endpoint == endpoint else { return }
                pairingURL = PairingLink(hostID: id, origin: endpoint, secret: code, hostName: name,
                                         hostIcon: icon, pushKey: PushHost.shared.publicKey).url
                try await Task.sleep(for: .seconds(295))
                pairingURL = nil
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }

    func refresh() async {
        guard let server = backend.server, enabled, !busy else { return }
        _ = await updateTunnel(server)
        await refreshDevices()
    }

    private func refreshDevices() async {
        guard let server = backend.server, enabled else { return }
        do {
            let current = try await server.devices()
            guard server === backend.server, enabled else { return }
            let known = Set(devices.map(\.id))
            if current.contains(where: { !known.contains($0.id) }) { pairingURL = nil }
            devices = current
        } catch { self.error = error.localizedDescription }
    }

    func connectionStatus(_ device: T3Server.Device) -> String {
        guard let connected = backend.connectedSessionIDs else { return "Paired" }
        return connected.contains(device.id) ? "Connected" : "Offline"
    }

    func revoke(_ device: T3Server.Device) {
        Task {
            do {
                try await backend.server?.revoke(device.id)
                await refreshDevices()
            } catch { self.error = error.localizedDescription }
        }
    }

    func notify(_ deliver: @escaping (String, [String]) -> Void) {
        guard enabled, let server = backend.server, let id = backend.environmentID else { return }
        Task {
            guard let active = try? await server.devices(), server === backend.server, enabled else { return }
            deliver(id, active.map(\.label))
        }
    }
}

extension T3Server.Device {
    var name: String { String(PushHost.displayName(label).dropFirst("Diffs ".count)) }
}

private struct ConnectError: LocalizedError {
    var errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

extension T3Server {
    /// T3's link command uses a terminal confirmation for its verified
    /// cloudflared download. Only answer that specific installation prompt.
    func link(signIn: @escaping @MainActor (URL) -> Void) async throws {
        guard let executable else { throw CancellationError() }
        var master: Int32 = -1, slave: Int32 = -1
        guard openpty(&master, &slave, nil, nil, nil) == 0 else { throw ConnectError("Could not start T3 Connect.") }
        let console = FileHandle(fileDescriptor: master, closeOnDealloc: true)
        let terminal = FileHandle(fileDescriptor: slave, closeOnDealloc: true)
        let process = Process()
        process.executableURL = executable
        process.arguments = ["connect", "link", "--headless", "--base-dir", home.path]
        process.environment = environment
        process.standardInput = terminal
        process.standardOutput = terminal
        process.standardError = terminal
        try process.run()
        try terminal.close()
        defer {
            if process.isRunning { process.terminate() }
            try? console.close()
        }
        // A terminal emits partial prompts and then waits for input. Foundation
        // can wait for the entire buffer, so read only the bytes available.
        guard fcntl(master, F_SETFL, O_NONBLOCK) != -1 else { throw ConnectError("Cannot read T3 Connect status.") }
        var buffer = [UInt8](repeating: 0, count: 4096)
        var log = Data()
        var installed = false, prompted = false
        let deadline = ContinuousClock.now.advanced(by: .seconds(720))
        while process.isRunning && ContinuousClock.now < deadline {
            try Task.checkCancellation()
            let count = Darwin.read(master, &buffer, buffer.count)
            if count > 0 {
                log.append(contentsOf: buffer.prefix(count))
                if log.count > 8192 { log.removeFirst(log.count - 8192) }
                let output = String(decoding: log.suffix(8192), as: UTF8.self)
                if !installed, output.contains("Download and install version") {
                    try console.write(contentsOf: Data("y\r".utf8))
                    installed = true
                }
                if !prompted, let range = output.range(of: #"https://accounts\.t3\.codes/device\?user_code=[A-Z0-9]+-[A-Z0-9]+(?=\s)"#,
                                                        options: .regularExpression),
                   let url = URL(string: String(output[range])) {
                    prompted = true
                    signIn(url)
                }
            }
            try await Task.sleep(for: .milliseconds(120))
        }
        struct State: Decodable { let desired: Bool }
        guard !process.isRunning, process.terminationStatus == 0,
              try await (command(["connect", "status"]) as State).desired else {
            throw ConnectError("T3 Connect setup did not finish. Check the sign-in and network, then try again.")
        }
    }
}
