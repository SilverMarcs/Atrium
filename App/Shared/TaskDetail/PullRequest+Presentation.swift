import DeveloperToolsSupport
import SwiftUI

extension PullRequest {
    var icon: ImageResource {
        switch state {
        case .open: .gitPullRequest
        case .draft: .gitPullRequestDraft
        case .merged: .gitMerge
        case .closed: .gitPullRequestClosed
        }
    }

    /// GitHub's color for its state, on its icon in the sidebar and toolbar.
    var tint: Color {
        switch state {
        case .open: .green
        case .draft: .secondary
        case .merged: .purple
        case .closed: .red
        }
    }

    /// Whether it's still in progress, as a draft or open for review.
    var isOpen: Bool { state == .open || state == .draft }

    var stateName: String {
        switch state {
        case .open: "Open"
        case .draft: "Draft"
        case .merged: "Merged"
        case .closed: "Closed"
        }
    }

    /// The state, checks and review, for menu subtitles and tooltips.
    var detail: String {
        var parts = [stateName]
        if isOpen {
            switch checks {
            case .passing: parts.append("Checks passed")
            case .failing: parts.append("Checks failing")
            case .pending: parts.append("Checks pending")
            case nil: parts.append("No checks reported")
            }
            switch review {
            case .approved: parts.append("Approved")
            case .changesRequested: parts.append("Changes requested")
            case .reviewRequired: parts.append("Review required")
            case nil: break
            }
            if isWatched == true { parts.append("Agent watching") }
        }
        return parts.joined(separator: " · ")
    }

    /// The number as "#1657". Interpolating the number into a localized
    /// string key would group it as "#1,657".
    var numberText: String { "#\(number)" }

    /// The repository's name without its owner.
    var repositoryName: String { repository.split(separator: "/").last.map(String.init) ?? repository }

    /// How much it needs the user, so a task shows its most pressing one.
    fileprivate var urgency: Int {
        switch (state, checks) {
        case (.open, .failing), (.draft, .failing): 4
        case (.open, _): 3
        case (.draft, _): 2
        case (.merged, _): 1
        case (.closed, _): 0
        }
    }
}

extension [PullRequest] {
    /// The one a task's toolbar and row stand for: failing checks first, then open work.
    var mostPressing: PullRequest? { self.max { $0.urgency < $1.urgency } }
}

/// The state of a task's most pressing pull request, for its sidebar row.
struct PullRequestIndicator: View {
    let pullRequests: [PullRequest]
    #if os(iOS)
    @ScaledMetric(relativeTo: .subheadline) private var iconSize: CGFloat = 14
    #else
    @ScaledMetric(relativeTo: .subheadline) private var iconSize: CGFloat = 11
    #endif

    var body: some View {
        if let pullRequest = pullRequests.mostPressing {
            Image(pullRequest.icon)
                .resizable()
                .scaledToFit()
                .frame(width: iconSize, height: iconSize)
                .foregroundStyle(pullRequest.tint)
                .accessibilityLabel("\(pullRequest.numberText) \(pullRequest.detail)")
                .help("\(pullRequest.numberText) \(pullRequest.detail)")
        }
    }
}
