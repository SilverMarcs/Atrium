import SwiftUI

/// Explains a failed recording. On the Mac a recording is tied to the
/// visible task; on iOS it carries on when its chat closes or the app leaves
/// the screen, and finishes when the chat is opened again.
struct ComposerDictationLifecycle: ViewModifier {
    let composer: TaskComposer
    @Environment(HostDirectory.self) private var hosts
    #if os(macOS)
    @Environment(\.scenePhase) private var scenePhase
    #endif

    func body(content: Content) -> some View {
        content
            #if os(macOS)
            .onChange(of: scenePhase) {
                if scenePhase == .background { composer.dictation.cancel(keepingAudio: true) }
            }
            .onDisappear { composer.dictation.cancel(keepingAudio: true) }
            #endif
            .alert(composer.dictation.canRetry ? "Couldn’t Transcribe" : "Couldn’t Dictate", isPresented: Binding(
                get: { composer.dictation.error != nil },
                set: { if !$0 { composer.dictation.error = nil } }
            )) {
                if composer.dictation.canRetry, let hostID = composer.dictation.hostID {
                    Button("Retry") { composer.toggleDictation(on: hostID, in: hosts.connections) }
                    Button("Cancel", role: .cancel) {}
                } else {
                    Button("OK") {}
                }
            } message: {
                if let error = composer.dictation.error {
                    Text(error)
                }
            }
    }
}

extension View {
    func composerDictationLifecycle(_ composer: TaskComposer) -> some View {
        modifier(ComposerDictationLifecycle(composer: composer))
    }
}
