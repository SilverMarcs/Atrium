import Foundation

/// A session's conversation, built from the `session/update`s Antigravity
/// sends: `session/load` replays a saved one the way a turn streams, so both
/// end up as the same messages with the same IDs. Only work boundaries and live
/// activity categories are kept for tools.
nonisolated struct AntigravityConversation {
    private enum Entry {
        case prompt(text: String, imageCount: Int, isSteer: Bool, startedAt: Date? = nil)
        case reply([Part], endedAt: Date? = nil)
    }

    private enum Part {
        case text(String)
        case tool(id: String, activity: ToolActivity?)
        /// A page shown with Diffs’ `show_page` tool.
        case page(TranscriptBlock)
        /// The turn was stopped, which a replay doesn't tell.
        case stopped
    }

    private var entries: [Entry] = []
    private var promptCount = 0
    private var archivedPrompts = 0
    private var archivedCount = 0
    private var archive: FileHandle?
    private var offsets: [(start: UInt64, length: Int, count: Int)] = []
    private var mediaCounts: [Int] = []
    private var toolCallIDs: Set<String> = []
    /// The images of prompts sent from Diffs, by message ID. A replay has none.
    private var originals: [String: [URL]] = [:]
    /// Message IDs start with the session's, so a fork's own messages never
    /// share an ID with those it shows from the chat it came from.
    private let sessionID: String

    init(sessionID: String) {
        self.sessionID = sessionID
    }

    var hasPrompts: Bool {
        promptCount > 0
    }

    var count: Int { archivedCount + entries.count }

    /// ACP replays a whole session. Seal completed turns into an anonymous
    /// file as they arrive and keep only the mutable tail in memory.
    private mutating func archiveIfNeeded() {
        guard entries.count >= 40,
              let cut = entries.indices.dropFirst(20).first(where: {
                  if case .prompt = entries[$0] { return true }
                  return false
              }) else { return }
        do {
            if archive == nil {
                let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
                guard FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600]) else { return }
                defer { try? FileManager.default.removeItem(at: url) }
                archive = try FileHandle(forUpdating: url)
            }
            guard let archive else { return }
            let rows = rendered(entries.prefix(cut))
            let data = try PropertyListEncoder().encode(rows)
            let start = try archive.seekToEnd()
            try archive.write(contentsOf: data)
            offsets.append((start, data.count, rows.count))
            archivedCount += rows.count
            archivedPrompts += rows.filter { $0.role == .user }.count
            entries.removeFirst(cut)
        } catch {
            // Keep the source rows if storage is unavailable.
        }
    }

    func page(before end: Int?, excluding inherited: Int, activeTools: [String: Bool] = [:]) throws -> HistoryPage {
        let end = min(end ?? count, count)
        guard end > inherited else { return HistoryPage(messages: []) }
        var rows: [TranscriptMessage] = []
        var position = end
        if end > archivedCount {
            rows = rendered(entries.prefix(end - archivedCount), activeTools: activeTools)
            position = archivedCount
        }
        var upper = archivedCount
        for offset in offsets.reversed() {
            if position <= inherited || rows.count >= 20 { break }
            let start = upper - offset.count
            defer { upper = start }
            guard start < position, let archive else { continue }
            try archive.seek(toOffset: offset.start)
            let data = try archive.read(upToCount: offset.length) ?? Data()
            let saved = try PropertyListDecoder().decode([TranscriptMessage].self, from: data)
            rows.insert(contentsOf: saved.prefix(position - start), at: 0)
            position = start
        }
        rows = Array(rows.suffix(end - inherited))
        for i in rows.indices where rows[i].role == .user && rows[i].imageCount == nil {
            if let n = Self.ordinal(ofPrompt: rows[i].id), mediaCounts.indices.contains(n - 1), mediaCounts[n - 1] > 0 {
                rows[i].imageCount = mediaCounts[n - 1]
            }
        }
        return HistoryPage(messages: rows, before: end - rows.count > inherited ? .antigravity(end - rows.count) : nil)
    }

    private func rendered(_ entries: ArraySlice<Entry>, activeTools: [String: Bool] = [:]) -> [TranscriptMessage] {
        var messages: [TranscriptMessage] = []
        var ordinal = archivedPrompts
        for entry in entries {
            switch entry {
            case .prompt(let text, let imageCount, let isSteer, let startedAt):
                ordinal += 1
                let id = promptID(ordinal)
                messages.append(TranscriptMessage(
                    id: id, role: .user, blocks: text.isEmpty ? [] : [.text(text, id: id)],
                    imageCount: imageCount == 0 ? nil : imageCount, editTarget: isSteer ? nil : id, isSteer: isSteer, turnStartedAt: startedAt))
            case .reply(let parts, let endedAt):
                let id = "\(sessionID).a\(ordinal)"
                var blocks: [TranscriptBlock] = []
                var activity: ToolActivity?
                for (index, part) in parts.enumerated() {
                    switch part {
                    case .text(let text): blocks.append(.text(text, id: "\(id).\(index)"))
                    case .tool(let toolID, let kind):
                        blocks.append(.tools(count: 1, id: "\(id).\(index)"))
                        activity = activeTools[toolID] == nil ? nil : kind
                    case .page(let page): blocks.append(page)
                    case .stopped: blocks.append(.event(.stopped, id: "\(id).\(index)"))
                    }
                }
                messages.append(TranscriptMessage(id: id, role: .assistant, blocks: blocks, turnEndedAt: endedAt, activeToolKind: activity))
            }
        }
        return messages
    }

    /// Adds a prompt sent from Diffs. A steer joins the turn in progress.
    mutating func send(_ text: String, images: [URL], isSteer: Bool, startedAt: Date? = nil) {
        archiveIfNeeded()
        entries.append(.prompt(text: text, imageCount: images.count, isSteer: isSteer, startedAt: startedAt))
        promptCount += 1
        if !images.isEmpty { originals[promptID(promptCount)] = images }
    }

    func files(ofPrompt messageID: String) -> [URL] { originals[messageID] ?? [] }

    /// An edit must never silently resend a subset of the originals.
    static func readImages(_ urls: [URL], only index: Int?) throws -> [Data] {
        if let index {
            guard urls.indices.contains(index) else { return [] }
            return [try Data(contentsOf: urls[index])]
        }
        return try urls.map { try Data(contentsOf: $0) }
    }

    mutating func restoreMediaCounts(_ counts: [Int]) { mediaCounts = counts }

    mutating func finish() {
        guard case .reply(let parts, _)? = entries.last else { return }
        entries[entries.count - 1] = .reply(parts, endedAt: .now)
    }

    mutating func stop() {
        appendToReply { $0.append(.stopped) }
    }

    /// Applies a `session/update`, and returns whether the messages changed.
    mutating func apply(_ update: [String: Any]) -> Bool {
        switch update["sessionUpdate"] as? String {
        case "user_message_chunk":
            if (update["content"] as? [String: Any])?["type"] as? String == "image" {
                if case .prompt(let previous, let count, let isSteer, let startedAt)? = entries.last {
                    entries[entries.count - 1] = .prompt(text: previous, imageCount: count + 1, isSteer: isSteer, startedAt: startedAt)
                } else {
                    send("", images: [], isSteer: false)
                    entries[entries.count - 1] = .prompt(text: "", imageCount: 1, isSteer: false)
                }
                return true
            }
            // A resource Diffs sent with a prompt, such as a side chat's boundary, replays as its own piece.
            guard let text = Self.text(in: update), !text.hasPrefix("Content of diffs://"), !text.hasPrefix("Content of atrium://") else { return false }
            // A replayed prompt can arrive in pieces.
            if case .prompt(let previous, let imageCount, let isSteer, let startedAt)? = entries.last {
                entries[entries.count - 1] = .prompt(text: previous + text, imageCount: imageCount, isSteer: isSteer, startedAt: startedAt)
            } else {
                send(text, images: [], isSteer: false)
            }
            return true
        case "agent_message_chunk":
            guard let text = Self.text(in: update), !text.isEmpty else { return false }
            if case .reply(let parts, _)? = entries.last, case .text(let previous)? = parts.last {
                appendToReply { parts in
                    parts[parts.count - 1] = .text(previous + text)
                }
                return true
            }
            // Antigravity prefixes later planner responses with blank lines for plain-text streams;
            // strip them when starting a new block after tool calls so Steps rows don't show leading blanks.
            let trimmed = String(text.drop(while: \.isNewline))
            guard !trimmed.isEmpty else { return false }
            appendToReply { parts in
                parts.append(.text(trimmed))
            }
            return true
        case "tool_call":
            guard let id = update["toolCallId"] as? String, toolCallIDs.insert(id).inserted else { return false }
            if let page = ChatPages.page(forTool: update["name"] as? String, arguments: update["rawInput"], id: "\(sessionID).\(id)") {
                appendToReply { $0.append(.page(page)) }
                return true
            }
            let kind: ToolActivity? = switch update["kind"] as? String {
            case "read": .read
            case "edit", "move", "delete": .edit
            case "search": .search
            default: nil
            }
            let activity = ToolActivity(tool: update["name"] as? String) ?? kind
            appendToReply { $0.append(.tool(id: id, activity: activity)) }
            return true
        default:
            return false
        }
    }

    private mutating func appendToReply(_ change: (inout [Part]) -> Void) {
        var parts: [Part] = []
        if case .reply(let existing, let endedAt)? = entries.last {
            // A reactive wake continues the same reply. Its prompt timestamp
            // would count the idle gap as work, so discard it on reopening.
            if endedAt != nil {
                for index in entries.indices.reversed() {
                    if case .prompt(let text, let images, false, _) = entries[index] {
                        entries[index] = .prompt(text: text, imageCount: images, isSteer: false)
                        break
                    }
                }
            }
            parts = existing
            entries.removeLast()
        }
        change(&parts)
        entries.append(.reply(parts))
    }

    private static func text(in update: [String: Any]) -> String? {
        guard let content = update["content"] as? [String: Any], content["type"] as? String == "text" else { return nil }
        return content["text"] as? String
    }

    private func promptID(_ ordinal: Int) -> String { "\(sessionID).u\(ordinal)" }

    /// A prompt's place among the prompts, from 1, by its message ID.
    static func ordinal(ofPrompt messageID: String) -> Int? {
        messageID.split(separator: ".").last.flatMap { $0.first == "u" ? Int($0.dropFirst()) : nil }
    }
}
