import Foundation

extension TranscriptBlock {
    var symbolName: String {
        if text != nil { return "text.bubble" }
        switch event {
        case .stopped: return "stop.circle"
        case .compacted: return "arrow.down.right.and.arrow.up.left"
        case nil: return activityKind.symbol
        }
    }

    fileprivate var activityKind: (symbol: String, label: String, action: String) {
        if let reporter {
            return reporter.event == nil
                ? ("arrowshape.turn.up.backward", "Reports", "received reports")
                : ("bell", "Events", "received updates")
        }
        switch latestToolCall?.kind(forCount: toolCount) {
        case .command: return ("terminal", "Commands", "ran commands")
        case .read: return ("doc.text", "Files read", "read files")
        case .edit: return ("pencil", "Edits", "edited files")
        case .search: return ("magnifyingglass", "Searches", "searched files")
        case .web: return ("globe", "Web searches", "searched the web")
        case .image: return ("photo", "Images", "viewed images")
        case .agent: return (Subagents.systemImage, "Agents", "delegated work")
        case .other, nil: return ("hammer", "Other tools", "used tools")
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

    static func activity(for call: Self?, status: AgentThreadStatus, compact: Bool = false) -> String? {
        if status == .waiting { return status.rawValue }
        return status == .processing ? call?.label(live: true, compact: compact) : nil
    }

    private func label(live: Bool, compact: Bool = false) -> String {
        func action(_ verb: String, _ detail: String?) -> String {
            guard !compact, let detail, !detail.isEmpty else { return verb }
            return verb + " " + detail
        }
        switch kind {
        case .command:
            guard let argument else { return "Command" }
            let line = Self.unwrapped(argument)
            guard compact else { return line }
            guard let range = Self.executableRange(in: line) else { return "Command" }
            let executable = line[range].trimmingCharacters(in: CharacterSet(charactersIn: "'\""))
            return (executable as NSString).lastPathComponent
        case .image:
            return action(live ? "Viewing" : "Viewed", argument ?? "an image")
        case .read:
            return action(live ? "Reading" : "Read", argument ?? "a file")
        case .edit:
            return action(live ? "Editing" : "Edited", argument ?? "a file")
        case .search:
            return action(live ? "Searching" : "Searched", argument)
        case .web:
            return action(live ? "Searching the web" : "Searched the web", argument)
        case .agent:
            if name == "collabAgentToolCall" {
                switch argument {
                case "wait", "waitAgent", "wait_agent": return "Wait for agents"
                case "sendInput", "send_input": return "Send input to agent"
                case "resumeAgent", "resume_agent": return "Resume agent"
                case "closeAgent", "close_agent": return "Close agent"
                default: return argument ?? "Subagent"
                }
            }
            let role = name == "subAgentActivity" ? argument?.replacingOccurrences(of: "_", with: " ").capitalized : argument
            return role ?? "Subagent"
        case .other:
            let tool = (name.components(separatedBy: "__").last ?? name)
                .replacingOccurrences(of: "_", with: " ")
                .replacingOccurrences(of: "([a-z])([A-Z])", with: "$1 $2", options: .regularExpression)
            return action(tool.prefix(1).uppercased() + tool.dropFirst(), argument)
        }
    }

    /// Locate the first command for emphasis without rewriting its arguments.
    static func executableRange(in line: String) -> Range<String.Index>? {
        var body = line.drop(while: \.isWhitespace)
        let assignment = #/^(?:export\s+)?[a-zA-Z_]\w*=(?:[^\s;'"|&]+|'[^']*'|"[^"]*")(?:;\s*|\s+)/#
        while let match = body.prefixMatch(of: assignment) {
            body = body[match.range.upperBound...]
        }
        return body.prefixMatch(of: #/"[^"]+"|'[^']+'|[^\s;|&<>'"=]+/#)?.range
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

extension [TranscriptBlock] {
    var activitySummary: String {
        let actions = activityCounts.map(\.action)
        guard let first = actions.first else { return "" }
        if actions == ["read files", "searched files"] {
            return "Read and searched files"
        }
        let phrases = [first.prefix(1).uppercased() + first.dropFirst()] + actions.dropFirst()
        return phrases.formatted(.list(type: .and).locale(Locale(identifier: "en_GB")))
    }

    /// In order of first appearance, even when a later call returns to the same tool.
    var activityCounts: [(symbol: String, label: String, action: String, count: Int)] {
        var counts: [(symbol: String, label: String, action: String, count: Int)] = []
        for block in self {
            let (symbol, label, action) = block.activityKind
            let count = Swift.max(1, block.toolCount)
            if let index = counts.firstIndex(where: { $0.symbol == symbol }) {
                counts[index].count += count
            } else {
                counts.append((symbol, label, action, count))
            }
        }
        return counts
    }
}
