import SwiftUI

struct TaskPermissionMenu: View {
    let selection: TaskPermissionSelection
    let perform: (TaskAction) -> Void

    var body: some View {
        let title = selection.mode?.title ?? "Permissions"
        let symbol = selection.mode?.symbolName ?? "shield"

        Menu {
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
        }
        .menuIndicator(.hidden)
        .disabled(!selection.canSelect)
        .help(title)
        .accessibilityLabel("Permissions")
        .accessibilityValue(title)
    }

    private func choose(_ mode: PermissionMode) {
        guard mode != selection.mode else { return }
        perform(.setPermissionMode(mode))
    }
}
