import SwiftUI

struct AssistantStepsButton: View {
    let steps: [TranscriptBlock]
    var isActivity = false
    var toolStatus: AgentThreadStatus?
    let showSteps: () -> Void
    @AppStorage(InlineToolCallsToggle.key) private var inline = false
    #if os(iOS)
    @ScaledMetric(relativeTo: .body) private var chatFontSize = ChatFontSize.iOS
    #else
    @AppStorage(ChatFontSize.key) private var chatFontSize = ChatFontSize.default
    #endif
    @State private var appeared = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // Start at the standalone spinner's leading edge and reveal the counts behind it.
        let entering = toolStatus != nil && !appeared && !reduceMotion
        let progress = toolStatus.map {
            TaskChatStatusFooter(status: $0, toolCall: steps.last?.latestToolCall, entering: entering)
        }
        Button(action: showSteps) {
            HStack(spacing: entering ? 0 : 7) {
                if isActivity {
                    ActivityCountsLabel(steps: steps)
                        .font(.system(size: inline ? chatFontSize - 1 : chatFontSize).monospacedDigit())
                        .foregroundStyle(inline ? .secondary : .primary)
                        .fixedSize(horizontal: entering, vertical: true)
                        .animation(reduceMotion ? nil : .toolIcon) { content in
                            content.opacity(entering ? 0 : 1)
                        }
                        .frame(width: entering ? 0 : nil, alignment: .leading)
                } else {
                    HStack(spacing: 7) {
                        Image(systemName: "list.bullet")
                            .imageScale(inline ? .small : .medium)
                        Text(steps.count == 1 ? "1 step" : "\(steps.count) steps")
                            .font(.caption.monospacedDigit())
                    }
                    .foregroundStyle(inline ? .secondary : .primary)
                }
                if let progress {
                    progress.controlSize(.mini)
                        .padding(.leading, inline ? 3 : 0)
                } else {
                    Image(systemName: "chevron.right")
                        .imageScale(.small)
                        .foregroundStyle(.secondary)
                }
            }
            .font(isActivity ? .system(size: chatFontSize).monospacedDigit() : .body)
            .padding(.horizontal, inline ? 0 : (entering ? 3 : 11))
            .padding(.vertical, inline ? 2 : 6)
            .background(.background.secondary.opacity(inline || entering ? 0 : 1), in: .rect(cornerRadius: 16))
            // Keep the full tap area even with tighter inline spacing.
            .contentShape(.rect.inset(by: inline ? -4 : 0))
            .clipped()
            .animation(reduceMotion || progress == nil ? nil : .snappy(duration: 0.3), value: progress?.activity)
            .animation(reduceMotion ? nil : .snappy(duration: 0.32), value: entering)
        }
        .buttonStyle(.plain)
        .onAppear { appeared = true }
        .accessibilityHint("Show steps")
    }
}

private extension Animation {
    static var toolIcon: Animation { .easeOut(duration: 0.16).delay(0.11) }
}

struct ActivityCountsLabel: View {
    let steps: [TranscriptBlock]
    #if os(macOS)
    private let iconSize: CGFloat = 12
    #else
    @ScaledMetric(relativeTo: .subheadline) private var iconSize = 15
    #endif
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let counts = steps.activityCounts
        // Keep existing symbols in place when a new category joins the run.
        ActivityCountsLayout {
            ForEach(counts, id: \.symbol) { item in
                HStack(spacing: 4) {
                    Image(systemName: item.symbol)
                        .resizable()
                        .scaledToFit()
                        .frame(width: iconSize, height: iconSize)
                    Text(item.count, format: .number)
                        .contentTransition(.numericText())
                        .animation(reduceMotion ? nil : .snappy, value: item.count)
                }
                .fixedSize()
                .transition(.opacity.combined(with: .scale(scale: 0.85)))
            }
        }
        .animation(reduceMotion ? nil : .toolIcon, value: counts.count)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(counts.map { "\($0.label), \($0.count)" }.joined(separator: ", "))
    }
}

/// Wrap whole icon/count pairs in long runs and at large text sizes.
private struct ActivityCountsLayout: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(subviews, width: proposal.width ?? .infinity)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        _ = arrange(subviews, width: bounds.width, origin: bounds.origin)
    }

    private func arrange(_ subviews: Subviews, width: CGFloat, origin: CGPoint? = nil) -> CGSize {
        var size = CGSize.zero
        var x: CGFloat = 0
        var y: CGFloat = 0
        for view in subviews {
            let item = view.sizeThatFits(.unspecified)
            if x > 0, x + item.width > width {
                x = 0
                y = size.height + 4
            }
            if let origin {
                view.place(at: CGPoint(x: origin.x + x, y: origin.y + y), anchor: .topLeading, proposal: .unspecified)
            }
            size.width = max(size.width, x + item.width)
            size.height = max(size.height, y + item.height)
            x += item.width + 7
        }
        return size
    }
}
