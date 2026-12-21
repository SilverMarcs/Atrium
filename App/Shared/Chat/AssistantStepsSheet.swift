import SwiftUI

/// Every step behind a reply, in order: each run of tool calls as its count,
/// progress notes, and each agent or background job that reported back.
struct AssistantStepsSheet: View {
    let steps: [TranscriptBlock]
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List(steps) { step in
                AssistantStepRow(step: step)
                    .lineLimit(step.toolCount > 0 ? 2 : nil)
                    .listRowSeparator(.hidden, edges: .top)
                    .listRowSeparator(.visible, edges: .bottom)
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
