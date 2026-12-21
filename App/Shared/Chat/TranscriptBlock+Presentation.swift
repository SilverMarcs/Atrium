import Foundation

extension TranscriptBlock {
    var symbolName: String {
        if text != nil { return "text.bubble" }
        if let reporter { return reporter.event == nil ? "arrowshape.turn.up.backward" : "bell" }
        switch event {
        case .stopped: return "stop.circle"
        case .compacted: return "arrow.down.right.and.arrow.up.left"
        case nil: break
        }
        switch latestToolCall?.kind(forCount: toolCount) {
        case .command: return "terminal"
        case .read: return "doc.text"
        case .edit: return "pencil"
        case .search: return "magnifyingglass"
        case .web: return "globe"
        case .image: return "photo"
        case .agent: return "person"
        case .other, nil: return "hammer"
        }
    }

    var title: String {
        switch event {
        case .stopped: "Stopped"
        case .compacted: "Context compacted"
        case nil: reporter?.title ?? latestToolCall?.summary(count: toolCount) ?? Self.toolCalls(toolCount)
        }
    }

    static func toolCalls(_ count: Int) -> String {
        count == 1 ? "1 tool call" : "\(count) tool calls"
    }
}

extension TranscriptToolCall {
    func summary(count: Int) -> String {
        guard count > 1 else { return label(live: false) }
        switch kind(forCount: count) {
        case .command: return "Ran \(count) commands"
        case .read: return "Read \(count) files"
        case .edit: return "Made \(count) edits"
        case .search: return "Ran \(count) searches"
        case .web: return "Searched the web \(count) times"
        case .image: return "Viewed \(count) images"
        case .agent, .other: return TranscriptBlock.toolCalls(count)
        }
    }

    /// Both the footer and the Mac composer show the same activity. A
    /// command awaiting approval stays in the footer until the user responds.
    static func activity(for call: Self?, status: AgentThreadStatus) -> (title: String, command: String?)? {
        if status == .waiting { return (status.rawValue, nil) }
        guard status == .processing, let call else { return nil }
        if let command = call.commandLine { return ("Running", command) }
        return (call.label(live: true), nil)
    }

    private func label(live: Bool) -> String {
        func action(_ verb: String, _ detail: String?) -> String {
            guard let detail, !detail.isEmpty else { return verb }
            return verb + " " + detail
        }
        switch kind {
        case .command:
            return live ? "Running a command" : action("Ran", commandLine ?? "a command")
        case .image:
            let file = argument?.split(separator: "/").last.map(String.init) ?? "an image"
            return action(live ? "Viewing" : "Viewed", file)
        case .read, .edit:
            let file = argument?.split(separator: "/").last.map(String.init) ?? "a file"
            if kind == .read { return action(live ? "Reading" : "Read", file) }
            return action(live ? "Editing" : "Edited", file)
        case .search:
            return action(live ? "Searching" : "Searched", argument)
        case .web:
            return action(live ? "Searching the web" : "Searched the web", argument)
        case .agent:
            let role = name == "subAgentActivity" ? argument?.replacingOccurrences(of: "_", with: " ").capitalized : argument
            return role ?? "Subagent"
        case .other:
            let tool = (name.components(separatedBy: "__").last ?? name)
                .replacingOccurrences(of: "_", with: " ")
                .replacingOccurrences(of: "([a-z])([A-Z])", with: "$1 $2", options: .regularExpression)
            return action(tool.prefix(1).uppercased() + tool.dropFirst(), argument)
        }
    }

    /// Omit simple setup assignments so the executable fits on a phone.
    /// Leave compound shell expressions alone.
    var commandLine: String? {
        guard kind == .command, let argument else { return nil }
        let line = Self.unwrapped(argument)
        let assignment = #/^(?:export\s+)?[a-zA-Z_]\w*=(?:[\w./:~-]+|'[\w./:~-]+'|"[\w./:~$-]+");\s*/#
        var body = line[...]
        while let match = body.prefixMatch(of: assignment) {
            body = body[match.range.upperBound...]
        }
        return body.isEmpty || body == "…" ? nil : String(body)
    }

    /// Codex wraps shell commands in a quoted invocation. The host may have
    /// already clipped the closing quote from long or multiline commands.
    private static func unwrapped(_ command: String) -> String {
        let parts = command.split(maxSplits: 2, whereSeparator: \.isWhitespace)
        guard parts.count == 3, let shell = parts[0].split(separator: "/").last,
              ["sh", "zsh", "bash"].contains(shell), ["-lc", "-c"].contains(parts[1]) else { return command }
        let body = parts[2]
        guard let quote = body.first, quote == "'" || quote == "\"" else { return String(body) }
        var line = String(body.dropFirst())
        // Codex shell quoting can interrupt a single-quoted wrapper around
        // a quoted argument. Keep the argument's quotes, including on a
        // clipped first line such as a here-document declaration.
        if quote == "'" { line = line.replacing(#/'"'(?:"')?/#, with: "'") }
        if line.last == quote && !line.count(where: { $0 == quote }).isMultiple(of: 2) {
            line.removeLast()
        }
        return line
    }
}
