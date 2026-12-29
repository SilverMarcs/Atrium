import Foundation
import Observation

/// Transport-independent conversation state, shared by local and remote clients.
@MainActor
@Observable
final class ConversationStore {
  // Per task, so a chat only updates for its own task's changes.
  let transcripts = KeyedState<[TranscriptMessage]> { !$0.isEmpty }
  let pendingPrompts = KeyedState<[PendingPrompt]>()
  let tasksAwaitingAgent = KeyedState<UUID>()
  @ObservationIgnored private var deliveries: [UUID: Task<Void, Never>] = [:]
  /// Takes a prompt that couldn't be sent back to its task's composer, with why.
  @ObservationIgnored var onReturn: ((_ prompt: PendingPrompt, _ taskID: String, _ reason: String?) -> Void)?
  /// The row IDs of prompts sent from here that the transcript shows, by their
  /// transcript message ID, so their rows keep the IDs they were drawn with.
  private let confirmedRows = KeyedState<[String: String]>()
  /// Each transcript's user message IDs, oldest first, as last reconciled.
  @ObservationIgnored private var userMessageIDs: [String: [String]] = [:]
  private static let acknowledgementTimeout: Duration = .seconds(20)

  @discardableResult
  func enqueue(_ text: String, images: [Data], to taskID: String, isSteer: Bool = false) -> PendingPrompt {
    let prompt = PendingPrompt(
      text: text, images: images,
      anchorUserMessageID: newestUserMessageID(in: taskID),
      expectedUserMessagesAfterAnchor: nextExpectedUserMessageCount(for: taskID),
      isSteer: isSteer
    )
    pendingPrompts[taskID, default: []].append(prompt)
    tasksAwaitingAgent[taskID] = prompt.id
    return prompt
  }

  /// One prompt's delivery lifecycle. Expiry is a delivery deadline,
  /// independent of the view's lifetime or animation timing.
  func deliver(
    _ id: UUID, to taskID: String,
    using send: @escaping @MainActor (PendingPrompt) async throws -> Void,
    status: @escaping @MainActor () -> AgentThreadStatus?
  ) {
    guard deliveries[id] == nil,
      let prompt = pendingPrompts[taskID]?.first(where: { $0.id == id }),
      prompt.state == .sending
    else { return }
    tasksAwaitingAgent[taskID] = id
    // Leaving the app right after sending still gets the prompt to the host.
    // Taken before the Task starts, so a new chat's hold hands over without a gap.
    let hold = BackgroundHold("Send Prompt")
    deliveries[id] = Task { [weak self] in
      do {
        try await send(prompt)
        hold.end()
        guard let self, !Task.isCancelled else { return }
        self.update(id, in: taskID) { $0.state = .sent }
        try await self.awaitTranscript(id, in: taskID, status: status)
      } catch {
        hold.end()
        if !Task.isCancelled {
          self?.giveBack(id, in: taskID, reason: error.localizedDescription)
        }
      }
      self?.deliveries[id] = nil
    }
  }

  /// Gives a sent prompt a while to show in the transcript. One the agent
  /// hasn't taken by then stays while it works, and goes once it stops.
  private func awaitTranscript(
    _ id: UUID, in taskID: String, status: @escaping @MainActor () -> AgentThreadStatus?
  ) async throws {
    try await Task.sleep(for: Self.acknowledgementTimeout)
    guard !Task.isCancelled else { return }
    if status() == .processing {
      update(id, in: taskID) { $0.isOverdue = true }
    } else {
      pendingPrompts[taskID]?.removeAll { $0.id == id && $0.state == .sent }
    }
    stopAwaitingAgent(for: taskID, after: id)
  }

  /// Shows a queued prompt the host is sending as a prompt on its way, in the
  /// same row, until the transcript shows it.
  func adopt(_ queued: QueuedPrompt, in taskID: String, status: @escaping @MainActor () -> AgentThreadStatus?) {
    guard pendingPrompts[taskID]?.contains(where: { $0.id == queued.id }) != true else { return }
    let prompt = PendingPrompt(
      id: queued.id, text: queued.text, images: queued.images, state: .sent,
      anchorUserMessageID: newestUserMessageID(in: taskID),
      expectedUserMessagesAfterAnchor: nextExpectedUserMessageCount(for: taskID)
    )
    pendingPrompts[taskID, default: []].append(prompt)
    tasksAwaitingAgent[taskID] = prompt.id
    deliveries[prompt.id] = Task { [weak self] in
      try? await self?.awaitTranscript(prompt.id, in: taskID, status: status)
      self?.deliveries[prompt.id] = nil
    }
  }

  /// The host put back a queued prompt it couldn't send, which shows as queued again.
  func dropAdopted(_ id: UUID, in taskID: String) {
    // The transcript may have arrived before the acknowledgement was lost.
    // Return the timeline ID to the held draft so both rows remain distinct.
    let row = PendingPrompt.timelineID(id)
    if let confirmed = confirmedRows[taskID]?.first(where: { $0.value == row }) {
      confirmedRows[taskID]?[confirmed.key] = nil
    }
    deliveries.removeValue(forKey: id)?.cancel()
    pendingPrompts[taskID]?.removeAll { $0.id == id }
    stopAwaitingAgent(for: taskID, after: id)
  }

  func update(_ id: UUID, in taskID: String, _ update: (inout PendingPrompt) -> Void) {
    guard var prompts = pendingPrompts[taskID],
      let index = prompts.firstIndex(where: { $0.id == id })
    else { return }
    update(&prompts[index])
    pendingPrompts[taskID] = prompts
  }

  /// Takes a prompt that couldn't be sent out of the timeline and hands it
  /// back to be sent again from the composer.
  func giveBack(_ id: UUID, in taskID: String, reason: String? = nil) {
    guard var prompts = pendingPrompts[taskID],
      let index = prompts.firstIndex(where: { $0.id == id })
    else { return }
    let prompt = prompts.remove(at: index)
    for later in prompts.indices.dropFirst(index) {
      prompts[later].expectedUserMessagesAfterAnchor -= 1
    }
    pendingPrompts[taskID] = prompts.isEmpty ? nil : prompts
    stopAwaitingAgent(for: taskID, after: id)
    onReturn?(prompt, taskID, reason)
  }

  func stopAwaitingAgent(for taskID: String, after id: UUID) {
    if tasksAwaitingAgent[taskID] == id { tasksAwaitingAgent[taskID] = nil }
  }

  /// Only a change of status answers a prompt: the status it was sent at, such
  /// as the last turn's `done`, keeps arriving with unrelated task-list changes
  /// until the agent starts on it.
  func noteStatus(_ status: AgentThreadStatus, previous: AgentThreadStatus?, for taskID: String) {
    if let previous, previous != status, status != .idle {
      tasksAwaitingAgent[taskID] = nil
    }
    if status != .processing, pendingPrompts[taskID]?.contains(where: { $0.isOverdue && $0.state == .sent }) == true {
      pendingPrompts[taskID]?.removeAll { $0.isOverdue && $0.state == .sent }
    }
  }

  func footerStatus(for taskID: String, status: AgentThreadStatus) -> AgentThreadStatus {
    if tasksAwaitingAgent[taskID] != nil && status != .waiting { return .processing }
    // A provider may report worker startup as processing before any turn exists.
    if status == .processing, transcripts[taskID]?.isEmpty != false,
       pendingPrompts[taskID]?.isEmpty != false { return .idle }
    return status
  }

  /// Recognizes prompts by their position after an anchor, including image-only
  /// prompts and providers that normalize the text stored in their transcripts.
  func reconcile(taskID: String) {
    followNewIDs(in: taskID)
    let messages = transcripts[taskID] ?? []
    let prompts = pendingPrompts[taskID] ?? []
    var confirmed = Set<UUID>()
    for prompt in prompts {
      guard let message = messages.prompt(prompt.expectedUserMessagesAfterAnchor, after: prompt.anchorUserMessageID)
      else { continue }
      confirmed.insert(prompt.id)
      confirmedRows[taskID, default: [:]][message.id] = prompt.timelineID
    }
    // Each write updates the chat showing this task, so only write what changed.
    if !confirmed.isEmpty {
      pendingPrompts[taskID]?.removeAll { confirmed.contains($0.id) }
    }
    if pendingPrompts[taskID]?.isEmpty == true { pendingPrompts[taskID] = nil }
    if let rows = confirmedRows[taskID] {
      let currentIDs = Set(messages.map(\.id))
      let kept = rows.filter { currentIDs.contains($0.key) }
      if kept != rows { confirmedRows[taskID] = kept }
    }
  }

  /// A host can give prompts it showed new IDs, as Claude does once it saves a
  /// turn. They keep their order, so those after the last one whose ID stayed
  /// are matched by place: their rows keep their IDs rather than being drawn
  /// and held again, and prompts on their way are counted from the new ones.
  private func followNewIDs(in taskID: String) {
    let ids = (transcripts[taskID] ?? []).filter { $0.role == .user }.map(\.id)
    let previous = userMessageIDs.updateValue(ids, forKey: taskID) ?? []
    guard ids != previous else { return }
    let shared = previous.last(where: ids.contains)
    func unshared(_ ids: [String]) -> ArraySlice<String> {
      ids[(shared.flatMap(ids.lastIndex).map { $0 + 1 } ?? 0)...]
    }
    for (old, new) in zip(unshared(previous), unshared(ids)) {
      if let row = confirmedRows[taskID]?[old] {
        confirmedRows[taskID]?[old] = nil
        confirmedRows[taskID]?[new] = row
      }
      for prompt in pendingPrompts[taskID] ?? [] where prompt.anchorUserMessageID == old {
        update(prompt.id, in: taskID) { $0.anchorUserMessageID = new }
      }
    }
  }

  /// The timeline keeps the pending row stable even when the provider replaces its ID.
  func providerMessageID(for row: String, in taskID: String) -> String {
    confirmedRows[taskID]?.first { $0.value == row }?.key ?? row
  }

  func displayMessages(for taskID: String) -> [TranscriptMessage] {
    let rows = confirmedRows[taskID] ?? [:]
    return (transcripts[taskID] ?? []).map { message in
      var message = message
      message.id = rows[message.id] ?? message.id
      return message
    }
  }

  func containsTimelineID(_ id: String, in taskID: String) -> Bool {
    pendingPrompts[taskID]?.contains { $0.timelineID == id } == true
      || transcripts[taskID]?.contains { $0.id == id } == true
      || confirmedRows[taskID]?.values.contains(id) == true
  }

  func reset() {
    for task in deliveries.values { task.cancel() }
    deliveries = [:]
    transcripts.removeAll()
    pendingPrompts.removeAll()
    tasksAwaitingAgent.removeAll()
    confirmedRows.removeAll()
    userMessageIDs = [:]
  }

  func remove(_ taskID: String) {
    for prompt in pendingPrompts[taskID] ?? [] {
      deliveries.removeValue(forKey: prompt.id)?.cancel()
    }
    transcripts[taskID] = nil
    pendingPrompts[taskID] = nil
    tasksAwaitingAgent[taskID] = nil
    confirmedRows[taskID] = nil
    userMessageIDs[taskID] = nil
  }

  private func newestUserMessageID(in taskID: String) -> String? {
    transcripts[taskID]?.promptAnchor
  }

  private func nextExpectedUserMessageCount(for taskID: String) -> Int {
    (pendingPrompts[taskID]?.count ?? 0) + 1
  }
}
