import Foundation
import Observation
import OSLog

@MainActor
@Observable
final class AgentUsageModel {
    private(set) var snapshot = AgentUsageSnapshot(status: "Loading…", usageMessage: "Loading…")
    private(set) var hasLoaded = false
    private(set) var updatedAt: Date?

    func refresh(_ provider: AgentProvider, read: (AgentProvider) async throws -> AgentUsageSnapshot) async {
        do {
            let result = try await read(provider)
            try Task.checkCancellation()
            snapshot = result
            updatedAt = .now
        } catch {
            guard !Task.isCancelled else { return }
            Logger(subsystem: "Diffs", category: "AgentUsage").error("\(provider.rawValue, privacy: .public) account read failed: \(error.localizedDescription, privacy: .public)")
            updatedAt = nil
            let message = (error as? HostClientError)?.localizedDescription ?? "Unavailable"
            snapshot = AgentUsageSnapshot(status: "Unavailable", usageMessage: message)
        }
        hasLoaded = true
    }
}
