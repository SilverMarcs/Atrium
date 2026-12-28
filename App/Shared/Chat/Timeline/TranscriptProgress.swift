import SwiftUI

/// A cached chat stays readable while its latest messages and posters arrive.
struct TranscriptProgress: View {
    let item: HostTask
    @State private var visible = false

    var body: some View {
        let refreshing = item.host.isRefreshingTranscript(in: item.task.id)
        let loading = refreshing || (item.host.loadingPosters[item.task.id] ?? 0) > 0
        ZStack {
            if visible {
                ProgressView()
                    .controlSize(.small)
                    .frame(width: 34, height: 34)
                    .glassEffect(.regular, in: .circle)
                    .accessibilityLabel(refreshing ? "Updating conversation" : "Loading video preview")
            }
        }
        .padding(.bottom, 8)
        .allowsHitTesting(false)
        .animation(.easeInOut(duration: 0.15), value: visible)
        .task(id: loading) {
            guard loading != visible else { return }
            // Skip quick loads and bridge the handoff to the poster request.
            try? await Task.sleep(for: .milliseconds(loading ? 300 : 120))
            if !Task.isCancelled { visible = loading }
        }
    }
}
