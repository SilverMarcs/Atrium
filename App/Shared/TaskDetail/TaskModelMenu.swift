import SwiftUI

/// A compact effort gauge or the full model and effort in the expanded Mac composer.
struct TaskModelMenu: View {
    let provider: AgentProvider
    let selection: TaskModelSelection
    let models: [AgentModel]
    let perform: (TaskAction) -> Void
    var isCompact = false

    var body: some View {
        let name = selection.modelName(using: models) ?? "Model"
        let model = models.model(running: selection.model)
        let detail = selection.reasoningEffort.map { id in model?.reasoningChoices.first { $0.id == id }?.label ?? id }

        Menu {
            TaskModelMenuItems(provider: provider, selection: selection, models: models,
                               selectedEffort: detail, perform: perform)
        } label: {
            #if os(iOS)
            ComposerControlLabel { gauge }
            #else
            if isCompact {
                gauge
                    .font(.title3)
                    .frame(width: ComposerBarLayout.inlineMenuSize, height: ComposerBarLayout.inlineMenuSize)
                    .contentShape(.circle)
            } else {
                ComposerMenuLabel {
                    Text(name).lineLimit(1)
                    if let detail { Text(detail).foregroundStyle(.tertiary) }
                }
            }
            #endif
        }
        .accessibilityLabel("Model")
        .accessibilityValue([provider.name, name, detail].compactMap { $0 }.joined(separator: " · "))
    }

    private var gauge: some View {
        Image(systemName: ComposerReasoningSymbol.name(for: selection.reasoningEffort))
            .symbolRenderingMode(.palette)
            .foregroundStyle(.blue, .secondary)
            .contentTransition(.symbolEffect(.replace))
    }
}
