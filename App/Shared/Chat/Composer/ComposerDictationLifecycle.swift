import SwiftUI

/// Explains a failed recording. On the Mac a recording is tied to the
/// visible task, unless a sent prompt waits for it; on iOS it carries on when its chat closes or the app leaves
/// the screen, and finishes when the chat is opened again.
struct ComposerDictationLifecycle: ViewModifier {
    let composer: TaskComposer
    @Environment(DictationSettings.self) private var settings
    #if os(macOS)
    @Environment(\.scenePhase) private var scenePhase
    #endif

    func body(content: Content) -> some View {
        content
            .onChange(of: settings.isEnabled, initial: true) {
                guard !settings.isEnabled else { return }
                composer.dictation.cancel()
                // Including a recording for a chat that isn't open.
                DictationMicrophone.shared.owner?.cancel()
            }
            #if os(macOS)
            .onChange(of: scenePhase) {
                if scenePhase == .background { stopUnsentRecording() }
            }
            .onDisappear { stopUnsentRecording() }
            #endif
            .dictationErrorAlert(composer.dictation) { composer.toggleDictation(using: settings) }
    }

    #if os(macOS)
    private func stopUnsentRecording() {
        guard !composer.isSubmittingDictation else { return }
        composer.dictation.cancel(keepingAudio: true)
    }
    #endif
}

/// Explains a failed recording, and offers to try a kept one again.
struct DictationErrorAlert: ViewModifier {
    let dictation: ComposerDictation
    let retry: () -> Void

    func body(content: Content) -> some View {
        content
            .alert(dictation.canRetry ? "Couldn’t Transcribe" : "Couldn’t Dictate", isPresented: Binding(
                get: { dictation.error != nil },
                set: { if !$0 { dictation.error = nil } }
            )) {
                if dictation.canRetry {
                    Button("Retry", action: retry)
                    Button("Cancel", role: .cancel) {}
                } else {
                    Button("OK") {}
                }
            } message: {
                if !dictation.canRetry, let error = dictation.error {
                    Text(error)
                }
            }
    }
}

extension View {
    func dictationErrorAlert(_ dictation: ComposerDictation, retry: @escaping () -> Void) -> some View {
        modifier(DictationErrorAlert(dictation: dictation, retry: retry))
    }

    func composerDictationLifecycle(_ composer: TaskComposer) -> some View {
        modifier(ComposerDictationLifecycle(composer: composer))
    }
}
