import SwiftDictationUI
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

extension View {
    func composerDictationLifecycle(_ composer: TaskComposer) -> some View {
        modifier(ComposerDictationLifecycle(composer: composer))
    }
}
