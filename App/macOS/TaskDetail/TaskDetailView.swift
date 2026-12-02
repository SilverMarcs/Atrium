import SwiftUI

/// A task's chat, on this Mac or a paired host, above its editor.
struct TaskDetailView: View {
    let item: HostTask
    @Environment(AppModel.self) private var app
    /// The task last read here, so a change to the one open isn't taken as
    /// opening it.
    @State private var readRef: TaskRef?
    /// The card over the browser grown to full size. It trails the chat
    /// being laid out as a card, so the card grows from the button and
    /// shrinks back into it.
    @State private var isCardExpanded = false

    private var task: WireTask { item.task }
    private var project: Project? {
        task.workspaceID.flatMap { app.project(WorkspaceRef(hostID: item.host.id, workspaceID: $0)) }
    }

    var body: some View {
        let overBrowser = app.showsBrowserInChat
        let inCard = app.showsChatOverBrowser
        ZStack(alignment: .bottomTrailing) {
            if overBrowser {
                BrowserInspectorView(item: item)
                // Under the card, which grows over it.
                ChatOverBrowserButton(item: item, isCardExpanded: inCard && isCardExpanded, open: openCard)
                    .padding(ChatOverBrowserCard.margin)
            }
            chat(overBrowser: overBrowser, inCard: inCard)
        }
        // Another chat shows its card as it was; a card left open as the
        // browser goes back to the inspector starts shrunk next time.
        .onChange(of: item.id, initial: true) { isCardExpanded = app.showsChatOverBrowser }
        .onChange(of: inCard) { _, inCard in
            if !inCard { isCardExpanded = false }
        }
        // The card opens to type in, and the chat out of sight leaves the
        // keyboard to the browser.
        .onChange(of: overBrowser && !inCard) { _, hidden in
            app.hosts.composer(for: item.id).isFocused = !hidden
        }
        .task(id: ChatReadTrigger(trigger: TaskReadTrigger(item), isHidden: overBrowser && !inCard)) {
            // Viewing a finished task reads it, on whichever host it's on;
            // out of sight behind the browser it stays unread until shown.
            guard !(overBrowser && !inCard) else { return }
            app.hosts.read(item, opening: readRef != item.id)
            readRef = item.id
        }
        .toolbar {
            TaskDetailToolbar(item: item)
        }
        .navigationTitle(app.hosts.navigationTitle(for: item))
        .modifier(ConnectionStatusSubtitle(
            hosts: [item.host],
            subtitle: app.hosts.navigationSubtitle(for: item)
        ))
        .focusedSceneValue(\.editorPanel, project?.editor)
    }

    /// The chat, in its place or, while the browser takes that, in a card
    /// over it or kept out of sight. One view throughout, so its timeline,
    /// composer and draft stay as they were.
    private func chat(overBrowser: Bool, inCard: Bool) -> some View {
        let hidden = overBrowser && !inCard
        // In a stack of its own, so the chat's identity stays inside it: the
        // toolbar would otherwise take it, and rebuild every item on each
        // chat opened.
        return ZStack {
            SessionChatView(item: item, project: project)
                // A new chat's task keeps its draft's timeline once the host creates it.
                .id(app.hosts.screenID(for: item.id))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let project {
                // Closed in the card over the browser, and kept as it was.
                BottomSheetView(project: project)
                    .frame(maxHeight: inCard ? 0 : nil)
                    .allowsHitTesting(!inCard)
                    .accessibilityHidden(inCard)
            }
        }
        .modifier(ChatOverBrowserCard(isCard: inCard, isExpanded: isCardExpanded, close: closeCard) {
            app.showBrowser(inChat: false)
        })
        // Kept out of sight while the browser shows in its place, so the chat
        // comes back as it was. Its replies' text views still take clicks
        // while transparent, from the browser's tabs and buttons above them,
        // so it also moves out of the window.
        .opacity(hidden ? 0 : 1)
        .allowsHitTesting(!hidden)
        .offset(x: hidden ? 100_000 : 0)
        .accessibilityHidden(hidden)
    }

    /// Lays the chat out as a card shrunk into the button, then grows it.
    private func openCard() {
        app.showsChatOverBrowser = true
        DispatchQueue.main.async {
            withAnimation(ChatOverBrowserCard.animation) { isCardExpanded = true }
        }
    }

    /// Shrinks the card into the button, then puts the chat out of sight.
    private func closeCard() {
        withAnimation(ChatOverBrowserCard.animation, completionCriteria: .logicallyComplete) {
            isCardExpanded = false
        } completion: {
            // Unless it opened again meanwhile.
            if !isCardExpanded { app.showsChatOverBrowser = false }
        }
    }
}

/// When to read the open chat again: as its task changes, and as it comes
/// out from behind the browser.
private struct ChatReadTrigger: Equatable {
    let trigger: TaskReadTrigger
    let isHidden: Bool
}
