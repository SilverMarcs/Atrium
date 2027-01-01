import SwiftUI

/// The task's model picker, named for the model and effort it runs with: a
/// menu in the expanded composer or a task toolbar.
struct TaskModelMenu: View {
  let provider: AgentProvider
  let selection: TaskModelSelection
  let models: [AgentModel]
  let perform: (TaskAction) -> Void
  var isComposerRow = false
  /// In the inline composer: on Mac only the effort gauge, in place of the
  /// model's name, and on iPad a smaller gauge.
  var isCompact = false

  /// The effort gauge the composers show in place of the model's name.
  private var effortGauge: some View {
    Label {
      Text("Model")
    } icon: {
      Image(systemName: ComposerReasoningSymbol.name(for: selection.reasoningEffort))
        .symbolRenderingMode(.palette)
        .foregroundStyle(.blue, .secondary)
    }
    .labelStyle(.iconOnly)
    .contentTransition(.symbolEffect(.replace))
  }

  var body: some View {
    let name = selection.modelName(using: models) ?? "Model"
    let detail = selection.reasoningEffort.map(AgentModel.effortName) ?? ""

    Menu {
      TaskModelMenuItems(
        selection: selection, models: models, perform: perform
      )
    } label: {
      if isComposerRow {
        #if os(iOS)
        ComposerControlLabel {
          // Scaled as the microphone beside it is, so both change size with
          // the composer.
          effortGauge
            .scaleEffect(isCompact ? 18.0 / 22 : 1)
        }
        #else
        if isCompact {
          effortGauge
            .font(.title3)
            .frame(width: ComposerBarLayout.inlineMenuSize, height: ComposerBarLayout.inlineMenuSize)
            .contentShape(.circle)
        } else {
          ComposerMenuLabel {
            Text(name)
            if !detail.isEmpty {
              Text(detail)
                .foregroundStyle(.tertiary)
            }
          }
        }
        #endif
      } else {
        Label {
          Text([name, detail].filter { !$0.isEmpty }.joined(separator: " · "))
        } icon: {
          Image(provider.symbolName)
        }
      }
    }
    #if os(macOS)
    .labelStyle(.titleAndIcon)
    #endif
    .accessibilityLabel("Model")
    .accessibilityValue([name, detail].filter { !$0.isEmpty }.joined(separator: " · "))
  }
}
