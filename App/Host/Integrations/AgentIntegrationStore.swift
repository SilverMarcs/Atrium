import AppKit
import Foundation
import Observation
import OSLog

/// Observable UI facade. Shared task state lives here; provider behavior lives in adapters.
@MainActor
@Observable
final class AgentIntegrationStore {
    let providers: [AgentProvider]
    private(set) var threads: [AgentThread] = []
    private(set) var interactions: [AgentInteraction] = []
    /// Background shell sessions currently running across all enabled providers.
    private(set) var backgroundSessions: [AgentBackgroundSession] = []
    /// Bumped whenever a provider-buffered background session produces new output.
    private(set) var backgroundOutputRevisions: [String: Int] = [:]
    private(set) var errors: [AgentProvider: String] = [:]
    private(set) var isRefreshing = false
    /// Every provider's tasks have been listed since launch, or failed to be.
    @ObservationIgnored private(set) var hasListedTasks = false
    @ObservationIgnored private var listingWaiters: [CheckedContinuation<Void, Never>] = []
    private(set) var deletingThreadIDs: Set<String> = []
    private(set) var stoppingThreadIDs: Set<String> = []
    private(set) var rewindingThreadIDs: Set<String> = []
    private(set) var renamingThreadIDs: Set<String> = []
    private(set) var deletedThreadIDs: Set<String> = []
    var actionError: String?
    private(set) var settledThreadIDs: Set<String>
    private(set) var snoozedUntil: [String: Date]
    /// Settled and snoozed threads whose agents work without bringing them
    /// back, such as to clean up after a merge.
    private(set) var asideThreadIDs: Set<String> = []
    /// The models each provider's threads can switch to, once listed.
    private(set) var models: [AgentProvider: [AgentModel]] = [:]
    private(set) var defaultSettings: [AgentProvider: TaskStartSettings] = [:]
    /// The providers whose command-line client is installed, as last detected.
    private var available: Set<AgentProvider>
    private var activity: [String: ThreadActivity]
    @ObservationIgnored var onAttention: ((AgentThread) -> Void)?
    /// Every status a thread reports that differs from the last, in order.
    @ObservationIgnored var onStatusChange: ((AgentThread) -> Void)?
    /// The background commands running changed.
    @ObservationIgnored var onBackgroundSessionsChange: (() -> Void)?
    /// A thread was deleted, by Diffs or its provider.
    @ObservationIgnored var onThreadRemoved: ((String) -> Void)?
    /// A thread was settled, by its ID.
    @ObservationIgnored var onThreadSettled: ((String) -> Void)?
    /// The feeds reloading tasks' conversations while someone follows them.
    @ObservationIgnored let recentTranscripts = RecentTranscripts()
    @ObservationIgnored var transcriptFeeds: [String: TranscriptFeed] = [:]
    /// The pages and images each task's transcript showed, as last read.
    @ObservationIgnored let media = TranscriptMedia()
    /// What chats forked from another provider's took from them.
    @ObservationIgnored private let inherited = InheritedConversations()
    @ObservationIgnored private var viewedThreadID: String?
    @ObservationIgnored private var pendingSave: Task<Void, Never>?
    @ObservationIgnored private var needsActivitySave = false
    @ObservationIgnored private var needsRetainedThreadsSave = false
    /// What was last written, so a flush that would rewrite the same values
    /// skips encoding them; nil until this launch's first write.
    @ObservationIgnored private var savedActivity: [String: ThreadActivity]?
    @ObservationIgnored private var savedRetainedThreads: [AgentThread]?
    @ObservationIgnored private var terminationObserver: (any NSObjectProtocol)?

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let settings: IntegrationSettings
    @ObservationIgnored private let adapters: [AgentProvider: any AgentProviderAdapter]
    // Results from before a provider was last found or lost must not update its new connection.
    @ObservationIgnored private var generations: [AgentProvider: Int] = [:]
    @ObservationIgnored private var revisions: [String: Int] = [:]
    @ObservationIgnored private var metadataRequests: Set<String> = []
    @ObservationIgnored private var metadataTask: Task<Void, Never>?
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var detectionTask: Task<Bool, Never>?
    @ObservationIgnored private var lastDetection: ContinuousClock.Instant?
    @ObservationIgnored private var requestedProviders: Set<AgentProvider> = []
    /// Only Diffs-created chats without an opening preview need a title on send.
    private enum PendingTitle {
        case awaitingPrompt
        case sending
        case generating(Task<Void, Never>)
    }
    @ObservationIgnored private var pendingTitles: [String: PendingTitle] = [:]
    @ObservationIgnored private var drafts: [String: AgentThread] = [:]
    /// Drafts set aside by settling, so restoring the thread brings them back.
    @ObservationIgnored private var settledDrafts: [String: AgentThread] = [:]
    @ObservationIgnored private var stopTasks: [String: Task<Void, Never>] = [:]
    /// What answers each request the host itself shows, such as one for a
    /// secret, rather than an agent's provider. Nil when it's withdrawn.
    @ObservationIgnored private var hostResponders: [String: (AgentDecision?) -> Void] = [:]
    @ObservationIgnored private var snoozeTask: Task<Void, Never>?
    /// When each provider's models are next listed: model catalogs rarely change.
    @ObservationIgnored private var modelsRefreshDates: [AgentProvider: Date] = [:]
    @ObservationIgnored private var listingModels: Set<AgentProvider> = []

    var availableProviders: [AgentProvider] { providers.filter { available.contains($0) } }
    /// The permission mode new chats start in, from Settings → Agents.
    var defaultPermissionMode: PermissionMode { settings.defaultPermissionMode }
    /// How long swiping a task snoozes it, from Settings → General.
    var defaultSnooze: SnoozeDuration { settings.defaultSnooze }
    /// The latest sessions, and the subagents and side chats of those shown, which don't count toward the limit.
    func visibleThreads() -> [AgentThread] {
        let sessions = availableProviders.flatMap { provider in
            let matching = threads.filter { $0.provider == provider && !$0.isSubagent && !$0.isSideChat }
                .sorted(by: AgentThread.newestFirst)
            // Snoozed threads and those working aside stay reachable however far newer activity pushes them down.
            let isKept = { (thread: AgentThread) in self.snoozedUntil[thread.id] != nil || self.asideThreadIDs.contains(thread.id) }
            return Array(matching.filter { !isKept($0) }.prefix(25)) + matching.filter(isKept)
        }
        var shown = Set(sessions.map(\.id))
        var children: [AgentThread] = []
        while true {
            let next = threads.filter { !shown.contains($0.id) && ($0.parentID ?? $0.sideChatParentID).map(shown.contains) == true }
            if next.isEmpty { break }
            children += next
            shown.formUnion(next.map(\.id))
        }
        return (sessions + children).sorted(by: AgentThread.newestFirst)
    }

    init(adapters: [any AgentProviderAdapter], settings: IntegrationSettings, defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.settings = settings
        self.adapters = Dictionary(uniqueKeysWithValues: adapters.map { ($0.provider, $0) })
        providers = adapters.map(\.provider)
        // The last launch's findings, until this one's detection finishes.
        available = Set((defaults.stringArray(forKey: Self.availableKey) ?? []).map(AgentProvider.init(rawValue:)))
            .intersection(providers)
        settledThreadIDs = Set(defaults.stringArray(forKey: "integration.settledThreadIDs") ?? [])
        snoozedUntil = defaults.dictionary(forKey: "integration.snoozedThreads") as? [String: Date] ?? [:]
        activity = defaults.data(forKey: "integration.threadActivity")
            .flatMap { try? JSONDecoder().decode([String: ThreadActivity].self, from: $0) } ?? [:]
        let savedThreads = defaults.data(forKey: "integration.retainedThreads")
            .flatMap { try? JSONDecoder().decode(RetainedAgentThreads.self, from: $0).threads } ?? []
        threads = savedThreads.compactMap { saved in
            var thread = saved
            if settledThreadIDs.contains(thread.id) { thread.status = .stopped }
            else if snoozedUntil[thread.id] != nil { thread.status = .unknown }
            else { return nil }
            return thread
        }
        for adapter in adapters {
            let provider = adapter.provider
            adapter.onEvent = { [weak self] event in self?.receive(event, from: provider) }
        }
        wakeExpiredSnoozes()
    }

    private static let availableKey = "integration.availableProviders"

    /// Finds which providers' command-line clients are installed. An installed
    /// provider is available everywhere, with nothing to turn on.
    /// Returns whether any lookup answered, so a failed shell is not trusted.
    private func detectInstallations() async -> Bool {
        let installed = await withTaskGroup(of: (AgentProvider, Bool?).self) { group in
            for provider in providers {
                group.addTask { await (provider, Self.isInstalled(provider)) }
            }
            return await group.reduce(into: [AgentProvider: Bool]()) { $0[$1.0] = $1.1 }
        }
        for (provider, isInstalled) in installed { setAvailable(isInstalled, provider) }
        return !installed.isEmpty
    }

    /// Joins a lookup already running, as launch and the first activation both
    /// refresh at once. A lookup in the last minute that found every provider is
    /// kept: looking again matters only while one is missing.
    private func detectInstallationsIfNeeded() async {
        if let detectionTask { _ = await detectionTask.value; return }
        if let lastDetection, ContinuousClock.now - lastDetection < .seconds(60),
           providers.allSatisfy(available.contains) { return }
        let task = Task { await detectInstallations() }
        detectionTask = task
        let foundAny = await task.value
        detectionTask = nil
        if foundAny { lastDetection = .now }
    }

    /// Whether the provider's command is on the agents' PATH, or nil when the
    /// lookup itself failed, which leaves a working provider as it was.
    private static func isInstalled(_ provider: AgentProvider) async -> Bool? {
        guard let output = try? await IntegrationProcess.run("/usr/bin/which", arguments: [provider.command], acceptedExitCodes: [0, 1]) else {
            return nil
        }
        return !String(decoding: output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func setAvailable(_ isAvailable: Bool, _ provider: AgentProvider) {
        guard adapters[provider] != nil, isAvailable != available.contains(provider) else { return }
        if isAvailable { available.insert(provider) }
        else { available.remove(provider) }
        defaults.set(availableProviders.map(\.rawValue), forKey: Self.availableKey)
        generations[provider, default: 0] += 1
        errors[provider] = nil
        models[provider] = nil
        defaultSettings[provider] = nil
        modelsRefreshDates[provider] = nil
        adapters[provider]?.setEnabled(isAvailable)
        if !isAvailable {
            removeInteractions { $0.taskID.hasPrefix(provider.rawValue + ":") }
            backgroundSessions.removeAll { $0.provider == provider }
            let prefix = provider.rawValue + ":"
            backgroundOutputRevisions = backgroundOutputRevisions.filter { !$0.key.hasPrefix(prefix) }
            for index in threads.indices where threads[index].provider == provider {
                threads[index].status = .unknown
            }
        }
    }

    func canMarkRead(_ thread: AgentThread) -> Bool {
        thread.hasUnreadResult && canChangeReadState(thread)
    }

    func canMarkUnread(_ thread: AgentThread) -> Bool {
        !thread.hasUnreadResult && canChangeReadState(thread)
    }

    private func canChangeReadState(_ thread: AgentThread) -> Bool {
        available.contains(thread.provider) && !deletingThreadIDs.contains(thread.id) && !stoppingThreadIDs.contains(thread.id)
    }

    func supportsDeletion(_ thread: AgentThread) -> Bool {
        adapters[thread.provider] != nil
    }

    func canRename(_ thread: AgentThread) -> Bool {
        available.contains(thread.provider) && !deletedThreadIDs.contains(thread.id) && !deletingThreadIDs.contains(thread.id)
            && !stoppingThreadIDs.contains(thread.id) && !renamingThreadIDs.contains(thread.id)
    }

    @discardableResult
    func renameThread(_ thread: AgentThread, to proposedTitle: String, automatic: Bool = false) async -> Bool {
        let title = proposedTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else {
            actionError = "Enter a name for this chat."
            return false
        }
        guard canRename(thread), let adapter = adapters[thread.provider] else { return false }
        let generation = generations[thread.provider, default: 0]
        if !automatic { cancelTitle(thread.id) }
        renamingThreadIDs.insert(thread.id)
        revisions[thread.id, default: 0] += 1
        defer { renamingThreadIDs.remove(thread.id) }
        do {
            try await adapter.renameThread(thread, to: title, automatic: automatic)
            guard isCurrent(thread.provider, generation: generation), !deletedThreadIDs.contains(thread.id),
                  let index = threads.firstIndex(where: { $0.id == thread.id }) else { return false }
            threads[index].title = title
            threads[index].hasProviderTitle = true
            if drafts[thread.id] != nil { drafts[thread.id] = threads[index] }
            revisions[thread.id, default: 0] += 1
            saveRetainedThreads()
            return true
        } catch {
            if !automatic, isCurrent(thread.provider, generation: generation), !deletedThreadIDs.contains(thread.id) {
                actionError = error.localizedDescription
            }
            return false
        }
    }

    func canDelete(_ thread: AgentThread) -> Bool {
        available.contains(thread.provider) && supportsDeletion(thread)
            && !deletingThreadIDs.contains(thread.id) && !deletedThreadIDs.contains(thread.id) && !stoppingThreadIDs.contains(thread.id)
            && !renamingThreadIDs.contains(thread.id)
    }

    func deletionMessage(for provider: AgentProvider) -> String {
        let scope = adapters[provider]?.capabilities.contains(.deleteDescendants) == true
            ? "This permanently deletes this thread and any child threads it created."
            : "This permanently deletes this thread and its associated agent history."
        return "\(scope) Open tasks for deleted threads will be stopped. This cannot be undone."
    }

    /// Deletes the thread and its saved history from the provider.
    func deleteThread(_ thread: AgentThread) async {
        guard canDelete(thread), let adapter = adapters[thread.provider] else { return }
        deletingThreadIDs.insert(thread.id)
        defer { deletingThreadIDs.remove(thread.id) }
        do {
            try await adapter.deleteThread(thread)
            removeDeletedThread(thread.id)
        } catch {
            // A provider notification can confirm deletion before its RPC connection closes.
            if !deletedThreadIDs.contains(thread.id) { actionError = error.localizedDescription }
        }
    }

    private func removeDeletedThread(_ id: String) {
        removeInteractions { $0.taskID == id }
        guard deletedThreadIDs.insert(id).inserted else { return }
        for sideChat in threads where sideChat.sideChatParentID == id {
            Task { await endSideChat(sideChat) }
        }
        onThreadRemoved?(id)
        recentTranscripts.remove(id)
        media.forget(id)
        inherited[id] = nil
        threads.removeAll { $0.id == id }
        backgroundSessions.removeAll { $0.taskID == id }
        drafts[id] = nil
        cancelTitle(id)
        activity[id] = nil
        metadataRequests.remove(id)
        settledThreadIDs.remove(id)
        asideThreadIDs.remove(id)
        revisions[id, default: 0] += 1
        if viewedThreadID == id { viewedThreadID = nil }
        saveSettled()
        clearSnooze(id)
        saveActivity()
    }

    private func receive(_ event: AgentEvent, from provider: AgentProvider) {
        switch event {
        case .interactionRequested(let request):
            guard available.contains(provider), !deletedThreadIDs.contains(request.taskID) else { return }
            interactions.removeAll { $0.id == request.id }
            interactions.append(request)
        case .interactionResolved(let id):
            interactions.removeAll { $0.id == id }
        case .backgroundSessionsChanged(let sessions):
            guard available.contains(provider) else { return }
            replaceBackgroundSessions(sessions, for: provider)
        case .backgroundSessionOutputChanged(let id):
            guard available.contains(provider) else { return }
            backgroundOutputRevisions[id, default: 0] += 1
        case .threadUpdated(let sessionID, let update):
            guard available.contains(provider) else { return }
            guard let index = threads.firstIndex(where: { $0.provider == provider && $0.sessionID == sessionID }) else { return }
            let previous = threads[index]
            if update.startsNewTurn, !asideThreadIDs.contains(previous.id) {
                resurface(previous)
            }
            let thread = reconcile(update.applying(to: threads[index]))
            threads[index] = thread
            if drafts[thread.id] != nil { drafts[thread.id] = thread }
            revisions[thread.id, default: 0] += 1
            // A provider may tell a subagent's state only from its session's.
            if thread.status != previous.status {
                for subagent in threads where subagent.parentID == thread.id && subagent.status != .done { requestMetadata(subagent.id) }
            }
            saveActivity()
        case .threadInvalidated(let sessionID):
            guard available.contains(provider) else { return }
            let id = "\(provider.rawValue):\(sessionID)"
            guard !deletedThreadIDs.contains(id) else { return }
            if threads.contains(where: { $0.id == id }) { requestMetadata(id) }
            else { Task { await refresh(provider: provider) } }
        case .listInvalidated:
            guard available.contains(provider) else { return }
            Task { await refresh(provider: provider) }
        case .threadDeleted(let sessionID):
            removeDeletedThread("\(provider.rawValue):\(sessionID)")
        case .transcriptChanged(let sessionID):
            guard available.contains(provider) else { return }
            let id = "\(provider.rawValue):\(sessionID)"
            recentTranscripts.remove(id)
            transcriptFeeds[id]?.refresh()
        }
    }

    private func requestMetadata(_ id: String) {
        guard threads.contains(where: { $0.id == id }) else { return }
        metadataRequests.insert(id)
        guard metadataTask == nil else { return }
        metadataTask = Task { [weak self] in
            guard let self else { return }
            defer { self.metadataTask = nil }
            while !self.metadataRequests.isEmpty {
                do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
                let ids = self.metadataRequests
                self.metadataRequests.removeAll()
                for id in ids { await self.refreshMetadata(id) }
            }
        }
    }

    private func refreshMetadata(_ id: String) async {
        guard !renamingThreadIDs.contains(id), let original = threads.first(where: { $0.id == id }), available.contains(original.provider),
              let adapter = adapters[original.provider] else { return }
        let generation = generations[original.provider, default: 0]
        let revision = revisions[id, default: 0]
        do {
            guard let updated = try await adapter.readThread(original.sessionID),
                  isCurrent(original.provider, generation: generation),
                  let index = threads.firstIndex(where: { $0.id == id }) else { return }
            if revisions[id, default: 0] != revision {
                requestMetadata(id)
                return
            }
            threads[index] = reconcile(updated)
            revisions[id, default: 0] += 1
            errors[original.provider] = nil
            saveActivity()
        } catch is CancellationError {
        } catch {
            if isCurrent(original.provider, generation: generation), !deletedThreadIDs.contains(id), !deletingThreadIDs.contains(id) {
                errors[original.provider] = error.localizedDescription
            }
        }
    }

    @discardableResult
    func settle(_ thread: AgentThread) -> AgentThread? {
        guard !deletedThreadIDs.contains(thread.id), !deletingThreadIDs.contains(thread.id), !renamingThreadIDs.contains(thread.id),
              let adapter = adapters[thread.provider] else { return nil }
        settledThreadIDs.insert(thread.id)
        asideThreadIDs.remove(thread.id)
        saveSettled()
        onThreadSettled?(thread.id)
        clearSnooze(thread.id)
        saveRetainedThreads()
        let draft = drafts.removeValue(forKey: thread.id)
        settledDrafts[thread.id] = draft
        metadataRequests.remove(thread.id)
        revisions[thread.id, default: 0] += 1
        if viewedThreadID == thread.id { viewedThreadID = nil }
        stopSession(of: thread, with: adapter) { [weak self] error in
            guard let self else { return }
            if self.settledThreadIDs.contains(thread.id) { self.restore(thread, draft: draft) }
            self.actionError = "Couldn’t stop this session: \(error.localizedDescription)"
        }
        return draft
    }

    /// Stops the thread's session, so it holds no agent process, and shows it as stopped.
    private func stopSession(of thread: AgentThread, with adapter: any AgentProviderAdapter, onFailure: @escaping (Error) -> Void) {
        guard stoppingThreadIDs.insert(thread.id).inserted else { return }
        stopTasks[thread.id] = Task { [weak self] in
            guard let self else { return }
            defer {
                self.stoppingThreadIDs.remove(thread.id)
                self.stopTasks[thread.id] = nil
            }
            do {
                try await adapter.stopThread(thread)
                guard !self.deletedThreadIDs.contains(thread.id) else { return }
                let index = self.threads.firstIndex(where: { $0.id == thread.id })
                var stopped = index.map { self.threads[$0] } ?? thread
                stopped.status = .stopped
                let result = self.reconcile(stopped)
                if let index { self.threads[index] = result }
                else { self.threads.append(result) }
                self.revisions[thread.id, default: 0] += 1
                self.saveActivity()
            } catch {
                onFailure(error)
            }
        }
    }

    /// A settled chat keeps no session running. One still running, such as one
    /// an earlier version opened to show it, is stopped once it's idle.
    private func releaseSettledSessions(of provider: AgentProvider, with adapter: any AgentProviderAdapter) {
        let running = threads.filter {
            $0.provider == provider && settledThreadIDs.contains($0.id) && $0.status.isLive && !$0.status.isWorking
                && !asideThreadIDs.contains($0.id) && !$0.isSubagent && !$0.isSideChat
                && !deletingThreadIDs.contains($0.id) && !deletedThreadIDs.contains($0.id) && !renamingThreadIDs.contains($0.id)
        }
        for thread in running {
            stopSession(of: thread, with: adapter) { _ in }
        }
    }

    /// A thread's work aside is over. A settled one settles again, which ends
    /// the session that work opened.
    func finishAside(_ thread: AgentThread) {
        if settledThreadIDs.contains(thread.id) { settle(thread) } else { asideThreadIDs.remove(thread.id) }
    }

    func restore(_ thread: AgentThread, draft: AgentThread? = nil) {
        guard !deletedThreadIDs.contains(thread.id), !deletingThreadIDs.contains(thread.id) else { return }
        let draft = draft ?? settledDrafts.removeValue(forKey: thread.id)
        settledThreadIDs.remove(thread.id)
        asideThreadIDs.remove(thread.id)
        saveSettled()
        if let draft { drafts[thread.id] = draft }
        if !threads.contains(where: { $0.id == thread.id }) {
            threads.append(reconcile(thread))
        }
        revisions[thread.id, default: 0] += 1
        saveRetainedThreads()
    }

    func thread(_ id: String) -> AgentThread? {
        threads.first { $0.id == id }
    }

    /// Whether the user is alerted about the thread: it isn't settled, snoozed or being deleted.
    func alertsAbout(_ id: String) -> Bool {
        !settledThreadIDs.contains(id) && snoozedUntil[id] == nil && !deletingThreadIDs.contains(id) && !deletedThreadIDs.contains(id)
    }

    /// Whether what a thread needs or finishes is reported on: the user is
    /// alerted about it, or it works aside, which a question brings it back from.
    private func reportsAttention(_ id: String) -> Bool {
        alertsAbout(id) || asideThreadIDs.contains(id)
    }

    func canSnooze(_ thread: AgentThread) -> Bool {
        alertsAbout(thread.id)
    }

    func snooze(_ thread: AgentThread, until date: Date) {
        guard canSnooze(thread), date > .now else { return }
        snoozedUntil[thread.id] = date
        if !threads.contains(where: { $0.id == thread.id }) {
            threads.append(reconcile(thread))
        }
        revisions[thread.id, default: 0] += 1
        saveSnoozes()
        saveActivity()
        scheduleSnoozeWake()
    }

    func unsnooze(_ thread: AgentThread) {
        guard snoozedUntil[thread.id] != nil else { return }
        resurface(thread)
    }

    /// Takes a settled or snoozed chat back up, as the latest. A successful
    /// prompt does so even when the provider doesn't report the start of a new turn.
    func resurface(_ thread: AgentThread) {
        if settledThreadIDs.contains(thread.id) { restore(thread) }
        clearSnooze(thread.id)
        resurface(thread.id, markUnread: false)
        saveActivity()
    }

    private func wakeExpiredSnoozes(now: Date = .now) {
        let expired = snoozedUntil.filter { $0.value <= now }.map(\.key)
        if !expired.isEmpty {
            for id in expired {
                snoozedUntil[id] = nil
                resurface(id, now: now, markUnread: true)
            }
            saveSnoozes()
            saveActivity()
        }
        scheduleSnoozeWake()
    }

    private func resurface(_ id: String, now: Date = .now, markUnread: Bool) {
        asideThreadIDs.remove(id)
        guard let index = threads.firstIndex(where: { $0.id == id }) else {
            activity[id]?.resurface(now: now, markUnread: markUnread)
            return
        }
        activity[id, default: ThreadActivity(thread: threads[index])].resurface(now: now, markUnread: markUnread)
        threads[index] = reconcile(threads[index])
        if drafts[id] != nil { drafts[id] = threads[index] }
        revisions[id, default: 0] += 1
    }

    private func scheduleSnoozeWake() {
        snoozeTask?.cancel()
        guard let next = snoozedUntil.values.min(), next != .distantFuture else {
            snoozeTask = nil
            return
        }
        snoozeTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(max(next.timeIntervalSinceNow, 0))) } catch { return }
            self?.wakeExpiredSnoozes()
        }
    }

    private func saveSnoozes() {
        defaults.set(snoozedUntil, forKey: "integration.snoozedThreads")
    }

    private func clearSnooze(_ id: String) {
        guard snoozedUntil.removeValue(forKey: id) != nil else { return }
        saveSnoozes()
        scheduleSnoozeWake()
    }

    private func saveSettled() {
        defaults.set(settledThreadIDs.sorted(), forKey: "integration.settledThreadIDs")
    }

    func markRead(_ thread: AgentThread) async {
        guard canMarkRead(thread) else { return }
        await updateReadState(thread, unread: false)
    }

    func markUnread(_ thread: AgentThread) async {
        guard canMarkUnread(thread) else { return }
        await updateReadState(thread, unread: true)
    }

    /// Threads with provider read state stay in sync with the provider's own clients; others are tracked by Diffs alone.
    private func updateReadState(_ thread: AgentThread, unread: Bool) async {
        guard let adapter = adapters[thread.provider] else { return }
        guard thread.readState != nil else {
            updateLocalReadState(thread, unread: unread)
            return
        }
        let generation = generations[thread.provider, default: 0]
        do {
            let updated = try await (unread ? adapter.markUnread(thread) : adapter.markRead(thread))
            guard isCurrent(thread.provider, generation: generation),
                  let index = threads.firstIndex(where: { $0.id == thread.id }) else { return }
            if unread {
                if viewedThreadID == thread.id { viewedThreadID = nil }
                activity[thread.id]?.clearReadRevision()
            }
            var latest = threads[index]
            latest.readState = updated
            if !unread { activity[thread.id]?.markRead(latest) }
            threads[index] = reconcile(latest)
            revisions[thread.id, default: 0] += 1
            saveActivity()
        } catch is CancellationError {
        } catch {
            if isCurrent(thread.provider, generation: generation) { actionError = error.localizedDescription }
        }
    }

    private func updateLocalReadState(_ thread: AgentThread, unread: Bool) {
        guard let index = threads.firstIndex(where: { $0.id == thread.id }) else { return }
        if unread {
            if viewedThreadID == thread.id { viewedThreadID = nil }
            activity[thread.id, default: ThreadActivity(thread: threads[index])].markUnread()
        } else {
            activity[thread.id]?.markRead(threads[index])
        }
        threads[index] = reconcile(threads[index])
        revisions[thread.id, default: 0] += 1
        saveActivity()
    }

    func setViewedThread(_ id: String?) {
        viewedThreadID = id
        guard let id else { return }
        acknowledgeResult(for: id)
    }

    /// Opening a task reads its result in Diffs independently of provider read support.
    func acknowledgeResult(for id: String) {
        guard let index = threads.firstIndex(where: { $0.id == id }) else { return }
        activity[threads[index].id]?.markRead(threads[index])
        threads[index].hasUnreadResult = false
        saveActivity()
    }

    private func reconcile(_ thread: AgentThread) -> AgentThread {
        var state = activity[thread.id] ?? ThreadActivity(thread: thread)
        let result = state.update(thread, isViewed: viewedThreadID == thread.id)
        activity[thread.id] = state
        let previous = threads.first(where: { $0.id == thread.id })
        if previous?.status != result.status { onStatusChange?(result) }
        // Initial history and reconnect snapshots establish a baseline; only
        // an observed transition should ask for the user's attention.
        if let previous,
           previous.status != .unknown, previous.status != result.status,
           result.status == .done || result.status == .waiting,
           available.contains(thread.provider), reportsAttention(thread.id) {
            onAttention?(result)
        }
        return result
    }

    /// Saving encodes every thread's activity, and a working agent changes it
    /// several times a second, on the main thread the chat animates on. Writes
    /// within a second are saved together, and on quit.
    private func saveActivity() {
        needsActivitySave = true
        scheduleSave()
    }

    private func saveRetainedThreads() {
        needsRetainedThreadsSave = true
        scheduleSave()
    }

    private func scheduleSave() {
        if pendingSave == nil {
            pendingSave = Task { [weak self] in
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
                self?.flushSaves()
            }
        }
        if terminationObserver == nil {
            terminationObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.willTerminateNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.flushSaves() }
            }
        }
    }

    func flushSaves() {
        pendingSave?.cancel()
        pendingSave = nil
        // A working agent rarely changes its activity, and comparing costs
        // far less than encoding every thread's.
        if needsActivitySave, activity != savedActivity, let data = try? JSONEncoder().encode(activity) {
            defaults.set(data, forKey: "integration.threadActivity")
            savedActivity = activity
        }
        if needsActivitySave || needsRetainedThreadsSave { writeRetainedThreads() }
        needsActivitySave = false
        needsRetainedThreadsSave = false
    }

    private func writeRetainedThreads() {
        let retained = providers.flatMap { provider in
            let sorted = threads.filter { $0.provider == provider }.sorted(by: AgentThread.newestFirst)
            return Array(sorted.filter { settledThreadIDs.contains($0.id) }.prefix(25)) + sorted.filter { snoozedUntil[$0.id] != nil }
        }
        if retained != savedRetainedThreads, let data = try? JSONEncoder().encode(retained) {
            defaults.set(data, forKey: "integration.retainedThreads")
            savedRetainedThreads = retained
        }
    }

    /// Lists tasks again, and a full refresh first looks again for installed
    /// providers, so one installed since launch shows up.
    func refresh(provider: AgentProvider? = nil) async {
        wakeExpiredSnoozes()
        if provider == nil {
            isRefreshing = true
            await detectInstallationsIfNeeded()
        }
        requestedProviders.formUnion(provider.map { [$0] } ?? availableProviders)
        if let refreshTask { await refreshTask.value; return }
        isRefreshing = true
        let task = Task {
            repeat {
                let requested = requestedProviders
                requestedProviders.removeAll()
                await withTaskGroup(of: Void.self) { group in
                    for provider in requested {
                        group.addTask { await self.refresh(provider) }
                    }
                }
            } while !requestedProviders.isEmpty
        }
        refreshTask = task
        await task.value
        refreshTask = nil
        isRefreshing = false
        endListingWait()
    }

    /// Waits for the tasks of a host that just started, so none looks
    /// deleted. A provider that hangs holds this up for ten seconds at most.
    /// Callers go on in the order they came.
    func waitForTasks() async {
        guard !hasListedTasks else { return }
        if listingWaiters.isEmpty {
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(10))
                self?.endListingWait()
            }
        }
        await withCheckedContinuation { listingWaiters.append($0) }
    }

    private func endListingWait() {
        hasListedTasks = true
        let waiters = listingWaiters
        listingWaiters = []
        for waiter in waiters { waiter.resume() }
    }

    private func refresh(_ provider: AgentProvider) async {
        guard available.contains(provider), let adapter = adapters[provider] else { return }
        let generation = generations[provider, default: 0]
        let initialRevisions = revisions
        do {
            let listed = try await adapter.listThreads()
            try Task.checkCancellation()
            guard isCurrent(provider, generation: generation) else { return }
            // A list request started before deletion may still contain its old snapshot.
            let latest = listed.filter { !deletedThreadIDs.contains($0.id) }
            let listedIDs = Set(latest.map(\.id))
            var unlisted: [AgentThread] = []
            for (id, draft) in drafts where draft.provider == provider {
                if listedIDs.contains(id) {
                    drafts[id] = nil
                    continue
                }
                unlisted.append(draft)
            }
            // A bounded provider page can omit a thread immediately after archiving it.
            // Keep recent settled entries so it cannot be replaced by older active history,
            // and every snoozed entry so it can still wake after newer threads push it off the page.
            let unlistedIDs = Set(unlisted.map(\.id))
            let omitted = threads.filter {
                $0.provider == provider && !listedIDs.contains($0.id) && !unlistedIDs.contains($0.id)
            }.sorted(by: AgentThread.newestFirst)
            let retained = Array(omitted.filter { settledThreadIDs.contains($0.id) }.prefix(25)) + omitted.filter { snoozedUntil[$0.id] != nil }
            let incoming = latest + unlisted + retained
            let incomingIDs = Set(incoming.map(\.id))
            let changed = threads.filter {
                $0.provider == provider && revisions[$0.id, default: 0] != initialRevisions[$0.id, default: 0]
            }
            let reconciled = incoming.map { source in
                changed.first(where: { $0.id == source.id }) ?? reconcile(source)
            } + changed.filter { !incomingIDs.contains($0.id) }
            threads.removeAll { $0.provider == provider }
            threads.append(contentsOf: reconciled)
            saveActivity()
            releaseSettledSessions(of: provider, with: adapter)
            errors[provider] = nil
            refreshModelsIfNeeded(provider)
        } catch is CancellationError {
        } catch {
            guard isCurrent(provider, generation: generation) else { return }
            errors[provider] = error.localizedDescription
            for index in threads.indices where threads[index].provider == provider {
                threads[index].status = .unknown
            }
        }
    }

    /// Whether the chat can be forked into any available provider.
    func canFork(_ thread: AgentThread) -> Bool {
        availableProviders.contains { canFork(thread, into: $0) }
    }

    /// Whether the chat can be forked into a provider: its own, which copies the
    /// conversation itself if it can, or another, which takes over the
    /// conversation through prompts.
    func canFork(_ thread: AgentThread, into provider: AgentProvider) -> Bool {
        available.contains(thread.provider) && available.contains(provider)
            && !deletingThreadIDs.contains(thread.id) && !deletedThreadIDs.contains(thread.id)
            && !stoppingThreadIDs.contains(thread.id) && !renamingThreadIDs.contains(thread.id)
    }

    /// Forks the chat into a provider, whole or before a prompt, as its
    /// `editTarget` names it. Returns the fork and the original images of
    /// that prompt, to send again.
    func forkThread(_ thread: AgentThread, into provider: AgentProvider, before messageID: String?) async throws -> (fork: AgentThread, images: [Data]) {
        guard canFork(thread, into: provider) else { throw IntegrationError(message: "This chat cannot be forked right now.") }
        let adapter = try availableAdapter(for: provider)
        let generation = generations[provider, default: 0]
        var images: [Data] = []
        if let messageID { images = try await availableAdapter(for: thread.provider).promptImages(of: thread, messageID: messageID) }
        let fork = provider == thread.provider
            ? try await adapter.forkThread(thread, before: messageID)
            : try await handOver(thread, before: messageID, to: adapter)
        guard isCurrent(provider, generation: generation) else { throw CancellationError() }
        if provider == thread.provider { try await inherit(from: thread, into: fork) }
        registerDraft(fork)
        return (fork, images)
    }

    /// A fork of a chat forked from another provider's shows the
    /// conversation that chat took, and hands it over again with its first
    /// prompt when the fork starts before the prompt that carried it.
    private func inherit(from thread: AgentThread, into fork: AgentThread) async throws {
        guard var conversation = inherited[thread.id] else { return }
        conversation.isDelivered = try await !availableAdapter(for: fork.provider).historyPage(for: fork, before: nil, preview: nil).messages.isEmpty
        inherited[fork.id] = conversation
    }

    /// Starts a chat with another provider that shows the thread's
    /// conversation, up to a prompt when one is given, and hands its agent the
    /// newest part that fits half the window of the model it runs, with its first prompt.
    private func handOver(_ thread: AgentThread, before messageID: String?, to adapter: any AgentProviderAdapter) async throws -> AgentThread {
        var messages = try await conversation(of: thread)
        if let messageID {
            guard let end = messages.firstIndex(where: { $0.editTarget == messageID }) else {
                throw IntegrationError(message: "That message is no longer in the conversation. Reload it and try again.")
            }
            messages.removeSubrange(end...)
        }
        // A cross-provider fork can outlive its source. Keep its previews
        // with the handoff, but never put the bytes in transcript events.
        for i in messages.indices where messages[i].images == nil && messages[i].attachmentCount > 0 {
            var previews: [Data] = []
            for index in 0..<messages[i].attachmentCount {
                try Task.checkCancellation()
                if let original = await promptImage(index, of: messages[i].id, in: thread),
                   let thumbnail = await TranscriptImage.display(original, maxPixelSize: 320) { previews.append(thumbnail) }
            }
            if previews.count == messages[i].attachmentCount { messages[i].images = previews }
        }
        let fork = try await adapter.createThread(directory: thread.directory, settings: nil, title: thread.forkTitle, worktree: nil)
        let reported = await adapter.contextWindow(for: fork)
        let window = reported ?? ForkHandoff.assumedContextWindow
        let handoff = ForkHandoff.text(of: messages.map(withPages), from: thread.provider,
                                       fittingIn: Int(Double(window) * ForkHandoff.windowShare))
        Logger(subsystem: "Diffs", category: "Forks").info("""
            Forked \(thread.id, privacy: .public) into \(fork.id, privacy: .public): a handoff of about \
            \(ForkHandoff.estimatedTokens(handoff ?? "")) tokens for a \(window)-token window\(reported == nil ? " (assumed)" : "", privacy: .public)
            """)
        if !messages.isEmpty { inherited[fork.id] = InheritedConversation(messages: messages, handoff: handoff) }
        return fork
    }

    func canStartSideChat(_ thread: AgentThread) -> Bool {
        available.contains(thread.provider) && !thread.isSubagent && !thread.isSideChat
            && !deletingThreadIDs.contains(thread.id) && !deletedThreadIDs.contains(thread.id) && !stoppingThreadIDs.contains(thread.id)
    }

    /// Starts a side chat about a thread's conversation. It replaces the
    /// thread's previous one, which ends once the new one has started.
    func startSideChat(of thread: AgentThread) async throws -> AgentThread {
        guard canStartSideChat(thread) else { throw IntegrationError(message: "A side chat can’t start here right now.") }
        let adapter = try availableAdapter(for: thread.provider)
        let generation = generations[thread.provider, default: 0]
        let sideChat = try await adapter.startSideChat(of: thread)
        guard isCurrent(thread.provider, generation: generation) else {
            await adapter.endSideChat(sideChat)
            throw CancellationError()
        }
        for previous in threads where previous.sideChatParentID == thread.id && previous.id != sideChat.id {
            await endSideChat(previous)
        }
        registerDraft(sideChat)
        return sideChat
    }

    private func endSideChat(_ thread: AgentThread) async {
        await adapters[thread.provider]?.endSideChat(thread)
        removeDeletedThread(thread.id)
    }

    func createThread(provider: AgentProvider, directory: String, settings: TaskStartSettings?,
                      inNewWorktree: Bool, worktreePrompt: String?) async throws -> AgentThread {
        let adapter = try availableAdapter(for: provider)
        let generation = generations[provider, default: 0]
        var settings = settings
        if let model = settings?.model {
            settings?.model = models[provider]?.model(running: model)?.id ?? model
            try validate(.model(settings?.model ?? model, reasoningEffort: settings?.reasoningEffort), provider: provider, model: settings?.model)
        }
        if let isFastMode = settings?.isFastMode {
            try validate(.fastMode(isFastMode), provider: provider, model: settings?.model ?? defaultSettings[provider]?.model)
        }
        // Every chat starts in a mode Diffs chose, rather than whatever the provider's own settings say.
        var started = settings ?? TaskStartSettings()
        started.permissionMode = PermissionMode.resolved(
            settings?.permissionMode ?? defaultPermissionMode,
            allowed: models[provider]?.permissionModes(running: settings?.model ?? defaultSettings[provider]?.model)
        )
        // Only a new checkout needs its name before the first turn.
        let preview = inNewWorktree ? worktreePrompt : nil
        let names: ChatNames? = if let preview { await chatNames(for: preview) } else { nil }
        try Task.checkCancellation()
        guard isCurrent(provider, generation: generation) else { throw CancellationError() }
        let worktree = inNewWorktree ? AgentWorktree(name: names?.branch ?? "\(provider.rawValue)-task") : nil
        let thread = try await adapter.createThread(directory: directory, settings: started, title: names?.title, worktree: worktree)
        try Task.checkCancellation()
        guard isCurrent(provider, generation: generation) else { throw CancellationError() }
        if preview == nil { pendingTitles[thread.id] = .awaitingPrompt }
        return thread
    }

    /// Keep the chosen provider boundary even if its CLI fails or is uninstalled.
    func generateText(_ request: AgentTextRequest) async throws -> String {
        let selection = settings.textGenerationModel
        let generator = try availableAdapter(for: selection.provider)
        return try await generator.generateText(request, model: selection.model)
    }

    private func chatNames(for prompt: String) async -> ChatNames? {
        // An image-only prompt has no text to share with the naming model.
        if prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return ChatNames(title: "Discuss Attached Image", branch: "discuss-attached-image")
        }
        guard let output = try? await generateText(ChatNames.request(for: prompt)) else { return nil }
        return ChatNames.parse(output)
    }

    private func cancelTitle(_ id: String) {
        if case let .generating(task) = pendingTitles.removeValue(forKey: id) { task.cancel() }
    }

    private func titleAfterFirstSend(_ thread: AgentThread, prompt: String) {
        guard case .sending = pendingTitles[thread.id] else { return }
        pendingTitles[thread.id] = .generating(Task {
            defer { pendingTitles[thread.id] = nil }
            guard let names = await chatNames(for: prompt), !Task.isCancelled,
                  let current = threads.first(where: { $0.id == thread.id }) else { return }
            await renameThread(current, to: names.title, automatic: true)
        })
    }

    func registerDraft(_ thread: AgentThread) {
        // A creation event may have already refreshed this thread into the list.
        if let current = threads.first(where: { $0.id == thread.id }) {
            drafts[thread.id] = current
        } else {
            let draft = reconcile(thread)
            drafts[thread.id] = draft
            threads.insert(draft, at: 0)
        }
        revisions[thread.id, default: 0] += 1
        saveActivity()
    }

    func prepareLaunch(for thread: AgentThread) async throws -> AgentLaunch {
        if let stopTask = stopTasks[thread.id] { await stopTask.value }
        try Task.checkCancellation()
        let adapter = try availableAdapter(for: thread.provider)
        // Opening a settled chat in a terminal takes it back up, so its session isn't stopped as settled.
        if settledThreadIDs.contains(thread.id) { restore(thread) }
        let generation = generations[thread.provider, default: 0]
        let launch = try await adapter.prepareLaunch(for: thread)
        try Task.checkCancellation()
        guard isCurrent(thread.provider, generation: generation) else { throw CancellationError() }
        return launch
    }

    /// A thread by task ID, asking its provider for one that isn't listed,
    /// such as a subagent whose session's turns Diffs hasn't read yet.
    func lookUpThread(_ id: String) async -> AgentThread? {
        if let thread = threads.first(where: { $0.id == id }) { return thread }
        let parts = id.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return nil }
        let provider = AgentProvider(rawValue: parts[0])
        guard available.contains(provider) else { return nil }
        return try? await adapters[provider]?.readThread(parts[1])
    }

    /// The task a local agent's tool call comes from, as its provider tells from the call's `_meta`.
    func toolCaller(meta: [String: Any]) -> String? {
        for provider in available {
            guard let adapter = adapters[provider], let sessionID = adapter.toolCallSession(meta: meta) else { continue }
            return "\(provider.rawValue):\(sessionID)"
        }
        return nil
    }

    func capabilities(of provider: AgentProvider) -> AgentCapabilities {
        adapters[provider]?.capabilities ?? []
    }

    func openConversation(_ thread: AgentThread) async throws {
        if let stopTask = stopTasks[thread.id] { await stopTask.value }
        try Task.checkCancellation()
        try await availableAdapter(for: thread.provider).openConversation(thread)
    }

    func respond(to request: AgentInteraction, with decision: AgentDecision) async throws {
        guard interactions.contains(where: { $0.id == request.id }),
              let thread = threads.first(where: { $0.id == request.taskID }) else {
            throw IntegrationError(message: "This request has already been answered or cancelled.")
        }
        if let responder = hostResponders.removeValue(forKey: request.id) {
            interactions.removeAll { $0.id == request.id }
            return responder(decision)
        }
        try await availableAdapter(for: thread.provider).respond(to: request.id, with: decision)
        interactions.removeAll { $0.id == request.id }
    }

    /// Shows a request the host itself makes in its task's chat, as an agent's
    /// question shows, and alerts the user as for one, until it's answered or
    /// withdrawn. False when the task is gone.
    func present(_ request: AgentInteraction, respond: @escaping (AgentDecision?) -> Void) -> Bool {
        guard let thread = threads.first(where: { $0.id == request.taskID }), !deletedThreadIDs.contains(thread.id) else { return false }
        hostResponders[request.id] = respond
        interactions.removeAll { $0.id == request.id }
        interactions.append(request)
        if reportsAttention(thread.id) {
            var waiting = thread
            waiting.status = .waiting
            onAttention?(waiting)
        }
        return true
    }

    /// Takes back a request the host showed, without answering it.
    func withdraw(_ id: String) {
        guard let responder = hostResponders.removeValue(forKey: id) else { return }
        interactions.removeAll { $0.id == id }
        responder(nil)
    }

    /// Whether a task waits on a request the host showed, which its agent
    /// doesn't report as waiting.
    func isWaitingOnHost(_ taskID: String) -> Bool {
        interactions.contains { $0.taskID == taskID && hostResponders[$0.id] != nil }
    }

    /// Drops requests, telling the host's own they were withdrawn.
    private func removeInteractions(where shouldRemove: (AgentInteraction) -> Bool) {
        for request in interactions where shouldRemove(request) {
            hostResponders.removeValue(forKey: request.id)?(nil)
        }
        interactions.removeAll(where: shouldRemove)
    }

    func historyPage(for thread: AgentThread, before cursor: HistoryCursor? = nil, forDisplay: Bool = true,
                     preview: ((HistoryPage) -> Void)? = nil) async throws -> HistoryPage {
        let adapter = try availableAdapter(for: thread.provider)
        let inherited = inherited[thread.id]?.messages ?? []
        if case .inherited(let end) = cursor {
            let page = HistoryPage.slice(inherited, before: end, cursor: HistoryCursor.inherited)
            return await present(page, in: thread, inherited: [], forDisplay: forDisplay)
        }
        let page = try await adapter.historyPage(for: thread, before: cursor, preview: preview.map { receive in
            { [weak self] page in
                if let self { receive(await self.present(page, in: thread, inherited: inherited)) }
            }
        })
        return await present(page, in: thread, inherited: inherited, forDisplay: forDisplay)
    }

    private func present(_ page: HistoryPage, in thread: AgentThread, inherited: [TranscriptMessage], forDisplay: Bool = true) async -> HistoryPage {
        var result = page
        if result.before == nil && !inherited.isEmpty { result.before = .inherited(inherited.count) }
        result.messages = page.messages.map { withPages(relayed($0, in: thread)).referencingImages }
        if forDisplay { result.messages = await media.prepare(result.messages, of: thread) }
        return result
    }

    /// Tool consumers usually need only the latest answer. Stop at the
    /// requested boundary even when it lies in an older provider page.
    func recentMessages(for thread: AgentThread, turns: Int = 1, through id: String? = nil) async throws -> [TranscriptMessage] {
        var pages: [[TranscriptMessage]] = []
        var remaining = turns
        var cursor: HistoryCursor?
        var seen = Set<HistoryCursor>()
        repeat {
            try Task.checkCancellation()
            let page = try await historyPage(for: thread, before: cursor, forDisplay: false)
            pages.append(page.messages)
            if let id {
                if page.messages.contains(where: { $0.id == id }) { break }
            } else {
                remaining -= page.messages.foldingReports().filter(\.startsTurn).count
                if remaining <= 0 { break }
            }
            guard let next = page.before, seen.insert(next).inserted else { break }
            cursor = next
        } while true
        return pages.reversed().flatMap { $0 }
    }

    /// The conversation as clients show it, except that pages stay in the
    /// replies that wrote them, as Diffs keeps it for a fork.
    private func conversation(of thread: AgentThread) async throws -> [TranscriptMessage] {
        let own = try await availableAdapter(for: thread.provider).transcript(for: thread).map { relayed($0, in: thread) }
        return (inherited[thread.id]?.messages ?? []) + own
    }

    private func withPages(_ source: TranscriptMessage) -> TranscriptMessage {
        guard source.role == .assistant else { return source }
        var message = source
        message.blocks = source.blocks.flatMap { block in
            guard case .text(let text, let id, let phase) = block else { return [block] }
            return ChatPages.blocks(inReply: text, id: id, phase: phase)
        }
        return message
    }

    private func relayed(_ source: TranscriptMessage, in thread: AgentThread) -> TranscriptMessage {
        var message = source
        // A fork's first prompt carries the conversation the chat shows ahead of it.
        if message.role == .user, let first = message.blocks.first, first.text != nil,
           let request = ForkHandoff.request(in: message.text) {
            message.blocks = request.isEmpty ? [] : [.text(request, id: first.id)]
        }
        if message.role == .user, let first = message.blocks.first, let text = first.text,
           let relayed = RelayedMessage.relay(in: message.text) ?? RelayedMessage.relay(in: text) {
            message.blocks = [.text(relayed.body, id: first.id)]
            message.relay = relayed.relay
        } else if message.role == .user, message.relay == nil, let parent = thread.parentSessionID {
            // Only its own agent prompts a subagent, so each of its prompts is that agent's, even a
            // fork's: Claude references its parent's history and Codex lists only the fork's own turns.
            message.relay = TranscriptRelay(kind: .task, senders: [.init(name: thread.provider.name, sessionID: parent)])
        }
        // An agent is named as its thread is listed, once it has been.
        for index in message.relay?.senders.indices ?? 0..<0 {
            guard let id = message.relay?.senders[index].sessionID,
                  let agent = threads.first(where: { $0.provider == thread.provider && $0.sessionID == id }) else { continue }
            message.relay?.senders[index].name = "\(agent.provider.name) · \(agent.title)"
        }
        return message
    }

    /// Sends a prompt, which unsettles the chat unless its agent is to work
    /// `aside`. Callers resurface it once the prompt is sent.
    func sendPrompt(_ text: String, images: [URL] = [], to thread: AgentThread, aside: Bool = false) async throws {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty || !images.isEmpty else { return }
        guard !thread.isSubagent else { throw IntegrationError(message: "A subagent takes instructions only from its own agent.") }
        guard thread.status != .waiting else {
            throw IntegrationError(message: "\(thread.provider.name) is waiting for an answer. Reply on the host.")
        }
        guard !rewindingThreadIDs.contains(thread.id) else {
            throw IntegrationError(message: "This conversation is being edited. Try again when it finishes.")
        }
        if let stopTask = stopTasks[thread.id] { await stopTask.value }
        try Task.checkCancellation()
        let adapter = try availableAdapter(for: thread.provider)
        // Before its session opens, so it isn't stopped again as settled.
        if aside { asideThreadIDs.insert(thread.id) }
        else if settledThreadIDs.contains(thread.id) { restore(thread) }
        // Reserve the first prompt before sending. A follow-up can finish first.
        if case .awaitingPrompt = pendingTitles[thread.id] {
            pendingTitles[thread.id] = .sending
            do {
                try await adapter.sendPrompt(text, images: images, to: thread)
                titleAfterFirstSend(thread, prompt: text)
            } catch {
                if case .sending = pendingTitles[thread.id] { pendingTitles[thread.id] = .awaitingPrompt }
                throw error
            }
            return
        }
        // A fork of another provider's chat hands its agent that chat's conversation with its first prompt.
        guard var conversation = inherited[thread.id], let handoff = conversation.handoff, !conversation.isDelivered else {
            return try await adapter.sendPrompt(text, images: images, to: thread)
        }
        // Marked first, so that a prompt sent meanwhile doesn't carry it too.
        conversation.isDelivered = true
        inherited[thread.id] = conversation
        do {
            try await adapter.sendPrompt(ForkHandoff.prompt(text, after: handoff), images: images, to: thread)
        } catch {
            inherited[thread.id]?.isDelivered = false
            throw error
        }
    }

    func skills(for thread: AgentThread) async throws -> [AgentSkill] {
        try await availableAdapter(for: thread.provider).skills(in: thread.directory)
    }

    /// The account and usage a provider reports, for Settings → Agents.
    func usage(of provider: AgentProvider) async throws -> AgentUsageSnapshot {
        try await availableAdapter(for: provider).accountUsage()
    }

    /// The processes that run agents' turns.
    var agentPIDs: [pid_t] { adapters.values.flatMap(\.agentPIDs) }

    func skills(provider: AgentProvider, directory: String) async throws -> [AgentSkill] {
        try await availableAdapter(for: provider).skills(in: directory)
    }

    /// An image attached to a prompt as it was sent, by the prompt's message ID
    /// and the image's place among its images. A fork keeps only the previews
    /// of the prompts it inherited from another provider.
    func promptImage(_ index: Int, of messageID: String, in thread: AgentThread) async -> Data? {
        guard index >= 0 else { return nil }
        if let inherited = inherited[thread.id]?.messages.first(where: { $0.id == messageID }) {
            guard let images = inherited.images, images.indices.contains(index) else { return nil }
            return images[index]
        }
        return try? await availableAdapter(for: thread.provider).promptImages(of: thread, messageID: messageID, only: index).first
    }

    func rewind(_ thread: AgentThread, before messageID: String) async throws -> (messages: [TranscriptMessage], images: [Data]) {
        guard thread.status != .processing, thread.status != .waiting, rewindingThreadIDs.insert(thread.id).inserted else {
            throw IntegrationError(message: "Wait for the agent to finish or stop it before editing a message.")
        }
        defer { rewindingThreadIDs.remove(thread.id) }
        let adapter = try availableAdapter(for: thread.provider)
        let images = try await adapter.promptImages(of: thread, messageID: messageID)
        let own = try await adapter.rewind(thread, before: messageID).map { relayed($0, in: thread) }
        // Rewinding a fork's first prompt takes its handoff too, so the next prompt carries it again.
        if own.isEmpty, inherited[thread.id]?.isDelivered == true { inherited[thread.id]?.isDelivered = false }
        media.forget(thread.id)
        recentTranscripts.remove(thread.id)
        // The refreshed feed reaches inherited rows via its own cursor.
        // Never splice the entire handoff directly onto a partial tail.
        let messages = own.map { withPages($0).referencingImages }
        return (await media.prepare(messages, of: thread), images)
    }

    func interrupt(_ thread: AgentThread) async throws {
        try await availableAdapter(for: thread.provider).interrupt(thread)
    }

    func endBackgroundWork(_ thread: AgentThread) async throws {
        try await availableAdapter(for: thread.provider).endBackgroundWork(thread)
    }

    private func refreshModelsIfNeeded(_ provider: AgentProvider) {
        guard let adapter = adapters[provider],
              !listingModels.contains(provider), modelsRefreshDates[provider].map({ $0 <= .now }) ?? true else { return }
        listingModels.insert(provider)
        let generation = generations[provider, default: 0]
        Task {
            defer { listingModels.remove(provider) }
            do {
                let listed = try await adapter.models()
                guard isCurrent(provider, generation: generation) else { return }
                models[provider] = listed
                defaultSettings[provider] = adapter.defaultSettings
                modelsRefreshDates[provider] = .now.addingTimeInterval(30 * 60)
            } catch {
                guard isCurrent(provider, generation: generation) else { return }
                modelsRefreshDates[provider] = .now.addingTimeInterval(2 * 60)
            }
        }
    }

    /// Checks a settings change against the models the provider lists, so only
    /// a choice its own picker offers reaches it.
    func validate(_ change: AgentSettingsChange, for thread: AgentThread) throws {
        try validate(change, provider: thread.provider, model: thread.model)
    }

    private func validate(_ change: AgentSettingsChange, provider: AgentProvider, model: String?) throws {
        let models = models[provider] ?? []
        switch change {
        case .model(let id, let reasoningEffort):
            guard let model = models.first(where: { $0.id == id }) else {
                throw IntegrationError(message: "\(provider.name) doesn’t offer that model.")
            }
            if let reasoningEffort, !model.reasoningEfforts.contains(reasoningEffort) {
                throw IntegrationError(message: "\(model.name) doesn’t offer that reasoning effort.")
            }
        case .fastMode(let isOn):
            if isOn, models.model(running: model)?.supportsFastMode != true {
                throw IntegrationError(message: "Fast mode isn’t available with this model.")
            }
        case .permissionMode(let mode):
            if models.permissionModes(running: model)?.contains(mode) == false {
                throw IntegrationError(message: "\(provider.name) can’t use that permission mode here.")
            }
        }
    }

    func changeSettings(_ change: AgentSettingsChange, of thread: AgentThread) async throws {
        try await availableAdapter(for: thread.provider).changeSettings(change, of: thread)
        // It may have queued the change until its turn finishes.
        if thread.provider.info.confirmsPermissionMode, case .permissionMode = change {
            await refreshMetadata(thread.id)
        } else {
            record(change, for: thread.id)
        }
    }

    /// Shows a settings change right away. Its adapter reports it from then on,
    /// until the provider reports the thread's settings itself.
    private func record(_ change: AgentSettingsChange, for id: String) {
        guard let index = threads.firstIndex(where: { $0.id == id }) else { return }
        threads[index] = change.applying(to: threads[index])
        if drafts[id] != nil { drafts[id] = threads[index] }
        revisions[id, default: 0] += 1
    }

    private func availableAdapter(for provider: AgentProvider) throws -> any AgentProviderAdapter {
        guard available.contains(provider), let adapter = adapters[provider] else {
            throw IntegrationError(message: "\(provider.name) isn’t installed on this Mac.")
        }
        return adapter
    }

    func stopBackgroundSession(id: String, of taskID: String) async throws {
        guard let session = backgroundSessions.first(where: { $0.id == id && $0.taskID == taskID }) else { return }
        try await availableAdapter(for: session.provider).stopBackgroundSession(session)
    }

    func backgroundSessionOutput(for session: AgentBackgroundSession) async -> WireCommandOutput? {
        guard available.contains(session.provider), let adapter = adapters[session.provider] else { return nil }
        return await adapter.backgroundSessionOutput(for: session)
    }

    private func replaceBackgroundSessions(_ sessions: [AgentBackgroundSession], for provider: AgentProvider) {
        let filtered = sessions.filter { !deletedThreadIDs.contains($0.taskID) }
        let updated = (backgroundSessions.filter { $0.provider != provider } + filtered)
            .sorted(by: AgentBackgroundSession.newestFirst)
        let activeIDs = Set(updated.map(\.id))
        if backgroundOutputRevisions.keys.contains(where: { !activeIDs.contains($0) }) {
            backgroundOutputRevisions = backgroundOutputRevisions.filter { activeIDs.contains($0.key) }
        }
        guard updated != backgroundSessions else { return }
        backgroundSessions = updated
        onBackgroundSessionsChange?()
    }

    private func isCurrent(_ provider: AgentProvider, generation: Int) -> Bool {
        available.contains(provider) && generations[provider, default: 0] == generation
    }
}

private extension TranscriptMessage {
    var referencingImages: Self {
        guard let images else { return self }
        var row = self
        row.imageCount = images.count
        row.images = nil
        return row
    }
}
