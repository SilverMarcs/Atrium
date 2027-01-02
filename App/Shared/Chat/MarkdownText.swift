import SwiftUI
import SwiftMarkdownView

/// Renders an agent's Markdown natively with TextKit, the same way LynkChat
/// does: syntax-highlighted code blocks with copy buttons, tables, quotes,
/// lists, headings, photos, videos and recordings. Media loads from the web, or
/// from the task's host for the paths an agent writes, and pages together with
/// the rest of the reply's when it's opened.
struct MarkdownText: View {
    let text: String
    @Environment(\.chatMedia) private var media

    private nonisolated struct MediaID: Hashable, Sendable {
        let host: String?
        let task: String?
        let sizes: [String: CGSize]
    }

    var body: some View {
        SwiftMarkdownView(text)
            .chatMarkdownStyle()
            // The same path means a different file in another chat or on another
            // host, and sizes can arrive after a cached snapshot.
            .markdownMedia(id: MediaID(host: media?.host.id, task: media?.taskID, sizes: media?.sizes ?? [:]),
                           // Sharp at a reply's width on any screen.
                           targetSize: 1600) { [media] image in
                guard let source = MediaSource(image.source) else { return nil }
                // A recording is titled by its file, as its caption often isn't a name.
                return source.media(titled: source.playback == .audio ? source.fileName : image.label,
                                    size: MediaPlayback.size(fromTitle: image.title),
                                    pdf: PDFMetadata.parse(image.title), in: media)
            }
            .transaction { $0.animation = nil }
    }
}

extension View {
    /// The font size and code theme chat Markdown shows in.
    func chatMarkdownStyle() -> some View {
        modifier(ChatMarkdownStyle())
    }
}

private struct ChatMarkdownStyle: ViewModifier {
    #if os(iOS)
    private let fontSize = ChatFontSize.iOS
    #else
    @AppStorage(ChatFontSize.key) private var fontSize = ChatFontSize.default
    #endif

    func body(content: Content) -> some View {
        content
            .markdownFontSize(fontSize)
            .markdownCodeTheme(light: "atom-one-light", dark: "atom-one-dark")
    }
}
