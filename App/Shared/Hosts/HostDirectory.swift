import Foundation
import Observation
import SwiftDictation
import SwiftMediaViewer
#if os(iOS)
import UIKit
#else
import SystemConfiguration
#endif

/// Every host this app is connected to, as its windows show them: on a Mac its
/// own host first, then every paired one, all connected at once. The
/// connections themselves are `HostConnections`; this adds what the app does
/// with them. The host filter narrows what lists show and which host a new
/// chat opens on; it never changes which hosts are connected.
@MainActor
@Observable
final class HostDirectory {
    let connections: HostConnections
    /// The host lists are narrowed to, or nil for all of them.
    var filter: String? {
        didSet { UserDefaults.standard.set(filter, forKey: Self.filterKey) }
    }
    /// A task to navigate to, from a notification, a fork or a task just created.
    var pendingTask: TaskRef?
    /// Lets the app carry settings from a draft into its new task.
    @ObservationIgnored var onDraftResolved: ((_ draft: TaskRef, _ task: TaskRef) -> Void)?
    /// The task on screen, if any, which the host it's on treats as read.
    private(set) var visibleTask: TaskRef?
    /// The draft each task on screen started as, when it was the draft on
    /// screen as its first prompt was sent. The task carries on in that
    /// draft's screen rather than a new one.
    private var startedAsDraft: [TaskRef: TaskRef] = [:]
    /// This install's APNs token, sent to each host so it can alert this phone.
    private(set) var pushRegistration: PushRegistration?

    /// A failure that belongs to no connected host.
    private var error: String?
    /// Why a pasted pairing link couldn't be used.
    private var linkError: String?
    @ObservationIgnored private var isActive = false
    /// The last task shown, whose draft closes once another task is shown
    /// unless it's the new chat, and which the next new chat starts like.
    @ObservationIgnored private var lastShownTask: TaskRef?
    /// The last task shown as it was then, so a new chat opened once it's
    /// deleted still starts like it.
    @ObservationIgnored private var lastShownSnapshot: WireTask?
    /// Tasks marked unread, which stay unread while they're open, with the
    /// status each was last seen in, so a new turn starting ends that.
    @ObservationIgnored private var keptUnread: [TaskRef: AgentThreadStatus] = [:]
    /// The draft last opened as the new chat, sent or not.
    private var newChatRef: TaskRef?
    private(set) var notificationDestination: TaskRef?
    /// What's typed in each task's composer, kept while other tasks are shown.
    @ObservationIgnored private var composers: [TaskRef: TaskComposer] = [:]

    private static let filterKey = "hostFilter"

    init(localHost: HostClient? = nil) {
        connections = HostConnections(localHost: localHost, credentials: KeychainCredentialStore(deviceName: Self.deviceName))
        let filter = UserDefaults.standard.string(forKey: Self.filterKey)
        self.filter = connections.hosts.contains { $0.id == filter } ? filter : nil
        connections.delegate = self
        // Image views that load by URL reach a host's images through its connection.
        SMVImageSources.register(scheme: HostImageURL.scheme) { [weak self] url, maxPixelSize in
            guard let image = HostImageURL(url), let host = await self?.host(image.hostID) else { throw URLError(.fileDoesNotExist) }
            let data = switch image.image {
            case .file(let path, let size):
                await host.image(taskID: image.taskID, path: path, maxPixelSize: maxPixelSize, size: size)
            case .prompt(let messageID, let index):
                await host.promptImage(taskID: image.taskID, messageID: messageID, index: index, maxPixelSize: maxPixelSize)
            }
            guard let data else { throw URLError(.fileDoesNotExist) }
            return data
        }
        // Videos and recordings stream through it in parts.
        SMVStreamSources.register(scheme: HostImageURL.scheme) { [weak self] url in
            guard let file = HostImageURL(url), case .file(let path, _) = file.image, let host = self?.host(file.hostID) else { return nil }
            return SMVStream(startsImmediately: host.isLocal || host.route == .localNetwork) { offset, length in
                try await host.mediaRange(taskID: file.taskID, path: path, offset: offset, length: length)
            }
        }
    }

    /// What paired hosts list this device as.
    private static var deviceName: String {
        #if os(iOS)
        UIDevice.current.name
        #else
        (SCDynamicStoreCopyComputerName(nil, nil) as String?) ?? "Mac"
        #endif
    }

    func start() {
        connections.start()
    }

    var hosts: [HostClient] { connections.hosts }
    var localHost: HostClient? { connections.localHost }
    var remoteHosts: [HostClient] { connections.remoteHosts }
    var hasPairedHost: Bool { hosts.contains { $0.pairedHost != nil } }

    func host(_ id: String?) -> HostClient? {
        connections.host(id)
    }

    /// The hosts lists show under the current filter.
    var visibleHosts: [HostClient] {
        guard let filter, let host = host(filter) else { return hosts }
        return [host]
    }

    /// What the host filter is called: the host's name, or All Hosts.
    var filterTitle: String {
        guard let filter, let host = host(filter) else { return "All Hosts" }
        return host.name
    }

    /// Whether rows need to say which host they're on.
    var showsHostNames: Bool { filter == nil && hosts.count > 1 }

    /// Every visible host's tasks, newest first.
    var tasks: [HostTask] {
        visibleHosts.flatMap { host in
            (host.tasks?.tasks ?? []).map { HostTask(host: host, task: $0) }
        }
        .sorted { WireTask.newestFirst($0.task, $1.task) }
    }

    /// Tasks shown on their own in the list. Child sessions appear under their parent.
    var listedTasks: [HostTask] {
        tasks.filter { $0.parent == nil }
    }

    /// Whether every visible host has sent its tasks at least once. Another
    /// device may stay out of reach, but this Mac's own host is on its way.
    var hasLoadedTasks: Bool {
        visibleHosts.allSatisfy { $0.tasks != nil || !($0.isConnected || $0.isLocal) }
    }

    /// Whether a visible host is still loading its threads.
    var isRefreshingTasks: Bool {
        visibleHosts.contains { $0.tasks?.isRefreshing == true }
    }

    /// Visible hosts whose CPU is saturated.
    var overloadedHosts: [HostClient] {
        visibleHosts.filter { $0.isConnected && $0.tasks?.isOverloaded == true }
    }

    /// The host's task, or what a draft shows until the host lists it.
    func task(_ ref: TaskRef) -> HostTask? {
        guard let host = host(ref.hostID), let task = host.displayedTask(ref.taskID) else { return nil }
        return HostTask(host: host, task: task)
    }

    /// The first failed action across hosts, shown as one alert.
    var actionError: String? {
        get { error ?? connections.forgottenReason ?? hosts.lazy.compactMap(\.actionError).first }
        set {
            guard newValue == nil else { return }
            error = nil
            connections.forgottenReason = nil
            for host in hosts { host.actionError = nil }
        }
    }

    func open(_ ref: TaskRef) {
        pendingTask = ref
    }

    // MARK: - Composers

    /// Every draft is the new chat, so what's typed in it stays as it moves
    /// between hosts.
    private static let newChatComposer = TaskRef(hostID: "", taskID: "new-chat")

    private static func composerKey(_ ref: TaskRef) -> TaskRef {
        TaskDraft.isDraftID(ref.taskID) ? newChatComposer : ref
    }

    /// The task's composer, keeping what's typed in it while other tasks are shown.
    func composer(for ref: TaskRef) -> TaskComposer {
        let key = Self.composerKey(ref)
        if let composer = composers[key] { return composer }
        let composer = TaskComposer()
        composers[key] = composer
        return composer
    }

    /// Forgets a composer that's left the screen with nothing in it, no
    /// recording still to land in it, and no sent prompt it still prepares.
    func releaseComposer(for ref: TaskRef) {
        let key = Self.composerKey(ref)
        guard let composer = composers[key], !composer.hasContent, composer.messageEdit == nil, composer.questionDrafts.isEmpty,
              !composer.dictation.hasSession, !composer.isPreparing else { return }
        composers[key] = nil
    }

    /// Whether the task's composer is recording, open or not.
    func isDictating(in ref: TaskRef) -> Bool {
        // Observes the microphone, so a row updates when any recording
        // starts or ends, including one whose composer came after the row.
        guard let owner = DictationMicrophone.shared.owner else { return false }
        return composers[Self.composerKey(ref)]?.dictation === owner && DictationMicrophone.shared.isRecording(owner)
    }

    /// Performs a task menu action that needs no confirmation. Rename and
    /// delete need confirmation first, so screens handle those; a fork opens
    /// once it's created.
    func perform(_ action: TaskMenuAction, on item: HostTask) {
        let host = item.host
        let request: TaskAction
        switch action {
        case .settle: request = .settle
        case .restore: request = .restore
        case .snooze(let duration):
            guard let duration = duration ?? host.tasks?.snoozeDuration else { return }
            request = .snooze(until: duration.end())
        case .unsnooze: request = .unsnooze
        case .markRead:
            keptUnread[item.id] = nil
            request = .markRead
        case .markUnread:
            keptUnread[item.id] = item.task.status
            request = .markUnread
        case .fork:
            fork(item, into: item.task.provider)
            return
        case .forkInto(let provider):
            fork(item, into: provider.id)
            return
        case .rename, .delete:
            return
        }
        host.send(.task(id: item.task.id, action: request))
    }

    /// Reads a task on screen: when it opens, and when its read state or
    /// status changes while it's open, unless it was marked unread since it
    /// opened or its last turn started.
    func read(_ item: HostTask, opening: Bool) {
        let status = item.task.status
        if let keptStatus = keptUnread[item.id] {
            let turnStarted = status == .processing && keptStatus != .processing
            keptUnread[item.id] = opening || turnStarted ? nil : status
        }
        guard item.task.hasUnreadResult, keptUnread[item.id] == nil else { return }
        item.host.send(.task(id: item.task.id, action: .viewed))
    }

    /// Forks the chat into a provider and opens the fork. A fork before one
    /// of its prompts has that prompt in its composer, as each provider puts
    /// back a prompt it goes back to.
    func fork(_ item: HostTask, into provider: AgentProvider, before message: TranscriptMessage? = nil) {
        fork(item, into: provider, before: message?.editTarget, prompt: message)
    }

    /// Forks the chat through a finished reply and opens the fork, its
    /// composer left empty.
    func fork(_ item: HostTask, into provider: AgentProvider, after point: ReplyForkPoint) {
        fork(item, into: provider, before: point.editTarget, prompt: nil)
    }

    private func fork(_ item: HostTask, into provider: AgentProvider, before editTarget: String?, prompt message: TranscriptMessage?) {
        let host = item.host
        Task {
            guard case .forked(let id, let images) = await host.perform(
                .task(id: item.task.id, action: .fork(into: provider, before: editTarget))
            ) else { return }
            let ref = TaskRef(hostID: host.id, taskID: id)
            if let message {
                let composer = composer(for: ref)
                composer.draft = message.text
                await composer.attach(images)
            }
            open(ref)
        }
    }

    // MARK: - New chat

    /// Hosts a new chat can start on.
    var newChatHosts: [HostClient] { hosts.filter(\.canStartTask) }

    /// Whether a new chat can start on any host.
    var canStartNewChat: Bool { !newChatHosts.isEmpty }

    /// The new chat while its first prompt is unsent. It stays, with whatever's
    /// typed in it, while other tasks are shown, and its empty chat can still
    /// move it to another project or host.
    var newChat: TaskRef? {
        guard let ref = newChatRef, host(ref.hostID)?.unsentDraft(ref.taskID) != nil else { return nil }
        return ref
    }

    /// Opens a new chat in the project on screen, or the last one shown.
    /// Every new chat button and ⌘N open it this way.
    func openNewChat() {
        guard let ref = prepareNewChat() else { return }
        open(ref)
    }

    /// Prepares the new chat as `openNewChat()` does, without navigating, for
    /// a detail column with nothing in it. With no chat shown yet, or one
    /// whose host or project is unavailable, it's the unsent new chat as
    /// it is, else one in the project this device last started a task in.
    /// While the lists are narrowed to a host that can start one, the new
    /// chat goes there, even when the chat shown is on another host, unless
    /// the chat shown is the new chat itself, wherever it was moved.
    @discardableResult
    func prepareNewChat() -> TaskRef? {
        if let newChat, lastShownTask == newChat { return newChat }
        let filterHost = newChatHosts.first { $0.id == filter }
        func isOnFilterHost(_ hostID: String) -> Bool { filterHost.map { $0.id == hostID } ?? true }
        if let item = lastShownTask.flatMap(lastShown), isOnFilterHost(item.host.id),
           let ref = prepareNewChat(matching: item) { return ref }
        if let newChat, isOnFilterHost(newChat.hostID) { return newChat }
        let lastHost = NewChatDefaults.standard.lastHostID
        guard let host = filterHost ?? newChatHosts.first(where: { $0.id == lastHost }) ?? newChatHosts.first,
              let workspaceID = host.defaultWorkspaceID else { return nil }
        return prepareNewChat(in: WorkspaceRef(hostID: host.id, workspaceID: workspaceID))
    }

    /// The last task shown, or what it was if it's since been deleted.
    private func lastShown(_ ref: TaskRef) -> HostTask? {
        if let item = task(ref) { return item }
        guard let host = host(ref.hostID), let snapshot = lastShownSnapshot,
              host.resolvedTaskID(ref.taskID) == snapshot.id, !TaskDraft.isDraftID(snapshot.id) else { return nil }
        return HostTask(host: host, task: snapshot)
    }

    /// Use the project's defaults even when the task on screen used a
    /// different agent. Its model choices carry over if the agent matches.
    private func prepareNewChat(matching item: HostTask) -> TaskRef? {
        let host = item.host
        let task = item.task
        if let newChat, newChat.hostID == host.id, newChat.taskID == task.id { return newChat }
        guard host.canStartTask, let workspaceID = task.workspaceID, host.workspace(workspaceID) != nil else { return nil }
        return prepareNewChat(in: WorkspaceRef(hostID: host.id, workspaceID: workspaceID), matching: task)
    }

    /// Opens the new chat in a project on any host, moving an unsent one
    /// there with what's typed in it.
    func openNewChat(in workspace: WorkspaceRef) {
        guard let ref = prepareNewChat(in: workspace) else { return }
        open(ref)
    }

    /// Adds a folder on this Mac as one of its projects, or finds the project
    /// it already is, and moves the new chat there.
    func openNewChat(inFolder url: URL, on host: HostClient) async {
        guard case .workspace(let id) = await host.perform(.addWorkspace(paths: [url.path(percentEncoded: false)])) else { return }
        openNewChat(in: WorkspaceRef(hostID: host.id, workspaceID: id))
    }

    private func prepareNewChat(in workspace: WorkspaceRef, matching task: WireTask? = nil) -> TaskRef? {
        guard let host = host(workspace.hostID) else { return nil }
        let current = newChat
        let existing = current.flatMap { $0.hostID == host.id ? host.unsentDraft($0.taskID) : nil }
        guard let draft = NewChatDefaults.standard.draft(
            in: workspace, providers: host.tasks?.providers ?? [], matching: task, reusing: existing
        ) else { return nil }
        host.openDraft(draft)
        if let current, existing != nil { return current }
        // One on screen closes once the new one replaces it.
        if let current, !isShowing(current) { self.host(current.hostID)?.closeDraft(current.taskID) }
        let ref = TaskRef(hostID: host.id, taskID: draft.id)
        newChatRef = ref
        return ref
    }

    // MARK: - Activity

    func setActive(_ isActive: Bool) {
        self.isActive = isActive
        publishActivity()
        if isActive { connections.resume() }
    }

    func setVisibleTask(_ ref: TaskRef?) {
        guard visibleTask != ref else { return }
        visibleTask = ref
        if startedAsDraft.keys.contains(where: { $0 != ref }) {
            startedAsDraft = startedAsDraft.filter { $0.key == ref }
        }
        if let ref {
            // A draft the new chat has moved on from leaves nothing behind.
            if let last = lastShownTask, last != ref, last != newChatRef { host(last.hostID)?.closeDraft(last.taskID) }
            lastShownTask = ref
            lastShownSnapshot = task(ref)?.task
        }
        publishActivity()
    }

    func isShowing(_ ref: TaskRef) -> Bool {
        visibleTask == ref
    }

    /// What a task's screen is identified by: the draft it started as, while
    /// it's still the one on screen, so sending a new chat's first prompt
    /// keeps the same timeline instead of building another.
    func screenID(for ref: TaskRef) -> TaskRef {
        startedAsDraft[ref] ?? ref
    }

    private func publishActivity() {
        for host in hosts {
            let taskID = visibleTask?.hostID == host.id ? visibleTask.map { host.resolvedTaskID($0.taskID) } : nil
            host.setActivity(ClientActivity(isActive: isActive, taskID: taskID))
        }
    }

    // MARK: - Pairing

    /// A host being paired, until it answers.
    var pairing: HostClient? { connections.pairing }
    var pairingError: String? { linkError ?? connections.pairingError }
    /// Changes each time a pairing succeeds, so a pairing sheet knows to close.
    var pairingCount: Int { connections.pairingCount }

    /// Pairs with a link from a host's QR code or Settings, scanned or pasted.
    func pair(with link: PairingLink) {
        linkError = nil
        Task { try? await connections.pair(with: link) }
    }

    func handle(_ url: URL) {
        guard let link = PairingLink(url: url) else { return }
        pair(with: link)
    }

    /// Reports a link that couldn't be paired with at all.
    func pairingFailed(message: String) {
        linkError = message
    }

    /// Shows sample chats and projects, so Diffs can be tried before a Mac is
    /// connected. Forgetting its host ends it.
    func startDemo() {
        filter = connections.startDemo().id
    }

    var demo: HostClient? { connections.demo }

    /// Forgets a host. Pairing it again needs a fresh link from its Settings.
    func forget(_ host: HostClient) {
        connections.forget(host)
    }

    // MARK: - Notifications

    func didRegisterForPush(_ registration: PushRegistration) {
        pushRegistration = registration
        for host in hosts where host.isConnected && !host.isLocal {
            host.send(.registerPush(registration))
        }
    }

    /// A listed chat can open while its host reconnects and updates the transcript.
    /// Only ask for a fresh list when the chat is missing from one we already have.
    func openNotification(hostID: String, taskID: String) {
        notificationDestination = nil
        guard let host = host(hostID) else {
            error = "The host that sent this notification is no longer paired."
            return
        }
        filter = filter == nil ? nil : hostID
        let destination = TaskRef(hostID: hostID, taskID: taskID)
        if host.task(taskID) != nil {
            open(destination)
        } else {
            notificationDestination = destination
            if host.tasks != nil { host.reload(.tasks) }
        }
        if !host.isConnected { host.retryNow() }
    }
}

extension HostDirectory: HostConnectionsDelegate {
    func hostDidConnect(_ host: HostClient) {
        if !host.isLocal, let pushRegistration { host.send(.registerPush(pushRegistration)) }
    }

    func hostDidUpdateTasks(_ host: HostClient, isFullSnapshot: Bool) {
        guard let destination = notificationDestination, destination.hostID == host.id else { return }
        if host.task(destination.taskID) != nil {
            open(destination)
        } else if isFullSnapshot {
            host.actionError = "This task is no longer available on \(host.name)."
        } else {
            return
        }
        notificationDestination = nil
    }

    func host(_ host: HostClient, didGiveBack prompt: PendingPrompt, to taskID: String) {
        composer(for: TaskRef(hostID: host.id, taskID: taskID)).takeBack(prompt.text, images: prompt.images)
    }

    func host(_ host: HostClient, didCreateTask taskID: String, from draft: TaskDraft) {
        NewChatDefaults.standard.remember(draft, on: host.id)
        let draftRef = TaskRef(hostID: host.id, taskID: draft.id)
        let taskRef = TaskRef(hostID: host.id, taskID: taskID)
        // The new chat's composer carries on as the task's, and the next new
        // chat starts empty.
        if let composer = composers.removeValue(forKey: Self.newChatComposer) {
            composers[taskRef] = composer
        }
        onDraftResolved?(draftRef, taskRef)
        // A task started on a host the lists are narrowed away from shows them all.
        if let filter, filter != host.id { self.filter = nil }
        // A draft on screen carries on as its task.
        if isShowing(draftRef) {
            startedAsDraft[taskRef] = draftRef
            open(taskRef)
        }
    }

    func host(_ host: HostClient, isShowingDraft draftID: String) -> Bool {
        isShowing(TaskRef(hostID: host.id, taskID: draftID))
    }

    func hostWasForgotten(_ host: HostClient) {
        if filter == host.id { filter = nil }
        if visibleTask?.hostID == host.id { visibleTask = nil }
        if notificationDestination?.hostID == host.id { notificationDestination = nil }
    }
}
