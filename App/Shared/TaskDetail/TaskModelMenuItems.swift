import SwiftUI

/// Keep T3's model order within each backend. Some providers aggregate several catalogs.
struct TaskModelMenuItems: View {
    let provider: AgentProvider
    let selection: TaskModelSelection
    let models: [AgentModel]
    let selectedEffort: String?
    let perform: (TaskAction) -> Void

    private var currentModel: AgentModel? { models.model(running: selection.model) }

    private var families: [String] {
        var seen: Set<String> = []
        return models.map { $0.family ?? provider.name }.filter { seen.insert($0).inserted }
    }

    var body: some View {
        Group {
            if currentModel?.supportsFastMode == true {
                Toggle("Fast Mode", systemImage: "bolt", isOn: Binding(
                    get: { selection.isFastMode },
                    set: { perform(.setFastMode($0)) }
                ))
            }
            let groups = Dictionary(grouping: models) { $0.family ?? provider.name }
            ForEach(families, id: \.self) { family in
                Section(family) {
                    ForEach(groups[family] ?? []) { model in
                        option(for: model)
                    }
                }
            }
        }
        .disabled(!selection.canSelectModel)
    }

    @ViewBuilder
    private func option(for model: AgentModel) -> some View {
        let selected = model.id == currentModel?.id
        let label = TaskModelOptionLabel(title: model.name, isSelected: selected)
        if model.reasoningChoices.isEmpty {
            Button {
                if !selected { perform(.selectModel(id: model.id, reasoningEffort: nil)) }
            } label: {
                label
            }
        } else {
            Menu {
                Picker("Reasoning effort", selection: Binding(
                    get: { selected ? selection.reasoningEffort : nil },
                    set: { perform(.selectModel(id: model.id, reasoningEffort: $0)) }
                )) {
                    ForEach(model.reasoningChoices, id: \.id) { effort in
                        Text(effort.label)
                            .tag(Optional(effort.id))
                    }
                }
                .labelsHidden()
                .pickerStyle(.inline)
            } label: {
                #if os(macOS)
                // AppKit can omit the checkmark image on submenu rows.
                Text(selected ? "\(model.name) · \(selectedEffort ?? "Current")" : model.name)
                #else
                label
                #endif
            }
            .accessibilityAddTraits(selected ? .isSelected : [])
        }
    }
}
