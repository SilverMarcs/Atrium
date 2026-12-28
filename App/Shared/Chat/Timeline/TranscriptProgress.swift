import SwiftUI

/// The last row of a cached chat while the host checks for newer messages.
struct TranscriptProgress: View {
    var body: some View {
        ProgressView()
            .controlSize(.regular)
            .frame(width: 34, height: 34)
            .padding(.top, ChatMessageSpacing.standard)
            .frame(maxWidth: .infinity)
            .allowsHitTesting(false)
            .accessibilityLabel("Updating conversation")
    }
}

extension View {
    /// Delay inserting the row itself so a quick refresh never becomes a scroll target.
    func transcriptProgress(for refresh: TaskRef?, showing visible: Binding<TaskRef?>) -> some View {
        task(id: refresh) {
            visible.wrappedValue = nil
            guard let refresh else { return }
            try? await Task.sleep(for: .milliseconds(300))
            if !Task.isCancelled { visible.wrappedValue = refresh }
        }
    }
}
