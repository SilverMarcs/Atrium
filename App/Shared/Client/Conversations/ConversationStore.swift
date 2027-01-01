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
  /// Takes a prompt that couldn't be sent back to its task's composer.
  @ObservationIgnored var onReturn: ((_ prompt: PendingPrompt, _ taskID: String) -> Void)?
  /// The row IDs of prompts sent from here that the transcript shows, by their
  /// transcript message ID, so their rows keep the IDs they were drawn with.
  private let confirmedRows = KeyedState<[String: String]>()
  /// Each transcript's user message IDs, oldest first, as last reconciled.
  @ObservationIgnored private var userMessageIDs: [String: [String]] = [:]
  private static let acknowledgementTimeout: Duration = .seconds(20)

  /// Prompts this device is queueing behind the agent's turn, oldest first,
  /// each until the host's task list shows it.
  let queueing = KeyedState<[PendingPrompt]>()

  /// Shows a prompt at the end of the timeline at once. One that needs work
  /// first waits in `preparing` until `finishPreparing`; any other waits
  /// only for the prompts before it, and `startReady` sends it.
  @discardableResult
  func enqueue(
    _ text: String, images: [Data], to taskID: String, id: UUID = UUID(),
    preparing: PendingPrompt.Preparation = .waiting, replacing replacedMessageID: String? = nil,
    isSteer: Bool = false
  ) -> PendingPrompt {
    let prompt = PendingPrompt(
      id: id, text: text, images: images, state: .preparing(preparing), isSteer: isSteer,
      replacedMessageID: replacedMessageID)
    pendingPrompts[taskID, default: []].append(prompt)
    return prompt
  }

  /// A prepared prompt takes its final text and images, and goes once the
  /// prompts before it have.
  func finishPreparing(_ id: UUID, text: String, images: [Data], in taskID: String) {
    update(id, in: taskID) {
      $0.text = text
      $0.images = images
      $0.state = .preparing(.waiting)
    }
  }

  /// Takes out a prompt that couldn't be prepared. Whoever prepared it puts
  /// what it was made of back.
  func cancelPreparing(_ id: UUID, in taskID: String) {
    guard pendingPrompts[taskID]?.contains(where: { $0.id == id && $0.isPreparing }) == true else { return }
    pendingPrompts[taskID]?.removeAll { $0.id == id && $0.isPreparing }
    if pendingPrompts[taskID]?.isEmpty == true { pendingPrompts[taskID] = nil }
  }

  /// The prompts that can go now, in order, each set on its way. One still
  /// being prepared holds those after it, so the agent gets them as sent.
  func startReady(in taskID: String, status: AgentThreadStatus?) -> [UUID] {
    guard var prompts = pendingPrompts[taskID] else { return [] }
    var started: [UUID] = []
    // Counted from the newest prompt already on its way, which the
    // transcript shows first. That can be later in the list, as a queued
    // prompt the host sent while this one was prepared.
    let newest = prompts.last(where: \.isDelivering)
    let anchor = newest.map(\.anchorUserMessageID) ?? newestUserMessageID(in: taskID)
    var delivering = newest?.expectedUserMessagesAfterAnchor ?? 0
    for index in prompts.indices {
      switch prompts[index].state {
      case .preparing(.waiting):
        delivering += 1
        prompts[index].anchorUserMessageID = anchor
        prompts[index].expectedUserMessagesAfterAnchor = delivering
        prompts[index].isSteer = status?.isWorking == true
        prompts[index].replacedMessageID = nil
        prompts[index].state = .sending
        started.append(prompts[index].id)
      case .preparing:
        pendingPrompts[taskID] = prompts
        return started
      case .sending, .sent, .failed:
        continue
      }
    }
    pendingPrompts[taskID] = prompts
    return started
  }

  /// A prompt the host didn't take goes to the end, to be sent again.
  func retry(_ id: UUID, in taskID: String) {
    guard var prompts = pendingPrompts[taskID],
      let index = prompts.firstIndex(where: { $0.id == id && $0.failure != nil })
    else { return }
    var prompt = prompts.remove(at: index)
    prompt.state = .preparing(.waiting)
    prompt.isOverdue = false
    prompts.append(prompt)
    pendingPrompts[taskID] = prompts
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
          self?.fail(id, in: taskID, reason: error.localizedDescription)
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
    let earlier = pendingPrompts[taskID]?.last(where: \.isDelivering)
    let prompt = PendingPrompt(
      id: queued.id, text: queued.text, images: queued.images, state: .sent,
      anchorUserMessageID: earlier.map(\.anchorUserMessageID) ?? newestUserMessageID(in: taskID),
      expectedUserMessagesAfterAnchor: (earlier?.expectedUserMessagesAfterAnchor ?? 0) + 1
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
    // Not one being taken from the queue here to send now.
    pendingPrompts[taskID]?.removeAll { $0.id == id && $0.state == .sent }
    stopAwaitingAgent(for: taskID, after: id)
  }

  func update(_ id: UUID, in taskID: String, _ update: (inout PendingPrompt) -> Void) {
    guard var prompts = pendingPrompts[taskID],
      let index = prompts.firstIndex(where: { $0.id == id })
    else { return }
    update(&prompts[index])
    pendingPrompts[taskID] = prompts
  }

  /// A prompt the host didn't take stays in the timeline, saying why, to be
  /// sent again or edited. Prompts on their way after it no longer count it.
  func fail(_ id: UUID, in taskID: String, reason: String) {
    guard var prompts = pendingPrompts[taskID],
      let index = prompts.firstIndex(where: { $0.id == id })
    else { return }
    let failed = prompts[index]
    if failed.isDelivering {
      for later in prompts.indices.dropFirst(index + 1)
      where prompts[later].isDelivering && prompts[later].anchorUserMessageID == failed.anchorUserMessageID {
        prompts[later].expectedUserMessagesAfterAnchor -= 1
      }
    }
    prompts[index].state = .failed(reason)
    prompts[index].isOverdue = false
    pendingPrompts[taskID] = prompts
    stopAwaitingAgent(for: taskID, after: id)
  }

  /// Takes a prompt that couldn't be sent out of the timeline and hands it
  /// back to the composer, to change and send again.
  func giveBack(_ id: UUID, in taskID: String) {
    guard var prompts = pendingPrompts[taskID],
      let index = prompts.firstIndex(where: { $0.id == id && $0.failure != nil })
    else { return }
    let prompt = prompts.remove(at: index)
    pendingPrompts[taskID] = prompts.isEmpty ? nil : prompts
    onReturn?(prompt, taskID)
  }

  func updateQueueing(_ id: UUID, in taskID: String, _ update: (inout PendingPrompt) -> Void) {
    guard var prompts = queueing[taskID], let index = prompts.firstIndex(where: { $0.id == id }) else { return }
    update(&prompts[index])
    queueing[taskID] = prompts
  }

  func stopQueueing(_ id: UUID, in taskID: String) {
    guard let prompts = queueing[taskID]?.filter({ $0.id != id }) else { return }
    queueing[taskID] = prompts.isEmpty ? nil : prompts
  }

  /// The host lists a prompt it was sent to queue before it replies. Only
  /// one is sent at a time, so a change of what it lists waiting is that one.
  func noteQueued(in taskID: String) {
    guard let sent = queueing[taskID]?.first(where: { $0.state == .sending }) else { return }
    stopQueueing(sent.id, in: taskID)
  }

  /// What waits for the agent's turn to end: what the host lists, then what
  /// this device is adding to it. One the host is sending, or this device is
  /// taking to send now, shows as a prompt on its way instead.
  func waitingPrompt(in taskID: String, listed: QueuedPrompt?) -> WaitingPrompt? {
    let listed = listed.flatMap { listed in
      listed.isSending || pendingPrompts[taskID]?.contains { $0.id == listed.id } == true ? nil : listed
    }
    guard let adding = queueing[taskID], let first = adding.first else { return listed.map { WaitingPrompt(prompt: $0) } }
    var prompt = listed ?? QueuedPrompt(id: first.id, text: "")
    for added in adding {
      prompt.text = QueuedPrompt.joined(added.text, to: prompt.text)
      prompt.images += added.images
    }
    return WaitingPrompt(prompt: prompt, preparation: adding.lazy.compactMap(\.preparation).first { $0 != .waiting } ?? .waiting)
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
       pendingPrompts[taskID]?.inFlight.isEmpty != false { return .idle }
    return status
  }

  /// Recognizes prompts by their position after an anchor, including image-only
  /// prompts and providers that normalize the text stored in their transcripts.
  func reconcile(taskID: String) {
    followNewIDs(in: taskID)
    let messages = transcripts[taskID] ?? []
    let prompts = pendingPrompts[taskID] ?? []
    var confirmed = Set<UUID>()
    for prompt in prompts where prompt.isDelivering {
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
      for prompt in pendingPrompts[taskID] ?? [] where prompt.isDelivering && prompt.anchorUserMessageID == old {
        update(prompt.id, in: taskID) { $0.anchorUserMessageID = new }
      }
    }
  }

  /// The timeline keeps the pending row stable even when the provider replaces its ID.
  func providerMessageID(for row: String, in taskID: String) -> String {
    confirmedRows[taskID]?.first { $0.value == row }?.key ?? row
  }

  /// The transcript as the timeline shows it: prompts sent from here keep
  /// their rows' IDs, and a message being replaced by an edit is gone with
  /// what came after it.
  func displayMessages(for taskID: String) -> [TranscriptMessage] {
    let rows = confirmedRows[taskID] ?? [:]
    var messages = (transcripts[taskID] ?? []).map { message in
      var message = message
      message.id = rows[message.id] ?? message.id
      return message
    }
    if let replaced = pendingPrompts[taskID]?.lazy.compactMap(\.replacedMessageID).first,
       let index = messages.firstIndex(where: { $0.id == replaced }) {
      messages.removeSubrange(index...)
    }
    return messages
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
    queueing.removeAll()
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
    queueing[taskID] = nil
    confirmedRows[taskID] = nil
    userMessageIDs[taskID] = nil
  }

  private func newestUserMessageID(in taskID: String) -> String? {
    transcripts[taskID]?.promptAnchor
  }
}
