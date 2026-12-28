import Foundation

/// The newest page on open, then everything from the oldest loaded message
/// onward, even when the connection changes or a turn spans many pages.
nonisolated struct TranscriptWindow: Codable, Sendable, Equatable {
    private static let pageSize = 60
    private static let pageBytes = 512 * 1024
    let firstID: String?
    let count: Int
    let earlierCount: Int

    init(_ messages: [TranscriptMessage], earlierCount: Int) {
        firstID = messages.first?.id
        count = messages.count
        self.earlierCount = earlierCount
    }

    static func page(in messages: [TranscriptMessage], resuming window: Self? = nil, earlier: Bool = false) -> [TranscriptMessage] {
        var start = window?.start(in: messages) ?? pageStart(in: messages, before: messages.count)
        if earlier { start = pageStart(in: messages, before: start) }
        return Array(messages[start...])
    }

    private static func pageStart(in messages: [TranscriptMessage], before end: Int) -> Int {
        let minimum = minimumStart(in: messages, before: end)
        guard minimum > 0 else { return 0 }
        // Charge each whole message in the binary wire format, including
        // prompt previews. Video references only cost their Markdown here.
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        var remaining = pageBytes
        var start = end
        while start > max(0, end - pageSize) {
            guard let bytes = try? encoder.encode(messages[start - 1]).count, bytes <= remaining else { break }
            remaining -= bytes
            start -= 1
        }
        if start == 0 { return 0 }
        if start >= minimum { return minimum }
        // Prefer a complete turn inside the budget when the cut splits one.
        return messages[start...minimum].firstIndex(where: \.startsTurn) ?? start
    }

    /// Include two answered prompts, plus any newer unfinished turn. Steers
    /// and replies started by a background event don't form extra pairs.
    private static func minimumStart(in messages: [TranscriptMessage], before end: Int) -> Int {
        guard end > 4 else { return 0 }
        var minimum = end - 4
        var answered = false
        var pairs = 0
        for index in messages[..<end].indices.reversed() {
            let message = messages[index]
            if message.role == .assistant {
                answered = !message.isWake
            } else if !message.isSteer, answered {
                minimum = min(minimum, index)
                pairs += 1
                if pairs == 2 { break }
                answered = false
            }
        }
        return minimum
    }

    private func start(in messages: [TranscriptMessage]) -> Int {
        guard earlierCount > 0 else { return 0 }
        if let firstID, let index = messages.lastIndex(where: { $0.id == firstID }) { return index }
        // Saving a turn can rename its first prompt and append replies at
        // once. Keep the old start, moving earlier if a rewind removed it.
        return min(earlierCount, max(0, messages.count - count), Self.pageStart(in: messages, before: messages.count))
    }
}

nonisolated struct TranscriptSubscription: Codable, Sendable {
    var id = UUID()
    /// Present when resuming an open view, absent when opening a fresh one.
    var window: TranscriptWindow?
    /// Reconnects retain the entire open window. A closed chat may have
    /// trimmed it differently on each device. Older peers ignore cachedPage
    /// and send a snapshot instead of patching a different suffix.
    struct CachedPage: Codable, Sendable {
        let revision: UUID
        let count: Int
    }
    var cachedPage: CachedPage?
    var cachedRevision: UUID?
}

/// Updates are ordered within one subscription. An older view or connection
/// cannot prepend rows into a new one, even if they follow the same task.
nonisolated struct TranscriptUpdate: Codable, Sendable {
    let subscription: UUID
    let base: UUID?
    var revision = UUID()
    let earlierCount: Int
    let change: Change

    enum Change: Codable, Sendable {
        case snapshot([TranscriptMessage])
        case current
        case replace(index: Int, count: Int, messages: [TranscriptMessage])
        case extend(index: Int, block: Int, utf8Count: Int, text: String, blocks: [TranscriptBlock])

        /// A page prepend, append, rewind or edit is one contiguous replacement.
        /// The common streaming case sends only the tail of the changing block.
        init(from old: [TranscriptMessage], to new: [TranscriptMessage]) {
            var start = 0
            while start < min(old.count, new.count), old[start] == new[start] { start += 1 }
            if start == old.count, start == new.count {
                self = .current
                return
            }
            var oldEnd = old.count
            var newEnd = new.count
            while oldEnd > start, newEnd > start, old[oldEnd - 1] == new[newEnd - 1] {
                oldEnd -= 1
                newEnd -= 1
            }
            if oldEnd == start + 1, newEnd == start + 1,
               let change = Self.extensionOf(old[start], to: new[start], at: start) {
                self = change
            } else {
                self = .replace(index: start, count: oldEnd - start, messages: Array(new[start..<newEnd]))
            }
        }

        private static func extensionOf(_ old: TranscriptMessage, to new: TranscriptMessage, at index: Int) -> Self? {
            var original = old
            original.blocks = new.blocks
            guard original == new else { return nil }
            var block = 0
            while block < min(old.blocks.count, new.blocks.count), old.blocks[block] == new.blocks[block] {
                block += 1
            }
            var suffix = ""
            var bytes = 0
            if block < min(old.blocks.count, new.blocks.count),
               case .text(let before, let id, let phase) = old.blocks[block],
               case .text(let after, id, phase) = new.blocks[block],
               after.utf8.starts(with: before.utf8) {
                bytes = before.utf8.count
                suffix = String(decoding: after.utf8.dropFirst(bytes), as: UTF8.self)
                block += 1
            }
            guard block > 0 else { return nil }
            return .extend(index: index, block: block, utf8Count: bytes, text: suffix, blocks: Array(new.blocks[block...]))
        }

        /// False asks the host for a fresh snapshot instead of splicing into
        /// a different base (e.g. when an edit and a feed refresh cross).
        func apply(to messages: inout [TranscriptMessage]) -> Bool {
            switch self {
            case .snapshot(let page):
                messages = page
            case .current:
                break
            case .replace(let index, let count, let replacement):
                guard index >= 0, index <= messages.count, count >= 0, count <= messages.count - index else { return false }
                messages.replaceSubrange(index..<(index + count), with: replacement)
            case .extend(let index, let block, let bytes, let suffix, let blocks):
                guard messages.indices.contains(index), block > 0, block <= messages[index].blocks.count else { return false }
                if !suffix.isEmpty {
                    guard case .text(let text, let id, let phase) = messages[index].blocks[block - 1],
                          text.utf8.count == bytes else { return false }
                    messages[index].blocks[block - 1] = .text(text + suffix, id: id, phase: phase)
                }
                messages[index].blocks.replaceSubrange(block..., with: blocks)
            }
            return true
        }
    }
}
