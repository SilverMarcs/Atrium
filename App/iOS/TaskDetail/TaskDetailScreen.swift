import SwiftDictation
import SwiftMediaViewer
import SwiftUI

/// One task's conversation, with a prompt field that sends to its agent on its host.
struct TaskDetailScreen: View {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(HostDirectory.self) private var hosts
    @Environment(\.isTaskListVisible) private var isTaskListVisible
    @Environment(\.chatSync) private var sync
    @Environment(\.replaceSideChat) private var replaceSideChat
    @Environment(\.openRoute) private var openRoute
    @Environment(\.openURL) private var openURL
    @Environment(\.isPresented) private var isPresented
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    let ref: TaskRef
    /// Shared by every task the screen shows, so the composer's field
    /// geometry it tracks survives switching tasks.
    @State private var sendAnimator = PromptFlights()
    /// The task last read while on screen, so a change to the one open isn't
    /// taken as opening it.
    @State private var readRef: TaskRef?
    @State private var timelineLogs = TimelineLogs()
    /// Holds approval alerts until the viewer has closed.
    @State private var isViewingMedia = false
    @State private var links = PullRequestLinkOpener()
    @AppStorage(SendMode.key) private var sendMode = SendMode.steer

    private var host: HostClient? { hosts.host(ref.hostID) }

    /// The task a draft has become, once the host creates it, so the screen
    /// carries on with it in place.
    private var resolvedRef: TaskRef { TaskRef(hostID: ref.hostID, taskID: host?.resolvedTaskID(ref.taskID) ?? ref.taskID) }

    /// Each task keeps its own draft and images while others are shown.
    private var composer: TaskComposer { hosts.composer(for: resolvedRef) }

    /// The host's task, or what a draft shows until the host lists it.
    private var item: HostTask? { hosts.task(resolvedRef) }
    private var task: WireTask? { item?.task }

    private var composerPrompt: String {
        guard let item, !TaskDraft.isDraftID(item.task.id) else { return "Ask anything…" }
        let task = item.task
        let hasConversation = item.host.conversations.transcripts.hasContent(for: task.id)
            || item.host.conversations.pendingPrompts[task.id]?.isEmpty == false
            || task.queuedPrompt != nil
        return hasConversation ? "Ask \(item.host.info(of: task.provider).name)" : "Ask anything…"
    }

    private var isPhone: Bool { UIDevice.current.userInterfaceIdiom == .phone }
    private var newChatPlacement: ToolbarItemPlacement { isPhone ? .primaryAction : .navigation }

    /// Whether the screen is in view. A collapsed split view, as on iPhone,
    /// keeps the detail column's screen while the task list shows, and stops
    /// presenting it as soon as going back starts, before it disappears, so a
    /// new chat created meanwhile doesn't open over the list.
    private var isOnScreen: Bool { horizontalSizeClass != .compact || isPresented }

    var body: some View {
        let composer = composer
        let log = timelineLogs.log(for: resolvedRef)
        Group {
            if let item {
                TaskChatView(item: item, log: log)
                    // Replace the scroll view and its anchors together, before the first
                    // layout can apply the previous chat's offset to the new rows.
                    // A draft keeps its timeline when it becomes a task.
                    .id(hosts.screenID(for: item.id))
                    .environment(\.openURL, links.action)
                    // On iPhone the composer inset can leave very little room
                    // for the picker. Use the empty timeline up to the toolbar.
                    .overlay(alignment: .bottom) {
                        if isPhone, let draft = item.host.newChatDraft(item.task.id) {
                            NewChatPicker(hosts: hosts, host: item.host, draft: draft)
                                .disabled(composer.isSubmittingDictation)
                                .clipped()
                        }
                    }
            } else if host?.tasks == nil || host?.isConnected != true {
                if sync == .idle { ProgressView().controlSize(.large) }
            } else {
                ContentUnavailableView(
                    "Task Unavailable",
                    systemImage: "questionmark.bubble",
                    description: Text("It may still be starting, or it was deleted on its host.")
                )
            }
        }
        // A draft's chat keeps this screen once its task has an ID on the host.
        .onChange(of: item?.id, initial: true) {
            links.item = item
            links.openRoute = openRoute
            links.openOther = openURL
        }
        .onAppear {
            if isOnScreen { hosts.setVisibleTask(resolvedRef) }
        }
        .onChange(of: isOnScreen ? item?.id : nil, initial: true) { sendAnimator.visibleTask = $1 }
        .onDisappear {
            sendAnimator.visibleTask = nil
            if hosts.visibleTask == resolvedRef { hosts.setVisibleTask(nil) }
            sendAnimator.cancelAll()
            hosts.releaseComposer(for: resolvedRef)
        }
        .onChange(of: isOnScreen) { _, isOnScreen in
            if isOnScreen {
                hosts.setVisibleTask(resolvedRef)
            } else if hosts.visibleTask == resolvedRef {
                hosts.setVisibleTask(nil)
            }
        }
        .navigationTitle(title)
        .navigationSubtitle(isTaskListVisible ? subtitle : sync.failure ?? subtitle)
        .toolbarTitleDisplayMode(.inline)
        .modifier(LeadingToolbarTitle())
        .toolbar {
            if !isTaskListVisible {
                ChatSyncProgress(placement: newChatPlacement)
            }
            if let task {
                // On iPhone the new-chat button sits just left of the More menu;
                // iPad keeps it at the leading edge.
                if task.isSideChat, let item {
                    ToolbarItem(placement: newChatPlacement) {
                        NewSideChatButton(sideChat: item, open: replaceSideChat)
                    }
                } else if task.workspaceID != nil {
                    ToolbarItem(placement: newChatPlacement) {
                        Button("New Session", systemImage: "square.and.pencil") { hosts.openNewChat() }
                    }
                }
                if let item {
                    let running = task.isSideChat ? 0 : item.workingSubagents + item.runningCount
                    ToolbarItem(placement: .primaryAction) {
                        TaskMoreMenu(host: item.host, taskID: task.id, running: running, log: log)
                            .id(item.id)
                    }
                }
            }
        }
        // A subagent answers only to its own agent, so it has no composer.
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if item?.task.isSubagent != true {
                ComposerBar(item: item, sendMode: sendMode, prompt: composerPrompt) {
                    if !isPhone, let item, let draft = item.host.newChatDraft(item.task.id) {
                        NewChatPicker(hosts: hosts, host: item.host, draft: draft)
                    }
                }
            }
        }
        .composerAttachmentPickers(composer)
        .replySelectionActions(composer, item: item)
        .composerDropHandler(composer, isEnabled: item?.task.actions.contains(.attachImages) == true)
        .composerDictationLifecycle(composer)
        .environment(composer)
        .environment(sendAnimator)
        .onSMVViewerPresentation { isViewingMedia = $0 }
        .sheet(isPresented: Bindable(composer).isShowingScratchpad) {
            if let item {
                ScratchpadSheet(item: item, composer: composer)
            }
        }
        .modifier(AgentInteractionPresentation(
            requests: item?.pendingRequests ?? [],
            drafts: Bindable(composer).questionDrafts,
            respond: { interaction, decision in
                _ = try await host?.request(.task(id: interaction.taskID, action: .respond(interactionID: interaction.id, decision: decision)))
            },
            canPresent: isOnScreen && scenePhase == .active && !composer.isShowingScratchpad
                && !composer.isPickingPhotos && !composer.isTakingPhoto && !composer.isImportingFiles
                && composer.dictation.error == nil && !isViewingMedia,
            prepareToPresent: { composer.isFocused = false }
        ))
        // The screen outlives its task when another opens, so the task it
        // leaves keeps its draft for when it opens again. A new task opened
        // from the screen's draft carries on with the draft's composer.
        .onChange(of: resolvedRef) { oldRef, newRef in
            // Only a screen in view shows its new task; one kept behind the
            // task list leaves it to be shown when it's opened.
            if hosts.visibleTask == oldRef { hosts.setVisibleTask(newRef) }
            guard oldRef.hostID != newRef.hostID || host?.drafts[oldRef.taskID]?.taskID != newRef.taskID else { return }
            // A recording carries on, to finish when its task opens again.
            hosts.composer(for: oldRef).isFocused = false
            sendAnimator.cancelAll()
            hosts.releaseComposer(for: oldRef)
        }
        .followsProjectScope(of: item)
        .task(id: isOnScreen ? item.map(TaskReadTrigger.init) : nil) {
            // Viewing a finished task reads it, as selecting it does on the host.
            guard isOnScreen, let item else {
                readRef = nil
                return
            }
            hosts.read(item, opening: readRef != item.id)
            readRef = item.id
        }
    }

    private var title: String { item.map(hosts.navigationTitle) ?? "Task" }
    private var subtitle: String { item.map(hosts.navigationSubtitle) ?? "" }
}

/// Puts the inline chat title at the leading edge where the system supports it
/// (iOS 27.2+); earlier versions keep it centered.
private struct LeadingToolbarTitle: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 27.2, *) {
            content.toolbarTitleAlignment(.leading)
        } else {
            content
        }
    }
}
