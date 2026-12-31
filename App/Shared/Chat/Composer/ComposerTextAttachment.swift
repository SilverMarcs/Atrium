import Foundation

/// Text kept out of the editor and sent inline ahead of the draft.
nonisolated struct ComposerTextAttachment: Identifiable {
    enum Kind { case quote, paste }

    let id = UUID()
    let kind: Kind
    /// The passage a quote replies to; empty for a paste.
    var passage = ""
    /// A quote's reply, or the pasted text.
    var text: String

    /// A quote of `passage`, with an empty reply to write in its sheet.
    static func quote(_ passage: String) -> Self {
        Self(kind: .quote, passage: passage, text: "")
    }

    /// The passage as its sheet shows it, only its start and end when it's long.
    var passagePreview: String { passage.truncatingMiddle(to: 280) }

    /// What its card shows: a quote's passage, then its reply.
    var preview: String { kind == .quote ? passage + "\n" + text : text }

    /// A quote's passage as Markdown, followed by its reply; a paste as is.
    var prompt: String {
        guard kind == .quote else { return text }
        let quoted = passage.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            .map { $0.allSatisfy(\.isWhitespace) ? ">" : "> \($0)" }
            .joined(separator: "\n")
        let reply = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return reply.isEmpty ? quoted : quoted + "\n\n" + reply
    }

    static func prompt(attachments: [ComposerTextAttachment], draft: String) -> String {
        (attachments.map(\.prompt) + [draft.trimmingCharacters(in: .whitespacesAndNewlines)])
            .filter { !$0.isEmpty }
            .joined(separator: "\n\n")
    }
}

extension String {
    /// The start and end of a long text with an ellipsis between them, cut at
    /// a word break where there's one close by.
    nonisolated func truncatingMiddle(to limit: Int) -> String {
        guard count > limit else { return self }
        let half = limit / 2
        let wordReach = 24
        var head = prefix(half)
        var tail = suffix(half)
        if let space = head.lastIndex(where: \.isWhitespace), head.distance(from: space, to: head.endIndex) <= wordReach {
            head = head[..<space]
        }
        if let space = tail.firstIndex(where: \.isWhitespace), tail.distance(from: tail.startIndex, to: space) <= wordReach {
            tail = tail[tail.index(after: space)...]
        }
        return head.trimmingCharacters(in: .whitespacesAndNewlines) + " … " + tail.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
