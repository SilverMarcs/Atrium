import SwiftUI

/// The selected run or the finished reply, in transcript order.
struct AssistantStepsSheet: View {
    let steps: [TranscriptBlock]
    var isActivity = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                // A live chip already selects one run.
                if isActivity { details(steps) } else { overview }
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

    private var overview: some View {
        List(AssistantReply.rows(in: steps)) { row in
            overviewRow(row)
                #if os(iOS)
                .listRowSeparator(.hidden, edges: .top)
                .listRowSeparator(.visible, edges: .bottom)
                #endif
        }
        .listStyle(.inset)
    }

    @ViewBuilder
    private func overviewRow(_ row: AssistantReply.Row) -> some View {
        if let text = row.text {
            MarkdownText(text: text)
        } else {
            NavigationLink {
                details(row.blocks)
                    .navigationTitle("Details")
                    #if os(iOS)
                    .toolbarTitleDisplayMode(.inline)
                    #endif
            } label: {
                HStack(spacing: 12) {
                    ActivityCountsLabel(steps: row.blocks)
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .layoutPriority(1)
                    if let latest = row.blocks.last {
                        Text.toolLabel(latest, compact: true)
                            #if os(macOS)
                            .font(.subheadline)
                            #endif
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
            }
        }
    }

    private func details(_ blocks: [TranscriptBlock]) -> some View {
        List(blocks) { step in
            AssistantStepRow(step: step)
                .listRowSeparator(.hidden, edges: .top)
                .listRowSeparator(.visible, edges: .bottom)
        }
        .listStyle(.inset)
    }
}
