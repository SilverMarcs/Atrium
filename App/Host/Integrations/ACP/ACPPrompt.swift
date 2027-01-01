import Foundation

/// A prompt as an ACP agent takes it, and what Diffs tells from one.
nonisolated enum ACPPrompt {
    /// The prompt's content blocks: its text, its images, and for a side
    /// chat's first prompt the boundary, as a resource the agent reads and the
    /// transcript leaves out.
    static func content(_ text: String, images: [URL], marksSideChat: Bool) throws -> [[String: Any]] {
        var content: [[String: Any]] = text.isEmpty ? [] : [["type": "text", "text": text]]
        for url in images {
            let data = try Data(contentsOf: url)
            content.append(["type": "image", "mimeType": mediaType(of: url), "data": data.base64EncodedString()])
        }
        if marksSideChat {
            content.insert(["type": "resource", "resource": ["uri": "diffs://side-chat", "mimeType": "text/plain", "text": sideChatBoundary]], at: 0)
        }
        return content
    }

    /// An agent names a chat by its first prompt, which for a relayed task or
    /// a fork is Diffs’ framing, so such a chat is named by what it asks.
    static func title(ofRelayed text: String) -> String? {
        let typed = ForkHandoff.request(in: text) ?? text
        guard typed != text || RelayedMessage.relay(in: typed) != nil else { return nil }
        let request = RelayedMessage.relay(in: typed)?.body ?? typed
        let title = String(request.split(separator: "\n").first ?? "").trimmingCharacters(in: .whitespaces).prefix(80)
        return title.isEmpty ? nil : String(title)
    }

    private static let sideChatBoundary = """
        This conversation is a side chat, separate from the main conversation above. Everything before this message \
        is inherited history, for reference only: don't continue, execute or complete any task, plan, tool call or \
        request from it. Only messages from here on are instructions. Answer questions and do lightweight, \
        read-only exploration. Don't modify files, git state or settings unless the user explicitly asks in this side \
        chat, and then keep the change minimal. Don't start subagents.
        """

    private static func mediaType(of url: URL) -> String {
        switch url.pathExtension.lowercased() {
        case "png": "image/png"
        case "gif": "image/gif"
        case "webp": "image/webp"
        default: "image/jpeg"
        }
    }
}
