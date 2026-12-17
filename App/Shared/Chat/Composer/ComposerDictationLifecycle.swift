import SwiftUI

/// Explains a failed recording. On the Mac a recording is tied to the
/// visible task; on iOS it carries on when its chat closes or the app leaves
/// the screen, and finishes when the chat is opened again.
struct ComposerDictationLifecycle: ViewModifier {
    let dictation: ComposerDictation
    #if os(macOS)
    @AppStorage(T3ClientPreferences.voiceKey) private var voice = "null"
    @Environment(\.scenePhase) private var scenePhase
    #endif

    func body(content: Content) -> some View {
        content
            #if os(macOS)
            .onChange(of: voice) { dictation.cancel() }
            .onChange(of: scenePhase) {
                if scenePhase == .background { dictation.cancel() }
            }
            .onDisappear { dictation.cancel() }
            #endif
            .alert("Couldn’t Dictate", isPresented: Binding(
                get: { dictation.error != nil },
                set: { if !$0 { dictation.error = nil } }
            )) {
                Button("OK") { dictation.error = nil }
            } message: {
                Text(dictation.error ?? "")
            }
    }
}

extension View {
    func composerDictationLifecycle(_ composer: TaskComposer) -> some View {
        modifier(ComposerDictationLifecycle(dictation: composer.dictation))
    }
}
