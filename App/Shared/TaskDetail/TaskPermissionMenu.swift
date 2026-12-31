import SwiftUI

/// The task's permission mode in the composer or a task toolbar.
/// A mode the chat switches to only by restarting asks first, with an alert
/// its owner shows through `restartMode`, as a menu inside another menu can't.
struct TaskPermissionMenu: View {
    let selection: TaskPermissionSelection
    @Binding var restartMode: PermissionMode?
    let perform: (TaskAction) -> Void
    var isComposerRow = false

    var body: some View {
        let current = selection.mode?.title ?? "Permissions"
        let pendingTitle = selection.pendingMode.map { mode in
            mode == .fullAccess && !selection.needingRestart.contains(mode)
                ? "Switching to \(mode.title)" : "\(mode.title) after this turn"
        }
        let title = pendingTitle.map { "\(current), \($0)" } ?? current
        let symbol = selection.pendingMode == nil ? selection.mode?.symbolName ?? "shield" : "clock"

        Menu {
            if let pendingTitle {
                Text(pendingTitle)
                if let current = selection.mode {
                    Button("Cancel Change") { perform(.setPermissionMode(current)) }
                }
            }
            Picker("Permissions", selection: Binding(get: { selection.mode }, set: { $0.map(choose) })) {
                ForEach(PermissionMode.allCases, id: \.self) { mode in
                    Label(mode.title, systemImage: mode.symbolName)
                        .tag(Optional(mode))
                        .disabled(!selection.available.contains(mode))
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            if isComposerRow {
                #if os(iOS)
                ComposerControlLabel(isWarning: selection.mode == .fullAccess) {
                    Label(title, systemImage: symbol)
                        .labelStyle(.iconOnly)
                }
                #else
                Label(title, systemImage: symbol)
                    .labelStyle(.iconOnly)
                    .font(.title2)
                    .foregroundStyle(selection.mode == .fullAccess ? .orange : .secondary)
                    .frame(width: ComposerBarLayout.menuControlSize, height: ComposerBarLayout.menuControlSize)
                    .contentShape(.circle)
                #endif
            } else {
                Label(title, systemImage: symbol)
            }
        }
        .menuIndicator(isComposerRow ? .hidden : .automatic)
        .disabled(!selection.canSelect)
        .help(title)
        .accessibilityLabel("Permissions")
        .accessibilityValue(title)
    }

    private func choose(_ mode: PermissionMode) {
        guard mode != selection.mode, mode != selection.pendingMode else { return }
        if selection.needingRestart.contains(mode) { restartMode = mode }
        else { perform(.setPermissionMode(mode)) }
    }
}

extension View {
    /// Asks whether to restart a chat for a mode it can't switch to otherwise.
    func permissionRestartAlert(_ mode: Binding<PermissionMode?>, provider: AgentProvider, perform: @escaping (TaskAction) -> Void) -> some View {
        alert(
            "Restart Chat?",
            isPresented: Binding(get: { mode.wrappedValue != nil }, set: { if !$0 { mode.wrappedValue = nil } }),
            presenting: mode.wrappedValue
        ) { mode in
            Button("Restart") { perform(.setPermissionMode(mode)) }
            Button("Cancel", role: .cancel) {}
        } message: { mode in
            Text("\(provider.name) started this chat without \(mode.title). It restarts to switch, once any running turn ends, and the conversation carries on.")
        }
    }
}
