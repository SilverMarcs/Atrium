import SwiftUI

/// A task's chat, on this Mac or a paired host. Its tabs, expanded out of
/// the inspector, show in its place with a strip of them, the chat a
/// button in the corner.
struct TaskDetailView: View {
    let item: HostTask
    @Environment(AppModel.self) private var app
    /// The card over the tab shown grown to full size. It trails the chat
    /// being laid out as a card, so the card grows from the button and
    /// shrinks back into it.
    @State private var isCardExpanded = false
    /// The chat area, which the card sizes itself from and a dragged
    /// button or card settles in either bottom corner of.
    @State private var area: CGSize = .zero

    private var task: WireTask { item.task }
    private var project: Project? {
        task.workspaceID.flatMap { app.project(WorkspaceRef(hostID: item.host.id, workspaceID: $0)) }
    }

    var body: some View {
        let shown = app.shownStageTab
        let inCard = app.showsChatOverStage
        let chatHidden = shown != nil && !inCard
        // A subagent has no composer to show on its own.
        let showsChat = app.chatCardShowsChat || task.isSubagent
        let composerOnly = inCard && !showsChat
        ZStack(alignment: app.chatCorner.bottomCorner) {
            if let shown {
                StageTabView(tab: shown, project: project)
                    .environment(\.isStageExpanded, true)
                    // Each tab's own view, so one tab's state doesn't carry
                    // into the next; a page left behind goes back to its
                    // hidden window.
                    .id(shown.id)
                // Under the card, which grows over it.
                ChatOverStageButton(item: item, isCardExpanded: inCard && isCardExpanded, isComposerShown: composerOnly,
                                    corner: Bindable(app).chatCorner, areaWidth: area.width, open: openCard)
                    .padding([.top, .horizontal], ChatOverStageCard.margin)
                    .padding(.bottom, ChatOverStageCard.bottomMargin(over: shown))
            }
            chat(inCard: inCard, showsChat: showsChat)
                // Kept out of sight while a tab shows in its place.
                .outOfWindow(chatHidden)
        }
        .coordinateSpace(ChatCorner.space)
        .onGeometryChange(for: CGSize.self, of: \.size) { area = $0 }
        .safeAreaBar(edge: .top) { strip(shown: shown) }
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
        .onChange(of: BrowserTabsState(item.host.browsers.tabs(for: item.task.id), in: item, canBrowse: app.canBrowse), initial: true) {
            app.syncStageBrowsers()
        }
        .onChange(of: app.simulatorSessions, initial: true) { app.syncStageSimulators() }
        .task(id: chatHidden || composerOnly ? nil : item.id) {
            if !chatHidden && !composerOnly { await app.hosts.showTranscript(item.id) }
        }
        .toolbar {
            TaskDetailToolbar(item: item, shown: shown, project: project)
        }
        .navigationTitle(shown?.title ?? app.hosts.navigationTitle(for: item))
        .toolbar(removing: shown?.replacesTitle == true ? .title : nil)
        .modifier(ConnectionStatusSubtitle(
            hosts: [item.host],
            subtitle: shown?.subtitle ?? app.hosts.navigationSubtitle(for: item)
        ))
    }

    @ViewBuilder
    private func strip(shown: StageTab?) -> some View {
        if let stage = app.chatStage, stage.isExpanded {
            StageTabBar(stage: stage, shown: shown, isInInspector: false)
        }
    }

    /// The chat, in its place or, while a tab takes that, in a card over it
    /// or kept out of sight. One view throughout, so its timeline, composer
    /// and draft stay as they were.
    private func chat(inCard: Bool, showsChat: Bool) -> some View {
        // In a stack of its own, so the chat's identity stays inside it: the
        // toolbar would otherwise take it, and rebuild every item on each
        // chat opened.
        ZStack {
            SessionChatView(item: item, project: project)
                // A new chat's task keeps its draft's timeline once the host creates it.
                .id(app.hosts.screenID(for: item.id))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .modifier(ChatOverStageCard(area: area, isCard: inCard, isExpanded: isCardExpanded, showsChat: showsChat,
                                    bottomMargin: ChatOverStageCard.bottomMargin(over: app.shownStageTab),
                                    corner: Bindable(app).chatCorner,
                                    customSize: Bindable(app).chatCardSize,
                                    close: closeCard,
                                    collapse: { withAnimation(ChatOverStageCard.openAnimation) { app.chatCardShowsChat = false } }) {
            app.isStageExpanded = false
        })
    }

    /// ⌃Tab and ⌃⇧Tab go round the tabs, as ⌘⇧] and ⌘⇧[ do from the menu.
    private var tabShortcuts: some View {
        Group {
            Button("Show Next Tab") { app.chatStage?.cycle(by: 1) }
                .keyboardShortcut(.tab, modifiers: .control)
            Button("Show Previous Tab") { app.chatStage?.cycle(by: -1) }
                .keyboardShortcut(.tab, modifiers: [.control, .shift])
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

private struct BrowserTabsState: Equatable {
    let chat: TaskRef
    let tabs: [ObjectIdentifier]
    let canBrowse: Bool

    init(_ tabs: BrowserTabs?, in item: HostTask, canBrowse: Bool) {
        chat = item.id
        self.tabs = tabs?.tabs.map(ObjectIdentifier.init) ?? []
        self.canBrowse = canBrowse
    }
}
