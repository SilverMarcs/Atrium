import SwiftDictation
import SwiftUI

/// The task's composer, along the bottom edge above the keyboard, on iPhone
/// and iPad alike, and along the bottom of the Mac's chat.
///
/// At rest it looks like the bottom bar it replaced: the attachment button
/// beside a field showing the draft's first line, with dictation inside it.
/// Focusing it grows the field's glass into one panel across the width, with
/// the whole draft above a row of the attachment button, dictation and Send.
/// Losing focus, by sending, going back or dragging the keyboard away,
/// collapses it again with the draft kept. On iPad the field at rest also
/// holds a compact model menu, before dictation.
///
/// On Mac it rests inline too, focused or not, with a compact model menu in
/// the field, and only expands once the draft outgrows the field's one
/// line. Expanded, its row also holds the chat's permission menu after the
/// attachment button and its model menu before dictation.
struct ComposerBar<Accessory: View>: View {
    @Environment(TaskComposer.self) private var composer
    @Environment(PromptFlights.self) private var flights
    @Environment(DictationSettings.self) private var dictationSettings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.composerCollapsedEdge) private var collapsedEdge
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif
    private var isCollapsed: Bool { collapsedEdge != nil }
    let item: HostTask?
    let sendMode: SendMode
    let prompt: String
    /// Shown above everything else the composer holds, such as where a new
    /// chat starts.
    @ViewBuilder let accessory: Accessory

    @State private var editFocusTask: Task<Void, Never>?
    @State private var width: CGFloat = 0
    @State private var keyboardCloseTask: Task<Void, Never>?
    @State private var isLoadingSkills = false
    @State private var skillLoadFailed = false
    @State private var showsSkillPopover = false
    #if os(macOS)
    /// The skill menu at the editor's /, kept with the editor it follows.
    @State private var skillMenu = ComposerSkillMenu()
    #endif

    /// Whether the editor has focus. It follows the editor rather than the
    /// request for focus, so the composer only starts to grow or shrink
    /// once UIKit has announced the keyboard moving with it.
    @State private var isEditing = false
    #if os(macOS)
    /// How wide the inline field's editor is, which decides when a draft
    /// outgrows it.
    @State private var inlineEditorWidth: CGFloat = 0
    #endif

    /// Expanded while the editor has focus, and on Mac once the draft no
    /// longer fits on the inline field's one line.
    private var isExpanded: Bool {
        #if os(macOS)
        !ComposerEditor.fitsInline(composer.draft, editorWidth: inlineEditorWidth)
        #else
        isEditing
        #endif
    }
    private var placeholder: String {
        if composer.isSubmittingDictation { return "Transcribing…" }
        return composer.messageEdit == nil ? prompt : "Edit message…"
    }

    /// What the prompt carries starts where the bar below it does.
    private var margin: CGFloat { ComposerMetrics.margin(isExpanded: isExpanded) }
    private var expandedEditorHeight: CGFloat {
        guard isExpanded, width > 0 else { return 0 }
        return ComposerEditor.expandedHeight(
            of: composer.draft, width: width - ComposerMetrics.expandedMargin * 2,
            maximumLines: ComposerTextView.maximumLines
        )
    }
    /// The Mac and iPad keep a compact model menu in their inline field,
    /// which the iPhone's and a narrow iPad window's have no room for.
    private var showsInlineModelMenu: Bool {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom == .pad && horizontalSizeClass != .compact
        #else
        true
        #endif
    }
    private var isModelMenuVisible: Bool { showsInlineModelMenu || isExpanded }
    private var isModelMenuCompact: Bool { showsInlineModelMenu && !isExpanded }
    /// The Mac's smaller resting circle takes a smaller plus.
    private var attachFont: Font {
        #if os(macOS)
        isExpanded ? .title2 : .title3
        #else
        .title2
        #endif
    }
    private var showsAttach: Bool { item?.task.actions.contains(.attachImages) != false }
    private var showsCancelEdit: Bool { composer.messageEdit != nil }
    private var skillLoadKey: String {
        guard composer.skillQuery != nil else { return "" }
        return taskSkillsKey
    }

    private var taskSkillsKey: String {
        guard let item else { return "" }
        return "\(item.host.id)/\(item.task.id)/\(item.task.provider.rawValue)/\(item.task.workspaceID?.uuidString ?? "")"
    }

    /// The task's skills as the host last listed them, which the menu shows
    /// while it lists them again.
    private var skills: [AgentSkill] {
        guard let item else { return [] }
        return item.host.skills(for: item.task)
    }

    /// The skills the editor tints.
    private var skillNames: Set<String> {
        guard let item else { return [] }
        return item.host.skillNames(for: item.task)
    }

    /// Why the skill suggestions list none, if they don't.
    private var skillStatus: String? {
        if skills.isEmpty {
            if isLoadingSkills { return "Loading Skills…" }
            if skillLoadFailed { return "Skills Unavailable" }
            return "No Skills Available"
        }
        return composer.matchingSkills(in: skills).isEmpty ? "No Matching Skills" : nil
    }

    var body: some View {
        @Bindable var composer = composer
        // The editor's metrics come from UIFont, which SwiftUI doesn't track.
        let _ = dynamicTypeSize
        let state = composer.sendState(for: item)
        let isActionEnabled = state != .send || (item != nil && composer.canSend)

        VStack(spacing: 0) {
            accessory
                .hiddenWhileComposerCollapsed()
            // What the prompt carries sits above the composer, as it did above
            // the bottom bar.
            Group {
                if let edit = composer.messageEdit {
                    ConversationEditContent(edit: edit, margin: margin)
                        .hiddenWhileComposerCollapsed()
                }
                if composer.hasAttachments {
                    ComposerAttachmentStrip(composer: composer, margin: margin)
                        .hiddenWhileComposerCollapsed()
                }
            }
            // The flying prompt takes over the images as soon as the draft clears.
            .transaction { transaction in
                if flights.isSending && !composer.hasAttachments {
                    transaction.animation = nil
                }
            }
            ZStack {
                // The container lets the attachment button's circle melt into
                // the field's glass as it grows.
                GlassEffectContainer(spacing: 0) {
                    ComposerBarLayout(isExpanded: isExpanded, draft: composer.draft, showsInlineModelMenu: showsInlineModelMenu, collapsedEdge: collapsedEdge) {
                        Color.clear
                            .composerFieldGlass(isExpanded: isExpanded && !isCollapsed)
                            .composerBarPart(.panel)

                        if showsAttach {
                            ComposerAttachmentMenu(item: item) {
                                Label { Text("Attach") } icon: { ComposerAttachGlyph(composer: composer) }
                                    .labelStyle(.iconOnly)
                                    .font(attachFont)
                                    .hiddenWhileComposerCollapsed()
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                                    .contentShape(.circle)
                                    .composerButtonGlass(isVisible: !isExpanded)
                            }
                            .buttonStyle(.plain)
                            .composerBarPart(.attach)
                        }

                        if showsCancelEdit {
                            Button {
                                withAnimation { composer.cancelEdit() }
                            } label: {
                                Label("Cancel Edit", systemImage: "xmark")
                                    .hiddenWhileComposerCollapsed()
                            }
                            .labelStyle(.iconOnly)
                            .font(.title3)
                            .foregroundStyle(.red)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .contentShape(.circle)
                            .composerButtonGlass(isVisible: !isExpanded)
                            .buttonStyle(.plain)
                            .keyboardShortcut(.cancelAction)
                            .help("Cancel Edit")
                            .composerBarPart(.cancelEdit)
                        }

                        // The resting circle joins the panel's glass. Its
                        // content is drawn above the container so the glass
                        // transition cannot fade the action itself.
                        ComposerBarActionGlass(
                            state: state,
                            isExpanded: isExpanded,
                            isCollapsed: isCollapsed,
                            isEnabled: isActionEnabled
                        )
                        .composerBarPart(.action)
                        #if os(iOS)
                        // Both overlaid layouts must reserve the same menu
                        // row, including when editing at a narrow iPad width.
                        if let item, item.offersComposerMenus {
                            Color.clear
                                .frame(width: ComposerModelMenu.width(for: item), height: ComposerMetrics.menuControlSize)
                                .composerBarPart(.model)
                            if item.task.permissionSelection(using: item.host.models(for: item.task.provider)) != nil {
                                Color.clear
                                    .frame(width: ComposerMetrics.menuControlSize, height: ComposerMetrics.menuControlSize)
                                    .composerBarPart(.permissions)
                            }
                        }
                        if dictationSettings.isEnabled {
                            Color.clear.frame(width: 44).composerBarPart(.dictation)
                        }
                        #endif
                    }
                }

                // The container draws its glass over everything inside it that
                // isn't glass itself, so the field's contents are laid over it by
                // an identical layout, with empty stand-ins for the buttons above.
                ComposerBarLayout(isExpanded: isExpanded, draft: composer.draft, showsInlineModelMenu: showsInlineModelMenu, collapsedEdge: collapsedEdge) {
                    if showsAttach { Color.clear.composerBarPart(.attach) }
                    if showsCancelEdit { Color.clear.composerBarPart(.cancelEdit) }

                    ComposerTextView(
                        composer: composer,
                        text: $composer.draft,
                        isFocused: $composer.isFocused,
                        isEditing: $isEditing,
                        placeholder: placeholder,
                        isExpanded: isExpanded,
                        pasteDelegate: composer.pasteDelegate,
                        skillNames: skillNames,
                        onSkillReturn: {
                            guard composer.skillQuery != nil,
                                  let first = composer.matchingSkills(in: skills).first else { return false }
                            showsSkillPopover = false
                            composer.selectSkill(first)
                            return true
                        },
                        onReturn: send
                    )
                    #if os(macOS)
                    .composerSkillMenu(
                        skillMenu, composer: composer, isPresented: $showsSkillPopover,
                        skills: composer.matchingSkills(in: skills), status: skillStatus,
                        select: { skill in
                            showsSkillPopover = false
                            composer.selectSkill(skill)
                        }
                    )
                    #else
                    // Keep the space above and below the text fixed as the
                    // draft scrolls, and above it as the composer grows.
                    .padding(.top, ComposerEditor.topInset)
                    .padding(.bottom, isExpanded ? ComposerEditor.expandedBottomInset : 0)
                    // The space above the text opens the composer too.
                    .background {
                        Color.clear
                            .contentShape(.rect)
                            .onTapGesture { composer.isFocused = true }
                            .accessibilityHidden(true)
                    }
                    .environment(\.addToScratchpad, item.flatMap { item in
                        item.task.workspaceID == nil || composer.messageEdit != nil ? nil : { composer.addToScratchpad(of: item) }
                    })
                    #endif
                    // Only the draft lifts away. The glass and buttons stay live.
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { flights.editorFrame = $0 }
                    .composerBarPart(.editor)

                    if let item, item.offersComposerMenus {
                        ComposerModelMenu(item: item, isCompact: isModelMenuCompact)
                            .composerRowControlVisible(isModelMenuVisible)
                            .composerBarPart(.model)
                        if let permissions = item.task.permissionSelection(using: item.host.models(for: item.task.provider)) {
                            ComposerPermissionMenu(item: item, selection: permissions)
                                .composerRowControlVisible(isExpanded)
                                .composerBarPart(.permissions)
                        }
                    }

                    if dictationSettings.isEnabled {
                        ComposerDictationButton(composer: composer, isExpanded: isExpanded)
                            .buttonStyle(.plain)
                            .composerBarPart(.dictation)
                    }

                    #if os(macOS)
                    Color.clear
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { inlineEditorWidth = $0 }
                        .composerBarPart(.inlineProbe)
                    #endif

                    // One Button keeps its identity and layout frame in both
                    // composer states, outside Liquid Glass's content animation.
                    ComposerBarActionButton(
                        state: state,
                        isExpanded: isExpanded,
                        isEditing: composer.messageEdit != nil,
                        followUp: item?.task.status.isWorking == true ? sendMode : nil,
                        isEnabled: isActionEnabled
                    ) {
                        if state == .send { send() } else if state == .stop, let item { composer.stop(item) }
                    }
                    .composerBarPart(.action)

                }
                // Folded into its circle, the composer is only glass.
                .hiddenWhileComposerCollapsed()
            }
        }
        .allowsHitTesting(!composer.isSubmittingDictation)
        #if os(iOS)
        // The skill suggestions rest just above the composer, over the
        // timeline, without changing the composer's height. Their bottom is
        // pinned to a zero-height strip along the composer's top edge, so
        // more rows grow the panel upward.
        .overlay(alignment: .top) {
            if showsSkillPopover, isEditing {
                Color.clear
                    .frame(height: 0)
                    .overlay(alignment: .bottom) {
                        ComposerSkillSuggestions(
                            skills: composer.matchingSkills(in: skills), status: skillStatus,
                            select: { skill in
                                showsSkillPopover = false
                                composer.selectSkill(skill)
                                composer.isFocused = true
                            }
                        )
                        .padding(.horizontal, ComposerMetrics.expandedMargin)
                        .padding(.bottom, ComposerMetrics.expandedMargin)
                    }
            }
        }
        .padding(.bottom, isExpanded ? ComposerMetrics.expandedMargin : ComposerMetrics.restingBottomPadding)
        // The system bottom bar kept the timeline this much further above
        // its items.
        .padding(.top, 10)
        // Its top edge is where the timeline's safe area ends.
        .background(ComposerKeyboardAnchor())
        #else
        .padding(.bottom, ComposerMetrics.expandedMargin)
        .composerFocusRequests()
        .toolbar {
            if let item, item.task.workspaceID != nil {
                ToolbarItem(placement: .keyboard) {
                    Button("Scratchpad") { composer.addToScratchpadOrRestoreNewest(of: item) }
                        .keyboardShortcut("s")
                        // Leaves ⌘S to the file editor while it has focus.
                        .disabled(!composer.isFocused)
                }
            }
        }
        #endif
        .animation(ComposerMetrics.expansionAnimation(reduceMotion: reduceMotion), value: isExpanded)
        .animation(.smooth(duration: 0.25), value: composer.draft.isEmpty)
        // Each line the draft gains or loses grows or shrinks the panel
        // smoothly, and the timeline follows it.
        .animation(.smooth(duration: 0.25), value: expandedEditorHeight)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .modifier(ComposerHaptics(composer: composer, item: item))
        // Lists the skills again each time a skill is asked for, so ones
        // added since show up.
        .task(id: skillLoadKey) {
            skillLoadFailed = false
            guard let item, composer.skillQuery != nil else { return }
            isLoadingSkills = true
            defer { isLoadingSkills = false }
            do { try await item.host.listSkills(for: item.task) }
            catch is CancellationError { }
            catch { skillLoadFailed = true }
        }
        // Lists the task's skills, so the ones a draft names are tinted
        // and the skill menu opens with them.
        .task(id: taskSkillsKey) {
            guard let item else { return }
            try? await item.host.listSkills(for: item.task)
        }
        .onChange(of: composer.skillQuery) { _, query in
            showsSkillPopover = item != nil && composer.isFocused && query != nil
        }
        .onChange(of: composer.isFocused) { _, focused in
            if focused, item != nil, composer.skillQuery != nil {
                showsSkillPopover = true
            }
        }
        .onChange(of: composer.messageEdit?.id) { _, id in
            editFocusTask?.cancel()
            guard id != nil else { return }
            editFocusTask = Task {
                do { try await Task.sleep(for: TaskComposer.contextMenuDismissalDelay) }
                catch { return }
                composer.isFocused = true
            }
        }
        #if os(iOS)
        .onChange(of: composer.editedPromptID) { _, _ in
            composer.isFocused = false
        }
        #endif
        // Leaving the task can tear the editor down while it still has
        // focus; the next task's first focus must register as a change.
        .onDisappear {
            editFocusTask?.cancel()
            keyboardCloseTask?.cancel()
            composer.isFocused = false
        }
    }

    /// Close the keyboard immediately while dictation finishes. A typed
    /// message can start moving before the keyboard closes.
    private func send() {
        guard let item else { return }
        guard composer.submit(to: item, animator: flights, mode: sendMode) else { return }
        #if os(iOS)
        keyboardCloseTask?.cancel()
        guard isExpanded, !composer.isSubmittingDictation else {
            composer.isFocused = false
            return
        }
        // Let the prompt begin its flight before closing the keyboard. The
        // same action button then travels with the collapsing composer.
        // One staying below the turn may land where the keyboard is.
        if case .space = flights.placement {
            composer.isFocused = false
            return
        }
        keyboardCloseTask = Task {
            do { try await Task.sleep(for: Self.keyboardCloseDelay) } catch { return }
            composer.isFocused = false
        }
        #endif
    }

    /// About as long as the sent prompt takes to fly up to the top.
    private static var keyboardCloseDelay: Duration { .milliseconds(200) }

}

extension View {
    /// What the composer's glass holds, and what sits over it: gone as soon
    /// as it starts to fold into its circle, and back once it has mostly
    /// unfolded, clear of the parts sliding out past it.
    func hiddenWhileComposerCollapsed() -> some View {
        modifier(HiddenWhileComposerCollapsed())
    }

    /// A control in the expanded composer's row, which keeps its place while
    /// hidden. It fades in once the glass has grown under it, and is gone
    /// before the glass shrinks past it.
    func composerRowControlVisible(_ isVisible: Bool) -> some View {
        allowsHitTesting(isVisible)
            .accessibilityHidden(!isVisible)
            .animation(isVisible ? .easeOut(duration: 0.15).delay(0.12) : .easeOut(duration: 0.1)) {
                $0.opacity(isVisible ? 1 : 0)
            }
    }
}

private struct HiddenWhileComposerCollapsed: ViewModifier {
    @Environment(\.composerCollapsedEdge) private var collapsedEdge

    func body(content: Content) -> some View {
        let isCollapsed = collapsedEdge != nil
        content.animation(isCollapsed ? nil : .easeIn(duration: 0.15).delay(0.12)) {
            $0.opacity(isCollapsed ? 0 : 1)
        }
    }
}

extension EnvironmentValues {
    /// The end the composer is folded to, in one glass circle that grows
    /// back out of it; nil while it isn't.
    @Entry var composerCollapsedEdge: HorizontalEdge? = nil
}
