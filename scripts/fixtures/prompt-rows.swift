import Foundation

@main
struct PromptRowTests {
    static func check(_ condition: @autoclosure () -> Bool, _ message: String) {
        precondition(condition(), message)
    }

    static func user(_ id: String, isSteer: Bool = false) -> TranscriptMessage {
        TranscriptMessage(id: id, role: .user, blocks: [.text(id, id: id)], isSteer: isSteer)
    }

    static func agent(_ id: String) -> TranscriptMessage {
        TranscriptMessage(id: id, role: .assistant, blocks: [.text(id, id: id)])
    }

    /// A chat's store, showing transcripts as its host sends them.
    @MainActor
    struct Chat {
        let store = ConversationStore()

        func show(_ messages: [TranscriptMessage]) {
            store.transcripts["chat"] = messages
            store.reconcile(taskID: "chat")
        }

        /// Sends a prompt and returns its row's ID.
        func send(isSteer: Bool = false) -> String {
            let prompt = store.enqueue("Prompt", images: [], to: "chat", isSteer: isSteer)
            _ = store.startReady(in: "chat", status: isSteer ? .processing : .idle)
            return prompt.timelineID
        }

        /// Shows a prompt that needs work before it's sent, such as an upload.
        func prepare(_ preparation: PendingPrompt.Preparation = .uploading, replacing: String? = nil) -> PendingPrompt {
            store.enqueue("Prompt", images: [], to: "chat", preparing: preparation, replacing: replacing)
        }

        /// Finishes preparing a prompt and returns the IDs of those that went.
        func finish(_ prompt: PendingPrompt) -> [UUID] {
            store.finishPreparing(prompt.id, text: prompt.text, images: [], in: "chat")
            return store.startReady(in: "chat", status: .idle)
        }

        func state(of id: UUID) -> PendingPrompt.State? {
            store.pendingPrompts["chat"]?.first { $0.id == id }?.state
        }

        var prompts: [String] { store.displayMessages(for: "chat").filter { $0.role == .user }.map(\.id) }
        var pending: [String] { (store.pendingPrompts["chat"] ?? []).map(\.timelineID) }
    }

    @MainActor
    static func checkTurnSpace() {
        // With the software keyboard up, the editor can be shorter than the
        // distance from the top of the screen to the held bubble's bottom.
        let limit = TimelineAnchorSpace.flightHeightLimit(editorHeight: 242, bubbleBottom: 260, cornerRadius: 20)
        for height: CGFloat in [180, 262, 312, 10_000] {
            let copyTop = 260 - min(height, limit)
            let rowTop = 260 - height
            check(copyTop == rowTop || copyTop + 20 <= 0, "A cropped top corner must never appear at handoff")
        }
        check(limit < 312, "Very tall pastes should only render the visible end and its corner allowance")
        check(TimelineAnchorSpace.replyRoom(in: 660) == 220 && TimelineAnchorSpace.replyRoom(in: 420) == 200,
              "A follow-up stays in place only with a third of the view, and never too little, left for its reply")
        // A 595-point phone viewport with a 44.3-point prompt.
        check(!TimelineAnchorSpace.hasReplyRoom(below: 504.7 + 16 + 44.3, in: 595),
              "A follow-up with no room for a reply should go to the top immediately")
        check(TimelineAnchorSpace.hasReplyRoom(below: 286 + 16 + 44.3, in: 595),
              "A short follow-up should stay in place when there is room")
        check(!TimelineAnchorSpace.hasReplyRoom(below: 286 + 16 + 200.3, in: 595),
              "A longer transcript may still need to move when the words arrive")
        let tallEditor = TimelineAnchorSpace.flightHeightLimit(editorHeight: 320, bubbleBottom: 240, cornerRadius: 20)
        check(tallEditor >= 320, "The copy must cover the text already visible in the editor")

        let space = TimelineAnchorSpace()
        space.anchorID = "first"
        space.notePromptOffset(180)
        check(space.promptOffset(for: "second") == 0 && space.promptOffset(for: "first") == 180,
              "The first layout of a new turn must not use the old prompt’s hidden lines")
        space.anchorID = "first"
        check(space.promptOffset == 180, "Confirming a prompt must keep its scroll position")
        space.anchorID = "second"
        check(space.promptOffset == 0, "A short prompt must not inherit the preceding prompt's offset")
        space.notePromptOffset(50)
        space.setTurnHeight(194)
        space.reset(pendingPromptID: "second")
        check(space.anchorID == "second" && space.promptOffset == 50 && space.turnHeight == 194,
              "Reopening a pending turn must preserve its anchor and measured prompt")
        space.reset(pendingPromptID: "third")
        check(space.anchorID == "third" && space.promptOffset == 0 && space.turnHeight == 0,
              "A different pending prompt must start with its own measurements")
        space.notePromptOffset(50)
        space.reset()
        check(space.anchorID == nil, "Opening without a pending prompt must return to the bottom")
        space.firstPromptID = "first"
        space.holdFirstPromptInPlace()
        space.notePromptOffset(40)
        check(space.anchorID == "first" && space.promptOffset == 0, "A prompt held where it was keeps all its lines in view")
        space.anchorID = "next"
        space.notePromptOffset(40)
        check(space.promptOffset == 40, "The next prompt is held by its last lines")
        space.reset()
        check(space.promptOffset == 0, "Reopening a chat must clear its prompt offset")

        let fill = TurnFill()
        fill.noteTurnEnd(400)
        fill.reset()
        fill.noteTurnTop(32_000)
        check(fill.height(minimum: 600) == 600, "An old end must not pad a new prompt by the history height")
        fill.noteTurnEnd(32_100)
        check(fill.height(minimum: 600) == 500, "A measured reply must consume the space below the prompt")
        fill.noteTurnEnd(35_000)
        check(fill.height(minimum: 600) == 0, "A long reply needs no extra space")
    }

    @MainActor
    static func checkHistoryRows() {
        func row(_ top: CGFloat, _ height: CGFloat) -> HistoryRowPlacement {
            HistoryRowPlacement(top: top, height: height, viewportHeight: 595)
        }

        // A long reply is measured twice while the reader is swiping up.
        let estimate = row(-600, 160)
        let plain = row(-600, 7064.7)
        let formatted = row(-7504.7, 4541.7)
        check(estimate.isNearby && !row(-800, 160).isNearby, "Prepare the preceding screen before it appears")
        check(row(-3000, 7064.7).isNearby, "Keep a reply spanning the whole viewport mounted")
        let pin = TimelinePin()
        pin.follow(turnAt: .top)
        check(!pin.isReading && pin.turnAnchor == .top, "History reflow keeps the held prompt even with no filler")
        pin.follow()
        check(!pin.isReading && pin.turnAnchor == nil, "Jump to Latest replaces the held prompt with the end")
        pin.follow(turnAt: .top)
        pin.release()
        check(pin.isReading && pin.turnAnchor == nil, "Editing or loading an earlier page releases the prompt")
        pin.follow(turnAt: .top)
        pin.notePhase(.tracking, atBottom: false)
        check(pin.isReading && pin.turnAnchor != nil, "A touch pauses following without releasing a prompt")
        pin.notePhase(.idle, atBottom: false)
        check(!pin.isReading && pin.turnAnchor == .top, "A tap above the end leaves a tall turn anchored")
        pin.notePhase(.interacting, atBottom: false)
        check(pin.turnAnchor == nil, "Scrolling takes over from a held prompt")
        let growth = plain.adjustment(from: estimate, isReading: pin.isReading)
        check(abs(growth - 6904.7) < 0.01, "Use the previous position even when growth crosses the viewport")
        let above = row(-600 - growth, 7064.7)
        pin.notePhase(.decelerating, atBottom: false)
        pin.notePhase(.idle, atBottom: false)
        let shrink = formatted.adjustment(from: above, isReading: pin.isReading)
        check(abs(shrink + 2523) < 0.01, "Formatting above a stationary reader must preserve the line being read")
        check(formatted.adjustment(from: plain, isReading: pin.isReading) == 0, "Do not move a visible reply")
        check(row(800, 900).adjustment(from: row(800, 44), isReading: pin.isReading) == 0,
              "Streaming below the reader must not change the offset")
        pin.notePhase(.interacting, atBottom: false)
        pin.notePhase(.idle, atBottom: true)
        check(formatted.adjustment(from: above, isReading: pin.isReading) == 0, "The end pin already handles resizes")
    }

    /// Prompts shown before they're ready keep the order they were sent in.
    @MainActor
    static func checkPreparedPrompts() {
        let ordered = Chat()
        ordered.show([user("a"), agent("a-reply")])
        let uploading = ordered.prepare()
        let typed = ordered.send()
        check(ordered.state(of: uploading.id) == .preparing(.uploading), "A prompt being prepared must wait")
        check(ordered.pending == [uploading.timelineID, typed], "Both prompts show at once, in the order sent")
        check(ordered.state(of: UUID(uuidString: String(typed.dropFirst("pending-".count)))!) == .preparing(.waiting),
              "A prompt sent after one being prepared must wait for it")
        check(ordered.finish(uploading).count == 2, "Finishing the first must send both, in order")
        ordered.show([user("a"), agent("a-reply"), user("b")])
        check(ordered.prompts == ["a", uploading.timelineID] && ordered.pending == [typed],
              "The first prompt the transcript shows is the first sent")
        ordered.show([user("a"), agent("a-reply"), user("b"), user("c")])
        check(ordered.prompts == ["a", uploading.timelineID, typed] && ordered.pending.isEmpty, "Then the second")

        let failed = Chat()
        failed.show([user("a"), agent("a-reply")])
        let first = failed.send(), second = failed.send()
        let firstID = UUID(uuidString: String(first.dropFirst("pending-".count)))!
        failed.store.fail(firstID, in: "chat", reason: "Offline")
        check(failed.state(of: firstID) == .failed("Offline"), "A prompt the host didn't take stays, saying why")
        failed.show([user("a"), agent("a-reply"), user("b")])
        check(failed.prompts == ["a", second] && failed.pending == [first],
              "A prompt after a failed one must be found in its place")
        failed.store.retry(firstID, in: "chat")
        _ = failed.store.startReady(in: "chat", status: .idle)
        failed.show([user("a"), agent("a-reply"), user("b"), user("c")])
        check(failed.prompts == ["a", second, first] && failed.pending.isEmpty, "A retried prompt goes after those sent since")

        let edit = Chat()
        edit.show([user("a"), agent("a-reply"), user("b"), agent("b-reply")])
        let replacement = edit.prepare(.rewinding, replacing: "b")
        edit.show([user("a"), agent("a-reply"), user("b"), agent("b-reply")])
        check(edit.prompts == ["a"] && edit.pending == [replacement.timelineID],
              "An edited message and what followed leave while the host rewinds, and aren't taken for the edit")
        edit.show([user("a"), agent("a-reply")])
        _ = edit.finish(replacement)
        edit.show([user("a"), agent("a-reply"), user("b2")])
        check(edit.prompts == ["a", replacement.timelineID] && edit.pending.isEmpty, "The edit is found once sent")

        // An edit of a message sent from here, which keeps its pending row's ID.
        let own = Chat()
        own.show([])
        let original = own.send()
        own.show([user("a"), agent("a-reply")])
        check(own.prompts == [original], "A confirmed prompt keeps its row")
        _ = own.prepare(.rewinding, replacing: original)
        check(own.store.displayMessages(for: "chat").isEmpty, "An edited message sent from here leaves too")

        // A failed prompt isn't on its way, so nothing waits for it.
        let refused = Chat()
        refused.show([])
        let refusedID = UUID(uuidString: String(refused.send().dropFirst("pending-".count)))!
        refused.store.fail(refusedID, in: "chat", reason: "Offline")
        check(refused.store.pendingPrompts["chat"]?.inFlight.isEmpty == true, "A failed prompt must not count as on its way")
        check(refused.store.footerStatus(for: "chat", status: .processing) == .idle, "A failed first prompt shows no activity")
        var returned: PendingPrompt?
        refused.store.onReturn = { prompt, _ in returned = prompt }
        refused.store.giveBack(refusedID, in: "chat")
        check(returned?.id == refusedID && refused.pending.isEmpty, "Editing a failed prompt hands it back")

        let cancelled = Chat()
        cancelled.show([])
        let upload = cancelled.prepare(.uploading)
        let after = cancelled.send()
        cancelled.store.cancelPreparing(upload.id, in: "chat")
        check(cancelled.pending == [after], "A prompt that couldn't be prepared leaves")
        check(cancelled.store.startReady(in: "chat", status: .idle).count == 1, "Those after it go on")
    }

    /// What waits for the turn to end is what the host lists and what this device adds to it.
    @MainActor
    static func checkQueueing() {
        let store = ConversationStore()
        func add(_ text: String, _ preparation: PendingPrompt.Preparation = .waiting) -> UUID {
            let prompt = PendingPrompt(text: text, state: .preparing(preparation))
            store.queueing["chat", default: []].append(prompt)
            return prompt.id
        }
        func shown(_ listed: QueuedPrompt?) -> WaitingPrompt? { store.waitingPrompt(in: "chat", listed: listed) }

        check(shown(nil) == nil, "Nothing waits")
        let first = add("", .uploading)
        check(shown(nil)?.preparation == .uploading && shown(nil)?.id == first, "A queued upload shows its status")
        store.updateQueueing(first, in: "chat") { $0.text = "A"; $0.state = .sending }
        var listed = QueuedPrompt(id: first, text: "A")
        store.noteQueued(in: "chat")
        check(shown(listed) == WaitingPrompt(prompt: listed), "Once the host lists it, it shows once, in the same row")

        let second = add("B", .uploading)
        store.noteQueued(in: "chat")
        check(shown(listed)?.prompt.text == "A\n\nB" && shown(listed)?.id == first, "One added later joins the one waiting")
        check(shown(listed)?.preparation == .uploading, "It can't be changed while part of it is still here")
        listed.isSending = true
        check(shown(listed)?.prompt.text == "B" && shown(listed)?.id == second,
              "Once the host sends the first, the other waits on its own, in its own row")
        store.stopQueueing(second, in: "chat")
        check(shown(listed) == nil && store.queueing["chat"] == nil, "One being sent doesn't wait")
    }

    /// Claude shows a turn's prompts under live IDs and gives them new ones once it saves the turn.
    @MainActor
    static func main() {
        checkTurnSpace()
        checkHistoryRows()
        for history in [[], [user("old"), agent("old-reply")]] {
            let chat = Chat()
            let old = history.filter { $0.role == .user }.map(\.id)
            chat.show(history)
            let prompt = chat.send()
            chat.show(history + [user("live-1"), agent("live-a")])
            check(chat.store.providerMessageID(for: prompt, in: "chat") == "live-1", "An acknowledged image must use the live ID")
            let first = chat.send(isSteer: true), second = chat.send(isSteer: true)
            chat.show(history + [user("live-1"), agent("live-a"), user("live-2", isSteer: true), user("live-3", isSteer: true)])
            check(chat.prompts == old + [prompt, first, second] && chat.pending.isEmpty, "Steers must take their place in the running turn")
            chat.show(history + [user("saved-1"), agent("saved-a"), user("saved-2", isSteer: true), user("saved-3", isSteer: true), agent("saved-b")])
            check(chat.prompts == old + [prompt, first, second], "Saving a turn must keep its prompts' rows")
            check(chat.store.providerMessageID(for: prompt, in: "chat") == "saved-1", "Images must follow saved IDs")
            check(chat.store.providerMessageID(for: second, in: "chat") == "saved-3", "Steers must resolve independently")
            let next = chat.send()
            chat.show(history + [user("saved-1"), agent("saved-a"), user("saved-2", isSteer: true), user("saved-3", isSteer: true), agent("saved-b"), user("live-4")])
            check(chat.prompts == old + [prompt, first, second, next], "The next prompt must not disturb the rows before it")
        }

        let lost = Chat()
        lost.show([])
        let queued = QueuedPrompt(id: UUID(), text: "Prompt", isSending: true)
        lost.store.adopt(queued, in: "chat") { .done }
        lost.show([user("confirmed")])
        check(lost.prompts == [PendingPrompt.timelineID(queued.id)], "An adopted delivery keeps its row")
        lost.store.dropAdopted(queued.id, in: "chat")
        check(lost.prompts == ["confirmed"], "The held draft and delivered prompt must have distinct rows")

        let elsewhere = Chat()
        elsewhere.show([user("old"), agent("old-reply"), user("live-1"), agent("live-a")])
        let steer = elsewhere.send(isSteer: true)
        elsewhere.show([user("old"), agent("old-reply"), user("live-1"), agent("live-a"), user("live-2", isSteer: true)])
        elsewhere.show([user("old"), agent("old-reply"), user("saved-1"), agent("saved-a"), user("saved-2", isSteer: true)])
        check(elsewhere.prompts == ["old", "saved-1", steer], "A steer into a turn another device started must keep its row")

        let waiting = Chat()
        waiting.show([user("old"), agent("old-reply"), user("live-1"), agent("live-a")])
        let late = waiting.send(isSteer: true)
        waiting.show([user("old"), agent("old-reply"), user("saved-1"), agent("saved-a")])
        check(waiting.prompts == ["old", "saved-1"] && waiting.pending == [late], "A prompt still on its way must not be taken for an earlier one")
        waiting.show([user("old"), agent("old-reply"), user("saved-1"), agent("saved-a"), user("live-2")])
        check(waiting.prompts == ["old", "saved-1", late] && waiting.pending.isEmpty, "It must be found once the transcript shows it")

        let rewound = Chat()
        rewound.show([user("a"), agent("a-reply")])
        _ = rewound.send()
        rewound.show([user("a"), agent("a-reply"), user("b")])
        rewound.show([user("a"), agent("a-reply")])
        let edited = rewound.send()
        rewound.show([user("a"), agent("a-reply"), user("c")])
        check(rewound.prompts == ["a", edited], "A prompt sent after a rewind must get its own row")

        checkPreparedPrompts()
        checkQueueing()
        print("Prompt row regressions passed")
    }
}
