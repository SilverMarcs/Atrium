import SwiftUI

struct NewChatAgentPicker: View {
    let host: HostClient
    let draft: TaskDraft

    var body: some View {
        let selected = host.info(of: draft.provider)
        if !host.availableProviders.isEmpty {
            Menu {
                Picker("Agent", selection: Binding(
                    get: { draft.provider },
                    set: { host.setProvider($0, ofDraft: draft.id) }
                ).animation()) {
                    ForEach(host.availableProviders) { provider in
                        Label {
                            Text(provider.name)
                        } icon: {
                            provider.image
                        }
                        .tag(provider.id)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } label: {
                NewChatPickerLabel(title: selected.name) {
                    selected.image
                        .resizable()
                        .scaledToFit()
                        .foregroundStyle(selected.iconColor)
                }
            }
            .disabled(host.availableProviders.count < 2)
            .accessibilityLabel("Agent")
            .accessibilityValue(selected.name)
        }
    }
}
