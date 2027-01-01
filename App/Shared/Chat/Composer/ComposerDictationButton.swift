import SwiftDictationUI
import SwiftUI

/// Dictates into the composer once an OpenAI key is saved in Settings.
struct ComposerDictationButton: View {
    let composer: TaskComposer
    let isExpanded: Bool
    @Environment(DictationSettings.self) private var settings

    static let inlineWidth = DictationButtonMetrics.width

    // Changing the symbol's font or image scale gives it a separate animation
    // during keyboard movement. Scale the same glyph with the composer instead.
    #if os(macOS)
    private static let expandedScale: CGFloat = 1
    #else
    /// A touch under full size, so the microphone sits level with the
    /// expanded row's other controls.
    private static let expandedScale: CGFloat = 0.95
    #endif

    var body: some View {
        let state = DictationButtonState(dictation: composer.dictation, isSending: composer.isSubmittingDictation)
        Button {
            composer.toggleDictation(using: settings)
        } label: {
            // Use the field's line height so the spinner can't make a one-line composer taller.
            Text("M")
                .hidden()
                .accessibilityHidden(true)
                .overlay {
                    DictationSymbol(state: state, scale: isExpanded ? Self.expandedScale : DictationButtonMetrics.inlineScale)
                }
                .frame(width: Self.inlineWidth)
                .padding(.vertical, 8)
                .contentShape(.rect)
        }
        .dictationControl(state) { composer.dictation.cancel() }
    }
}
