import SwiftUI

/// The progress notes folded above a reply, in transcript order.
struct AssistantStepsSheet: View {
    let steps: [TranscriptBlock]
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                // One document, as in the reply, so text selects across notes.
                MarkdownText(text: steps.compactMap(\.text).joined(separator: "\n\n"))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .scenePadding()
            }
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
