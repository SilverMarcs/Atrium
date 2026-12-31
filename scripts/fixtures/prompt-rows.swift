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
            store.enqueue("Prompt", images: [], to: "chat", isSteer: isSteer).timelineID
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
        let tallEditor = TimelineAnchorSpace.flightHeightLimit(editorHeight: 320, bubbleBottom: 240, cornerRadius: 20)
        check(tallEditor >= 320, "The copy must cover the text already visible in the editor")

        let space = TimelineAnchorSpace()
        space.anchorID = "first"
        space.promptOffset = 180
        space.anchorID = "first"
        check(space.promptOffset == 180, "Confirming a prompt must keep its scroll position")
        space.anchorID = "second"
        check(space.promptOffset == 0, "A short prompt must not inherit the preceding prompt's offset")
        space.promptOffset = 50
        space.setTurnHeight(194)
        space.reset(pendingPromptID: "second")
        check(space.anchorID == "second" && space.promptOffset == 50 && space.turnHeight == 194,
              "Reopening a pending turn must preserve its anchor and measured prompt")
        space.reset(pendingPromptID: "third")
        check(space.anchorID == "third" && space.promptOffset == 0 && space.turnHeight == 0,
              "A different pending prompt must start with its own measurements")
        space.promptOffset = 50
        space.reset()
        check(space.anchorID == nil, "Opening without a pending prompt must return to the bottom")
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

        print("Prompt row regressions passed")
    }
}
