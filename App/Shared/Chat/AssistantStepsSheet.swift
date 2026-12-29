import SwiftUI

/// The progress notes folded above a reply, in transcript order.
struct AssistantStepsSheet: View {
    let steps: [TranscriptBlock]
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List(steps) { step in
                if let text = step.text {
                    MarkdownText(text: text)
                        #if os(iOS)
                        .listRowSeparator(.hidden, edges: .top)
                        .listRowSeparator(.visible, edges: .bottom)
                        #endif
                }
            }
            .listStyle(.inset)
            .navigationTitle("Steps")
            #if os(iOS)
            .toolbarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .close) {
                    Button(role: .close) { dismiss() }
                }
            }
        }
        #if os(macOS)
        .frame(width: 480, height: 480)
        #else
        .presentationDetents([.medium, .large])
        #endif
    }
}
