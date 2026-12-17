import SwiftUI

/// What happened between two texts of a reply, so they don't read as one, such
/// as what woke the agent again, or at its end, that it was stopped.
struct ReplyPill: View {
    let blocks: [TranscriptBlock]

    var body: some View {
        // Other work can finish along with a pull request's update, which is the news.
        if let block = blocks.first(where: { $0.reporter?.isPullRequestUpdate == true }) ?? blocks.first {
            HStack(spacing: 10) {
                line
                HStack(spacing: 6) {
                    Image(systemName: block.symbolName)
                        .imageScale(.small)
                    Text(blocks.count > 1 ? "\(block.title) + \(blocks.count - 1) more" : block.title)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(.background.secondary, in: .capsule)
                .layoutPriority(1)
                line
            }
            .padding(.vertical, 6)
            .accessibilityElement(children: .combine)
        }
    }

    private var line: some View {
        VStack { Divider() }
            .frame(minWidth: 16)
    }
}
