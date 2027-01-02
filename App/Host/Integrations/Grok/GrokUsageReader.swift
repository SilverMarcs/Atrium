import Foundation

/// The plan and its usage, as `grok usage --json` reports them.
@MainActor
enum GrokUsageReader {
    static func read() async throws -> AgentUsageSnapshot {
        let output: Data
        do {
            output = try await IntegrationProcess.run(AgentProvider.grok.command, arguments: ["usage", "--json"], timeout: .seconds(20))
        } catch {
            if error.localizedDescription.localizedStandardContains("not logged in") || error.localizedDescription.localizedStandardContains("sign in") {
                return AgentUsageSnapshot(status: "Not signed in", usageMessage: "Sign in using the Grok Build CLI.")
            }
            throw error
        }
        guard let usage = try JSONSerialization.jsonObject(with: output) as? [String: Any], usage["status"] as? String == "ok" else {
            throw IntegrationError(message: "\(AgentProvider.grok.name) didn’t return account information.")
        }
        var snapshot = AgentUsageSnapshot(status: "Signed in", plan: usage["plan"] as? String, usageMessage: nil)
        if let used = usage["usedPercent"] as? Double {
            let resets = (usage["resetsAt"] as? String).flatMap { try? Date($0, strategy: .iso8601) }
            let limit: AgentUsageWindow.Limit = usage["period"] as? String == "weekly" ? .weekly : .other("Plan usage")
            snapshot.windows = [AgentUsageWindow(id: "plan", limit: limit, usedPercent: used, resetsAt: resets)]
        }
        return snapshot
    }
}
