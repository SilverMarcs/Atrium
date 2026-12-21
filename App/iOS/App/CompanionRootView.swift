import SwiftUI

struct CompanionRootView: View {
    @Environment(HostDirectory.self) private var hosts
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var dictationSettings = DictationSettings()
    @State private var selectedTask: TaskRef?
    /// The task the detail column keeps showing once going back on iPhone has
    /// cleared the selection. See `detailTask`.
    @State private var lastSelectedTask: TaskRef?
    @State private var detailPath: [Route] = []
    @State private var settingsPage: SettingsSheet.Page?

    var body: some View {
        Group {
            if !hosts.hosts.isEmpty {
                // Tasks in the sidebar and the selected task in the detail column on
                // iPad; on iPhone the split view collapses into a single stack.
                NavigationSplitView {
                    TasksScreen(
                        selection: $selectedTask,
                        isCoveredByChat: horizontalSizeClass == .compact && hosts.visibleTask != nil
                    ) { settingsPage = $0 }
                        .navigationSplitViewColumnWidth(min: 300, ideal: 340)
                } detail: {
                    NavigationStack(path: $detailPath) {
                        Group {
                            if let detailTask {
                                TaskDetailScreen(ref: detailTask)
                            } else {
                                NewChatUnavailableView { lastSelectedTask = $0 }
                            }
                        }
                        .navigationDestination(for: Route.self) { route in
                            RouteDestination(route: route)
                        }
                    }
                    // Subagents and side chats open over their session, so Back returns to it.
                    .environment(\.openSubagent) { ref in detailPath.append(.task(ref)) }
                    .environment(\.openSideChat) { ref in detailPath.append(.task(ref)) }
                    .environment(\.openCommand) { ref, commandID in detailPath.append(.command(ref, commandID: commandID)) }
                    .environment(\.openPullRequest) { ref, url in detailPath.append(.pullRequest(ref, url: url)) }
                    .environment(\.replaceSideChat) { ref in
                        if !detailPath.isEmpty { detailPath.removeLast() }
                        detailPath.append(.task(ref))
                    }
                }
            } else {
                NavigationStack {
                    PairingScreen()
                }
            }
        }
        .environment(dictationSettings)
        .onOpenURL { url in hosts.handle(url) }
        .onChange(of: selectedTask) { _, ref in
            if let ref { lastSelectedTask = ref }
            detailPath = []
        }
        .onChange(of: hosts.pendingTask, initial: true) { _, ref in
            guard let ref else { return }
            selectedTask = ref
            detailPath = []
            hosts.pendingTask = nil
            #if DEBUG
            if let route = Route.debugLaunch(for: ref, in: hosts) {
                // After the selection change has reset the path.
                Task { detailPath = [route] }
            }
            #endif
        }
        .onChange(of: DetailPresence(ref: detailTask, isListed: detailTask.flatMap(hosts.task) != nil)) { old, new in
            // Only the shown task leaving its host's list, not one that's
            // still starting or a different task being opened.
            guard let ref = new.ref, old.ref == ref, old.isListed, !new.isListed else { return }
            detailTaskWasRemoved(ref)
        }
        .onChange(of: hosts.hosts.map(\.id)) { _, ids in
            if let selected = selectedTask, !ids.contains(selected.hostID) { selectedTask = nil }
            if let last = lastSelectedTask, !ids.contains(last.hostID) { lastSelectedTask = nil }
        }
        .sheet(item: $settingsPage) { page in
            SettingsSheet(page: page)
                .environment(dictationSettings)
        }
        .alert(
            "Couldn’t Complete Action",
            isPresented: Binding(get: { hosts.actionError != nil }, set: { if !$0 { hosts.actionError = nil } })
        ) {
            Button("OK") { hosts.actionError = nil }
        } message: {
            Text(hosts.actionError ?? "")
        }
    }

    /// Going back on iPhone clears the selection, but the detail column keeps
    /// the last task's screen rather than swapping in a placeholder. Opening a
    /// task then updates that screen in place: a screen swapped in while the
    /// collapsed split view pushes the column is attached twice, so its tasks
    /// run twice (subscribing, unsubscribing and resubscribing to the
    /// transcript, and marking it read twice).
    private var detailTask: TaskRef? {
        selectedTask ?? lastSelectedTask
    }

    /// The shown task was deleted. On iPad the detail column then shows the
    /// new chat, as the Mac does, through the same placeholder that prepares
    /// it. On iPhone the screen goes back to the list if it's in view, and
    /// stays behind it otherwise until another task opens in it.
    private func detailTaskWasRemoved(_ ref: TaskRef) {
        if horizontalSizeClass == .compact {
            if selectedTask == ref { selectedTask = nil }
        } else {
            selectedTask = nil
            lastSelectedTask = nil
            detailPath = []
        }
    }
}

/// The task the detail column shows, and whether its host still lists it.
private struct DetailPresence: Equatable {
    let ref: TaskRef?
    let isListed: Bool
}

/// The screen a route pushes, in its project on its host.
private struct RouteDestination: View {
    @Environment(HostDirectory.self) private var hosts
    let route: Route

    var body: some View {
        switch route {
        case .sourceControl(let ref):
            if let host = hosts.host(ref.hostID) { SourceControlScreen(host: host, workspaceID: ref.workspaceID) }
        case .repositoryChanges(let ref, let folder):
            if let host = hosts.host(ref.hostID) { RepositoryChangesScreen(host: host, workspaceID: ref.workspaceID, folder: folder) }
        case .commitLog(let ref, let repository):
            if let host = hosts.host(ref.hostID) { CommitLogScreen(host: host, workspaceID: ref.workspaceID, repository: repository) }
        case .commit(let ref, let repository, let hash, let subject):
            if let host = hosts.host(ref.hostID) {
                CommitFilesScreen(host: host, workspaceID: ref.workspaceID, repository: repository, hash: hash, subject: subject)
            }
        case .review(let ref, let repository, let base):
            if let host = hosts.host(ref.hostID) { ReviewChangesScreen(host: host, workspaceID: ref.workspaceID, repository: repository, base: base) }
        case .fileDiff(let ref, let file, let repository, let stage):
            if let host = hosts.host(ref.hostID) {
                FileDiffScreen(host: host, workspaceID: ref.workspaceID, file: file, repository: repository, stage: stage)
            }
        case .commands(let ref, let taskID):
            if let host = hosts.host(ref.hostID) { CommandsScreen(host: host, workspaceID: ref.workspaceID, taskID: taskID) }
        case .command(let ref, let commandID):
            if let host = hosts.host(ref.hostID) { CommandConsoleScreen(host: host, workspaceID: ref.workspaceID, commandID: commandID) }
        case .backgroundSession(let ref, let taskID, let sessionID):
            if let host = hosts.host(ref.hostID) {
                BackgroundSessionConsoleScreen(host: host, workspaceID: ref.workspaceID, taskID: taskID, sessionID: sessionID)
            }
        case .files(let ref, let folder):
            if let host = hosts.host(ref.hostID) { FilesScreen(host: host, workspaceID: ref.workspaceID, folder: folder) }
        case .file(let ref, let path, let line):
            if let host = hosts.host(ref.hostID) { FilePreviewScreen(host: host, workspaceID: ref.workspaceID, path: path, line: line) }
        case .search(let ref):
            if let host = hosts.host(ref.hostID) { SearchScreen(host: host, workspaceID: ref.workspaceID) }
        case .task(let ref):
            TaskDetailScreen(ref: ref)
        case .pullRequest(let ref, let url):
            if let host = hosts.host(ref.hostID) { PullRequestScreen(host: host, taskID: ref.taskID, url: url) }
        }
    }
}
