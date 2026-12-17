import Observation
import SwiftUI

/// The Mac app: its own host, every host it's connected to, and what the
/// window shows. Nothing here touches projects, Git or files; that all goes
/// through a `HostClient`, including for this Mac's own host.
@MainActor
@Observable
final class AppModel {
    let hosts: HostDirectory
    /// The tasks selected in the sidebar, on whichever hosts they live.
    var selectedTasks: Set<TaskRef> = []
    /// The task the window shows: the selection when it's a single task. A
    /// subagent or side chat, as from an alert, shows as a tab of the chat
    /// it works for, which is selected instead.
    var selection: TaskRef? {
        get { selectedTasks.count == 1 ? selectedTasks.first : nil }
        set {
            if let ref = newValue, let child = hosts.task(ref), let parent = child.parent {
                selectedTasks = [TaskRef(hostID: ref.hostID, taskID: parent.id)]
                showInTab(child)
            } else {
                selectedTasks = newValue.map { [$0] } ?? []
            }
        }
    }
    var showingProjects = false
    var sidebarVisibility: NavigationSplitViewVisibility = .automatic
    /// What each chat shows beside itself, in its inspector or expanded in
    /// its place, once it has shown anything.
    var stages: [TaskRef: ChatStage] = [:]
    /// The width a tab's list beside its detail was dragged to, and whether
    /// it's hidden: one for every list in every chat, kept while the app runs.
    var listColumnWidth: CGFloat?
    var isListColumnHidden = false
    /// The bottom corner of the chat area the chat's button and card sit in,
    /// dragged across to either side: one for every chat, kept while the app runs.
    var chatCorner: HorizontalEdge = .trailing
    /// The browser each of this Mac's chats has open, as tabs of the chat.
    let browsers: AgentBrowsers
    /// Bumped to put the cursor in the sidebar's filter field.
    var sidebarSearchFocusRequest = 0
    /// A running command the user asked to run again, awaiting confirmation.
    var pendingRunReplacement: (project: Project, command: WireCommand)?

    @ObservationIgnored private var projects: [WorkspaceRef: Project] = [:]
    @ObservationIgnored private let server: HostServer

    /// The app delegate reaches the app through this for notification taps.
    static private(set) weak var shared: AppModel?

    init() {
        let server = HostServer()
        self.server = server
        browsers = server.browsers
        let localHost = HostClient(localID: server.hello.hostID, name: server.hostName, icon: server.hostIcon) {
            LoopbackConnection(server: server)
        }
        let hosts = HostDirectory(localHost: localHost)
        self.hosts = hosts
        hosts.onDraftResolved = { [weak self] draft, task in self?.transferInspector(from: draft, to: task) }
        hosts.start()
        Self.shared = self
    }

    var t3: T3Backend { server.t3 }
    var localHost: HostClient? { hosts.localHost }
    var selectedTask: HostTask? { selection.flatMap(hosts.task) }

    /// The project of the task on screen, with its inspector and editor.
    var selectedProject: Project? {
        guard let task = selectedTask, let workspaceID = task.task.workspaceID else { return nil }
        return project(WorkspaceRef(hostID: task.host.id, workspaceID: workspaceID))
    }

    func project(_ ref: WorkspaceRef) -> Project? {
        if let project = projects[ref] { return project }
        guard let host = hosts.host(ref.hostID) else { return nil }
        let project = Project(host: host, workspaceID: ref.workspaceID)
        project.editor.open = { [weak self, weak project] request in
            guard let self, let project else { return }
            open(request, from: project)
        }
        projects[ref] = project
        return project
    }
}
