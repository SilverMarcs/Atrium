import SwiftUI

/// Explains a failed recording. On the Mac a recording is tied to the
/// visible task; on iOS it carries on when its chat closes or the app leaves
/// the screen, and finishes when the chat is opened again.
struct ComposerDictationLifecycle: ViewModifier {
    let composer: TaskComposer
    #if os(macOS)
    @AppStorage(T3ClientPreferences.voiceKey) private var voice = "null"
    @Environment(\.scenePhase) private var scenePhase
    #else
    @AppStorage(DictationSettingsSection.enabledKey) private var dictationEnabled = false
    #endif

    func body(content: Content) -> some View {
        content
            #if os(iOS)
            .onChange(of: dictationEnabled) {
                if !dictationEnabled { composer.dictation.cancel() }
            }
            #else
            .onChange(of: voice) { composer.dictation.cancel() }
            .onChange(of: scenePhase) {
                if scenePhase == .background { composer.dictation.cancel() }
            }
            .onDisappear { composer.dictation.cancel() }
            #endif
            .alert("Couldn’t Dictate", isPresented: Binding(
                get: { composer.dictation.error != nil },
                set: { if !$0 { composer.dictation.error = nil } }
            )) {
                Button("OK") { composer.dictation.error = nil }
            } message: {
                Text(composer.dictation.error ?? "")
            }
    }
}

extension View {
    func composerDictationLifecycle(_ composer: TaskComposer) -> some View {
        modifier(ComposerDictationLifecycle(composer: composer))
    }
}
