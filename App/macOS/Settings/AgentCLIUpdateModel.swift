import Foundation
import Observation

@MainActor
@Observable
final class AgentCLIUpdateModel {
    /// The version installed.
    private(set) var version: String?
    private(set) var latestVersion: String?
    private(set) var isChecking = false
    private(set) var isUpdating = false
    private(set) var checkFailed = false
    private(set) var errorMessage = ""
    var showingError = false

    /// The host's, which runs the CLIs.
    private let mac: MacHost

    init(mac: MacHost) {
        self.mac = mac
    }

    private func ask(_ request: MacRequest) async throws -> String {
        guard case .version(let version) = try await mac.perform(request) else { throw HostClientError.unexpectedReply }
        return version
    }

    var updateAvailable: Bool {
        guard let version, let latestVersion else { return false }
        return latestVersion.compare(version, options: .numeric) == .orderedDescending
    }

    var status: String {
        if isUpdating { return "Updating…" }
        if isChecking { return "Checking for updates…" }
        let version = version.map { "Version \($0) · " } ?? ""
        if checkFailed { return version + "Update check unavailable" }
        if let latestVersion, updateAvailable { return version + "\(latestVersion) available" }
        return version + "Up to date"
    }

    var buttonTitle: String { latestVersion == nil && checkFailed ? "Check Again" : "Update" }
    var isDisabled: Bool { isChecking || isUpdating || (!checkFailed && !updateAvailable) }

    func refresh(_ provider: AgentProvider) async {
        guard !isUpdating, !isChecking else { return }
        isChecking = true
        checkFailed = false
        latestVersion = nil
        defer { isChecking = false }
        do {
            version = try await ask(.readCLI(provider))
            let latest = try await ask(.latestCLI(provider))
            try Task.checkCancellation()
            latestVersion = latest
        } catch {
            guard !Task.isCancelled else { return }
            checkFailed = true
        }
    }

    func performAction(_ provider: AgentProviderInfo) async {
        if checkFailed { return await refresh(provider.id) }
        guard updateAvailable, !isUpdating, let latestVersion else { return }
        isUpdating = true
        defer { isUpdating = false }
        do {
            let updated = try await ask(.updateCLI(provider.id))
            version = updated
            if updated.compare(latestVersion, options: .numeric) == .orderedAscending {
                errorMessage = "The updater finished, but \(provider.name) is still reporting version \(updated)."
                showingError = true
            }
        } catch {
            errorMessage = error.localizedDescription
            showingError = true
        }
    }
}
