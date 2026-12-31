import Foundation

/// A file attached to a prompt other than as an image, such as a PDF or an
/// archive. The host saves it as it is, under its name, and the prompt starts
/// with a reference to it for the agent to read.
nonisolated struct PromptFile: Codable, Sendable {
    var name: String
    var data: Data
}

/// The `@"<path>"` lines through which a prompt hands its agent attached
/// files, in the form Claude reads as file references. Other agents see the
/// path and read the file themselves.
nonisolated enum PromptReference {
    /// The folder in the host's media where each prompt file has a folder of
    /// its own, named by a UUID, so it keeps its name.
    static let filesFolder = "PromptFiles"

    static func line(for path: String) -> String {
        "@\"" + path.replacing("\\", with: "\\\\").replacing("\"", with: "\\\"") + "\""
    }

    /// The path a reference line names, or nil for any other line.
    static func path(in line: Substring) -> String? {
        guard line.count > 3, line.hasPrefix("@\""), line.hasSuffix("\"") else { return nil }
        return String(line.dropFirst(2).dropLast()).replacing("\\\"", with: "\"").replacing("\\\\", with: "\\")
    }

    /// `text` with a reference to each file. They lead, except after a slash
    /// command, which Claude recognizes only at the start of a prompt.
    static func prompt(_ text: String, attaching paths: [String]) -> String {
        let references = paths.map(line(for:))
        let text = text.isEmpty ? [] : [text]
        return (text.first?.first == "/" ? text + references : references + text).joined(separator: "\n")
    }

    /// Takes the references to saved prompt files out of a prompt to show
    /// them as files. Only whole lines naming a file in a `PromptFiles/<UUID>/`
    /// folder count, so the user's own references and prose stay as written,
    /// while prompts queued together or after a slash command still show
    /// their files.
    static func files(in text: String) -> (paths: [String], text: String) {
        guard text.contains("/\(filesFolder)/") else { return ([], text) }
        var paths: [String] = []
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).filter { line in
            guard let path = path(in: line), isPromptFile(path) else { return true }
            paths.append(path)
            return false
        }
        guard !paths.isEmpty else { return ([], text) }
        return (paths, lines.joined(separator: "\n").trimmingCharacters(in: .newlines))
    }

    private static func isPromptFile(_ path: String) -> Bool {
        let components = path.split(separator: "/", omittingEmptySubsequences: false)
        guard path.hasPrefix("/"), components.count >= 4 else { return false }
        return components[components.count - 3] == filesFolder
            && UUID(uuidString: String(components[components.count - 2])) != nil
            && !components[components.count - 1].isEmpty
    }
}
