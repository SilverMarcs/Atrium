import SwiftUI

/// The column beside the chat: what the chat can show beside itself, as
/// tabs, with an overview of everything it can open while none shows.
struct InspectorView: View {
    let item: HostTask
    let project: Project?
    @Environment(AppModel.self) private var app

    var body: some View {
        let shown = app.inspectorStageTab
        // Toolbar must hang off a stable container, not the content switch:
        // attached to the conditional, its items are recreated (NSToolbar
        // remove+add, visible flicker) every time the tab shown changes.
        VStack(spacing: 0) { columnContent(shown) }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .toolbar {
                if let shown {
                    StageToolbar(tab: shown, isCompact: true)
                }

                ToolbarSpacer(.flexible)

                // The inspector's items stay in the toolbar while it's away,
                // so Run sits beside Expand and the inspector's button whether
                // the tabs show here or in the chat's place.
                if let project {
                    // Present for every project: conditionally inserting/removing
                    // it (or forcing recreation with .id) makes NSToolbar remove+add
                    // the item on project switches, flashing the whole toolbar.
                    ToolbarItem(placement: .primaryAction) {
                        RunCommandMenu(project: project)
                    }
                }
                // This one button expands the tab shown and collapses it back.
                ToolbarItem(placement: .primaryAction) {
                    let expanded = app.isStageExpanded
                    Button(expanded ? "Collapse" : "Expand",
                           systemImage: expanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right") {
                        app.isStageExpanded.toggle()
                    }
                    .contentTransition(.symbolEffect(.replace))
                    .disabled(app.selectedStageTab == nil)
                    .help(expanded ? "Show Tabs in the Inspector" : "Show Tabs in Place of the Chat")
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("Inspector", systemImage: "sidebar.trailing") {
                        app.showingInspector.toggle()
                    }
                }
            }
            .safeAreaBar(edge: .top) {
                if let stage = app.chatStage, !stage.tabs.isEmpty {
                    StageTabBar(stage: stage, shown: shown, isInInspector: true)
                }
            }
            // One width for every tab, which can be dragged wide.
            .inspectorColumnWidth(min: 280, ideal: 400, max: 900, rememberedFor: item.id)
    }

    @ViewBuilder
    private func columnContent(_ shown: StageTab?) -> some View {
        if let shown {
            StageTabView(tab: shown, item: item, project: project)
                // Each tab's own view, so one tab's state doesn't carry into the next.
                .id(shown.id)
        } else {
            InspectorOverview(item: item, project: project)
        }
    }
}

/// Runs the project's default command, or picks another from its menu.
// Structurally constant control (always a Menu): swapping the root view
// type (Button <-> Menu) inside the ToolbarItem makes NSToolbar recreate
// the item, flashing the whole toolbar on workspace switches.
private struct RunCommandMenu: View {
    let project: Project

    var body: some View {
        let runnable = project.commands.filter(\.canRun)
        let defaultCommand = project.defaultCommand

        Menu {
            Picker("Default Command", selection: Binding(
                get: { defaultCommand?.id ?? runnable.first?.id },
                set: { newID in
                    if let command = project.commands.first(where: { $0.id == newID }) {
                        project.send(.setDefault, to: command)
                    }
                }
            )) {
                ForEach(runnable) { cmd in
                    Label(cmd.title, systemImage: "play.fill").tag(Optional(cmd.id))
                        .labelStyle(.titleOnly)
                }
            }
            .labelsHidden()
            .pickerStyle(.inline)
        } label: {
            Image(systemName: (defaultCommand?.isRunning ?? false) ? "stop.fill" : "play.fill")
                .contentTransition(.symbolEffect(.replace))
        } primaryAction: {
            if let defaultCommand {
                project.toggle(defaultCommand)
            }
        }
        .menuIndicator(runnable.count > 1 ? .visible : .hidden)
        .disabled(defaultCommand == nil)
    }
}
