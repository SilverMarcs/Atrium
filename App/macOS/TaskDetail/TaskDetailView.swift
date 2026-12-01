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
        // In a stack of its own, so the chat's identity stays inside it: the
        // toolbar below would otherwise take it, and rebuild every item on
        // each chat opened.
        ZStack {
            SessionChatView(item: item, project: project)
                // A new chat's task keeps its draft's timeline once the host creates it.
                .id(app.hosts.screenID(for: item.id))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let project {
                BottomSheetView(project: project)
            }
        }
        // Kept underneath while the browser shows in its place, so the
        // chat comes back as it was. Its replies' text views still take
        // clicks while transparent, from the browser's tabs and buttons
        // above them, so it also moves out of the window.
        .opacity(app.showsBrowserInChat ? 0 : 1)
        .allowsHitTesting(!app.showsBrowserInChat)
        .offset(x: app.showsBrowserInChat ? 100_000 : 0)
        .accessibilityHidden(app.showsBrowserInChat)
        .overlay {
            if app.showsBrowserInChat {
                BrowserInspectorView(item: item)
            }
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
}
