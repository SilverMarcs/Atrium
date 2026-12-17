import SwiftUI

/// The title and status share the first line, with project, host, and provider below.
struct TaskRowContent<ProjectIcon: View>: View {
    let title: String
    var snippet: String?
    let projectName: String
    var hostName: String? = nil
    /// The symbol of the host it's on, shown with or instead of its name.
    let hostSymbol: String
    let hostLabel: TaskRowHostLabel
    let provider: AgentProvider
    let status: AgentThreadStatus
    /// The request it's waiting on, which picks its status symbol.
    var waitingOn: AgentInteraction? = nil
    let hasUnreadResult: Bool
    let isSettled: Bool
    let snoozedUntil: Date?
    var pullRequests: [PullRequest] = []
    var isDictating = false
    @ViewBuilder let projectIcon: ProjectIcon

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(title)
                    .lineLimit(1)

                Spacer()

                if isDictating {
                    DictatingIndicator()
                }

                TaskStatusIndicator(status: status, hasUnreadResult: hasUnreadResult, isSettled: isSettled, waitingOn: waitingOn)
                    .controlSize(.mini)
                    .font(.caption2)
            }
            if let snippet, !snippet.isEmpty {
                Text(verbatim: snippet)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            HStack(spacing: 5) {
                projectIcon
                Text(projectName)
                    .lineLimit(1)
                if let hostName {
                    Label(hostName, systemImage: hostSymbol)
                        .labelStyle(hostLabel)
                        .lineLimit(1)
                        .foregroundStyle(.tertiary)
                        .help(hostName)
                }

                Spacer(minLength: 0)

                if let snoozedUntil {
                    Text(snoozedUntil, format: .dateTime.weekday().hour().minute())
                        .lineLimit(1)
                        .help("Snoozed until \(snoozedUntil.formatted(date: .abbreviated, time: .shortened))")
                }

                PullRequestIndicator(pullRequests: pullRequests)

                ProviderIcon(provider: provider, isLive: status.isLive)
                    .help(provider.name)
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
        .padding(.horizontal, 1)
    }
}

/// The composer's recording waveform, for a chat that's recording while closed.
private struct DictatingIndicator: View {
    var body: some View {
        Label("Dictating", systemImage: "waveform")
            .labelStyle(.iconOnly)
            .font(.caption)
            .foregroundStyle(.tint)
            .symbolEffect(.variableColor.iterative.dimInactiveLayers.reversing, options: .repeat(.continuous))
            .help("Dictating")
    }
}
