import SwiftMarkdownView
import SwiftUI

/// Offers Quote and Stash for text selected in the agent's replies, and
/// presents the sheet that writes or changes a quote's reply. A subagent
/// answers only to its own agent, so it offers neither.
struct ReplySelectionActions: ViewModifier {
    @Bindable var composer: TaskComposer
    let item: HostTask?

    func body(content: Content) -> some View {
        content
            #if os(macOS)
            .markdownSelectionPopover()
            #endif
            .markdownActions { [composer, item] target in
                guard case .selection(let text) = target, item?.task.isSubagent != true else { return [] }
                var actions: [MarkdownAction] = []
                // An edit doesn't take quotes.
                if composer.messageEdit == nil {
                    actions.append(MarkdownAction("Quote", systemImage: "quote.opening") { composer.quote(text) })
                }
                actions.append(MarkdownAction("Stash", systemImage: "note.text") {
                    composer.stashSelection(text)
                })
                return actions
            }
            .sheet(item: $composer.editedQuote) { quote in
                ComposerQuoteSheet(quote: quote, host: item?.host, isNew: !composer.quotes.contains { $0.id == quote.id }) {
                    composer.save($0)
                }
            }
    }
}

extension View {
    /// Lets text selected in the chat be quoted in the composer or put aside
    /// in the stash.
    func replySelectionActions(_ composer: TaskComposer, item: HostTask?) -> some View {
        modifier(ReplySelectionActions(composer: composer, item: item))
    }
}
