import AppKit
import Observation

/// This Mac's host as only its own app sees it: what Settings changes, how
/// it's doing, and the browser tabs and simulators its chats show. The rest
/// goes through its `HostClient`, as with any other host.
@MainActor
@Observable
final class MacHost {
    let launcher = HostLauncher()
    let settings = MacHostSettings()
    let browsers = HostBrowsers()
    let simulators = HostSimulators()
    private(set) var status: HostStatus?
    @ObservationIgnored private weak var connection: LocalHostConnection?
    @ObservationIgnored private var isInFront = false

    init() {
        settings.send = { [weak self] in try await self?.perform(.setSettings($0)) }
        browsers.host = self
        simulators.host = self
    }

    /// Whether Diffs is in front, which decides where alerts go.
    func setInFront(_ isInFront: Bool) {
        guard isInFront != self.isInFront else { return }
        self.isInFront = isInFront
        send(.presence(isInFront: isInFront))
        if isInFront { NSApp.dockTile.badgeLabel = nil }
    }

    /// Sends a request whose reply nobody waits for.
    func send(_ request: MacRequest) { connection?.send(request) }

    /// Sends a request at once, in order with the others. The reply always comes later.
    func send(_ request: MacRequest, onReply: @escaping (Result<MacReply, any Error>) -> Void) {
        if let connection { return connection.send(request, onReply: onReply) }
        Task { onReply(.failure(HostClientError.notConnected)) }
    }

    @discardableResult
    func perform(_ request: MacRequest) async throws -> MacReply {
        try await withCheckedThrowingContinuation { continuation in
            send(request) { continuation.resume(with: $0) }
        }
    }

    /// Opens a file of a project in its default app.
    func openInDefaultApp(_ file: URL) {
        Task {
            do {
                try await perform(.openFile(path: file.path(percentEncoded: false)))
            } catch {
                // An older host can't, and what else goes wrong macOS explains.
                NSWorkspace.shared.open(file)
            }
        }
    }

    /// Asks something of the host and says whether it took it on, which a
    /// host that hangs or can't be reached doesn't within a few seconds.
    func isTaken(_ request: MacRequest) async -> Bool {
        await withCheckedContinuation { continuation in
            var waiting: CheckedContinuation<Bool, Never>? = continuation
            func finish(_ isTaken: Bool) {
                waiting?.resume(returning: isTaken)
                waiting = nil
            }
            send(request) { reply in
                if case .success = reply { finish(true) } else { finish(false) }
            }
            Task {
                try? await Task.sleep(for: .seconds(3))
                finish(false)
            }
        }
    }

    // MARK: - Connection

    func connect(_ connection: LocalHostConnection) {
        self.connection = connection
        send(.presence(isInFront: isInFront))
        browsers.hostConnected()
        simulators.hostConnected()
    }

    func disconnect(_ connection: LocalHostConnection) {
        guard self.connection === connection else { return }
        self.connection = nil
        status = nil
        settings.disconnected()
    }

    func receive(_ event: MacEvent) {
        switch event {
        case .settings(let settings): self.settings.apply(settings)
        case .status(let status):
            self.status = status
            if status.interruptible.isEmpty, status.resumable.isEmpty { launcher.moveHostHere() }
        case .browsers(let state): browsers.apply(state)
        case .browserCursor(let tab, let cursor): browsers.tab(tab)?.cursor = cursor
        case .simulators(let state): simulators.apply(state)
        case .attention:
            NSApp.requestUserAttention(.criticalRequest)
            if !NSApp.isActive { NSApp.dockTile.badgeLabel = " " }
        case .clearAttention: NSApp.dockTile.badgeLabel = nil
        case .quit: AppModel.shared?.quitStopped()
        case .unknown: break
        }
    }
}

/// The host's settings, changed here at once and there right after. What's
/// changed before the host has said what they are, or while it can't be
/// reached, goes to it once it has, leaving its other settings alone.
@MainActor
@Observable
@dynamicMemberLookup
final class MacHostSettings {
    private var values = HostSettings()
    /// The changes the host hasn't confirmed, each to one setting.
    @ObservationIgnored private var changes: [(id: UUID, make: (inout HostSettings) -> Void)] = []
    /// The host said what its settings are, on this connection.
    @ObservationIgnored private var isLoaded = false
    @ObservationIgnored var send: (HostSettings) async throws -> Void = { _ in }

    subscript<Value>(dynamicMember key: WritableKeyPath<HostSettings, Value>) -> Value {
        get { values[keyPath: key] }
        set {
            values[keyPath: key] = newValue
            changes.append((UUID(), { $0[keyPath: key] = newValue }))
            if isLoaded { sendChanges() }
        }
    }

    func apply(_ settings: HostSettings) {
        var settings = settings
        for change in changes { change.make(&settings) }
        if settings != values { values = settings }
        guard !isLoaded else { return }
        isLoaded = true
        if !changes.isEmpty { sendChanges() }
    }

    func disconnected() { isLoaded = false }

    private func sendChanges() {
        let sent = Set(changes.map(\.id))
        let values = values
        Task {
            // Kept when the host went away meanwhile, for the next one.
            do { try await send(values) } catch HostClientError.disconnected, HostClientError.notConnected { return } catch {}
            changes.removeAll { sent.contains($0.id) }
        }
    }
}
