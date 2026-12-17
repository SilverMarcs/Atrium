import SwiftUI

/// Dictates into the composer through the selected chat’s host.
struct ComposerDictationButton: View {
    let composer: TaskComposer
    let host: HostClient
    var isInline = false
    /// The waveform's scale, which the iPhone composer enlarges to match
    /// the toolbar buttons it replaced.
    var symbolScale: Image.Scale = .small

    #if os(macOS)
    static let inlineWidth: CGFloat = 36
    #else
    /// A comfortable touch target beside the field's text.
    static let inlineWidth: CGFloat = 44
    #endif

    #if os(macOS)
    @State private var confirmRemote = false
    #endif

    private var state: ComposerDictationButtonState {
        ComposerDictationButtonState(isRecording: composer.dictation.isRecording,
                                    isBusy: composer.dictation.isBusy, isSending: composer.isSubmittingDictation)
    }
    private var color: Color { state == .recording ? .accentColor : .secondary }

    var body: some View {
        Button {
            #if os(macOS)
            if !host.isLocal && !composer.dictation.isRecording {
                confirmRemote = true
                return
            }
            #endif
            composer.toggleDictation(on: host)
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
        #if os(macOS)
        .confirmationDialog("Send this recording through the remote Mac to OpenAI?", isPresented: $confirmRemote) {
            Button("Record and Transcribe") { composer.toggleDictation(on: host) }
        }
        #endif
        .foregroundStyle(color)
        // Toolbar buttons take their color from the tint.
        .tint(color)
        .disabled(composer.dictation.isBusy || composer.isSubmittingDictation)
        .accessibilityLabel(state == .transcribing ? "Transcribing" : state == .recording ? "Finish Dictation" : "Dictate")
        .accessibilityValue(state == .transcribing ? "Processing" : state == .recording ? "Recording" : "Ready")
        .help(state == .recording ? "Finish dictation and transcribe" : "Dictate with OpenAI via this chat’s host")
    }
}

/// A waveform, or a spinner while the recording is transcribed.
private struct DictationSymbol: View {
    let state: ComposerDictationButtonState
    let scale: Image.Scale
    @ScaledMetric(relativeTo: .body) private var size = 20

    var body: some View {
        Group {
            if state == .transcribing {
                ProgressView()
                    .controlSize(.small)
            } else if state == .recording {
                Label("Finish Dictation", systemImage: "waveform")
                    .labelStyle(.iconOnly)
                    .imageScale(scale)
                    // The waveform ripples back and forth while it listens; a one-way
                    // sweep leaves every bar dim between passes.
                    .symbolEffect(.variableColor.iterative.dimInactiveLayers.reversing, options: .repeat(.continuous))
            } else {
                Label("Dictate", systemImage: "waveform")
                    .labelStyle(.iconOnly)
                    .imageScale(scale)
            }
        }
        .frame(width: size, height: size)
    }
}
