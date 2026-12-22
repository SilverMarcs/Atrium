import SwiftUI

struct DictationSettingsSection: View {
    /// Off on a page of its own, whose title already names it.
    var showsHeader = true
    @Environment(DictationSettings.self) private var settings
    @State private var key = ""

    var body: some View {
        Section {
            SecureField("OpenAI API key", text: $key)
                .textContentType(.password)
                #if os(iOS)
                .textInputAutocapitalization(.never)
                #endif
                .autocorrectionDisabled()
            Button("Save API Key") { settings.save(key) }
                .disabled(key.trimmingCharacters(in: .whitespacesAndNewlines) == settings.apiKey)
            if let error = settings.error {
                Text(error).foregroundStyle(.red)
            }
        } header: {
            if showsHeader { Text("Dictation") }
        } footer: {
            Text("Enables dictation in the composer using gpt-transcribe")
        }
        .onAppear { key = settings.apiKey }
        .onChange(of: settings.apiKey) { _, saved in key = saved }
    }
}
