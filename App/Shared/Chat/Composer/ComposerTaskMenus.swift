import SwiftUI

/// The task's model menu in the composer's row, before dictation, after a
/// ring showing context usage once its provider has said. Compact, in the
/// Mac's and iPad's inline field, it's only the effort gauge, without the ring.
struct ComposerModelMenu: View {
    let item: HostTask
    var isCompact = false

    /// The row's width for the menu and its ring, which the iPhone and iPad
    /// glass layer reserves too.
    static func width(for item: HostTask) -> CGFloat {
        ComposerBarLayout.menuControlSize + (item.task.contextUsage == nil ? 0 : ComposerContextRing.addedWidth)
    }

    /// On iPad the ring keeps its place before the compact menu, hidden, so
    /// it never crosses the menu as the composer expands.
    private var laysOutRing: Bool {
        #if os(iOS)
        true
        #else
        !isCompact
        #endif
    }

    var body: some View {
        let models = item.host.models(for: item.task.provider)
        HStack(spacing: ComposerContextRing.spacing) {
            if laysOutRing, let usage = item.task.contextUsage {
                ComposerContextRing(usage: usage)
                    #if os(iOS)
                    .opacity(isCompact ? 0 : 1)
                    .allowsHitTesting(!isCompact)
                    .accessibilityHidden(isCompact)
                    // The model menu's label caps its symbol at this size.
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    #endif
            }
            TaskModelMenu(
                provider: item.task.provider, selection: item.task.modelSelection, models: models,
                perform: { item.host.send(.task(id: item.task.id, action: $0)) }, isComposerRow: true,
                isCompact: isCompact
            )
            .disabled(models.isEmpty)
            .composerRowMenuStyle()
        }
        #if os(iOS)
        // The ring, drawn only once it shows, joins the composer where it is
        // as the keyboard moves it, not where it will end up.
        .geometryGroup()
        #endif
    }
}

/// The task's permission-mode menu in the composer's row, after the
/// attachment button. It asks before restarting the chat.
struct ComposerPermissionMenu: View {
    let item: HostTask
    let selection: TaskPermissionSelection
    @State private var restartMode: PermissionMode?

    var body: some View {
        let perform = { (action: TaskAction) in item.host.send(.task(id: item.task.id, action: action)) }
        TaskPermissionMenu(selection: selection, restartMode: $restartMode, perform: perform, isComposerRow: true)
            .composerRowMenuStyle()
            .permissionRestartAlert($restartMode, provider: item.task.provider, perform: perform)
    }
}

extension HostTask {
    /// Side chats run with their parent's settings; ordinary chats and drafts
    /// offer their model and permission menus in the composer.
    var offersComposerMenus: Bool {
        !task.isSubagent && !task.isSideChat
    }
}

private extension View {
    func composerRowMenuStyle() -> some View {
        self
            #if os(macOS)
            .menuStyle(.button)
            #endif
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
    }
}
