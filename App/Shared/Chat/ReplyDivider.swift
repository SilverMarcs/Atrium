import SwiftUI

/// Pull request updates and context compactions separate parts of a reply.
struct ReplyDivider: View {
    let blocks: [TranscriptBlock]

    var body: some View {
        if let block = blocks.first, let title = title(for: block) {
            HStack(spacing: 10) {
                line
                Text(blocks.count > 1 ? "\(title) + \(blocks.count - 1) more" : title)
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

    private func title(for block: TranscriptBlock) -> String? {
        block.event == .compacted ? "Context compacted" : block.reporter?.event
    }

    private var line: some View {
        VStack { Divider() }
            .frame(minWidth: 16)
    }
}
