import SwiftUI

/// The task's composer, along the bottom edge above the keyboard, on iPhone
/// and iPad alike, and along the bottom of the Mac's chat.
///
/// At rest it looks like the bottom bar it replaced: the attachment button
/// beside a field showing the draft's first line, with dictation inside it.
/// Focusing it grows the field's glass into one panel across the width, with
/// the whole draft above a row of the attachment button, dictation and Send.
/// Losing focus, by sending, going back or dragging the keyboard away,
/// collapses it again with the draft kept.
///
/// On Mac it rests inline too, focused or not, with a compact model menu in
/// the field, and only expands once the draft outgrows the field's one
/// line. Expanded, its row also holds the chat's permission menu after the
/// attachment button and its model menu before dictation.
struct ComposerBar<Accessory: View>: View {
    @Environment(TaskComposer.self) private var composer
    @Environment(DictationSettings.self) private var dictationSettings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isComposerCollapsed) private var isCollapsed
    let item: HostTask?
    let prompt: String
    /// Sends the draft from the field at the given frame, if known, returning
    /// whether it was sent.
    let submit: (CGRect?) -> Bool
    /// Shown above everything else the composer holds, such as where a new
    /// chat starts.
    @ViewBuilder let accessory: Accessory

    @State private var editFocusTask: Task<Void, Never>?
    @State private var editorFrame = CGRect.zero
    @State private var width: CGFloat = 0
    @State private var keyboardCloseTask: Task<Void, Never>?
    @State private var isLoadingSkills = false
    @State private var skillLoadFailed = false
    @State private var showsSkillPopover = false
    #if os(iOS)
    @State private var menusReady = false
    #else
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
    private var expandedEditorHeight: CGFloat {
        guard isExpanded, width > 0 else { return 0 }
        return ComposerEditor.expandedHeight(
            of: composer.draft, width: width - ComposerBarLayout.expandedMargin * 2,
            maximumLines: ComposerTextView.maximumLines
        )
    }
    private var isSubmittingEdit: Bool { composer.messageEdit?.isSubmitting == true }
    private var areMenusVisible: Bool {
        #if os(iOS)
        isExpanded && menusReady
        #else
        isExpanded
        #endif
    }
    /// The Mac keeps a compact model menu in its inline field.
    private var isModelMenuVisible: Bool {
        #if os(iOS)
        areMenusVisible
        #else
        true
        #endif
    }
    private var isModelMenuCompact: Bool {
        #if os(macOS)
        !isExpanded
        #else
        // Keep the context ring laid out with the model picker while both are hidden.
        false
        #endif
    }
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
    private var action: ComposerBarActionButton.Action {
        composer.sendState(for: item) == .stop ? .stop : .send
    }
    private var skillLoadKey: String {
        guard let item, composer.skillQuery != nil else { return "" }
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

        VStack(spacing: 0) {
            accessory
                .hiddenWhileComposerCollapsed()
            // What the prompt carries sits above the composer, as it did above
            // the bottom bar.
            if let edit = composer.messageEdit {
                ConversationEditContent(edit: edit)
                    .hiddenWhileComposerCollapsed()
            }
            if composer.hasAttachments {
                ComposerAttachmentStrip(composer: composer)
                    .hiddenWhileComposerCollapsed()
            }
            ZStack {
                // The container lets the attachment button's circle melt into
                // the field's glass as it grows.
                GlassEffectContainer(spacing: 0) {
                    ComposerBarLayout(isExpanded: isExpanded, draft: composer.draft, isCollapsed: isCollapsed) {
                        Color.clear
                            .glassEffect(.regular, in: .rect(cornerRadius: isExpanded && !isCollapsed ? ComposerBarLayout.cornerRadius : ComposerBarLayout.restingRowHeight / 2))
                            .composerBarPart(.panel)

                        if showsAttach {
                            ComposerAttachmentMenu(item: item) {
                                Label { Text("Attach") } icon: { ComposerAttachGlyph(composer: composer) }
                                    .labelStyle(.iconOnly)
                                    .font(attachFont)
                                    .hiddenWhileComposerCollapsed()
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                                    .contentShape(.circle)
                                    .glassEffect(isExpanded ? .identity : .regular.interactive(), in: .circle)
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
                            .glassEffect(isExpanded ? .identity : .regular.interactive(), in: .circle)
                            .buttonStyle(.plain)
                            .keyboardShortcut(.cancelAction)
                            .help("Cancel Edit")
                            .disabled(isSubmittingEdit)
                            .composerBarPart(.cancelEdit)
                        }

                        // The resting circle joins the panel's glass. Its
                        // content is drawn above the container so the glass
                        // transition cannot fade the action itself.
                        ComposerBarActionGlass(
                            action: action,
                            isExpanded: isExpanded,
                            isCollapsed: isCollapsed,
                            isEnabled: action == .stop || (item != nil && composer.canSend),
                            isBusy: composer.sendState(for: item) == .sending
                        )
                        .composerBarPart(.action)
                        #if os(iOS)
                        // Both overlaid layouts must reserve the same menu
                        // row, including when editing at a narrow iPad width.
                        if let item, item.offersComposerMenus {
                            Color.clear
                                .frame(width: ComposerModelMenu.width(for: item), height: ComposerBarLayout.menuControlSize)
                                .composerBarPart(.model)
                            if item.task.permissionSelection(using: item.host.models(for: item.task.provider)) != nil {
                                Color.clear
                                    .frame(width: ComposerBarLayout.menuControlSize, height: ComposerBarLayout.menuControlSize)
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
                ComposerBarLayout(isExpanded: isExpanded, draft: composer.draft, isCollapsed: isCollapsed) {
                    if showsAttach { Color.clear.composerBarPart(.attach) }
                    if showsCancelEdit { Color.clear.composerBarPart(.cancelEdit) }

                    ComposerTextView(
                        composer: composer,
                        text: $composer.draft,
                        isFocused: $composer.isFocused,
                        isEditing: $isEditing,
                        placeholder: composer.messageEdit == nil ? prompt : "Edit message…",
                        isExpanded: isExpanded,
                        isEditable: !isSubmittingEdit,
                        pasteDelegate: composer.pasteDelegate,
                        skillNames: skillNames,
                        allowsShellCommand: composer.allowsShellCommand(in: item),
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
                    #endif
                    #if os(iOS)
                    .environment(\.addToScratchpad, item.flatMap { item in
                        item.task.workspaceID == nil || composer.messageEdit != nil ? nil : { composer.addToScratchpad(of: item) }
                    })
                    #endif
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { editorFrame = $0 }
                    .composerBarPart(.editor)

                    if let item, item.offersComposerMenus {
                        ComposerModelMenu(item: item, isCompact: isModelMenuCompact)
                            .opacity(isModelMenuVisible ? 1 : 0)
                            .allowsHitTesting(isModelMenuVisible)
                            .accessibilityHidden(!isModelMenuVisible)
                            .animation(nil, value: isModelMenuVisible)
                            .composerBarPart(.model)
                        if let permissions = item.task.permissionSelection(using: item.host.models(for: item.task.provider)) {
                            ComposerPermissionMenu(item: item, selection: permissions)
                                .opacity(areMenusVisible ? 1 : 0)
                                .allowsHitTesting(areMenusVisible)
                                .accessibilityHidden(!areMenusVisible)
                                .animation(nil, value: areMenusVisible)
                                .composerBarPart(.permissions)
                        }
                        #if os(macOS)
                        if let draft = item.host.newChatDraft(item.task.id) {
                            NewChatCheckoutPicker(host: item.host, draft: draft, isComposerRow: true)
                                .composerRowMenuStyle()
                                .opacity(areMenusVisible ? 1 : 0)
                                .allowsHitTesting(areMenusVisible)
                                .accessibilityHidden(!areMenusVisible)
                                .animation(nil, value: areMenusVisible)
                                .composerBarPart(.checkout)
                        }
                        #endif
                    }

                    if dictationSettings.isEnabled {
                        ComposerDictationButton(composer: composer, isInline: true, symbolScale: .large)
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
                        action: action,
                        isExpanded: isExpanded,
                        isEditing: composer.messageEdit != nil,
                        runsInTerminal: composer.shellCommand(for: item) != nil,
                        isEnabled: action == .stop || (item != nil && composer.canSend),
                        isBusy: composer.sendState(for: item) == .sending
                    ) {
                        if action == .send { send() } else if let item { composer.stop(item) }
                    }
                    .composerBarPart(.action)

                }
                // Folded into its circle, the composer is only glass.
                .hiddenWhileComposerCollapsed()
            }
        }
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
                        .padding(.horizontal, ComposerBarLayout.expandedMargin)
                        .padding(.bottom, ComposerBarLayout.expandedMargin)
                    }
            }
        }
        // At rest the bar sits a little into the home indicator's margin, as
        // the system bottom bar does; above the keyboard it keeps clear.
        .padding(.bottom, isExpanded ? ComposerBarLayout.expandedMargin : -6)
        // The system bottom bar kept the timeline this much further above
        // its items.
        .padding(.top, 10)
        // Its top edge is where the timeline's safe area ends.
        .background(ComposerKeyboardAnchor())
        #else
        .padding(.bottom, ComposerBarLayout.expandedMargin)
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
        .animation(reduceMotion ? .easeInOut(duration: 0.2) : .smooth(duration: 0.4, extraBounce: 0.05), value: isExpanded)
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
        .task(id: isExpanded) {
            menusReady = false
            guard isExpanded else { return }
            do { try await Task.sleep(for: .milliseconds(10)) }
            catch { return }
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) { menusReady = true }
        }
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

    /// Sends the draft and, once it's gone, collapses the composer and
    /// closes its keyboard. A draft that couldn't be sent stays open.
    private func send() {
        guard submit(editorFrame) else { return }
        #if os(iOS)
        guard isExpanded else {
            composer.isFocused = false
            return
        }
        // Let the prompt begin its flight before closing the keyboard. The
        // same action button then travels with the collapsing composer.
        keyboardCloseTask?.cancel()
        keyboardCloseTask = Task {
            do { try await Task.sleep(for: Self.keyboardCloseDelay) } catch { return }
            composer.isFocused = false
        }
        #endif
    }

    /// About as long as the sent prompt takes to fly up to the top.
    private static var keyboardCloseDelay: Duration { .milliseconds(200) }

}

extension ComposerBar where Accessory == EmptyView {
    init(item: HostTask?, prompt: String, submit: @escaping (CGRect?) -> Bool) {
        self.init(item: item, prompt: prompt, submit: submit) { EmptyView() }
    }
}

extension View {
    /// What the composer's glass holds, and what sits over it: gone as soon
    /// as it starts to fold into its circle, and back once it has mostly
    /// unfolded, clear of the parts sliding out past it.
    func hiddenWhileComposerCollapsed() -> some View {
        modifier(HiddenWhileComposerCollapsed())
    }
}

private struct HiddenWhileComposerCollapsed: ViewModifier {
    @Environment(\.isComposerCollapsed) private var isCollapsed

    func body(content: Content) -> some View {
        content.animation(isCollapsed ? nil : .easeIn(duration: 0.15).delay(0.12)) {
            $0.opacity(isCollapsed ? 0 : 1)
        }
    }
}

extension EnvironmentValues {
    /// The composer folded into one glass circle, which grows back out of it.
    @Entry var isComposerCollapsed = false
}
