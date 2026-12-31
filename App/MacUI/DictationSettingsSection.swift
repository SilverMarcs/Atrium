import SwiftUI

/// Shared by the Mac app and the standalone host's settings window.
struct DictationSettingsSection: View {
    let state: HostDictationState?
    let connected: Bool
    let request: (HostRequest) async throws -> HostReply
    @State private var error: String?

    var body: some View {
        Section("Dictation") {
            LabeledContent("TinyASR · English") {
                if !connected {
                    Text("Host offline")
                } else {
                    switch state {
                    case .ready:
                        Button("Remove Model", role: .destructive) { setEnabled(false) }
                    case .notInstalled:
                        Button("Download Model (35 MB)") { setEnabled(true) }
                    case .downloading, .removing:
                        HStack {
                            ProgressView().controlSize(.small)
                            Text(state == .downloading ? "Downloading…" : "Removing…")
                        }
                    case nil:
                        Text("Update Diffs Host to enable dictation.")
                    }
                }
            }
            if let error { Text(error).foregroundStyle(.red) }
        }
    }

    private func setEnabled(_ enabled: Bool) {
        error = nil
        Task {
            do {
                if case .failed(let message) = try await request(.setDictationEnabled(enabled)) {
                    error = message
                }
            } catch { self.error = error.localizedDescription }
        }
    }
}
