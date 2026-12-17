import SwiftUI

struct ContentView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.scenePhase) private var scenePhase
    @State private var searchText = ""
    @FocusState private var isSearchFocused: Bool

    var body: some View {
        @Bindable var app = app
        NavigationSplitView(columnVisibility: $app.sidebarVisibility) {
            TaskListView(searchText: searchText)
                .navigationSplitViewColumnWidth(min: 160, ideal: 200, max: 300)
                .searchable(text: $searchText, placement: .sidebar, prompt: "Filter tasks or projects")
                .searchFocused($isSearchFocused)
        } detail: {
            if app.t3.version == nil, app.selectedTask?.host.isLocal != false {
                T3ConnectionView(backend: app.t3)
            } else if app.selectedTasks.count > 1 {
                MultipleTasksSelectedView()
            } else if let task = app.selectedTask {
                TaskDetailView(item: task)
            } else {
                NewChatUnavailableView { app.selection = $0 }
            }
        }
        .toolbar {
            // The sidebar's own control goes with it, so a hidden sidebar
            // leaves the same control at the window's leading edge.
            if app.sidebarVisibility == .detailOnly {
                ToolbarItem(placement: .navigation) {
                    SidebarMenu(listsChats: true)
                }
            }
        }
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
        }
        .onChange(of: app.hosts.pendingTask) { _, ref in
            guard let ref else { return }
            app.selection = ref
            app.hosts.pendingTask = nil
        }
        .focusedSceneValue(\.isMainWindow, true)
        .onOpenURL { app.hosts.handle($0) }
        // Opened from the sidebar menu, which a hidden sidebar takes away.
        .sheet(isPresented: $app.showingProjects) { ProjectsSheet(hosts: app.hosts) }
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
