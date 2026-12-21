import Foundation

/// Text kept out of the editor and sent inline ahead of the draft.
nonisolated struct ComposerTextAttachment: Identifiable {
    enum Kind { case quote, paste }

    let id = UUID()
    let kind: Kind
    var text: String

    /// Add Markdown markers once, leaving a blank line for an optional reply.
    static func quote(_ passage: String) -> Self {
        let quoted = passage.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            .map { $0.allSatisfy(\.isWhitespace) ? ">" : "> \($0)" }
            .joined(separator: "\n")
        return Self(kind: .quote, text: quoted + "\n\n")
    }

    static func prompt(attachments: [ComposerTextAttachment], draft: String) -> String {
        let parts = attachments.map { $0.kind == .quote ? $0.text.trimmingCharacters(in: .newlines) : $0.text }
        return (parts + [draft.trimmingCharacters(in: .whitespacesAndNewlines)])
            .filter { !$0.isEmpty }
            .joined(separator: "\n\n")
    }
}
