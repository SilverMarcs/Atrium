import SwiftUI

/// What woke the agent again, between its earlier answer and what it wrote
/// after, so the two don't read as one text.
struct ReplyWakePill: View {
    let wake: [TranscriptBlock]

    var body: some View {
        // Other work can finish along with a pull request's update, which is the news.
        if let report = wake.first(where: { $0.reporter?.isPullRequestUpdate == true }) ?? wake.first {
            HStack(spacing: 10) {
                line
                HStack(spacing: 6) {
                    Image(systemName: report.symbolName)
                        .imageScale(.small)
                    Text(wake.count > 1 ? "\(report.stepTitle) + \(wake.count - 1) more" : report.stepTitle)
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
