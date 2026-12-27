import SwiftUI

/// Dictates into the composer, shown once an OpenAI key is saved in
/// Settings: inside the prompt field when inline, or as a toolbar button.
struct ComposerDictationButton: View {
    let composer: TaskComposer
    var isInline = false
    /// The waveform's scale, which the iPhone composer enlarges to match
    /// the toolbar buttons it replaced.
    var symbolScale: Image.Scale = .small
    @Environment(DictationSettings.self) private var settings

    #if os(macOS)
    static let inlineWidth: CGFloat = 36
    #else
    /// A comfortable touch target beside the field's text.
    static let inlineWidth: CGFloat = 44
    #endif

    private var state: ComposerDictationButtonState {
        ComposerDictationButtonState(isRecording: composer.dictation.isRecording,
                                    isBusy: composer.dictation.isBusy, isSending: composer.isSubmittingDictation,
                                    canRetry: composer.dictation.canRetry)
    }
    private var color: Color {
        switch state {
        case .recording: .accentColor
        case .retry: .orange
        default: .secondary
        }
    }

    var body: some View {
        if settings.isEnabled {
            Button {
                composer.toggleDictation(using: settings)
            } label: {
                if isInline {
                    // The field's own line height, so this control can't make a
                    // one-line composer taller, including while busy.
                    Text("M")
                        .hidden()
                        .accessibilityHidden(true)
                        .overlay { DictationSymbol(state: state, scale: symbolScale) }
                        .frame(width: Self.inlineWidth)
                        .padding(.vertical, 8)
                        .contentShape(.rect)
                } else {
                    DictationSymbol(state: state, scale: symbolScale)
                }
            }
            .foregroundStyle(color)
            // Toolbar buttons take their color from the tint.
            .tint(color)
            .disabled(composer.dictation.isBusy || composer.isSubmittingDictation)
            .accessibilityLabel(state.label)
            .accessibilityValue(state.value)
            .help(state == .recording ? "Finish dictation and transcribe" : state.label)
            .contextMenu {
                if state == .retry {
                    Button("Discard Recording", systemImage: "trash", role: .destructive) {
                        composer.dictation.cancel()
                    }
                }
            }
        }
    }
}

/// Shows retry in the waveform’s place if transcription fails.
private struct DictationSymbol: View {
    let state: ComposerDictationButtonState
    let scale: Image.Scale
    @ScaledMetric(relativeTo: .body) private var size = 20

    var body: some View {
        Group {
            if state == .transcribing {
                ProgressView()
                    #if os(iOS)
                    .controlSize(.regular)
                    #else
                    .controlSize(.small)
                    #endif
            } else if state == .recording {
                Label("Finish Dictation", systemImage: "waveform")
                    .labelStyle(.iconOnly)
                    .imageScale(scale)
                    // The waveform ripples back and forth while it listens; a one-way
                    // sweep leaves every bar dim between passes.
                    .symbolEffect(.variableColor.iterative.dimInactiveLayers.reversing, options: .repeat(.continuous))
            } else {
                Label(state.label, systemImage: state == .retry ? "arrow.clockwise" : "waveform")
                    .labelStyle(.iconOnly)
                    .imageScale(scale)
            }
        }
        .frame(width: size, height: size)
    }
}
