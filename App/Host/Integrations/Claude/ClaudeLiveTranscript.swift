import Foundation

/// A hooked session's chat: Claude's saved history plus what its hooks report as it works.
@MainActor
final class ClaudeLiveTranscript {
    private(set) var messages: [TranscriptMessage]
    private(set) var files: [String: [URL]] = [:]
    private var batches: [String: [Int: String]] = [:]

    let before: HistoryCursor?
    init(history: HistoryPage) {
        messages = history.messages
        before = history.before
    }

    func prompt(_ text: String, id: String, images: [URL] = [], isSteer: Bool = false, relay: TranscriptRelay? = nil) {
        guard !text.isEmpty || !images.isEmpty else { return }
        var messageID = ClaudeTranscript.livePromptPrefix + id
        // A steer comes with the prompt ID of the turn it joins, so it needs one of its own.
        if messages.contains(where: { $0.id == messageID }) { messageID = ClaudeTranscript.livePromptPrefix + UUID().uuidString }
        if !images.isEmpty { files[messageID] = images }
        messages.append(ClaudeTranscript.restoringAttachments(in: TranscriptMessage(
            id: messageID, role: .user, blocks: text.isEmpty ? [] : [.text(text, id: messageID)],
            imageCount: images.isEmpty ? nil : images.count, isSteer: isSteer, relay: relay, turnStartedAt: isSteer ? nil : .now)))
        trim()
    }

    func display(_ event: [String: Any]) {
        guard let id = event["message_id"] as? String, let index = event["index"] as? Int,
              let delta = event["delta"] as? String else { return }
        batches[id, default: [:]][index] = delta
        let text = (batches[id] ?? [:]).sorted { $0.key < $1.key }.map(\.value).joined()
        guard !text.isEmpty else { return }
        block(.text(text, id: "claude-display-" + id))
    }

    func tool(_ event: [String: Any]) {
        guard let id = event["tool_use_id"] as? String else { return }
        if messages.last?.role != .assistant {
            messages.append(TranscriptMessage(id: id, role: .assistant, blocks: []))
            trim()
        }
        if let block = ClaudeTranscript.block(forTool: event["tool_name"] as? String, input: event["tool_input"],
                                              directory: event["cwd"] as? String, id: id) {
            messages[messages.count - 1].blocks.append(block)
        } else {
            messages[messages.count - 1].blocks.append(.tools(count: 1, id: id))
            messages[messages.count - 1].activeToolKind = ToolActivity(tool: event["tool_name"] as? String)
        }
    }

    func toolFinished(_ id: String) -> Bool {
        guard messages.last?.blocks.last?.id == id, messages.last?.activeToolKind != nil else { return false }
        messages[messages.count - 1].activeToolKind = nil
        return true
    }

    func finish(_ text: String) {
        if !text.isEmpty, messages.last?.blocks.last?.text != text {
            block(.text(text, id: "claude-result-" + UUID().uuidString))
        }
        if messages.last?.role == .assistant {
            messages[messages.count - 1].turnEndedAt = .now
            messages[messages.count - 1].activeToolKind = nil
        }
    }

    func add(_ event: TranscriptBlock.Event) {
        block(.event(event, id: "claude-event-" + UUID().uuidString))
    }

    private func block(_ block: TranscriptBlock) {
        for index in messages.indices.reversed() {
            if let existing = messages[index].blocks.firstIndex(where: { $0.id == block.id }) {
                messages[index].blocks[existing] = block
                return
            }
        }
        if messages.last?.role == .assistant {
            messages[messages.count - 1].blocks.append(block)
        } else {
            messages.append(TranscriptMessage(id: block.id, role: .assistant, blocks: [block]))
        }
        trim()
    }

    private func trim() {
        if batches.count > 100 {
            let ids = Set(messages.flatMap(\.blocks).map(\.id))
            batches = batches.filter { ids.contains("claude-display-" + $0.key) }
        }
    }
}
