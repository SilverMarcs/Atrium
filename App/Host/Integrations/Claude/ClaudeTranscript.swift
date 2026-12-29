import Foundation

/// Turns Claude Code transcript lines (`~/.claude/projects/…/<session>.jsonl`) into
/// transcript messages. Each user prompt starts a message; everything the agent
/// writes or runs until the next prompt joins one assistant message.
nonisolated enum ClaudeTranscript {
    /// Before its turn is saved, a prompt its hook reported is shown under the
    /// hook's prompt ID, which every record Claude saves for the turn carries,
    /// except a steer, which gets an ID of its own.
    static let livePromptPrefix = "claude-prompt-"

    /// Whether `record` is the prompt shown as `messageID`: by its own ID once
    /// its turn is saved, or by its prompt ID while the turn is live.
    static func isPrompt(_ record: [String: Any], shownAs messageID: String) -> Bool {
        if record["uuid"] as? String == messageID { return true }
        guard messageID.hasPrefix(livePromptPrefix), let promptID = record["promptId"] as? String else { return false }
        return livePromptPrefix + promptID == messageID
    }

    /// Reads the original embedded bytes, before display thumbnails are made.
    static func imageData(in record: [String: Any]) -> [Data] {
        if let message = record["message"] as? [String: Any], let content = message["content"] as? [[String: Any]] {
            return content.compactMap { block in
                guard block["type"] as? String == "image", let source = block["source"] as? [String: Any],
                      let data = source["data"] as? String else { return nil }
                return Data(base64Encoded: data)
            }
        }
        if let attachment = record["attachment"] as? [String: Any], attachment["type"] as? String == "file",
           let content = attachment["content"] as? [String: Any], content["type"] as? String == "image",
           let file = content["file"] as? [String: Any], let data = file["base64"] as? String,
           let decoded = Data(base64Encoded: data) { return [decoded] }
        return []
    }

    private static let userMarker = Data(#""type":"user""#.utf8)
    private static let toolResultMarker = Data(#""type":"tool_result""#.utf8)
    private static let attachmentMarker = Data(#""type":"attachment""#.utf8)
    private static let queuedCommandMarker = Data(#""type":"queued_command""#.utf8)
    private static let stopMarker = Data(#""subtype":"stop_hook_summary""#.utf8)

    /// The conversation of the lines, oldest first. A prompt starts a message
    /// of its own, and nothing after it changes the messages before it. A
    /// subagent's transcript is all sidechain records, which a session's leaves out.
    static func messages(fromLines lines: some Sequence<Data>, sidechain: Bool = false) -> [TranscriptMessage] {
        var messages: [TranscriptMessage] = []
        var referencedPreviews: [String: [String: Data]] = [:]
        var assistant: TranscriptMessage?
        func flushAssistant() {
            if let assistant, !assistant.blocks.isEmpty { messages.append(assistant) }
            assistant = nil
        }
        func add(_ event: TranscriptBlock.Event, id: String) {
            if assistant == nil { assistant = TranscriptMessage(id: id, role: .assistant, blocks: []) }
            assistant?.blocks.append(.event(event, id: id))
        }
        for line in lines {
            guard let record = record(in: line, sidechain: sidechain), let uuid = record["uuid"] as? String else { continue }
            let message = record["message"] as? [String: Any]
            switch record["type"] as? String {
            case "system":
                if record["subtype"] as? String == "compact_boundary" { add(.compacted, id: uuid) }
            case "user":
                if isInterruption(message?["content"]) { add(.stopped, id: uuid); continue }
                let images = imageData(in: record).compactMap { TranscriptImage.thumbnail($0) }
                let typed = prompt(message?["content"]).map { isCoordinatorMessage(record) ? (text: coordinatorText($0.text), relay: $0.relay) : $0 }
                let text = images.isEmpty ? typed?.text ?? "" : PromptAttachments.references(in: typed?.text ?? "").text
                guard !text.isEmpty || !images.isEmpty else { continue }
                flushAssistant()
                messages.append(TranscriptMessage(id: uuid, role: .user, blocks: text.isEmpty ? [] : [.text(text, id: uuid)], images: images.isEmpty ? nil : images,
                                                  editTarget: uuid, relay: typed?.relay))
            case "attachment":
                if let attachment = record["attachment"] as? [String: Any], attachment["type"] as? String == "file",
                   let content = attachment["content"] as? [String: Any], content["type"] as? String == "image",
                   let file = content["file"] as? [String: Any], let encoded = file["base64"] as? String,
                   encoded.utf8.count <= 28 * 1024 * 1024, let data = Data(base64Encoded: encoded),
                   let preview = TranscriptImage.thumbnail(data), let user = messages.lastIndex(where: { $0.role == .user }) {
                    if let filename = attachment["filename"] as? String,
                       let file = PromptAttachments.references(in: messages[user].blocks.first?.text ?? "").files.first(where: {
                           $0.path == filename || $0.lastPathComponent == filename
                       }) {
                        // Keep owned references until the whole prompt is assembled,
                        // so embedded and file-backed images retain their send order.
                        referencedPreviews[messages[user].id, default: [:]][file.path] = preview
                        continue
                    }
                    messages[user].images = (messages[user].images ?? []) + [preview]
                    if let filename = attachment["filename"] as? String {
                        messages[user].blocks = messages[user].blocks.compactMap { block in
                            guard case .text(let text, let id, _) = block else { return block }
                            let stripped = text.replacing("@\"\(filename)\"", with: "").replacing("@\(filename)", with: "")
                                .trimmingCharacters(in: .whitespacesAndNewlines)
                            return stripped.isEmpty ? nil : .text(stripped, id: id)
                        }
                    }
                    continue
                }
                // A prompt sent while the agent works joins its turn as an attachment.
                guard let prompt = steeringPrompt(record["attachment"]) else { continue }
                flushAssistant()
                messages.append(TranscriptMessage(id: uuid, role: .user, blocks: [.text(prompt.text, id: uuid)], editTarget: uuid, isSteer: true, relay: prompt.relay))
            case "assistant":
                var blocks = assistant?.blocks ?? []
                for (index, content) in (message?["content"] as? [[String: Any]] ?? []).enumerated() {
                    append(content, id: "\(uuid).\(index)", directory: record["cwd"] as? String, to: &blocks)
                }
                guard !blocks.isEmpty else { continue }
                if assistant == nil { assistant = TranscriptMessage(id: uuid, role: .assistant, blocks: []) }
                assistant?.blocks = blocks
            default:
                continue
            }
        }
        flushAssistant()
        messages = messages.map { restoringAttachments(in: $0, embeddedPreviews: referencedPreviews[$0.id] ?? [:]) }
        return messages
    }

    /// Claude may leave Diffs’ image references as plain text and read the
    /// files with a tool. Restore those prompts without relying on a separate
    /// provider attachment record, in saved history and live hook messages alike.
    static func restoringAttachments(in message: TranscriptMessage, embeddedPreviews: [String: Data] = [:]) -> TranscriptMessage {
        guard message.role == .user, message.relay == nil,
              case .text(let text, let id, _) = message.blocks.first else { return message }
        let attachments = PromptAttachments.references(in: text)
        guard !attachments.files.isEmpty else { return message }
        var restored = message
        var images = message.images ?? []
        var unavailable = false
        for file in attachments.files {
            if let image = embeddedPreviews[file.path] ?? TranscriptImage.thumbnail(at: file) { images.append(image) }
            else { unavailable = true }
        }
        let displayText = ([unavailable ? String(localized: "[Image unavailable]") : "", attachments.text])
            .filter { !$0.isEmpty }.joined(separator: "\n")
        restored.blocks.removeFirst()
        if !displayText.isEmpty { restored.blocks.insert(.text(displayText, id: id), at: 0) }
        restored.images = images.isEmpty ? nil : images
        return restored
    }

    /// Whether the line is a prompt, which starts a turn. Most lines are agent
    /// output or tool results, which are ruled out without decoding them.
    static func startsTurn(_ line: Data) -> Bool {
        let isPrompt = contains(userMarker, in: line) && !contains(toolResultMarker, in: line)
        let isSteering = contains(attachmentMarker, in: line) && contains(queuedCommandMarker, in: line)
        guard isPrompt || isSteering, let record = record(in: line) else { return false }
        switch record["type"] as? String {
        case "user":
            guard let prompt = prompt((record["message"] as? [String: Any])?["content"]) else { return !imageData(in: record).isEmpty }
            return startsTurn(prompt)
        case "attachment": return steeringPrompt(record["attachment"]).map(startsTurn) ?? false
        default: return false
        }
    }

    /// Only prompts start a turn here, which can be rewound to: agents and
    /// background work reporting back join the turn before them, even one
    /// the agent woke up to on its own.
    private static func startsTurn(_ prompt: (text: String, relay: TranscriptRelay?)) -> Bool {
        prompt.relay?.kind != .results && !RelayedMessage.isResults(prompt.text)
    }

    /// The identifier of the record Claude saves once a turn's Stop hooks finish.
    /// Claude saves records in order, so everything the turn wrote before it is saved too.
    static func stopID(_ line: Data) -> String? {
        guard contains(stopMarker, in: line), let record = record(in: line), record["type"] as? String == "system",
              record["subtype"] as? String == "stop_hook_summary" else { return nil }
        return record["uuid"] as? String
    }

    /// A byte search, since tool results can make a line megabytes long.
    private static func contains(_ marker: Data, in line: Data) -> Bool {
        line.withUnsafeBytes { line in
            marker.withUnsafeBytes { marker in
                memmem(line.baseAddress, line.count, marker.baseAddress, marker.count) != nil
            }
        }
    }

    /// Whether a user turn is the notice Claude saves where it was stopped.
    static func isInterruption(_ content: Any?) -> Bool {
        let text = content as? String
            ?? (content as? [[String: Any]])?.first { $0["type"] as? String == "text" }?["text"] as? String
        return text?.hasPrefix("[Request interrupted") == true
    }

    /// The line's record, unless it was injected, is the summary Claude goes on
    /// from after a compaction, or belongs to a sub-agent
    /// when reading its session, or to the session when reading a sub-agent.
    /// A subagent's later instructions from its session are kept, though Claude
    /// marks them injected.
    private static func record(in line: Data, sidechain: Bool = false) -> [String: Any]? {
        guard let record = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
              (record["isSidechain"] as? Bool == true) == sidechain,
              record["isMeta"] as? Bool != true || isCoordinatorMessage(record),
              record["isCompactSummary"] as? Bool != true else { return nil }
        return record
    }

    // MARK: - Claude's frames

    /// What a user turn says: a prompt typed, pasted or relayed by Diffs, or
    /// subagents reporting back and background work telling the agent what
    /// happened, with the relay naming them. Nil for tool results,
    /// slash-command output, injected context and other sessions' messages.
    static func prompt(_ content: Any?) -> (text: String, relay: TranscriptRelay?)? {
        let text: String
        if let string = content as? String {
            text = string
        } else if let blocks = content as? [[String: Any]] {
            guard !blocks.contains(where: { $0["type"] as? String == "tool_result" }) else { return nil }
            text = blocks.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined(separator: "\n")
        } else {
            return nil
        }
        let trimmed = unwrappingPastes(text).trimmingCharacters(in: .whitespacesAndNewlines)
        let notices = notifications(in: trimmed)
        if !notices.isEmpty {
            return (notices.map(\.text).joined(separator: "\n\n---\n\n"), TranscriptRelay(kind: .results, senders: notices.map(\.sender)))
        }
        if let skill = skillInvocation(trimmed) { return (skill, nil) }
        guard !trimmed.isEmpty, !isWrapped(trimmed), !isInterruption(trimmed), !isPeerMessage(trimmed) else { return nil }
        return (trimmed, nil)
    }

    /// The tags Claude wraps its own context, notifications and command output
    /// in. Anything else starting with `<` is what the user typed or pasted.
    private static let wrapperTags: Set = [
        "command-name", "command-message", "command-args", "local-command-stdout", "local-command-stderr",
        "local-command-caveat", "bash-input", "bash-stdout", "bash-stderr", "task-notification", "agent-message",
        "system-reminder", "artifact-content-authored-by-others"
    ]

    /// A skill run from the prompt, as it was typed. Claude saves one starting
    /// with `<command-message>`; its built-in commands, such as the `/context`
    /// Diffs runs to fork, start with `<command-name>` and stay hidden.
    private static func skillInvocation(_ text: String) -> String? {
        guard text.hasPrefix("<command-message>"), let name = element("command-name", in: text[...]) else { return nil }
        let arguments = element("command-args", in: text[...]) ?? ""
        return arguments.isEmpty ? name : "\(name) \(arguments)"
    }

    private static func isWrapped(_ text: String) -> Bool {
        text.hasPrefix("<") && wrapperTags.contains(String(text.dropFirst().prefix { $0.isLetter || $0 == "-" || $0 == "_" }))
    }

    /// Claude saves a long paste between `<pasted_content id="…">` and
    /// `</pasted_content id="…">` lines; the prompt shows just what was pasted.
    private static func unwrappingPastes(_ text: String) -> String {
        guard text.contains("<pasted_content ") else { return text }
        return text.split(separator: "\n", omittingEmptySubsequences: false).filter { line in
            !((line.hasPrefix("<pasted_content ") || line.hasPrefix("</pasted_content")) && line.hasSuffix(">"))
        }.joined(separator: "\n")
    }

    /// A prompt that joined a turn mid-way: one typed or relayed, a subagent
    /// reporting back, or a subagent's instruction from its session. Nil for other
    /// task notifications and messages from other sessions.
    private static func steeringPrompt(_ attachment: Any?) -> (text: String, relay: TranscriptRelay?)? {
        guard let attachment = attachment as? [String: Any], attachment["type"] as? String == "queued_command" else { return nil }
        switch ((attachment["origin"] as? [String: Any])?["kind"] as? String ?? "human", attachment["commandMode"] as? String) {
        case ("human", "prompt"), (_, "task-notification"), ("coordinator", _): return prompt(attachment["prompt"])
        default: return nil
        }
    }

    /// What each task notification tells the agent: a subagent that finished,
    /// with its report, or by Claude's summary what happened to a background
    /// command, a monitor or a subagent that hasn't reported yet.
    private static func notifications(in text: String) -> [(sender: TranscriptRelay.Sender, text: String)] {
        guard text.hasPrefix("<task-notification>") else { return [] }
        return text.split(separator: "</task-notification>").compactMap { notification in
            guard let summary = element("summary", in: notification) else { return nil }
            if summary.hasPrefix("Agent \"") {
                let quoted = summary.dropFirst("Agent \"".count)
                if let end = quoted.lastIndex(of: "\""),
                   [" finished", " completed", " failed"].contains(String(quoted[quoted.index(after: end)...])) {
                    let agent = xmlUnescaped(String(quoted[..<end]))
                    return (.init(name: "\(AgentProvider.claude.name) · \(agent)"), element("result", in: notification) ?? "")
                }
            }
            let event = xmlUnescaped(summary)
            return (.init(name: AgentProvider.claude.name, event: event), event)
        }
    }

    /// A message from another of the user's Claude sessions, such as a subagent
    /// handing back its report: its task notification stands for it.
    private static func isPeerMessage(_ text: String) -> Bool {
        let lines = text.split(separator: "\n", maxSplits: 2, omittingEmptySubsequences: false)
        guard let first = lines.first else { return false }
        return first.hasPrefix("<agent-message ")
            || first == "Another Claude session sent a message:" && lines.count > 1 && lines[1].hasPrefix("<agent-message ")
    }

    private static func isCoordinatorMessage(_ record: [String: Any]) -> Bool {
        (record["origin"] as? [String: Any])?["kind"] as? String == "coordinator"
    }

    /// An instruction a subagent took between turns, without the line Claude
    /// introduces it with and the reminder it closes with.
    private static func coordinatorText(_ text: String) -> String {
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        if lines.first?.hasPrefix("The coordinator sent a message") == true { lines.removeFirst() }
        if lines.last == "Address this before completing your current task." { lines.removeLast() }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func element(_ name: String, in text: Substring) -> String? {
        guard let start = text.range(of: "<\(name)>"), let end = text.range(of: "</\(name)>", range: start.upperBound..<text.endIndex) else { return nil }
        return text[start.upperBound..<end.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func xmlUnescaped(_ text: String) -> String {
        text.replacing("&quot;", with: "\"").replacing("&lt;", with: "<").replacing("&gt;", with: ">").replacing("&amp;", with: "&")
    }

    // MARK: - Tool calls

    /// The block a tool call shows as: the images, audio and video `SendUserFile` sent, written
    /// as Markdown, or the report a subagent hands back, which closes its
    /// reply. Nil for a call that's only counted.
    static func block(forTool name: String?, input: Any?, directory: String?, id: String) -> TranscriptBlock? {
        if let page = ChatPages.page(forTool: name, arguments: input, id: id) { return page }
        switch name {
        case "SubagentHandback":
            guard let report = (input as? [String: Any])?["message"] as? String,
                  !report.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return .text(report, id: id)
        case "SendUserFile":
            guard let input = input as? [String: Any] else { return nil }
            // Audio and video show the way images do, and play.
            let images = (input["files"] as? [String] ?? []).filter {
                TranscriptImage.fileExtensions.contains(URL(filePath: $0).pathExtension.lowercased()) || MediaPlayback(path: $0) != nil
            }
            guard !images.isEmpty else { return nil }
            let caption = (input["caption"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let markdown = images.map { file in
                let path = directory.map { TranscriptMedia.resolve(file, in: $0) } ?? file
                return MediaSource.markdownImage(path: path, alt: URL(filePath: file).lastPathComponent)
            }
            return .text(((caption.isEmpty ? [] : [caption]) + markdown).joined(separator: "\n\n"), id: id)
        default:
            return nil
        }
    }

    private static func append(_ content: [String: Any], id: String, directory: String?, to blocks: inout [TranscriptBlock]) {
        switch content["type"] as? String {
        case "text":
            guard let text = content["text"] as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            blocks.append(.text(text, id: id))
        case "tool_use":
            if let block = block(forTool: content["name"] as? String, input: content["input"], directory: directory, id: id) {
                blocks.append(block)
            } else {
                // Match the live hook and the background task's tool_use_id after the turn is saved.
                let call = TranscriptToolCall(name: content["name"] as? String, arguments: content["input"])
                blocks.appendToolCall(call, id: content["id"] as? String ?? id)
            }
        default:
            break
        }
    }
}
