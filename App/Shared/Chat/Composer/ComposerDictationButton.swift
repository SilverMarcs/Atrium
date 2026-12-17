import SwiftUI

/// Dictates into the composer using the selected T3 destination.
struct ComposerDictationButton: View {
    let dictation: ComposerDictation
    let host: HostClient
    var isSubmitting = false
    var isInline = false
    /// The waveform's scale, which the iPhone composer enlarges to match
    /// the toolbar buttons it replaced.
    var symbolScale: Image.Scale = .small
    let start: (HostClient, VoiceDestination) -> Void

    #if os(macOS)
    static let inlineWidth: CGFloat = 36
    #else
    /// A comfortable touch target beside the field's text.
    static let inlineWidth: CGFloat = 44
    #endif

    #if os(macOS)
    @Environment(AppModel.self) private var app
    @AppStorage(T3ClientPreferences.voiceKey) private var voice = "null"
    #endif

    private var state: ComposerDictationButtonState {
        ComposerDictationButtonState(isRecording: dictation.isRecording,
                                    isBusy: dictation.isBusy, isSending: isSubmitting)
    }
    private var color: Color { state == .recording ? .accentColor : .secondary }

    var body: some View {
        Button {
            if dictation.isRecording {
                dictation.finishAndTranscribe()
                return
            }
            #if os(macOS)
            guard let destination = T3ClientPreferences.destination(voice) else {
                dictation.error = "Choose a transcription destination in T3 Code → Settings → Voice."
                return
            }
            let local = destination.kind == .device || destination.environmentId == app.t3.environmentID
            guard let target = local ? app.localHost : app.hosts.host(destination.environmentId) else {
                dictation.error = "Connect to the selected transcription host or choose another in T3 Code → Settings → Voice."
                return
            }
            start(target, destination)
            #else
            guard let destination = host.voiceDestination else {
                dictation.error = "Choose a destination in Settings → Transcription from the task list title menu."
                return
            }
            start(host, destination)
            #endif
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
                    #if os(iOS)
                    .contentShape(Rectangle().inset(by: -12))
                    #endif
            }
        }
        .foregroundStyle(color)
        // Toolbar buttons take their color from the tint.
        .tint(color)
        .disabled(dictation.isBusy || isSubmitting)
        .accessibilityLabel(state == .transcribing ? "Transcribing" : state == .recording ? "Finish Dictation" : "Dictate")
        .accessibilityValue(state == .transcribing ? "Processing" : state == .recording ? "Recording" : "Ready")
        .help(state == .recording ? "Finish dictation and transcribe" : "Dictate")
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
