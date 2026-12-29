import AppKit
import Observation
import SwiftUI

/// The Mac app: every host it's connected to, this Mac's own background host
/// among them, and what the window shows. Nothing here touches projects, Git
/// or files; that all goes through a `HostClient`.
@MainActor
@Observable
final class AppModel {
    let hosts: HostDirectory
    /// This Mac's own host, for what only this app does with it.
    let mac = MacHost()
    /// What Settings → Integrations turns on for this Mac's agents.
    var integrationSettings: MacHostSettings { mac.settings }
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
    var browsers: HostBrowsers { mac.browsers }
    /// The simulators each of this Mac's chats shows, as tabs of the chat.
    var simulators: HostSimulators { mac.simulators }
    /// Bumped to put the cursor in the sidebar's filter field.
    var sidebarSearchFocusRequest = 0
    /// A running command the user asked to run again, awaiting confirmation.
    var pendingRunReplacement: (project: Project, command: WireCommand)?
    /// What an alert is about, until this Mac's host has sent its tasks.
    @ObservationIgnored private var pendingAlert: AlertTarget?
    /// ChatGPT asking to connect, awaiting the user's approval.
    var pendingAgentConnection: AgentConnectionRequest?
    /// Why connecting ChatGPT failed.
    var agentConnectionError: String?

    @ObservationIgnored private var projects: [WorkspaceRef: Project] = [:]
    var throttledAgentProcesses: Int { mac.status?.throttledAgentProcesses ?? 0 }

    /// The app delegate reaches the app through this for notification taps.
    static private(set) weak var shared: AppModel?

    init() {
        let mac = mac
        // Until the host says what it's called.
        let name = Host.current().localizedName ?? "Mac"
        let localHost = HostClient(localID: HostIdentity.hostIDForApp(), name: name) { LocalHostConnection(mac: mac) }
        let hosts = HostDirectory(localHost: localHost)
        self.hosts = hosts
        hosts.onDraftResolved = { [weak self] draft, task in self?.transferInspector(from: draft, to: task) }
        hosts.start()
        Self.shared = self
    }

    /// Reads a provider's account and usage for Settings → Agents.
    func readUsage(_ provider: AgentProvider) async throws -> AgentUsageSnapshot {
        guard let localHost else { throw HostClientError.notConnected }
        return try await localHost.usage(of: provider)
    }

    /// Opens the task or command an alert is about, on this Mac's own host.
    func open(_ target: AlertTarget) {
        guard let localHost else { return }
        // Opened by the alert, Diffs may not know its chats yet.
        guard localHost.tasks != nil else { return pendingAlert = target }
        pendingAlert = nil
        switch target {
        case .task(let id):
            selection = TaskRef(hostID: localHost.id, taskID: id)
        case .command(let workspaceID, let commandID):
            guard let project = project(WorkspaceRef(hostID: localHost.id, workspaceID: workspaceID)) else { return }
            project.selectedCommand = .command(commandID)
            if selectedProject === project {
                showCommandOutput(in: project)
            } else {
                project.opensCommandInspectorOnSelection = true
            }
        }
    }

    /// The window has nothing to show but why this Mac's host can't run.
    var showsOnlyHostProblem: Bool {
        mac.launcher.problem != nil && selectedTasks.count < 2 && selectedTask == nil && !hosts.canStartNewChat
    }

    func openPendingAlert() {
        if let pendingAlert { open(pendingAlert) }
    }

    /// A pairing link connects this Mac to another host; ChatGPT's request
    /// to connect waits for the user to approve it.
    func handle(_ url: URL) {
        if let target = AlertTarget(url: url) { return open(target) }
        guard let request = AgentConnectionRequest(url: url) else { return hosts.handle(url) }
        #if DEBUG
        // Development builds can approve at once and print where the browser
        // would go, for tests that can't click.
        // `readOnly` or a permission mode, such as `fullAccess`.
        if let level = ProcessInfo.processInfo.environment["DIFFS_DEBUG_APPROVE_AGENT"] {
            let access = PermissionMode(rawValue: level).map(AgentAccess.upTo) ?? .readOnly
            Task {
                let redirect = try? await redirect(for: request, access: access)
                FileHandle.standardError.write(Data("Diffs agent redirect: \(redirect?.absoluteString ?? "failed")\n".utf8))
            }
            return
        }
        #endif
        pendingAgentConnection = request
    }

    /// Pairs ChatGPT with what the user lets it do, and sends the browser on to finish its sign-in.
    func approve(_ request: AgentConnectionRequest, access: AgentAccess) {
        Task {
            do { NSWorkspace.shared.open(try await redirect(for: request, access: access)) }
            catch { agentConnectionError = error.localizedDescription }
        }
    }

    /// Where the browser goes on once the host has paired ChatGPT.
    private func redirect(for request: AgentConnectionRequest, access: AgentAccess) async throws -> URL {
        guard case .url(let url) = try await mac.perform(.approveAgent(sealedRequest: request.sealed, access: access)) else {
            throw HostClientError.unexpectedReply
        }
        return url
    }

    var localHost: HostClient? { hosts.localHost }

    /// Has this Mac's host look again for tasks and agents. Until it's
    /// connected there's nothing to ask: it sends everything as it does.
    func refreshTasks() {
        if let localHost, localHost.isConnected { localHost.send(.refreshTasks) }
    }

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
