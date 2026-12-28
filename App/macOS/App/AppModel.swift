import AppKit
import Observation
import SwiftUI

/// The Mac app: its own host, every host it's connected to, and what the
/// window shows. Nothing here touches projects, Git or files; that all goes
/// through a `HostClient`, including for this Mac's own host.
@MainActor
@Observable
final class AppModel {
    let hosts: HostDirectory
    /// What Settings → Integrations turns on for this Mac's agents.
    let integrationSettings: IntegrationSettings
    /// Reads a provider's account and usage for Settings → Agents.
    let readUsage: (AgentProvider) async throws -> AgentUsageSnapshot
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
    /// Whether each of this Mac's projects holds an app that runs in a
    /// simulator, by its folders, once looked at: see `SimulatorProjects`.
    var simulatorProjects: [[String]: Bool] = [:]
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
    /// The simulators each of this Mac's chats shows, as tabs of the chat.
    let simulators: AgentSimulators
    /// Bumped to put the cursor in the sidebar's filter field.
    var sidebarSearchFocusRequest = 0
    /// A running command the user asked to run again, awaiting confirmation.
    var pendingRunReplacement: (project: Project, command: WireCommand)?
    /// ChatGPT asking to connect, awaiting the user's approval.
    var pendingAgentConnection: AgentGateway.Request?
    /// Why connecting ChatGPT failed.
    var agentConnectionError: String?

    @ObservationIgnored private var projects: [WorkspaceRef: Project] = [:]
    @ObservationIgnored private let server: HostServer
    var throttledAgentProcesses: Int { server.agentLoad.count }

    /// The app delegate reaches the app through this for notification taps.
    static private(set) weak var shared: AppModel?

    init() {
        let server = HostServer()
        self.server = server
        integrationSettings = server.integrationSettings
        readUsage = server.usage(of:)
        browsers = server.browsers
        simulators = server.simulators
        let localHost = HostClient(localID: server.hello.hostID, name: server.hostName, icon: server.hostIcon) {
            LoopbackConnection(server: server)
        }
        let hosts = HostDirectory(localHost: localHost)
        self.hosts = hosts
        hosts.onDraftResolved = { [weak self] draft, task in self?.transferInspector(from: draft, to: task) }
        hosts.start()
        Self.shared = self
    }

    /// A pairing link connects this Mac to another host; ChatGPT's request
    /// to connect waits for the user to approve it.
    func handle(_ url: URL) {
        guard let request = AgentGateway.Request(url: url) else { return hosts.handle(url) }
        #if DEBUG
        // Development builds can approve at once and print where the browser
        // would go, for tests that can't click.
        // `readOnly` or a permission mode, such as `fullAccess`.
        if let level = ProcessInfo.processInfo.environment["DIFFS_DEBUG_APPROVE_AGENT"] {
            let access = PermissionMode(rawValue: level).map(AgentAccess.upTo) ?? .readOnly
            Task {
                let redirect = try? await AgentGateway.approve(request, access: access, on: server)
                FileHandle.standardError.write(Data("Diffs agent redirect: \(redirect?.absoluteString ?? "failed")\n".utf8))
            }
            return
        }
        #endif
        pendingAgentConnection = request
    }

    /// Pairs ChatGPT with what the user lets it do, and sends the browser on to finish its sign-in.
    func approve(_ request: AgentGateway.Request, access: AgentAccess) {
        Task {
            do { NSWorkspace.shared.open(try await AgentGateway.approve(request, access: access, on: server)) }
            catch { agentConnectionError = error.localizedDescription }
        }
    }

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
