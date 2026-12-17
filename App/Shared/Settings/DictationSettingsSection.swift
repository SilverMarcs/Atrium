import SwiftUI

struct DictationSettingsSection: View {
    static let enabledKey = "dictation.openAIEnabled"
    @AppStorage(enabledKey) private var enabled = false

    var body: some View {
        Section {
            Toggle("Dictate with OpenAI", isOn: $enabled)
                .onChange(of: enabled) {
                    // On iOS the recording can outlive its chat view.
                    if !enabled { DictationMicrophone.shared.owner?.cancel() }
                }
        } header: {
            Text("Dictation")
        } footer: {
            Text("Recordings go to the chat’s host Mac, which sends them to OpenAI. Add your OpenAI API key in T3 Code → Settings → Voice on that Mac.")
        }
    }
}
