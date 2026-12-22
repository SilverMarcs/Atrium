import SwiftUI

/// What the inspector can open for a chat, as tiles in sections: the
/// project's tools, the chat's pull requests, its own tools and its
/// subagents, each with how it stands. Each opens as a tab.
struct InspectorOverview: View {
    let item: HostTask
    let project: Project?
    @Environment(AppModel.self) private var app

    var body: some View {
        let kinds = app.newTabKinds
        let pullRequests = item.task.pullRequests
        let subagents = item.subagents
        let tools = NewTabKind.tools.filter(kinds.contains)
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if project != nil {
                    section("Project") {
                        ForEach(NewTabKind.project) { tile($0) }
                    }
                }
                if !pullRequests.isEmpty {
                    let showsRepository = Set(pullRequests.map(\.repository)).count > 1
                    section("Pull Requests") {
                        ForEach(pullRequests) { pullRequest in
                            OverviewTile(title: "\(pullRequest.numberText) \(pullRequest.title)",
                                         status: Text(pullRequest.overviewStatus(showingRepository: showsRepository))) {
                                Image(pullRequest.icon).overviewIcon(pullRequest.tint == .secondary ? .gray : pullRequest.tint)
                            } action: {
                                app.openPullRequest(pullRequest, of: item)
                            }
                        }
                    }
                }
                if !tools.isEmpty || !subagents.isEmpty {
                    section("Tools") {
                        ForEach(tools) { tile($0) }
                        if !subagents.isEmpty { subagentsTile(subagents) }
                    }
                }
            }
            .padding(12)
        }
    }

    private func subagentsTile(_ subagents: [WireTask]) -> some View {
        let running = subagents.count { $0.status == .processing }
        return OverviewTile(title: "Subagents", status: subagentStatus(subagents, running: running)) {
            Image(systemName: Subagents.systemImage).overviewIcon(Color(red: 218/255, green: 98/255, blue: 80/255))
                .overlay(alignment: .bottomTrailing) {
                    if running > 0 {
                        Image(systemName: AgentThreadStatus.processing.systemImage)
                            .font(.caption)
                            .symbolEffect(.rotate)
                            .padding(2)
                            .background(.background, in: Circle())
                            .offset(x: 4, y: 4)
                            .accessibilityHidden(true)
                    }
                }
        } action: {
            app.openSubagents()
        }
    }

    private func subagentStatus(_ subagents: [WireTask], running: Int) -> Text {
        let waiting = subagents.count { $0.status == .waiting }
        if waiting > 0 { return Text("\(waiting) waiting").foregroundStyle(.orange) }
        let failed = subagents.count { $0.status == .failed }
        if failed > 0 { return Text("\(failed) failed").foregroundStyle(.red) }
        if running > 0 { return Text("\(running) of \(subagents.count) working") }
        if subagents.allSatisfy({ $0.status == .done }) { return Text("\(subagents.count) completed") }
        return Text("\(subagents.count) total")
    }

    private func section<Content: View>(_ title: LocalizedStringKey, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
                .padding(.leading, 4)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 8)], spacing: 8, content: content)
        }
    }

    private func tile(_ kind: NewTabKind) -> some View {
        OverviewTile(title: kind.title, status: status(of: kind)) {
            kind.icon.overviewIcon(kind.tint)
        } action: {
            app.openNewTab(kind)
        }
    }

    /// How each tool stands, under its name.
    private func status(of kind: NewTabKind) -> Text {
        switch kind {
        case .files:
            let folders = project?.scope.folders ?? []
            return Text(folders.map(\.name).formatted(.list(type: .and, width: .narrow)))
        case .changes:
            let repositories = project?.git.listedRepositories ?? []
            let files = repositories.reduce(0) { $0 + $1.changedFileCount }
            guard files > 0 else { return Text("No changes") }
            let added = repositories.reduce(0) { $0 + $1.uncommittedLines.added }
            let removed = repositories.reduce(0) { $0 + $1.uncommittedLines.removed }
            // The counts in green and red, as the Changes tab shows them.
            return Text("\(files) \(files == 1 ? "file" : "files") · \(LineCounts.text(added: added, removed: removed))")
        case .pullRequests:
            // Not a tile: each pull request has its own above.
            return Text(verbatim: "")
        case .commands:
            let running = item.runningCount
            if running > 0 { return Text("\(running) running") }
            let commands = project?.commands.count ?? 0
            return Text(commands == 0 ? "No commands" : "\(commands) \(commands == 1 ? "command" : "commands")")
        case .browser:
            let pages = app.browsers.tabs(for: item.task.id)?.tabs ?? []
            return Text(pages.isEmpty ? "New page" : pages.count == 1 ? pages[0].tabTitle : "\(pages.count) pages")
        case .simulator:
            let shown = app.simulators.shown[item.task.id]?.count ?? 0
            return Text(shown == 0 ? "Choose a device" : "\(shown) open")
        case .sideChat:
            return Text(item.sideChat?.title ?? "Ask on the side")
        }
    }
}

/// A tile of the overview: an icon beside a name and how it stands, the
/// whole tile one button.
private struct OverviewTile<Icon: View>: View {
    let title: String
    /// Secondary, apart from any colors of its own, such as line counts'.
    let status: Text
    @ViewBuilder let icon: Icon
    let action: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        // Semantic fills can flash black while the inspector regains focus.
        let background = (colorScheme == .dark ? Color.white : Color.black).opacity(0.06)
        Button(action: action) {
            HStack(spacing: 10) {
                icon
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .fontWeight(.medium)
                        .lineLimit(1)
                    status
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(10)
            .background(background, in: .rect(cornerRadius: 12))
            .contentShape(.rect(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .help(title)
    }
}

private extension Image {
    /// A white symbol on a rounded colour square, as System Settings shows its panes.
    func overviewIcon(_ color: Color) -> some View {
        resizable()
            .scaledToFit()
            .symbolVariant(.fill)
            .foregroundStyle(.white)
            .padding(6)
            .frame(width: 28, height: 28)
            .background(color.gradient, in: .rect(cornerRadius: 7))
    }
}

private extension PullRequest {
    /// Its state and checks, and its repository when the chat has several.
    func overviewStatus(showingRepository: Bool) -> String {
        var parts = [stateName]
        if isOpen, checks == .failing { parts.append("Checks failing") }
        if showingRepository, let name = repository.split(separator: "/").last { parts.insert(String(name), at: 0) }
        return parts.joined(separator: " · ")
    }
}
