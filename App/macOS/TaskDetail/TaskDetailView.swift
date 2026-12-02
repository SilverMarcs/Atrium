import SwiftUI

/// A task's chat, on this Mac or a paired host, above its editor.
struct TaskDetailView: View {
    let item: HostTask
    @Environment(AppModel.self) private var app
    /// The task last read here, so a change to the one open isn't taken as
    /// opening it.
    @State private var readRef: TaskRef?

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
            }
            chat(overBrowser: overBrowser, inCard: inCard)
            if overBrowser, !inCard {
                ChatOverBrowserButton(item: item) { app.showsChatOverBrowser = true }
                    .padding(ChatOverBrowserCard.margin)
            }
        }
        // The card opens to type in, and the chat out of sight leaves the
        // keyboard to the browser.
        .onChange(of: overBrowser && !inCard) { _, hidden in
            app.hosts.composer(for: item.id).isFocused = !hidden
        }
        .task(id: TaskReadTrigger(item)) {
            // Viewing a finished task reads it, on whichever host it's on.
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
        .modifier(ChatOverBrowserCard(isCard: inCard) { app.showsChatOverBrowser = false })
        // Kept out of sight while the browser shows in its place, so the chat
        // comes back as it was. Its replies' text views still take clicks
        // while transparent, from the browser's tabs and buttons above them,
        // so it also moves out of the window.
        .opacity(hidden ? 0 : 1)
        .allowsHitTesting(!hidden)
        .offset(x: hidden ? 100_000 : 0)
        .accessibilityHidden(hidden)
    }
}
