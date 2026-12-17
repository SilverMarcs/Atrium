import Foundation
import Observation
import Synchronization

/// Exercise the same generated page, native observation and optimistic prompt
/// handoff used by both Apple clients.
@MainActor
func checkConversationStore() {
    let project = WireWorkspace(id: UUID(), name: "Project", folders: ["/project"])
    var snapshot = WireTasksSnapshot(tasks: [], workspaces: [project], providers: [], snoozePresets: [],
                                     defaultPermissionMode: .approvalRequired)
    let preset = SnoozePreset(id: "later", label: "Later", whenLabel: "Later", snoozedUntil: "2026-10-05T12:00:00Z")
    snapshot.apply(T3Sidebar(tasks: [], snoozePresets: [preset], olderSettled: nil))
    precondition(snapshot.snoozePresets == [preset] && snapshot.workspaces == [project])
    precondition(snapshot.defaultPermissionMode == .approvalRequired)

    let store = ConversationStore()
    let queue = QueuedPrompt(
        id: UUID(), runID: "run", messageID: "q", text: "queued", imageCount: 0,
        canSendNow: true, isFromAgent: false
    )
    func row(_ id: String, _ text: String) -> TranscriptMessage {
        TranscriptMessage(id: id, role: .assistant, blocks: [.text(text, id: "step")])
    }

    let page = T3TranscriptPage(
        messages: [row("a", "first"), row("b", "second")], queue: [queue], acknowledged: ["q"], hasEarlier: true
    )
    let changed = Mutex(false)
    withObservationTracking {
        _ = store.pages["chat"]
    } onChange: {
        changed.withLock { $0 = true }
    }
    store.receive(page, for: "other", shown: nil)
    precondition(!changed.withLock { $0 })
    store.receive(page, for: "chat", shown: nil)
    precondition(changed.withLock { $0 })
    store.replace([row("b", "stream"), row("a", "updated"), row("unknown", "stale")], in: "chat")
    var expected = page
    expected.messages = [row("a", "updated"), row("b", "stream")]
    precondition(store.pages["chat"] == expected && store.pages["other"] == page)

    // A send still in flight can be returned to the composer after the last viewer leaves.
    let sent = PendingPrompt(text: "sent", images: [], prefersQueue: false)
    let pending = PendingPrompt(text: "pending", images: [Data([1])], prefersQueue: true)
    store.enqueue(sent, to: "chat")
    store.enqueue(pending, to: "chat")
    store.beganSending(sent.id)
    store.beganSending(pending.id)
    store.finishedSending(sent.id, in: "chat", keepBubble: true)
    store.release("chat")
    store.replace([row("a", "too late")], in: "chat")
    precondition(store.pages["chat"] == nil && store.pendingPrompts["chat"] == [pending])
    precondition(store.finishedSending(pending.id, in: "chat", keepBubble: false))
    precondition(store.pendingPrompts["chat"] == nil)

    // Acknowledgement can arrive before the launch reply or before the send returns.
    store.enqueue(sent, to: "draft")
    store.enqueue(pending, to: "draft")
    let initial = TranscriptMessage(id: sent.timelineID, role: .user, blocks: [.text(sent.text, id: "prompt")])
    let first = T3TranscriptPage(messages: [initial], queue: [], acknowledged: [initial.id], hasEarlier: false)
    store.receive(first, for: "chat", shown: nil)
    var shown: UUID?
    let moved = store.promoteDraft("draft", to: "chat") { id, _ in shown = id }
    precondition(shown == sent.id && moved == [pending] && store.pendingPrompts["draft"] == nil)
    store.beganSending(pending.id)
    var next = first
    next.acknowledged.append(pending.timelineID)
    store.receive(next, for: "chat", shown: nil)
    precondition(!store.finishedSending(pending.id, in: "chat", keepBubble: false))
    precondition(store.pendingPrompts["chat"] == nil)
}
