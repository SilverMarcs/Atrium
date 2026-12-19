import CryptoKit
import Foundation
import Security

/// A notification capability is independent of T3 account and session credentials.
/// Only its hash travels in the pairing link (Mac) or T3 client label (phone).
private struct PushIdentity {
    let bearer: String
    let identifier: String

    init?(role: String, nonce: UUID? = nil) {
        let item = KeychainItem(service: KeychainItem.service("push"), account: role)
        let secret: Data
        switch item.read() {
        case .found(let data):
            guard data.count == 32 else { return nil }
            secret = data
        case .missing:
            secret = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
            guard item.save(secret) == errSecSuccess else { return nil }
        case .failed:
            return nil
        }
        // A replacement pairing cannot inherit the old session's notifications.
        let key = nonce.map {
            Data(HMAC<SHA256>.authenticationCode(for: Data($0.uuidString.utf8), using: SymmetricKey(data: secret)))
        } ?? secret
        bearer = Self.encode(key)
        identifier = Self.encode(Data(SHA256.hash(data: key).prefix(nonce == nil ? 32 : 16)))
    }

    private static func encode(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    private static let session = URLSession(configuration: .ephemeral, delegate: NoRedirects(), delegateQueue: nil)

    private nonisolated final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    func send(_ action: String, hostKey: String, deviceKey: String, data: [String: String]) async -> Bool {
        guard hostKey.wholeMatch(of: #/[A-Za-z0-9_-]{43}/#) != nil,
              deviceKey.wholeMatch(of: #/[A-Za-z0-9_-]{22}/#) != nil,
              let url = URL(string: "https://diffs-t3-push.lynksphere.com/v1/\(hostKey)/\(deviceKey)/\(action)") else { return false }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONEncoder().encode(data)
        guard let (_, response) = try? await Self.session.data(for: request),
              let http = response as? HTTPURLResponse else { return false }
        return http.statusCode == 204 || (action != "subscribe" && [404, 410].contains(http.statusCode))
    }
}

#if os(iOS)
import Observation
import UIKit
import UserNotifications

@MainActor @Observable
final class PushSubscriptions {
    static let shared = PushSubscriptions()
    // Retain only public routing data so forgetting a host offline can be retried.
    private struct Address: Codable {
        var hostID: String
        var hostKey: String
    }

    private static let addressesKey = "pushAddresses"
    private var addresses: [UUID: Address] = UserDefaults.standard.data(forKey: PushSubscriptions.addressesKey)
        .flatMap { try? JSONDecoder().decode([UUID: Address].self, from: $0) } ?? [:] {
        didSet { UserDefaults.standard.set(try? JSONEncoder().encode(addresses), forKey: Self.addressesKey) }
    }

    private var registration: [String: String]?
    private var pending: [UUID: Task<Void, Never>] = [:]

    private var subscriptionStatus: [UUID: String] = [:]
    private(set) var registrationError: String?

    func register() async {
        registrationError = nil
        do {
            guard try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) else { return }
            UIApplication.shared.registerForRemoteNotifications()
        } catch {
            registrationFailed(error)
        }
    }

    func registrationFailed(_ error: Error) {
        registrationError = error.localizedDescription
    }

    func status(for host: HostClient) -> String {
        guard let paired = host.pairedHost, paired.pushKey != nil else { return "Pair again" }
        guard host.isConnected else { return "Offline" }
        return subscriptionStatus[paired.pushNonce] ?? "Waiting for registration"
    }

    func repairProblem(for link: PairingLink) -> String? {
        guard link.pushKey?.wholeMatch(of: #/[A-Za-z0-9_-]{43}/#) != nil else {
            return "This link has no push address. Use Pair Device in Diffs on your Mac."
        }
        guard PushIdentity(role: "phone") != nil else {
            return "Unlock your device and retry. Diffs couldn’t access the Keychain."
        }
        return nil
    }

    func clientLabel(_ name: String, host: PairedHost) -> String {
        guard host.pushKey != nil, let device = PushIdentity(role: "phone", nonce: host.pushNonce) else { return name }
        return name + " • " + device.identifier
    }

    func registered(_ token: Data, hosts: [HostClient]) {
        registrationError = nil
        #if DEBUG
        let environment = "sandbox"
        #else
        let environment = "production"
        #endif
        registration = ["token": token.map { String(format: "%02x", $0) }.joined(), "environment": environment]
        for host in hosts where host.isConnected { subscribe(host) }
    }

    func subscribe(_ host: HostClient) {
        guard let registration, let paired = host.pairedHost, let key = paired.pushKey else { return }
        let address = Address(hostID: host.id, hostKey: key)
        addresses[paired.pushNonce] = address
        update(paired.pushNonce, address, registration)
    }

    func removeUnpaired(_ hosts: [HostClient]) {
        let current = Set(hosts.compactMap { $0.pairedHost?.pushNonce })
        for (nonce, address) in addresses where !current.contains(nonce) {
            update(nonce, address, nil)
        }
    }

    private func update(_ nonce: UUID, _ address: Address, _ registration: [String: String]?) {
        pending[nonce]?.cancel()
        guard let device = PushIdentity(role: "phone", nonce: nonce) else {
            subscriptionStatus[nonce] = "Keychain unavailable"
            return
        }
        subscriptionStatus[nonce] = registration == nil ? nil : "Subscribing…"
        pending[nonce] = Task {
            let action = registration == nil ? "unsubscribe" : "subscribe"
            var payload = registration ?? [:]
            payload["hostID"] = address.hostID
            for delay in [0, 5, 30, 120] {
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                let success = await device.send(action, hostKey: address.hostKey, deviceKey: device.identifier, data: payload)
                guard !Task.isCancelled else { return }
                if success {
                    if registration != nil { subscriptionStatus[nonce] = "Subscribed" }
                    if registration == nil { addresses[nonce] = nil }
                    break
                }
                if registration != nil { subscriptionStatus[nonce] = delay == 120 ? "Subscription failed" : "Retrying…" }
            }
            if !Task.isCancelled { pending[nonce] = nil }
        }
    }
}
#elseif os(macOS)
@MainActor
final class PushHost {
    static let shared = PushHost()
    private var cachedIdentity: PushIdentity?
    private var identity: PushIdentity? {
        if cachedIdentity == nil { cachedIdentity = PushIdentity(role: "host") }
        return cachedIdentity
    }
    var publicKey: String? { identity?.identifier }

    static func deviceKey(_ label: String) -> String? {
        guard let match = label.firstMatch(of: #/ • ([A-Za-z0-9_-]{22})$/#) else { return nil }
        return String(match.1)
    }

    static func displayName(_ label: String) -> String {
        guard let key = deviceKey(label) else { return label }
        return String(label.dropLast(key.count + 3))
    }

    /// Only pass current session labels from T3. The relay has no endpoint
    /// that lists subscribers or broadcasts to previously paired devices.
    func alert(hostID: String, clientLabels: [String], title: String, subtitle: String, body: String, taskID: String) {
        send("alert", labels: clientLabels, data: [
            "hostID": hostID, "taskID": taskID, "title": String(title.prefix(256)),
            "subtitle": String(subtitle.prefix(512)), "body": String(body.prefix(1000))
        ])
    }

    func clear(hostID: String, clientLabels: [String]) {
        send("clear", labels: clientLabels, data: ["hostID": hostID])
    }

    private func send(_ action: String, labels: [String], data: [String: String]) {
        guard let identity else { return }
        for key in Set(labels.compactMap(Self.deviceKey)) {
            Task {
                _ = await identity.send(action, hostKey: identity.identifier, deviceKey: key, data: data)
            }
        }
    }
}
#endif
