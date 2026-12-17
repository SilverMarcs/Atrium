import SwiftUI

struct NewChatAgentPicker: View {
    let host: HostClient
    let draft: TaskDraft

    var body: some View {
        let available = host.availableProviders(in: draft.workspaceID)
        let provider = draft.providerOverride ?? host.displayedTask(draft.id)?.provider
        let selected = available.first { $0.id == provider?.id }
        Menu {
            Picker("Provider", selection: Binding(
                get: { selected?.id },
                set: { id in
                    if let choice = available.first(where: { $0.id == id }) {
                        host.setProvider(choice, ofDraft: draft.id)
                    }
                }
            ).animation()) {
                if selected == nil {
                    Text("Unavailable").tag(String?.none).disabled(true)
                }
                ForEach(available) { choice in
                    Label {
                        Text(choice.name)
                        if available.contains(where: { $0.name == choice.name && $0.id != choice.id }) {
                            Text(choice.id)
                        }
                    } icon: {
                        choice.icon
                    }
                    .tag(Optional(choice.id))
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            NewChatPickerLabel(title: selected?.name ?? provider?.name ?? "Choose Provider") {
                if let selected {
                    selected.icon.resizable().scaledToFit().foregroundStyle(selected.color)
                } else {
                    Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
                }
            }
        }
        .disabled(available.isEmpty || (selected != nil && available.count == 1))
        .accessibilityLabel("Provider")
        .accessibilityValue(selected?.name ?? "Unavailable")
    }
}
