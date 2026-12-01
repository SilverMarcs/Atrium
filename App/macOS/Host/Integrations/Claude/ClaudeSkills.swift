import Foundation

/// Lists the skills Claude offers in a folder by asking Claude, which applies its
/// own rules for user, project, plugin and synced skills.
@MainActor
enum ClaudeSkills {
    static func list(directory: String) async throws -> [AgentSkill] {
        let request = #"{"type":"control_request","request_id":"atrium","request":{"subtype":"initialize"}}"# + "\n"
        let output = try await IntegrationProcess.run("claude", arguments: [
            "-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose", "--no-session-persistence",
            "--settings", #"{"disableAllHooks":true}"#
        ], directory: directory, input: Data(request.utf8), timeout: .seconds(30))
        let response = output.split(separator: UInt8(ascii: "\n")).lazy
            .compactMap { try? JSONDecoder().decode(ClaudeInitializeResponse.self, from: Data($0)) }
            .first { $0.type == "control_response" && $0.requestID == "atrium" }
        guard let commands = response?.commands else {
            throw IntegrationError(message: "Claude did not list its skills.")
        }
        // Built-in commands drive Claude's terminal UI; the rest are skills.
        return commands
            .compactMap { command in
                guard command.builtin != true, let name = command.name, !name.isEmpty else { return nil }
                return AgentSkill(name: name, description: command.description ?? "")
            }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}
