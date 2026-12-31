import SwiftUI

struct ContentView: View {
    @Environment(AppModel.self) private var app
    #if !APP_STORE
    @Environment(UpdaterManager.self) private var updater
    #endif
    @Environment(\.scenePhase) private var scenePhase
    @State private var searchText = ""
    @AppStorage("hasCompletedOnboarding") private var hasCompletedOnboarding = false
    @State private var showingOnboarding = false
    @FocusState private var isSearchFocused: Bool

    private var syncChat: TaskRef? {
        if app.showsChatOverStage && app.chatCardShowsChat { return app.selection }
        switch app.shownStageTab {
        case .sideChat(let tab): return tab.item?.id
        case .subagents(let tab): return tab.shown?.id
        case nil: return app.selection
        default: return nil
        }
    }

    var body: some View {
        @Bindable var app = app
        NavigationSplitView(columnVisibility: $app.sidebarVisibility) {
            TaskListView(searchText: searchText)
                .navigationSplitViewColumnWidth(min: 160, ideal: 200, max: 300)
                .searchable(text: $searchText, placement: .sidebar, prompt: "Filter tasks or projects")
                .searchFocused($isSearchFocused)
                .onChange(of: app.localHost?.tasks == nil) { app.openPendingAlert() }
        } detail: {
            if app.selectedTasks.count > 1 {
                MultipleTasksSelectedView()
            } else if let task = app.selectedTask {
                TaskDetailView(item: task)
            } else if app.showsOnlyHostProblem {
                HostProblemView(launcher: app.mac.launcher)
            } else {
                // An alert's chat may have been opened meanwhile.
                NewChatUnavailableView { if app.selectedTask == nil { app.selection = $0 } }
            }
        }
        .toolbar {
            // The sidebar's own control goes with it, so a hidden sidebar
            // leaves the same control at the window's leading edge.
            if app.sidebarVisibility == .detailOnly {
                ChatSyncProgress(placement: .navigation)
                ToolbarItem(placement: .navigation) {
                    SidebarMenu(listsChats: true)
                }
            }
        }
        .modifier(ChatSyncStatus(hosts: app.hosts, chat: syncChat, showsList: app.sidebarVisibility != .detailOnly))
        .task(id: app.sidebarSearchFocusRequest) {
            guard app.sidebarSearchFocusRequest > 0 else { return }
            if app.sidebarVisibility == .detailOnly {
                withAnimation { app.sidebarVisibility = .automatic }
                // The field exists once the sidebar has slid in.
                guard (try? await Task.sleep(for: .milliseconds(250))) != nil else { return }
            }
            isSearchFocused = true
        }
        .inspector(isPresented: $app.showingInspector) {
            // Shown only for a chat: see `showingInspector`.
            if let task = app.selectedTask {
                InspectorView(item: task, project: app.selectedProject)
            }
        }
        // Each chat opens with its own inspector at once. Sliding it in or out
        // there would lay out the chat that's opening again on every frame.
        // A new chat carrying on as its task is the same screen, which keeps
        // its first prompt's animations.
        .transaction(value: app.selection.map(app.hosts.screenID(for:))) { $0.disablesAnimations = true }
        // The selected project's Git status and commands back the inspector,
        // the editor's change markers and the Run command alike.
        .followsProjectScope(of: app.selectedTask)
        .task(id: app.selectedProject?.id) {
            guard let project = app.selectedProject else { return }
            await project.host.follow(.commands(workspaceID: project.workspaceID))
        }
        .onChange(of: app.selectedProject?.id, initial: true) {
            guard let project = app.selectedProject, project.opensCommandInspectorOnSelection else { return }
            project.opensCommandInspectorOnSelection = false
            app.showCommandOutput(in: project)
        }
        .onChange(of: app.selectedTask?.id, initial: true) { _, ref in
            app.hosts.setVisibleTask(ref)
        }

        .onChange(of: scenePhase, initial: true) { _, phase in
            app.hosts.setActive(phase == .active)
            if phase == .active { app.refreshTasks() }
        }
        .onChange(of: app.hosts.pendingTask) { _, ref in
            guard let ref else { return }
            app.selection = ref
            app.hosts.pendingTask = nil
            #if DEBUG
            // Development builds can open a tab at launch, such as files, changes or commands.
            if let name = ProcessInfo.processInfo.environment["DIFFS_DEBUG_TAB"],
               let kind = NewTabKind.allCases.first(where: { "\($0)".lowercased() == name.lowercased() }) {
                app.openNewTab(kind)
            }
            #endif
        }
        #if DEBUG
        .task { await app.hosts.applyDebugLaunch() }
        #endif
        .safeAreaInset(edge: .bottom, spacing: 0) { if !app.showsOnlyHostProblem { HostProblemBanner(launcher: app.mac.launcher) } }
        .focusedSceneValue(\.isMainWindow, true)
        // A pairing link from another host's Settings connects this Mac to it,
        // and ChatGPT's request to connect asks first. The menu bar item's
        // Check for Updates comes as a link too.
        .onOpenURL { url in
            #if !APP_STORE
            if url == HostLink.checkForUpdatesURL { return updater.checkForUpdates() }
            #endif
            app.handle(url)
        }
        .alert(
            "Connect ChatGPT to Diffs?",
            isPresented: Binding(get: { app.pendingAgentConnection != nil }, set: { if !$0 { app.pendingAgentConnection = nil } }),
            presenting: app.pendingAgentConnection
        ) { request in
            Button("Full Access") { app.approve(request, access: .upTo(.fullAccess)) }
            Button("Supervised") { app.approve(request, access: .upTo(.supervised)) }
            Button("Read Only") { app.approve(request, access: .readOnly) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Full Access: ChatGPT can start and prompt sessions on this Mac in any mode, and answer their questions and approvals. Supervised: sessions it hands work to ask you before edits and commands, and it can't approve them. Read Only: it can only list and read sessions. Remote access turns on so it can reach this Mac. Remove it any time in Settings → Remote.")
        }
        .alert(
            "Couldn’t connect ChatGPT",
            isPresented: Binding(get: { app.agentConnectionError != nil }, set: { if !$0 { app.agentConnectionError = nil } }),
            presenting: app.agentConnectionError
        ) { _ in
            Button("OK", role: .cancel) {}
        } message: { message in
            Text(message)
        }
        // Opened from the sidebar menu, which a hidden sidebar takes away.
        .sheet(isPresented: $app.showingProjects) { ProjectsSheet(hosts: app.hosts) }
        .sheet(isPresented: $showingOnboarding) {
            hasCompletedOnboarding = true
        } content: {
            OnboardingView()
        }
        .task {
            if !hasCompletedOnboarding { showingOnboarding = true }
        }
        .alert(
            "Replace running command?",
            isPresented: Binding(get: { app.pendingRunReplacement != nil }, set: { if !$0 { app.pendingRunReplacement = nil } }),
            presenting: app.pendingRunReplacement
        ) { pending in
            Button("Replace", role: .confirm) { pending.project.run(pending.command) }
            Button("Cancel", role: .cancel) {}
        } message: { pending in
            Text("“\(pending.command.title)” is currently running. Replacing will stop it and start a new instance.")
        }
    }
}
