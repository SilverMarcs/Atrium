import SwiftMarkdownView
import SwiftUI

/// A task's conversation on its host, with a composer that sends to its agent.
struct SessionChatView: View {
  let item: HostTask
  let project: Project?
  let log: TimelineLog
  var isChatVisible = true
  @Environment(AppModel.self) private var app
  @Environment(\.scenePhase) private var scenePhase
  @AppStorage(ChatFontSize.key) private var chatFontSize = ChatFontSize.default
  @AppStorage(SendMode.key) private var sendMode = SendMode.steer
  @State private var pin = TimelinePin()
  @State private var history = TimelineHistory()
  @State private var anchorSpace = TimelineAnchorSpace()
  @State private var turnFill = TurnFill()
  @State private var scrollPolicy = ConversationScrollPolicy()
  @State private var visibleRefresh: TaskRef?
  @State private var flights = PromptFlights()
  @State private var links = ChatLinkOpener()
  @State private var endCheck = TimelineEndCheck()
  /// Replaced to lay the lazy stack out afresh; see `TimelineEndCheck`.
  @State private var stackID = 0
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.promptPreviewLines) private var promptPreviewLines
  /// Only the composer shows, in the card over the chat area's stage.
  @Environment(\.showsComposerOnly) private var composerOnly
  /// The card over the stage, which opens up from the composer.
  @Environment(CardComposerHeight.self) private var cardComposer: CardComposerHeight?

  private static let topID = "top"
  private static let bottomID = "bottom"
  /// Space below the newest message, so it reads as the end of the timeline
  /// rather than running into the composer.
  private static let bottomGap = ChatMessageSpacing.standard * 3

  private var host: HostClient { item.host }
  private var task: WireTask { item.task }
  private var conversation: ConversationStore { host.conversations }
  private var transcriptError: String? { host.transcriptErrors[task.id] }
  /// The skills its prompts tint, once the composer has listed them.
  private var skillNames: Set<String> { host.skillNames(for: task) }

  var body: some View {
    let composer = app.hosts.composer(for: item.id)
    let actions = promptActions(composer)
    let transcript = conversation.transcripts[task.id]
    let refresh = transcript != nil && !composerOnly && host.isRefreshingTranscript(in: task.id) ? item.id : nil
    let hasEarlier = host.hasEarlierMessages(in: task.id)
    let loadingEarlier = host.isLoadingEarlierMessages(in: task.id)
    let prompts = conversation.pendingPrompts[task.id] ?? []
    let turns = ConversationTurns(
      provider: task.provider, messages: conversation.displayMessages(for: task.id), pendingPrompts: prompts, status: task.status)
    let rows = conversation.rows(for: task.id, turns: turns, queued: task.queuedPrompt)
    let footerStatus = conversation.footerStatus(for: task.id, status: item.progressStatus)
    let replyForks = task.actions.contains(.fork)
      ? ReplyForkPoint.points(in: rows.map(\.message), liveIDs: turns.liveIDs) : [:]
    // A queued prompt hasn't started a turn yet.
    let queuedRowID = rows.last?.queuedPrompt == nil ? nil : rows.last?.id
    let newestPromptID = rows.last { $0.message.role == .user && $0.queuedPrompt == nil }?.id
    // A prompt sent from here starts the latest turn, held at the top of the
    // timeline. A host can give the held prompt a new ID, as Claude does once
    // it saves the turn; the prompt that starts the latest turn stays held instead.
    let anchorID = anchorSpace.anchorID.flatMap { id in
      rows.contains { $0.id == id } ? id
        : rows.last { $0.message.role == .user && !$0.message.isSteer && $0.queuedPrompt == nil }?.id
    }
    ScrollViewReader { proxy in
      ScrollView {
        // A chat shorter than the view rests at its top, so the composer
        // growing or shrinking below it leaves its rows where they are.
        LazyVStack(alignment: .leading, spacing: 0) {
          // Where a chat shorter than the view rests, as a row rather than
          // padding so scrolling to it lands at the top exactly.
          Color.clear
            .frame(height: 4)
            .id(Self.topID)
            .accessibilityHidden(true)
          if hasEarlier {
            EarlierMessagesButton(host: host, taskID: task.id, pin: pin)
          }
          ForEach(rows.enumerated(), id: \.element.id) { index, row in
            SessionChatMessageRow(
              message: row.message,
              isStreaming: turns.liveIDs.contains(row.id),
              outline: turns.outline(of: row.message),
              isRewindable: row.pendingPrompt == nil && row.message.editTarget != nil,
              pendingPrompt: row.pendingPrompt,
              queuedPrompt: row.queuedPrompt,
              replyFork: replyForks[row.id]
            )
            .equatable()
            .timelineRow(row.id, log: log)
            // The first message has the usual gap above it too, so held at
            // the top it sits as far below the toolbar as a later prompt.
            .padding(.top, index == 0 ? ChatMessageSpacing.standard : ChatMessageSpacing.before(row.message.role, after: rows[index - 1].message.role))
            .promptAnchor(row.id == anchorID ? anchorSpace : nil)
            .background {
              if row.id == anchorID {
                TurnTopReporter(fill: turnFill)
                  .padding(.top, anchorSpace.promptOffset)
              }
            }
            .historyAnchor(row.id, in: history, enabled: loadingEarlier || (hasEarlier && index == 0))
            .onAppear { endCheck.laidOut.insert(row.id) }
            .onDisappear { endCheck.laidOut.remove(row.id) }
            .transition(turns.liveIDs.contains(row.id) && !reduceMotion ? .replyArrival : .identity)
          }
          if let footer = turns.footer(status: footerStatus) {
            TaskChatStatusFooter(footer: footer, promptID: newestPromptID)
              .padding(.top, ChatMessageSpacing.standard)
              .transition(.replyActivity)
          }
          if let transcriptError {
            Label(transcriptError, systemImage: "exclamationmark.triangle")
              .padding(.top, ChatMessageSpacing.standard)
              .frame(maxWidth: .infinity)
              .foregroundStyle(.red)
              .padding(.vertical)

            Button("Retry") { host.reload(.transcript(taskID: task.id)) }
              .padding(.top, ChatMessageSpacing.standard)
          } else if let refresh, refresh == visibleRefresh {
            TranscriptProgress()
          }
          TurnFiller(fill: turnFill, anchorSpace: anchorSpace, isHolding: anchorID != nil, bottomGap: Self.bottomGap)
          // The end is a row of the lazy stack, so scrolling to it lays out
          // the rows above it from the end.
          Color.clear
            .frame(height: Self.bottomGap)
            .id(Self.bottomID)
            .accessibilityHidden(true)
        }
        .id(stackID)
        .coordinateSpace(.named(TurnFill.coordinateSpace))
        .modifier(ReplyPrefetch(rows: rows, turns: turns))
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { flights.rowWidth = $0 }
        // Only across: the rows' frame in the window moves with every scrolled frame.
        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxX } action: { flights.rowsMaxX = $0 }
        .background { TimelineScrollViewFinder(flights: flights) }
        .padding(.horizontal, 16)
        .frame(maxWidth: SessionChatLayout.maximumWidth)
        .frame(maxWidth: .infinity)
      }
      .modifier(TimelineDiagnostics(log: log, item: item, flights: flights, pin: pin, anchor: anchorSpace,
                                    rows: rows.count, lastRow: rows.last?.id, stack: stackID))
      // Resolve media in replies against this task’s host for viewing and saving.
      .modifier(SaveMediaMenu())
      .transcriptProgress(for: refresh, showing: $visibleRefresh)
      .environment(\.chatMedia, ChatMedia(host: host, taskID: task.id, directory: task.path))
      .environment(\.skillNames, skillNames)
      .onChange(of: skillNames, initial: true) { flights.skillNames = skillNames }
      .environment(\.promptActions, actions)
      .scrollEdgeEffectHidden(true, for: .bottom)
      .scrollEdgeEffectHidden(TaskDraft.isDraftID(task.id), for: .top)
      .scrollEdgeEffectStyle(.soft, for: .top)
      .defaultScrollAnchor(.bottom, for: .initialOffset)
      // Only the reader scrolling decides whether the timeline stays pinned.
      // Checking the position as content grows would unpin it whenever growth
      // lands mid-scroll.
      .onScrollPhaseChange { _, phase, context in
        defer { log.phase(phase, geometry: context.geometry, pin: pin) }
        switch phase {
        case .tracking, .interacting, .decelerating:
          pin.isReaderScrolling = true
          endCheck.cancel()
        case .idle where pin.isReaderScrolling:
          pin.isReaderScrolling = false
          pin.isPinned = context.geometry.isAtBottom
        default:
          break
        }
      }
      .onScrollGeometryChange(for: CGSize.self, of: \.containerSize) { _, size in
        history.viewport = size.height
        anchorSpace.noteViewport(size)
      }
      // The bottom aligns with the held lines only while there is filler.
      // Once a reply outgrows the viewport, reflow mustn't jump to its end.
      .onChange(of: turnFill.turnTop) { _, top in
        guard top != nil, anchorSpace.promptOffset > 0, let anchorID, pin.isPinned,
              !pin.isReaderScrolling, composer.messageEdit == nil,
              turnFill.height(minimum: anchorSpace.restingViewportHeight - Self.bottomGap) > 0 else { return }
        scrollToLatest("turn", proxy, holding: anchorID, animated: false)
      }
      .onChange(of: rows.first?.id) { old, _ in
        guard !pin.isPinned, let old, rows.contains(where: { $0.id == old }) else { return }
        history.restore(with: proxy, log: log)
      }
      // Where a sent prompt is held, which its copy flies to before its row lays out.
      .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { flights.timelineTop = $0 }
      // Content growing below a pinned timeline (a streaming reply, the
      // working indicator) carries it along; content shrinking under it, as
      // the lazy stack measures rows it had estimated, puts it straight back
      // at the end. A reply below a prompt held at the top grows into the
      // space under it instead, and once it outgrows that the reader reads
      // down from the prompt.
      .onScrollGeometryChange(for: CGSize.self) { geometry in
        CGSize(width: geometry.containerSize.height, height: geometry.contentSize.height)
      } action: { old, new in
        flights.noteLayout()
        pin.contentFits = new.height <= new.width
        guard composer.messageEdit == nil, new != old, pin.isPinned, !pin.isReaderScrolling, anchorID == nil else { return }
        let grew = new.height > old.height || new.width < old.width
        scrollToLatest("resize", proxy, holding: nil, animated: grew && scrollPolicy.animatesGrowth && !flights.isSending)
      }
      // A jump to the end is checked once the timeline stops moving.
      .onScrollGeometryChange(for: CGSize.self) { geometry in
        CGSize(width: geometry.contentOffset.y, height: geometry.contentSize.height)
      } action: { _, _ in
        if endCheck.isArmed { checkEnd(rows.last?.id, proxy) }
      }
      // The jump that makes room for a sent prompt slides on the render server.
      .onScrollGeometryChange(for: CGFloat.self, of: \.contentOffset.y) { old, new in
        guard !pin.isReaderScrolling else { return }
        flights.noteScroll(by: new - old)
      }
      .overlay {
        if transcript == nil, rows.isEmpty, transcriptError == nil {
          ProgressView()
        }
      }
      .modifier(JumpToLatest(enabled: transcript != nil && composer.messageEdit == nil && !composerOnly) {
        scrollToLatest("jump", proxy, holding: nil)
      })
      .font(.system(size: chatFontSize))
      // With only the composer showing, over the stage, once the card's
      // animation has faded the timeline.
      .outOfWindow(composerOnly, after: .seconds(0.4))
      .safeAreaInset(edge: .bottom) {
        // A subagent answers only to its own agent.
        if !task.isSubagent {
          ComposerBar(item: item, sendMode: sendMode, prompt: composerPrompt(status: footerStatus)) {
            if let draft = host.newChatDraft(task.id) {
              NewChatPicker(hosts: app.hosts, host: host, draft: draft)
                .padding(.top, 8)
            }
          }
          .overlay(alignment: .top) {
            if composerOnly {
              ChatCardGrabber {
                withAnimation(ChatOverStageCard.openAnimation) { app.chatCardShowsChat = true }
              }
              // Just above the field.
              .offset(y: -ChatCardGrabber.reach)
              .hiddenWhileComposerCollapsed()
            }
          }
          .frame(maxWidth: SessionChatLayout.maximumWidth)
          .frame(maxWidth: .infinity)
          .onGeometryChange(for: CGFloat.self, of: \.size.height) { cardComposer?.height = $0 }
        }
      }
      // Another task, or a transcript arriving for the first time, opens at
      // its newest message, pinned.
      .onChange(
        of: TranscriptTracker(
          taskID: task.id,
          hasTranscript: transcript != nil,
          count: rows.count,
          lastID: rows.last?.id,
          queuedRowID: queuedRowID
        ), initial: true
      ) { old, new in
        log.note("track count=\(new.count) last=\(TimelineLog.tag(new.lastID)) editing=\(composer.messageEdit != nil)")
        guard composer.messageEdit == nil else { return }
        // A draft's first prompt carries on in the task the host creates for it.
        if host.drafts[old.taskID]?.taskID == new.taskID, anchorSpace.anchorID == nil {
          anchorSpace.anchorID = rows.last { $0.message.role == .user && $0.id.hasPrefix("pending-") }?.id
        }
        let continuesConversation = old.taskID == new.taskID || TaskDraft.isDraftID(old.taskID)
        let preservesTurn = continuesConversation && anchorSpace.anchorID.map {
          conversation.containsTimelineID($0, in: task.id)
        } == true
        if scrollPolicy.observe(from: old, to: new, preservingTurn: preservesTurn) {
          log.note("reset stack=\(stackID) continues=\(continuesConversation)")
          pin = TimelinePin()
          anchorSpace.reset()
          turnFill.reset()
          endCheck.hasRebuilt = false
          scrollToLatest("reset", proxy, holding: nil, animated: false)
          checkEnd(rows.last?.id, proxy)
          return
        }
        // A queued prompt the host sends starts the next turn in its own row,
        // held at the top like a prompt sent then.
        if let queued = old.queuedRowID, new.queuedRowID == nil, queued == newestPromptID {
          hold(queued, proxy)
          return
        }
        // Scroll when a new message arrives. A shrinking transcript keeps the
        // reader where they are.
        guard new.lastID != old.lastID, new.count >= old.count else { return }
        // A prompt sent from here is held at the top, and each prompt after
        // it takes its place there, even when the reader had scrolled up.
        let sentFromHere = new.lastID?.hasPrefix("pending-") == true
        if new.lastID == newestPromptID, let newestPromptID, sentFromHere || anchorSpace.anchorID != nil {
          hold(newestPromptID, proxy)
          return
        }
        guard old.lastID != nil else { return }
        // A reply arriving below a prompt held at the top leaves the prompt
        // there for the reader to read down from.
        guard anchorID == nil else { return }
        // A reader who scrolled back through the conversation stays where
        // they are, as they do while a reply streams.
        guard pin.isPinned, !pin.isReaderScrolling else { return }
        scrollToLatest("message", proxy, holding: nil)
      }
      .onChange(of: composer.messageEdit?.id) { _, id in
        guard id != nil, let messageID = composer.messageEdit?.messageID else { return }
        log.note("edit row=\(TimelineLog.tag(messageID)) center")
        pin.isPinned = false
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.25)) {
          proxy.scrollTo(messageID, anchor: .center)
        }
      }
      .onChange(of: composer.editedPromptID) { _, id in
        guard let id else { return }
        // Replacing an older turn shrinks the transcript, so it can't use the
        // new-row check above to hold its prompt.
        hold("pending-" + id.uuidString, proxy)
      }
      .onChange(of: chatFontSize, initial: true) { flights.fontSize = chatFontSize }
      // Nor does a sent prompt fly anywhere with only the composer showing.
      .onChange(of: reduceMotion || composerOnly, initial: true) { _, still in flights.reduceMotion = still }
      .onChange(of: promptPreviewLines, initial: true) { flights.promptPreviewLines = promptPreviewLines }
      .task(id: task.id) {
        // A draft has no conversation on the host until its first prompt creates it.
        guard !TaskDraft.isDraftID(task.id) else { return }
        await host.follow(.transcript(taskID: task.id))
      }
      .onChange(of: isChatVisible ? item.id : nil, initial: true) { _, visible in
        log.note("chat visible=\(visible != nil)")
        flights.visibleTask = visible
      }
      .onDisappear {
        flights.visibleTask = nil
        flights.cancelAll()
        endCheck.cancel()
        app.hosts.releaseComposer(for: item.id)
      }
    }
    .modifier(AgentInteractionPresentation(
      requests: item.pendingRequests,
      respond: { request, decision in
        _ = try await host.request(.task(id: request.taskID, action: .respond(interactionID: request.id, decision: decision)))
      },
      // Requests from subagents are answered in their session's own terminal too.
      openTerminal: host.isLocal && task.actions.contains(.openTerminal)
        ? { host.send(.task(id: task.id, action: .openTerminal)) } : nil,
      canPresent: isChatVisible && scenePhase == .active && !composer.isShowingScratchpad
        && !composer.isPickingPhotos && !composer.isImportingFiles && composer.dictation.error == nil
    ))
    .focusedSceneValue(\.latestPromptEdit, latestPromptEdit(rows: rows, actions: actions))
    .composerAttachmentPickers(composer)
    .focusedSceneValue(\.showScratchpad, task.workspaceID == nil || task.isSubagent ? nil : { composer.isShowingScratchpad = true })
    .sheet(isPresented: Bindable(composer).isShowingScratchpad) {
      ScratchpadSheet(item: item, composer: composer)
    }
    .replySelectionActions(composer, item: item)
    .composerDictationLifecycle(composer)
    .composerDropHandler(composer)
    .environment(composer)
    .environment(flights)
    // One action for the chat's lifetime: a new one on every update would
    // update every reply's Markdown view.
    .environment(\.openURL, links.action)
    .environment(\.chatLinks, links)
    .markdownActions { [links] target in
      guard case .link(let link) = target, let url = URL(string: link) else { return [] }
      return links.menuActions(for: url)
    }
    .onChange(of: project?.id, initial: true) { links.project = project }
    // A draft's chat keeps this view once its task has an ID on the host.
    .onChange(of: task.id, initial: true) {
      links.app = app
      links.item = item
      links.browse = app.browse(in: item)
    }
  }

  private func composerPrompt(status: AgentThreadStatus) -> String {
    guard composerOnly, status.isWorking else { return "Message \(task.provider.name)…" }
    return status == .waiting ? "Needs input…" : "\(task.provider.name) is working…"
  }

  /// Reads the task's state when a bubble's menu asks, rather than handing
  /// every row values that change with each send.
  private func promptActions(_ composer: TaskComposer) -> PromptActions {
    PromptActions(
      isEditEnabled: { [host, taskID = task.id] messageID in
        host.task(taskID)?.actions.contains(.editMessage) == true
          && host.conversations.pendingPrompts[taskID]?.isEmpty != false
          && composer.canBeginEditing(messageID)
      },
      edit: { [host, taskID = task.id] message in
        guard let task = host.displayedTask(taskID) else { return }
        composer.beginEditing(message, in: HostTask(host: host, task: task))
      },
      isForkEnabled: { [host, taskID = task.id] in host.task(taskID)?.actions.contains(.fork) == true },
      fork: { [host, hosts = app.hosts, taskID = task.id] message in
        guard let task = host.displayedTask(taskID) else { return }
        hosts.fork(HostTask(host: host, task: task), into: task.provider, before: message)
      },
      forkAfter: { [host, hosts = app.hosts, taskID = task.id] point in
        guard let task = host.displayedTask(taskID) else { return }
        hosts.fork(HostTask(host: host, task: task), into: task.provider, after: point)
      },
      editQueued: { [host, taskID = task.id] in
        guard let task = host.displayedTask(taskID) else { return }
        composer.editQueuedPrompt(of: HostTask(host: host, task: task))
      },
      sendQueuedNow: { [host, taskID = task.id] in
        guard let task = host.displayedTask(taskID) else { return }
        composer.sendQueuedPromptNow(of: HostTask(host: host, task: task))
      }
    )
  }

  /// The newest prompt's bubble Edit action, offered when its menu would offer it.
  private func latestPromptEdit(rows: [ConversationRow], actions: PromptActions) -> LatestPromptEdit? {
    guard let row = rows.last(where: { $0.message.role == .user && $0.queuedPrompt == nil }),
          row.pendingPrompt == nil, row.message.editTarget != nil,
          actions.isEditEnabled(row.id) else { return nil }
    return LatestPromptEdit(messageID: row.id) { [message = row.message] in actions.edit(message) }
  }

  /// Holds a prompt sent from here at the top of the timeline, as the start
  /// of the latest turn. A prompt just sent jumps there once the timeline
  /// has laid out its row, and its copy and the content slide instead.
  private func hold(_ promptID: String, _ proxy: ScrollViewProxy) {
    scrollPolicy.noteSend()
    anchorSpace.anchorID = promptID
    turnFill.reset()
    guard flights.isSending else { return scrollToLatest("hold", proxy, holding: promptID) }
    flights.makeRoom { scrollToLatest("send", proxy, holding: promptID, animated: false) }
  }

  /// Lays the lazy stack out afresh when a jump to the end, once the
  /// timeline stops moving, left its last row out; see `TimelineEndCheck`.
  private func checkEnd(_ lastRowID: String?, _ proxy: ScrollViewProxy) {
    endCheck.pending?.cancel()
    endCheck.pending = Task {
      guard (try? await Task.sleep(for: .milliseconds(150))) != nil else { return }
      endCheck.isArmed = false
      let present = lastRowID.map(endCheck.laidOut.contains) == true
      log.note("end check laidOut=\(endCheck.laidOut.count) last=\(TimelineLog.tag(lastRowID))"
        + " present=\(present) fits=\(pin.contentFits) pinned=\(pin.isPinned)")
      guard lastRowID != nil, !present, !endCheck.hasRebuilt, !pin.contentFits,
            pin.isPinned, !pin.isReaderScrolling, anchorSpace.anchorID == nil else { return }
      endCheck.hasRebuilt = true
      stackID += 1
      log.note("rebuild stack=\(stackID)")
      DispatchQueue.main.async { scrollToLatest("rebuild", proxy, holding: nil, animated: false) }
    }
  }

  /// Scrolls to the newest message: to `holding`, a prompt held at the top
  /// of the timeline, or else to the end. A sent prompt's scroll jumps, and
  /// its copy and the content slide on the render server instead.
  private func scrollToLatest(_ reason: String, _ proxy: ScrollViewProxy, holding promptID: String?, animated: Bool = true) {
    pin.isPinned = true
    let animates = animated && !reduceMotion
    func scroll(to id: String, anchor: UnitPoint) {
      let target = id == promptID ? "prompt" : id
      log.note("request \(reason) target=\(target) animated=\(animates) anchor=\(TimelineLog.tag(promptID))")
      proxy.scrollTo(id, anchor: anchor)
    }
    var transaction = Transaction(animation: animates ? .easeOut(duration: 0.25) : nil)
    transaction.disablesAnimations = !animates
    withTransaction(transaction) {
      if let promptID {
        if anchorSpace.promptOffset > 0 {
          scroll(to: Self.bottomID, anchor: .bottom)
        } else {
          scroll(to: promptID, anchor: .top)
        }
      } else {
        // SwiftUI takes a short chat asked to show its end past its top, by
        // as much as the top inset, as the composer resizes.
        if !animates, !pin.contentFits { endCheck.isArmed = true }
        scroll(to: pin.contentFits ? Self.topID : Self.bottomID, anchor: pin.contentFits ? .top : .bottom)
      }
    }
  }
}

/// Whether a jump to the end left the timeline blank. The jump lands where
/// the lazy stack estimated the newest rows; when they measure shorter,
/// SwiftUI pulls the offset in but can lay out none of the rows now in view,
/// and the chat stays blank until the reader scrolls. Scrolling again doesn't
/// lay them out, but a new lazy stack does.
@MainActor
final class TimelineEndCheck {
  /// The rows the lazy stack has laid out.
  var laidOut: Set<String> = []
  /// A jump to the end is waiting for the timeline to stop moving.
  var isArmed = false
  /// The stack was laid out afresh since the chat opened, which is enough.
  var hasRebuilt = false
  var pending: Task<Void, Never>?

  func cancel() {
    isArmed = false
    pending?.cancel()
  }
}

/// Opens links in replies: one of the chat's pull requests in the Pull
/// Requests tab, other web pages and HTML files in the chat's browser, other
/// files in the project in its editor, files elsewhere on this Mac in Finder,
/// and anything else with the system. A web link's context menu offers the other places.
@MainActor
final class ChatLinkOpener {
  weak var app: AppModel?
  var item: HostTask?
  var project: Project?
  /// Opens a page in the chat's browser, for a chat that has one.
  var browse: ((URL) -> Void)?

  private(set) lazy var action = OpenURLAction { [weak self] url in
    self?.open(url) ?? .systemAction
  }

  private func open(_ url: URL) -> OpenURLAction.Result {
    if let openPullRequest = openPullRequest(url) {
      openPullRequest()
      return .handled
    }
    if url.isWebPage, let browse {
      browse(url)
      return .handled
    }
    guard let project, url.isFileURL || url.scheme == nil else { return .systemAction }
    let link = url.isFileURL ? url.absoluteString : (url.relativeString.removingPercentEncoding ?? url.relativeString)
    project.openLink(link, browse: browse)
    return .handled
  }

  /// Ways to open a web link other than a click's.
  func menuActions(for url: URL) -> [MarkdownAction] {
    guard url.isWebPage else { return [] }
    var actions: [MarkdownAction] = []
    if let openPullRequest = openPullRequest(url) {
      actions.append(MarkdownAction("Open Pull Request", systemImage: "arrow.triangle.pull", perform: openPullRequest))
    }
    if let browse, app?.integrationSettings.isBrowserEnabled == true {
      actions.append(MarkdownAction("Open in Browser Tab", systemImage: "globe") { browse(url) })
    }
    let browser = NSWorkspace.shared.urlForApplication(toOpen: url).map { FileManager.default.displayName(atPath: $0.path) }
    actions.append(MarkdownAction("Open in \(browser ?? "Default Browser")", systemImage: "safari") {
      NSWorkspace.shared.open(url)
    })
    return actions
  }

  /// Whether the agent's pages can open on their own in the chat's browser.
  var canOpenPages: Bool {
    guard let app, let item else { return false }
    return app.canOpenPages(from: item)
  }

  /// Shows a page the agent showed, saved as a file, in the chat's browser,
  /// in the chat's place; false while the chat has no browser.
  func openPage(_ file: URL) -> Bool {
    guard let app, let item else { return false }
    return app.openPage(file, from: item)
  }

  /// Shows the chat's pull request `url` goes to in a tab; nil for any other link.
  private func openPullRequest(_ url: URL) -> (@MainActor () -> Void)? {
    guard let app, let item, let pullRequest = item.linkedPullRequest(at: url) else { return nil }
    return { app.openPullRequest(pullRequest, of: item) }
  }
}
