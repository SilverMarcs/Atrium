import Foundation
import Observation
import UIKit

/// The share sheet's state: what's shared, the chat it goes to or the new
/// chat it starts, and sending it there.
///
/// The extension connects to every paired host the way the app does, as
/// the same device, with the pairing the app keeps in their shared App Group
/// and Keychain group.
@MainActor
@Observable
final class ShareModel {
    enum Destination: Hashable {
        case chat(TaskRef)
        case newChat
    }

    let connections: HostConnections
    var destination: Destination? {
        didSet { prepareNewChat() }
    }
    var text = ""
    var searchText = ""
    private(set) var images: [SharedImage] = []
    private(set) var files: [ComposerFile] = []
    private(set) var isLoadingContent = true
    private(set) var isSending = false
    var errorMessage: String?
    /// The host the new chat starts on, and its draft there, which the
    /// agent and checkout pickers change as they do in the app.
    private(set) var newChat: TaskRef?

    @ObservationIgnored private let providers: [NSItemProvider]
    /// The chat picked from the share sheet's suggestions, as `hostID:taskID`.
    @ObservationIgnored private var suggestedChat: TaskRef?
    @ObservationIgnored private let complete: () -> Void
    @ObservationIgnored private let cancelRequest: () -> Void
    /// Makes sending again after a lost reply, or a failure after the host
    /// took the prompt, give the same prompt rather than a second one. Each
    /// chat has its own, since the host performs a key only once, whichever
    /// chat it's for.
    @ObservationIgnored private var promptKeys: [TaskRef: UUID] = [:]
    /// Where each host saved the files it was sent, by the file's ID.
    @ObservationIgnored private var savedPaths: [String: [UUID: String]] = [:]
    /// Set once the share sheet is on its way out.
    @ObservationIgnored private var isFinishing = false

    init(
        providers: [NSItemProvider],
        suggestedConversation: String?,
        complete: @escaping () -> Void,
        cancel: @escaping () -> Void
    ) {
        self.providers = providers
        self.complete = complete
        cancelRequest = cancel
        connections = HostConnections(credentials: KeychainCredentialStore(deviceName: UIDevice.current.name))
        if let parts = suggestedConversation?.split(separator: ":", maxSplits: 1), parts.count == 2 {
            suggestedChat = TaskRef(hostID: String(parts[0]), taskID: String(parts[1]))
        }
    }

    var hosts: [HostClient] { connections.hosts }

    // MARK: - Chats

    /// Every host's chats that take prompts, newest first. Subagents and side
    /// chats are left out, as in the app's list.
    var chats: [HostTask] {
        hosts.flatMap { host in
            (host.tasks?.tasks ?? []).filter { $0.origin?.parentID == nil }.map { HostTask(host: host, task: $0) }
        }
        .sorted { WireTask.newestFirst($0.task, $1.task) }
    }

    var matchingChats: [HostTask] {
        chats.filter { TaskSearch.matches(searchText, $0) }
    }

    var hasLoadedChats: Bool { hosts.contains { $0.tasks != nil } }

    /// Whether more than one host is paired, so rows say which they're on.
    var showsHostNames: Bool { hosts.count > 1 }

    func chat(_ ref: TaskRef) -> HostTask? {
        guard let host = connections.host(ref.hostID), let task = host.task(ref.taskID) else { return nil }
        return HostTask(host: host, task: task)
    }

    /// Selects the chat from the share sheet's suggestions once its host lists it.
    func selectSuggestedChat() {
        guard destination == nil, let ref = suggestedChat, chat(ref) != nil else { return }
        suggestedChat = nil
        destination = .chat(ref)
    }

    // MARK: - New chat

    var newChatHost: HostClient? { connections.host(newChat?.hostID) }

    var newChatDraft: TaskDraft? {
        guard let newChat, let host = newChatHost else { return nil }
        return host.drafts[newChat.taskID]
    }

    /// Opens the new chat's draft where chats last started, once a host can
    /// start one. A draft already open stays as it is.
    func prepareNewChat() {
        guard destination == .newChat, newChatDraft == nil else { return }
        let defaults = NewChatDefaults.standard
        let host = connections.host(defaults.lastHostID).flatMap { $0.canStartTask ? $0 : nil }
            ?? hosts.first(where: \.canStartTask)
        guard let host, let workspaceID = host.defaultWorkspaceID else { return }
        openNewChat(in: WorkspaceRef(hostID: host.id, workspaceID: workspaceID))
    }

    /// Moves the new chat to a project, which can be on another host.
    func openNewChat(in workspace: WorkspaceRef) {
        guard let host = connections.host(workspace.hostID) else { return }
        let current = host.id == newChatHost?.id ? newChatDraft : nil
        guard let draft = NewChatDefaults.standard.draft(
            in: workspace, providers: host.tasks?.providers ?? [], reusing: current
        ) else { return }
        if let previous = newChat, previous.hostID != host.id {
            newChatHost?.closeDraft(previous.taskID)
        }
        host.openDraft(draft)
        newChat = TaskRef(hostID: host.id, taskID: draft.id)
    }

    // MARK: - Content

    func load() async {
        connections.start()
        let content = await SharedContentLoader.load(providers)
        images = content.images
        files = content.files
        // Loading a large file leaves time to start typing.
        text = [content.text, text].filter { !$0.isEmpty }.joined(separator: "\n")
        errorMessage = content.problem
        isLoadingContent = false
    }

    func remove(_ image: SharedImage) {
        images.removeAll { $0.id == image.id }
    }

    func remove(_ file: ComposerFile) {
        files.removeAll { $0.id == file.id }
    }

    private var trimmedText: String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var hasContent: Bool { !trimmedText.isEmpty || !images.isEmpty || !files.isEmpty }

    var canSend: Bool {
        guard !isLoadingContent, !isSending, hasContent else { return false }
        switch destination {
        case .chat(let ref): return chat(ref) != nil
        case .newChat: return newChatDraft != nil
        case nil: return false
        }
    }

    // MARK: - Sending

    /// Sends to the chosen chat, or starts the new chat with it, and closes
    /// the share sheet once the host has taken the prompt.
    func send() async {
        guard canSend, let destination else { return }
        isSending = true
        errorMessage = nil
        defer { isSending = false }
        do {
            switch destination {
            case .chat(let ref):
                guard let item = chat(ref) else { return }
                try await send(to: item.task, on: item.host)
            case .newChat:
                guard let host = newChatHost, let draft = newChatDraft else { return }
                try await startChat(from: draft, on: host)
            }
            finish(complete)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func send(to task: WireTask, on host: HostClient) async throws {
        guard task.actions.contains(.prompt) else {
            let provider = host.info(of: task.provider).name
            throw HostClientError.rejected(task.status == .waiting
                ? "\(provider) is waiting for an answer. Reply in Diffs."
                : "\(provider) can’t take a prompt right now.")
        }
        try await waitUntilConnected(host)
        let prompt = try await prompt(uploadingFilesTo: host)
        let ref = TaskRef(hostID: host.id, taskID: task.id)
        try await host.submitPrompt(prompt, images: images.map(\.image.data), to: task.id, key: promptKey(for: ref))
        await SharedChatDonation.donate(ref, title: task.title)
    }

    /// Has the host create the new chat, then prompts it.
    private func startChat(from draft: TaskDraft, on host: HostClient) async throws {
        try await waitUntilConnected(host)
        let prompt = try await prompt(uploadingFilesTo: host)
        let preview = draft.checkout == .worktree ? String(trimmedText.prefix(HostProtocol.maxNamingCharacters)) : ""
        let taskID = try await host.createTask(
            provider: draft.provider, workspaceID: draft.workspaceID, settings: draft.settings,
            checkout: draft.checkout, worktreePrompt: preview.isEmpty ? nil : preview, key: draft.key
        )
        NewChatDefaults.standard.remember(draft, on: host.id)
        let ref = TaskRef(hostID: host.id, taskID: taskID)
        do {
            try await host.submitPrompt(prompt, images: images.map(\.image.data), to: taskID, key: promptKey(for: ref))
        } catch {
            // The chat exists now, so the pickers no longer apply to it and
            // sending again goes there.
            host.closeDraft(draft.id)
            destination = .chat(ref)
            throw error
        }
        await SharedChatDonation.donate(ref, title: host.workspace(draft.workspaceID)?.name ?? "New Chat")
    }

    private func promptKey(for chat: TaskRef) -> UUID {
        if let key = promptKeys[chat] { return key }
        let key = UUID()
        promptKeys[chat] = key
        return key
    }

    /// The message with a reference to each file, once the host has saved
    /// them. Each goes on its own, so only one is ever being sent, and a
    /// retry on the same host uses the ones it has.
    private func prompt(uploadingFilesTo host: HostClient) async throws -> String {
        for file in files where savedPaths[host.id]?[file.id] == nil {
            guard let upload = file.upload else { continue }
            savedPaths[host.id, default: [:]][file.id] = try await host.savePromptFiles([upload]).first
        }
        return PromptReference.prompt(trimmedText, attaching: files.compactMap { savedPaths[host.id]?[$0.id] })
    }

    /// Gives a host that's still connecting a while to come in.
    private func waitUntilConnected(_ host: HostClient) async throws {
        await host.waitUntilConnected(seconds: 15)
        guard host.isConnected else {
            if case .offline(let reason) = host.state { throw HostClientError.rejected("\(host.name) is offline: \(reason)") }
            throw HostClientError.notConnected
        }
    }

    // MARK: - Closing

    func cancel() {
        finish(cancelRequest)
    }

    private func finish(_ action: () -> Void) {
        guard !isFinishing else { return }
        isFinishing = true
        connections.stop()
        action()
    }
}
