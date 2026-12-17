import Foundation
import Observation

/// Every host this device is paired with, plus a Mac's own host, each kept
/// connected at once. T3 owns the live sessions in one shared runtime.
@MainActor
@Observable
final class HostConnections {
    private(set) var hosts: [HostClient] = []
    /// A host being paired, until it answers.
    private(set) var pairing: HostClient?
    private(set) var pairingError: String?
    /// Changes each time a pairing succeeds, so a pairing sheet knows to close.
    private(set) var pairingCount = 0
    @ObservationIgnored var localEnvironmentID: (() -> String?)?

    /// Learns what happens on every host, for what an app does in response.
    @ObservationIgnored weak var delegate: (any HostConnectionsDelegate)?
    @ObservationIgnored let credentials: KeychainCredentialStore

    init(localHost: HostClient? = nil, credentials: KeychainCredentialStore) {
        self.credentials = credentials
        if let localHost { hosts.append(localHost) }
        for host in credentials.pairedHosts {
            guard host.id != localHost?.id else { continue }
            hosts.append(HostClient(paired: host))
        }
        for host in hosts { host.connections = self }
    }

    func start() {
        for host in hosts { host.start() }
    }

    func resume() {
        T3WebClient.resume()
        for host in hosts where !host.isConnected { host.start() }
    }

    var localHost: HostClient? { hosts.first(where: \.isLocal) }
    var remoteHosts: [HostClient] { hosts.filter { !$0.isLocal } }

    func host(_ id: String?) -> HostClient? {
        hosts.first { $0.id == id }
    }

    // MARK: - Pairing

    func pair(with link: PairingLink) {
        pairing?.stop()
        pairing = nil
        guard link.hostID != localEnvironmentID?() else {
            pairingError = "This Mac is already connected."
            return
        }
        pairingError = nil
        let host = HostClient(paired: PairedHost(link: link), pairingCode: link.secret)
        host.connections = self
        pairing = host
        host.start()
    }

    func didPair(_ host: HostClient) {
        guard pairing === host else { return }
        pairing = nil
        if let existing = self.host(host.id) {
            existing.stop()
            hosts.removeAll { $0 === existing }
        }
        hosts.append(host)
        pairingCount += 1
    }

    func pairingFailed(_ host: HostClient, message: String) {
        guard pairing === host else { return }
        pairing = nil
        pairingError = message
    }

    /// Forgets a host. Pairing it again needs a fresh link from its Settings.
    func forget(_ host: HostClient) {
        guard let paired = host.pairedHost else { return }
        host.stop()
        credentials.forget(paired)
        hosts.removeAll { $0 === host }
        delegate?.hostWasForgotten(host)
    }
}

/// What an app does as its hosts connect and change, such as registering for
/// alerts or showing a task the host just created. Every method is optional.
@MainActor
protocol HostConnectionsDelegate: AnyObject {
    /// A host accepted this device's connection; requests can follow.
    func hostDidConnect(_ host: HostClient)
    /// The current T3 session delivered a sidebar snapshot.
    func hostDidLoadTasks(_ host: HostClient)
    /// A host created a draft's task for its first prompt.
    func host(_ host: HostClient, didCreateTask taskID: String, from draft: TaskDraft)
    /// A host couldn't take a prompt, which goes back to its task's composer.
    func host(_ host: HostClient, didGiveBack prompt: PendingPrompt, to taskID: String)
    /// Whether a draft is on screen, which keeps it standing in for its task.
    func host(_ host: HostClient, isShowingDraft draftID: String) -> Bool
    /// A host was forgotten, by the user or because it revoked this device.
    func hostWasForgotten(_ host: HostClient)
}

extension HostConnectionsDelegate {
    func hostDidConnect(_ host: HostClient) {}
    func hostDidLoadTasks(_ host: HostClient) {}
    func host(_ host: HostClient, didCreateTask taskID: String, from draft: TaskDraft) {}
    func host(_ host: HostClient, isShowingDraft draftID: String) -> Bool { false }
    func hostWasForgotten(_ host: HostClient) {}
}
