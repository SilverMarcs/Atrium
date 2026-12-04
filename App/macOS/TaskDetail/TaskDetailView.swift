import SwiftUI

/// A task's chat, on this Mac or a paired host, with a strip of what else
/// its area holds: files, diffs and, when it shows there, its browser.
/// Each shows in the chat's place, with the chat a button in its corner.
struct TaskDetailView: View {
    let item: HostTask
    @Environment(AppModel.self) private var app
    /// The task last read here, so a change to the one open isn't taken as
    /// opening it.
    @State private var readRef: TaskRef?
    /// The card over the tab shown grown to full size. It trails the chat
    /// being laid out as a card, so the card grows from the button and
    /// shrinks back into it.
    @State private var isCardExpanded = false

    private var task: WireTask { item.task }
    private var project: Project? {
        task.workspaceID.flatMap { app.project(WorkspaceRef(hostID: item.host.id, workspaceID: $0)) }
    }

    var body: some View {
        let tabs = app.stageTabs
        let shown = app.shownStageTab
        let inCard = app.showsChatOverStage
        let chatHidden = shown != nil && !inCard
        ZStack(alignment: .bottomTrailing) {
            if let shown {
                StageTabView(tab: shown, project: project)
                    // Each tab's own view, so one tab's state doesn't carry
                    // into the next; a page left behind goes back to its
                    // hidden window.
                    .id(shown.id)
                // Under the card, which grows over it.
                ChatOverStageButton(item: item, isCardExpanded: inCard && isCardExpanded, open: openCard)
                    .padding([.top, .horizontal], ChatOverStageCard.margin)
                    .padding(.bottom, ChatOverStageCard.bottomMargin(over: shown))
            }
            chat(inCard: inCard)
                // Kept out of sight while a tab shows in its place, so the
                // chat comes back as it was. Its replies' text views still
                // take clicks while transparent, from the views above them,
                // so it also moves out of the window.
                .opacity(chatHidden ? 0 : 1)
                .allowsHitTesting(!chatHidden)
                .offset(x: chatHidden ? 100_000 : 0)
                .accessibilityHidden(chatHidden)
        }
        .safeAreaBar(edge: .top) { strip(tabs, shown: shown) }
        .background { tabShortcuts }
        // Another chat shows its card as it was; a card left open as the
        // chat goes back in place starts shrunk next time.
        .onChange(of: item.id, initial: true) { isCardExpanded = app.showsChatOverStage }
        .onChange(of: inCard) { _, inCard in
            if !inCard { isCardExpanded = false }
        }
        // The card opens to type in, and the chat out of sight leaves the
        // keyboard to the tab shown.
        .onChange(of: chatHidden) { _, hidden in
            app.hosts.composer(for: item.id).isFocused = !hidden
        }
        .onChange(of: BrowserTabsState(app.browsers.tabs(for: item.task.id), in: item, canBrowse: app.canBrowse), initial: true) {
            app.syncStageBrowsers()
        }
        .task(id: ChatReadTrigger(trigger: TaskReadTrigger(item), isHidden: chatHidden)) {
            // Viewing a finished task reads it, on whichever host it's on;
            // out of sight behind a tab it stays unread until shown.
            guard !chatHidden else { return }
            app.hosts.read(item, opening: readRef != item.id)
            readRef = item.id
        }
        .toolbar {
            TaskDetailToolbar(item: item, shown: shown)
        }
        .navigationTitle(shown?.title ?? app.hosts.navigationTitle(for: item))
        // A page's address takes the title's place, as in Safari.
        .toolbar(removing: shown?.isBrowser == true ? .title : nil)
        .modifier(ConnectionStatusSubtitle(
            hosts: [item.host],
            subtitle: shown?.subtitle ?? app.hosts.navigationSubtitle(for: item)
        ))
    }

    @ViewBuilder
    private func strip(_ tabs: [StageTab], shown: StageTab?) -> some View {
        if let stage = app.chatStage, !tabs.isEmpty {
            StageTabBar(stage: stage, tabs: tabs, shown: shown)
        }
    }

    /// The chat, in its place or, while a tab takes that, in a card over it
    /// or kept out of sight. One view throughout, so its timeline, composer
    /// and draft stay as they were.
    private func chat(inCard: Bool) -> some View {
        // In a stack of its own, so the chat's identity stays inside it: the
        // toolbar would otherwise take it, and rebuild every item on each
        // chat opened.
        ZStack {
            SessionChatView(item: item, project: project)
                // A new chat's task keeps its draft's timeline once the host creates it.
                .id(app.hosts.screenID(for: item.id))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .modifier(ChatOverStageCard(isCard: inCard, isExpanded: isCardExpanded,
                                    bottomMargin: ChatOverStageCard.bottomMargin(over: app.shownStageTab), close: closeCard) {
            app.showStageTab(nil)
        })
    }

    /// ⌃Tab and ⌃⇧Tab go round the strip's tabs, as ⌘⇧] and ⌘⇧[ do from
    /// the menu; ⌘W closes the tab shown.
    private var tabShortcuts: some View {
        Group {
            Button("Show Next Tab") { app.chatStage?.cycle(by: 1) }
                .keyboardShortcut(.tab, modifiers: .control)
            Button("Show Previous Tab") { app.chatStage?.cycle(by: -1) }
                .keyboardShortcut(.tab, modifiers: [.control, .shift])
            // Ahead of the menu's Close, which closes the window from the
            // chat. Not a File menu item: a group there whose items came and
            // went took the whole File menu away.
            Button("Close Tab") { if let shown = app.shownStageTab { app.chatStage?.close(shown) } }
                .keyboardShortcut("w", modifiers: .command)
                .disabled(app.shownStageTab == nil)
        }
        .disabled(app.stageTabs.isEmpty)
        .opacity(0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// Lays the chat out as a card shrunk into the button, then grows it.
    private func openCard() {
        app.showsChatOverStage = true
        DispatchQueue.main.async {
            withAnimation(ChatOverStageCard.openAnimation) { isCardExpanded = true }
        }
    }

    /// Shrinks the card into the button, then puts the chat out of sight.
    private func closeCard() {
        withAnimation(ChatOverStageCard.closeAnimation, completionCriteria: .logicallyComplete) {
            isCardExpanded = false
        } completion: {
            // Unless it opened again meanwhile.
            if !isCardExpanded { app.showsChatOverStage = false }
        }
    }
}

/// When to read the open chat again: as its task changes, and as it comes
/// out from behind a tab.
private struct ChatReadTrigger: Equatable {
    let trigger: TaskReadTrigger
    let isHidden: Bool
}

/// The chat's browser tabs as they open and close, and whether Settings
/// leaves them on, for the chat area's strip to follow.
private struct BrowserTabsState: Equatable {
    let chat: TaskRef
    let tabs: [ObjectIdentifier]
    let canBrowse: Bool

    init(_ tabs: BrowserTabs?, in item: HostTask, canBrowse: Bool) {
        chat = item.id
        self.tabs = item.host.isLocal ? tabs?.tabs.map(ObjectIdentifier.init) ?? [] : []
        self.canBrowse = canBrowse
    }
}
