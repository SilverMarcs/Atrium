import SwiftUI

/// What happened between two texts of a reply, so they don't read as one, such
/// as what woke the agent again, or at its end, that it was stopped.
struct ReplyDivider: View {
    let blocks: [TranscriptBlock]

    var body: some View {
        // Other work can finish along with a pull request's update, which is the news.
        if let block = blocks.first(where: { $0.reporter?.isPullRequestUpdate == true }) ?? blocks.first {
            HStack(spacing: 10) {
                line
                Text(blocks.count > 1 ? "\(block.title) + \(blocks.count - 1) more" : block.title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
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
