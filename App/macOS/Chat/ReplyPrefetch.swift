import SwiftMarkdownView
import SwiftUI

/// Lays the timeline's finished replies out off the main thread ahead of
/// time, newest first, so a reply scrolling into view for the first time
/// doesn't typeset its Markdown on the main thread. A streaming reply is left
/// out until it finishes, since its text keeps changing.
struct ReplyPrefetch: ViewModifier {
  let rows: [ConversationRow]
  let turns: ConversationTurns
  @State private var texts: [String] = []

  func body(content: Content) -> some View {
    let finished = rows.reversed().map(\.message).filter { $0.role == .assistant && !turns.liveIDs.contains($0.id) }
    content
      .markdownPrefetch(texts)
      .onChange(of: finished, initial: true) {
        texts = finished.flatMap { AssistantReply(blocks: $0.blocks, outline: turns.outline(of: $0), isLive: false).sections.compactMap(\.text) }
      }
  }
}
