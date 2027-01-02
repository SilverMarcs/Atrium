import SwiftMediaViewer
import SwiftUI

/// A task's conversation, scrolled to the latest message, with the agent's state below it.
struct TaskChatView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.colorScheme) private var colorScheme
    @Environment(PromptFlights.self) private var flights
    let item: HostTask
    let log: TimelineLog
    @Environment(TaskComposer.self) private var composer
    @Environment(HostDirectory.self) private var hosts
    @State private var pin = TimelinePin()
    @State private var history = TimelineHistory()
    @State private var anchorSpace = TimelineAnchorSpace()
    @State private var scrollPolicy = ConversationScrollPolicy()
    @State private var playbackPositions = SMVPlaybackPositions()
    @State private var lastTracker: TranscriptTracker?
    /// New visits start with fresh per-row state, including folded progress.
    @State private var timelineID = 0

    private static let topID = "top"
    private static let bottomID = "bottom"
    private static let footerID = "footer"

    private var promptPreviewLines: Int { horizontalSizeClass == .compact ? 12 : 6 }
    private var task: WireTask { item.task }
    private var host: HostClient { item.host }
    /// The skills its prompts tint, once the composer has listed them.
    private var skillNames: Set<String> { host.skillNames(for: task) }

    var body: some View {
        // A prompt the transcript shows keeps its pending row's ID, so the
        // row stays put and its turn isn't held at the top again.
        let messages = host.conversations.transcripts[task.id].map { _ in host.conversations.displayMessages(for: task.id) }
        let hasEarlier = host.hasEarlierMessages(in: task.id)
        let loadingEarlier = host.isLoadingEarlierMessages(in: task.id)
        let pendingPrompts = host.conversations.pendingPrompts[task.id] ?? []
        // Waiting for the turn to end, until the host sends it as a prompt on its way.
        let waitingPrompt = host.waitingPrompt(of: task)
        // A prompt just sent shows the agent working with it, before the host
        // reports so, so the indicator arrives with the prompt's row.
        let footerStatus = host.conversations.footerStatus(for: task.id, status: item.progressStatus)
        // A prompt the host didn't take waits at the end without starting a turn.
        let inFlight = pendingPrompts.inFlight
        let newestPromptID = inFlight.last?.timelineID ?? messages?.last { $0.role == .user }?.id
        // A prompt sent from this device starts the latest turn, held at the
        // top, and stays there if the host doesn't take it. A host can give
        // the held prompt a new ID, as Claude does once it saves the turn; the
        // prompt that starts the latest turn then stays held in its place.
        let anchorID = inFlight.last { !anchorSpace.followUps.contains($0.timelineID) }?.timelineID ?? anchorSpace.anchorID.flatMap { id in
            if id == waitingPrompt?.timelineID { return id }
            guard messages?.contains(where: { $0.id == id }) == false,
                  !pendingPrompts.contains(where: { $0.timelineID == id }) else { return id }
            return messages?.last { $0.role == .user && !$0.isSteer && !anchorSpace.followUps.contains($0.id) }?.id
        }
        let promptOffset = anchorSpace.promptOffset(for: anchorID)
        let turns = ConversationTurns(provider: task.provider, messages: messages ?? [], pendingPrompts: pendingPrompts, status: task.status)
        let inset = anchorID == anchorSpace.anchorID ? anchorSpace.followUpInset : 0
        let footer = turns.footer(status: footerStatus, anchorID: inset > 0 ? nil : anchorID)
        let footerPromptID = waitingPrompt?.timelineID ?? newestPromptID
        let sections = TimelineSections(messages: turns.messages, pendingPrompts: pendingPrompts, anchorID: anchorID, waitingID: waitingPrompt?.timelineID)
        // A turn stays in the layout after Jump to Latest has pinned its
        // end. Check the current pin when the keyboard moves, keeping a
        // new prompt out of this path until it has its own anchor.
        let followsEndOnInset = {
            pin.isPinned && (!sections.hasTurn ||
                (anchorID == anchorSpace.anchorID && pin.turnAnchor == nil && !anchorSpace.isHolding))
        }
        // Mark where a follow-up would start, before the activity and the
        // blank space that holds the current turn at the top.
        let lastRole = pendingPrompts.isEmpty ? turns.messages.last?.role : .user
        let endGap = ChatMessageSpacing.before(.user, after: lastRole)
        let firstPromptID = hasEarlier || turns.messages.first?.role != .user ? nil : turns.messages.first?.id
        let timelineEnd = TimelineMarker(flights: flights, view: \.timelineEnd)
            .frame(height: 0)
            .offset(y: endGap)
            .accessibilityHidden(true)
        let editEnabled = task.actions.contains(.editMessage) && inFlight.isEmpty
        let forkEnabled = task.actions.contains(.fork)
        let replyForks = forkEnabled
            ? ReplyForkPoint.points(in: turns.messages, liveIDs: turns.liveIDs, hasLaterPrompts: !pendingPrompts.isEmpty || waitingPrompt != nil)
            : [:]
        let messageRow = { (message: TranscriptMessage) in
            TranscriptMessageRow(
                message: message, isStreaming: turns.liveIDs.contains(message.id), outline: turns.outline(of: message),
                isReading: pin.isReading,
                edit: message.editTarget != nil
                    ? PromptAction(isEnabled: { editEnabled && composer.canBeginEditing(message.id) }, perform: { composer.beginEditing(message, in: item) }) : nil,
                fork: message.editTarget != nil
                    ? PromptAction(isEnabled: { forkEnabled }, perform: { hosts.fork(item, into: task.provider, before: message) }) : nil,
                forkReply: replyForks[message.id].map { point in { hosts.fork(item, into: task.provider, after: point) } }
            )
            .measureTimelineRow(message.id, in: history)
        }
        // The last visible row for timeline diagnostics.
        let endRowID: String? = if footer != nil {
            Self.footerID
        } else {
            waitingPrompt?.timelineID
                ?? sections.historyPendingPrompts.last?.timelineID ?? sections.historyMessages.last?.id
        }

        ScrollViewReader { proxy in
            let timeline = ScrollView {
                VStack(spacing: 0) {
                    // Keep row positions independent of LazyVStack's running
                    // estimate. Only HistoryRow decides when to release content.
                    VStack(alignment: .leading, spacing: 0) {
                        // Where a timeline shorter than the view rests.
                        Color.clear
                            .frame(height: 0)
                            .id(Self.topID)
                            .accessibilityHidden(true)
                        if hasEarlier {
                            EarlierMessagesButton(host: host, taskID: task.id, pin: pin)
                        }
                        ForEach(sections.historyMessages.enumerated(), id: \.element.id) { index, message in
                            let live = turns.liveIDs.contains(message.id)
                            HistoryRow(keepMounted: live || index == sections.historyMessages.count - 1,
                                       pin: pin, taskID: item.id, log: log,
                                       reservedHeight: history.height(of: message.id, width: flights.rowWidth)) {
                                messageRow(message)
                                    .timelineRow(message.id, log: log)
                            }
                            .transition(live && !reduceMotion ? .replyArrival : .identity)
                            // Leave the usual gap below the history button so
                            // the first row keeps its inset when a page arrives.
                            .padding(.top, index == 0 && hasEarlier ? ChatMessageSpacing.standard :
                                ChatMessageSpacing.before(message.role, after: index > 0 ? sections.historyMessages[index - 1].role : nil))
                            .historyAnchor(message.id, in: history, enabled: loadingEarlier || (hasEarlier && index == 0))
                        }
                        ForEach(sections.historyPendingPrompts.enumerated(), id: \.element.id) { index, prompt in
                            PendingPromptRow(prompt: prompt, item: item)
                                .timelineRow(prompt.timelineID, log: log)
                                .padding(.top, ChatMessageSpacing.before(.user, after: index > 0 ? .user : sections.historyMessages.last?.role))
                        }
                        if !sections.hasTurn {
                            timelineEnd
                            if let waitingPrompt {
                                QueuedPromptView(waiting: waitingPrompt, item: item)
                                    .timelineRow(waitingPrompt.timelineID, log: log)
                                    .id(waitingPrompt.timelineID)
                                    .padding(.top, ChatMessageSpacing.before(
                                        .user, after: sections.historyPendingPrompts.isEmpty ? sections.historyMessages.last?.role : .user))
                            }
                            if let footer {
                                TaskChatStatusFooter(footer: footer, promptID: footerPromptID)
                                    .padding(.top, ChatMessageSpacing.standard)
                                    .transition(ReplyActivityTransition(flights: flights))
                                    .id(Self.footerID)
                            }
                            bottomTarget
                        }
                    }
                    .id(timelineID)
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { flights.rowWidth = $0 }
                    // A history resize moves the entire turn. Correct it
                    // in this layout update, before the old offset is drawn.
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                        log.note("history height=\(height) held=\(sections.hasTurn)")
                        guard sections.hasTurn, anchorID == anchorSpace.anchorID, !flights.hasPendingScroll,
                              !pin.isReading, composer.messageEdit == nil else { return }
                        scrollToPin("history", with: proxy, animated: false)
                    }
                    // Start the turn's scroll target above the follow-up. Put the
                    // overlap on history so scrollTo measures the entire target.
                    .padding(.bottom, -inset)
                    // The latest turn has its own minimum height and scroll target.
                    if sections.hasTurn {
                        // Keep the gap outside the scroll target.
                        Color.clear
                            .frame(height: promptOffset + ChatMessageSpacing.before(
                                sections.turnMessages.first?.role ?? .user,
                                after: sections.historyPendingPrompts.isEmpty ? sections.historyMessages.last?.role : .user
                            ))
                            .accessibilityHidden(true)
                        // At least the resting viewport's height, so its
                        // prompt can scroll to the top.
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(sections.turnMessages.enumerated(), id: \.element.id) { index, message in
                                messageRow(message)
                                    .timelineRow(message.id, log: log)
                                    .transition(turns.liveIDs.contains(message.id) && !reduceMotion ? .replyArrival : .identity)
                                    .promptAnchor(message.id == anchorID ? anchorSpace : nil)
                                    .padding(.top, ChatMessageSpacing.before(message.role, after: index > 0 ? sections.turnMessages[index - 1].role : nil))
                            }
                            ForEach(sections.turnPendingPrompts.enumerated(), id: \.element.id) { index, prompt in
                                PendingPromptRow(prompt: prompt, item: item)
                                    .timelineRow(prompt.timelineID, log: log)
                                    .promptAnchor(prompt.timelineID == anchorID ? anchorSpace : nil)
                                    .padding(.top, ChatMessageSpacing.before(.user, after: index > 0 ? .user : sections.turnMessages.last?.role))
                            }
                            timelineEnd
                            if let waitingPrompt {
                                QueuedPromptView(waiting: waitingPrompt, item: item)
                                    .timelineRow(waitingPrompt.timelineID, log: log)
                                    .id(waitingPrompt.timelineID)
                                    .padding(.top, ChatMessageSpacing.before(
                                        .user, after: sections.turnPendingPrompts.isEmpty ? sections.turnMessages.last?.role : .user))
                            }
                            if let footer {
                                TaskChatStatusFooter(footer: footer, promptID: footerPromptID)
                                    .padding(.top, ChatMessageSpacing.standard)
                                    .transition(ReplyActivityTransition(flights: flights))
                            }
                        }
                        // The scroll target starts at the held lines. Keep the rest of
                        // the prompt in the scrollable area above it.
                        .padding(.top, inset - promptOffset)
                        .onGeometryChange(for: CGFloat.self) { geometry in
                            geometry.size.height
                        } action: { height in
                            anchorSpace.setTurnHeight(height)
                        }
                        .frame(minHeight: anchorSpace.turnMinimumHeight, alignment: .top)
                        .historyAnchor(TimelineAnchorSpace.turnID, in: history, enabled: loadingEarlier || (hasEarlier && sections.historyMessages.isEmpty))
                        .id(TimelineAnchorSpace.turnID)
                        .onChange(of: promptOffset) {
                            guard !pin.isReading, pin.turnAnchor != nil, !flights.hasPendingScroll,
                                  composer.messageEdit == nil else { return }
                            scrollToPin("prompt offset", with: proxy, animated: false)
                        }
                        bottomTarget
                    }
                }
                .background { TimelineScrollViewFinder(flights: flights) }
                // A prompt just sent closes the keyboard in the same turn, before
                // its turn has been measured, but it always fits below itself.
                // A timeline that fits in the view rests at its top while the
                // composer moves over the space below it.
                .followsComposerOnKeyboard(promptID: anchorID) { [host, anchorSpace, composer, taskID = task.id] in
                    (pin.isPinned || pin.isNearEnd) && !pin.contentFits && !pin.isReaderScrolling && composer.messageEdit == nil
                        && host.conversations.pendingPrompts[taskID]?.inFlight.isEmpty != false && !anchorSpace.isHolding
                }
                .dismissesComposerOnTap { [composer] in
                    // Resigning at once, rather than through the composer's
                    // focus, lets UIKit announce the keyboard hiding before
                    // the composer starts to shrink.
                    guard composer.isFocused else { return }
                    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                }
            }

            timeline.modifier(TimelineDiagnostics(log: log, item: item, flights: flights, pin: pin, anchor: anchorSpace,
                                          rows: turns.messages.count + pendingPrompts.count, lastRow: endRowID, stack: timelineID))
            // The container is what shows between the bars and keyboard. The
            // latest turn is sized for it with the keyboard hidden, so its
            // prompt holds still as the keyboard comes and goes. Before the
            // bars are laid out, there are no insets yet.
            .onScrollGeometryChange(for: CGSize?.self) { geometry in
                geometry.contentInsets.top > 0 ? geometry.containerSize : nil
            } action: { _, size in
                if let size {
                    history.viewport = size.height
                    anchorSpace.noteViewport(size)
                }
            }
            .onChange(of: turns.messages.first?.id) { old, _ in
                guard !pin.isPinned, let old, turns.messages.contains(where: { $0.id == old }) else { return }
                history.restore(with: proxy, log: log)
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidHideNotification)) { _ in
                log.note("keyboard hidden")
                anchorSpace.keyboardDidHide()
            }
            // Resolve media in replies against this task’s host for viewing, saving and dragging.
            .modifier(ReplyMediaActions())
            .environment(\.chatMedia, ChatMedia(host: host, taskID: task.id, directory: task.path))
            .smvPlaybackPositions(playbackPositions)
            .environment(\.skillNames, skillNames)
            // Opens at the end. Content shorter than the view rests at its
            // top: aligning it to the bottom gives the scroll view a top inset
            // that SwiftUI moves the offset by whenever it changes, as the
            // keyboard and composer come and go, past where it can rest.
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            .contentMargins(.top, TimelineAnchorSpace.topMargin, for: .scrollContent)
            .contentMargins(.horizontal, 15, for: .scrollContent)
            // Three times the gap between messages, so the last one reads as
            // the end of the timeline rather than running into the composer.
            .contentMargins(.bottom, ChatMessageSpacing.standard * 3, for: .scrollContent)
            .scrollDismissesKeyboard(.interactively)
            .scrollsOnComposerFocus {
                // A reader who scrolled more than a screen back through the
                // conversation, or is still scrolling, stays where they are.
                guard pin.isPinned || pin.isNearEnd, !pin.isReaderScrolling else { return }
                // Insets already move a pinned timeline with the keyboard. A
                // second animation to the same end can outlive dismissal.
                guard !followsEndOnInset() else { return }
                scrollToLatest("focus", with: proxy, animated: scrollPolicy.animatesGrowth)
            } scrollToEditingMessage: { id in
                scrollToEditingMessage(id, with: proxy)
            }
            .onChange(of: composer.messageEdit?.id) { _, id in
                guard id != nil, composer.isFocused, let messageID = composer.messageEdit?.messageID else { return }
                scrollToEditingMessage(messageID, with: proxy)
            }
            .onChange(of: composer.editedPromptID) { _, id in
                guard let id else { return }
                // Replacing an older turn shrinks the transcript, so it cannot
                // use the normal new-row count check to establish this anchor.
                scrollPolicy.noteSend()
                anchorSpace.anchorID = "pending-" + id.uuidString
                holdLatestPrompt(with: proxy)
            }
            .modifier(FollowUpPlacement(
                anchorSpace: anchorSpace, endGap: endGap, footer: footer,
                firstPromptID: firstPromptID
            ))
            .onChange(of: reduceMotion, initial: true) { flights.reduceMotion = reduceMotion }
            .environment(\.promptPreviewLines, promptPreviewLines)
            .onChange(of: promptPreviewLines, initial: true) { flights.promptPreviewLines = promptPreviewLines }
            .onChange(of: dynamicTypeSize, initial: true) { flights.dynamicTypeSize = dynamicTypeSize }
            .onChange(of: colorScheme, initial: true) { flights.colorScheme = colorScheme }
            .onChange(of: skillNames, initial: true) { flights.skillNames = skillNames }
            // A reopened chat or a newly loaded transcript starts at its newest message.
            .onChange(of: TranscriptTracker(
                taskID: task.id,
                hasTranscript: messages != nil,
                count: (messages?.count ?? 0) + inFlight.count,
                lastID: inFlight.last?.timelineID ?? messages?.last?.id,
                visit: host.transcriptVisit(in: task.id)
            ), initial: true) { _, newTracker in
                // Dismissing full-screen media can repeat the initial callback.
                // Compare with the last transcript this timeline actually showed.
                guard lastTracker != newTracker else { return }
                let oldTracker = lastTracker ?? newTracker
                // Back on iPhone can keep this screen with its old scroll position.
                // Ignore the cached transcript shrinking while it is offscreen.
                if oldTracker.taskID == newTracker.taskID, oldTracker.visit != nil, newTracker.visit == nil { return }
                let reopened = newTracker.reopens(oldTracker)
                log.note("track count=\(newTracker.count) last=\(TimelineLog.tag(newTracker.lastID)) reopened=\(reopened) editing=\(composer.messageEdit != nil)")
                lastTracker = newTracker
                guard composer.messageEdit == nil else { return }
                if host.drafts[oldTracker.taskID]?.taskID == newTracker.taskID, anchorSpace.anchorID == nil {
                    anchorSpace.anchorID = inFlight.last?.timelineID
                        ?? host.conversations.displayMessages(for: task.id).last {
                            $0.role == .user && $0.id.hasPrefix("pending-")
                        }?.id
                }
                let continuesConversation = !reopened && (oldTracker.taskID == newTracker.taskID || TaskDraft.isDraftID(oldTracker.taskID))
                let preservesTurn = continuesConversation && anchorSpace.anchorID.map {
                    host.conversations.containsTimelineID($0, in: task.id)
                } == true
                if scrollPolicy.observe(from: oldTracker, to: newTracker, preservingTurn: preservesTurn) {
                    if !continuesConversation {
                        timelineID += 1
                    }
                    log.note("reset stack=\(timelineID) continues=\(continuesConversation)")
                    pin = TimelinePin()
                    anchorSpace.reset(pendingPromptID: inFlight.last?.timelineID)
                    scrollToLatest("reset", with: proxy, animated: false)
                    return
                }
                // Scroll when a new message arrives. A shrinking transcript
                // keeps the reader where they are.
                guard newTracker.lastID != oldTracker.lastID,
                      newTracker.count >= oldTracker.count else { return }
                // A prompt sent from this device is held at the top, and each
                // prompt after it takes its place there.
                let isNewPrompt = newTracker.lastID == newestPromptID
                if isNewPrompt, let newestPromptID, anchorSpace.followUps.contains(newestPromptID) {
                    scrollPolicy.noteSend()
                    if case .space(_, anchors: true) = flights.placement { pin.follow(turnAt: .top) }
                    return
                }
                let sentFromHere = newTracker.lastID?.hasPrefix("pending-") == true
                if isNewPrompt, sentFromHere || anchorSpace.anchorID != nil {
                    anchorSpace.anchorID = newestPromptID
                    holdLatestPrompt(with: proxy)
                    return
                }
                guard oldTracker.lastID != nil else { return }
                // The transcript showing a pending prompt swaps one row for
                // another at the end; let the send's scroll finish.
                let confirmedPendingPrompt = oldTracker.lastID?.hasPrefix("pending-") == true
                    && newTracker.count == oldTracker.count
                guard !confirmedPendingPrompt else { return }
                // A reply arriving below a prompt held at the top leaves the
                // prompt there for the reader to read down from.
                guard !sections.hasTurn else { return }
                // A reader who scrolled back through the conversation stays
                // where they are, as they do while a reply streams.
                guard !pin.isReading else { return }
                scrollToLatest("message", with: proxy)
            }
            .onChange(of: waitingPrompt) { old, waiting in
                guard let waiting, waiting.timelineID == anchorSpace.anchorID,
                      waiting.prompt.text != old?.prompt.text || waiting.prompt.images.count != old?.prompt.images.count else { return }
                scrollPolicy.noteSend()
                holdLatestPrompt(with: proxy)
            }
            .modifier(PromptFlightTracking(pin: pin, log: log))
            // Move the pinned end in both directions. The keyboard follower
            // draws the motion, but the scroll view needs the new resting
            // offset even when dismissal makes more room for the timeline.
            .onScrollGeometryChange(for: FittingValue.self) { geometry in
                FittingValue(geometry.contentInsets.bottom, in: geometry)
            } action: { old, new in
                pin.contentFits = new.fits
                // Shrinking until the timeline fits, SwiftUI puts it where its
                // last scroll to the end now lands, past its top; see
                // `scrollToLatest`.
                guard new.value != old.value || (new.fits && !old.fits),
                      composer.messageEdit == nil, !pin.isReaderScrolling, followsEndOnInset() else { return }
                scrollToLatest("inset", with: proxy, animated: false)
            }
            // Dragging the keyboard away scrolls the timeline a little off its
            // end, which shouldn't keep the composer from taking it back there.
            .onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.distanceToEnd < geometry.containerSize.height
            } action: { _, isNearEnd in
                pin.isNearEnd = isNearEnd
            }
            .onScrollGeometryChange(for: FittingValue.self) { geometry in
                FittingValue(geometry.contentSize.height, in: geometry)
            } action: { old, new in
                pin.contentFits = new.fits
                let oldHeight = old.value, newHeight = new.value
                guard composer.messageEdit == nil, newHeight != oldHeight, !pin.isReading else { return }
                guard !sections.hasTurn else { return }
                // Markdown can finish measuring after initial placement. Keep
                // those corrections immediate until a same-task update arrives.
                scrollToLatest("resize", with: proxy, animated: newHeight > oldHeight && scrollPolicy.animatesGrowth)
            }
            .overlay {
                if messages == nil, let error = host.transcriptErrors[task.id] {
                    ContentUnavailableView {
                        Label("Couldn’t Load Conversation", systemImage: "exclamationmark.bubble")
                    } description: {
                        Text(error)
                    } actions: {
                        Button("Retry") { host.reload(.transcript(taskID: task.id)) }
                    }
                } else if messages?.isEmpty == true, pendingPrompts.isEmpty, host.drafts[task.id] == nil {
                    ContentUnavailableView("No Messages Yet", systemImage: "bubble.left", description: Text("Send a prompt to start."))
                }
            }
            .overlay(alignment: .bottom) {
                if messages != nil, let error = host.transcriptErrors[task.id] {
                    Button("Retry", systemImage: "arrow.clockwise") { host.reload(.transcript(taskID: task.id)) }
                        .buttonStyle(.glass)
                        .accessibilityHint(error)
                        .padding(.bottom, 8)
                }
            }
            .modifier(JumpToLatest(enabled: messages != nil && composer.messageEdit == nil,
                                   turn: sections.hasTurn ? anchorSpace : nil) {
                scrollToLatest("jump", with: proxy, holdingPrompt: sections.hasTurn && anchorSpace.isHolding,
                               turnAnchor: anchorSpace.jumpAnchor)
            })
        }

    }

    private var bottomTarget: some View {
        Color.clear
            .frame(height: TimelineAnchorSpace.bottomTargetHeight)
            .accessibilityHidden(true)
            .id(Self.bottomID)
    }

    private func scrollToEditingMessage(_ id: String, with proxy: ScrollViewProxy) {
        log.note("edit row=\(TimelineLog.tag(id)) fits=\(pin.contentFits)")
        pin.release()
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.25)) {
            // A timeline that fits shows the message where it rests; see
            // `scrollToLatest`.
            proxy.scrollTo(pin.contentFits ? Self.topID : id, anchor: pin.contentFits ? .top : .bottom)
        }
    }

    /// Holds the latest prompt at the top of the timeline. A prompt just sent
    /// from here jumps there, and its copy and the content slide on the
    /// render server instead.
    private func holdLatestPrompt(with proxy: ScrollViewProxy) {
        guard flights.scrollView?.isDragging != true else { return }
        // History can resize before makeRoom runs. Choose the prompt now
        // so that layout never scrolls to the blank space below it.
        pin.follow(turnAt: .top)
        guard flights.isSending else { return scrollToPin("hold", with: proxy, animated: true) }
        flights.makeRoom {
            // A new drag clears the target. An earlier swipe can still be coasting.
            guard pin.turnAnchor != nil else { return }
            scrollToPin("send", with: proxy, animated: false)
        }
    }

    /// Scrolls to the newest message: to the prompt held at the top, while
    /// its turn fits below it, else to the end.
    private func scrollToLatest(_ reason: String, with proxy: ScrollViewProxy, holdingPrompt: Bool? = nil, turnAnchor: UnitPoint = .top, animated: Bool = true) {
        let holdsPrompt = holdingPrompt ?? anchorSpace.isHolding
        pin.follow(turnAt: holdsPrompt ? turnAnchor : nil)
        scrollToPin(reason, with: proxy, animated: animated)
    }

    /// Reapply the chosen destination when the history above it changes.
    private func scrollToPin(_ reason: String, with proxy: ScrollViewProxy, animated: Bool) {
        let shouldAnimate = animated && !reduceMotion
        let target = pin.turnAnchor.map { "turn@\($0.y)" } ?? (pin.contentFits ? "top" : "bottom")
        log.note("request \(reason) target=\(target) animated=\(shouldAnimate) anchor=\(TimelineLog.tag(anchorSpace.anchorID))")
        var transaction = Transaction(animation: shouldAnimate ? .easeOut(duration: 0.25) : nil)
        transaction.disablesAnimations = !shouldAnimate
        withTransaction(transaction) {
            if let turnAnchor = pin.turnAnchor {
                proxy.scrollTo(TimelineAnchorSpace.turnID, anchor: turnAnchor)
            } else if pin.contentFits {
                // SwiftUI takes a short timeline asked to show its end past
                // its top, by as much as the top inset, and asks for that
                // again as the insets change.
                proxy.scrollTo(Self.topID, anchor: .top)
            } else {
                proxy.scrollTo(Self.bottomID, anchor: .bottom)
            }
        }
    }
}

/// A drag takes priority over a pending send. Once a programmatic scroll
/// lands, the flying prompt can follow its live row.
private struct PromptFlightTracking: ViewModifier {
    @Environment(PromptFlights.self) private var flights
    let pin: TimelinePin
    let log: TimelineLog

    func body(content: Content) -> some View {
        content
            .onChange(of: ObjectIdentifier(pin), initial: true) { flights.pin = pin }
            .onScrollGeometryChange(for: CGFloat.self, of: \.contentOffset.y) { old, new in
                guard !pin.isReaderScrolling else { return }
                flights.noteScroll(by: new - old)
            }
            .onScrollPhaseChange { _, phase, context in
                if phase == .interacting { flights.cancelRoomScroll() }
                pin.notePhase(phase, atBottom: context.geometry.isAtBottom)
                log.phase(phase, geometry: context.geometry, pin: pin)
            }
    }
}

private extension View {
    func measureTimelineRow(_ id: String, in history: TimelineHistory) -> some View {
        onGeometryChange(for: CGSize.self, of: \.size) { history.measured(id, size: $0) }
    }
}

/// A value of the timeline's scroll geometry, with whether its content
/// fits in the view, which a scroll to its end has to know first.
private struct FittingValue: Equatable {
    let value: CGFloat
    let fits: Bool

    init(_ value: CGFloat, in geometry: ScrollGeometry) {
        self.value = value
        fits = geometry.contentFits
    }
}
