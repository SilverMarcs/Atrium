import SwiftUI

/// In the inspector, the primary click returns to the list. The arrow
/// switches directly to another detail without popping the stack.
struct StageListNavigation: ToolbarContent {
    let tab: StageTab
    @Environment(AppModel.self) private var app
    @AppStorage("showHiddenFiles") private var showHiddenFiles = false

    var body: some ToolbarContent {
        if case .files(let files) = tab, files.showsDetail, let editor = files.editor {
            navigation("Files", items: fileChoices(editor), selected: editor.fileURL,
                       show: { files.show($0, in: editor.project) }, back: { files.showsDetail = false })
        } else if case .changes(let changes) = tab, changes.showsDetail,
                  let state = app.selectedProject?.git, state.listsFolders {
            let items = state.listedFolders.map { Choice(id: $0.key, title: $0.name) }
            navigation("Changes", items: items, selected: changes.shown(in: state)?.key,
                       show: { changes.show($0, in: state) }, back: { changes.showsDetail = false })
        } else if case .commands(let commands) = tab, commands.showsDetail, let project = app.selectedProject {
            let saved = project.commands.map { Choice(id: Project.CommandSelection.command($0.id), title: $0.title) }
            let sessions = (app.selectedTask?.task.backgroundSessions ?? []).map {
                Choice(id: Project.CommandSelection.background($0.id), title: "Background · \($0.title)")
            }
            navigation("Commands", items: saved + sessions, selected: project.selectedCommand,
                       show: { project.selectedCommand = $0 }, back: { commands.showsDetail = false })
        } else if case .pullRequests(let requests) = tab, requests.showsDetail, requests.showsList {
            let all = requests.pullRequests
            let showsRepository = Set(all.map(\.repository)).count > 1
            let items = all.map { request in
                let prefix = showsRepository ? "\(request.repositoryName) " : ""
                return Choice(id: request.url, title: "\(prefix)\(request.numberText) \(request.title)")
            }
            navigation("Pull Requests", items: items, selected: requests.shown?.url,
                       show: requests.show, back: { requests.showsDetail = false })
        } else if case .subagents(let agents) = tab, agents.showsDetail, agents.showsList {
            let items = agents.subagents.map { Choice(id: $0.id, title: $0.title) }
            navigation("Subagents", items: items, selected: agents.shown?.task.id,
                       show: agents.show, back: { agents.showsDetail = false })
        }
    }

    /// Match the tree's filters and expansion, keeping the open file even
    /// if it has disappeared from the tree since it was opened.
    private func fileChoices(_ editor: EditorTab) -> [Choice<URL>] {
        let tree = editor.project.fileTree
        let includeRoot = tree.roots.count > 1
        var items: [Choice<URL>] = []
        var prefix = ""
        for row in tree.rows(showsHidden: showHiddenFiles) {
            // A linked worktree can have a different name from its project folder.
            if includeRoot, let folder = row.folder { prefix = folder.name + "/" }
            guard !row.entry.isDirectory else { continue }
            let path = row.id.split(separator: "/").suffix(row.depth).joined(separator: "/")
            items.append(Choice(id: row.entry.url, title: prefix + path))
        }
        if !items.contains(where: { $0.id == editor.fileURL }) {
            items.insert(Choice(id: editor.fileURL, title: editor.fileURL.lastPathComponent), at: 0)
        }
        return items
    }

    private struct Choice<ID: Hashable>: Identifiable, Hashable {
        let id: ID
        let title: String
    }

    private struct Choices<ID: Hashable>: Hashable {
        let items: [Choice<ID>]
        let selected: ID?
    }

    @ToolbarContentBuilder
    private func navigation<ID: Hashable>(_ title: String, items: [Choice<ID>], selected: ID?,
                                          show: @escaping (ID) -> Void, back: @escaping () -> Void) -> some ToolbarContent {
        ToolbarItem {
            // The last background session can end while its output is open.
            if items.isEmpty {
                Button(title, systemImage: "chevron.left", action: back)
                    .help("Back to \(title)")
            } else {
                TrackedToolbarMenu(value: Choices(items: items, selected: selected)) { choices in
                    Menu {
                        Picker(title, selection: Binding(get: { choices.selected }, set: { id in
                            if let id { show(id) }
                        })) {
                            ForEach(choices.items) { item in
                                Text(item.title).tag(item.id)
                            }
                        }
                        .pickerStyle(.inline)
                        .labelsHidden()
                    } label: {
                        Label(title, systemImage: "chevron.left")
                    } primaryAction: {
                        back()
                    }
                    .help("Back to \(title)")
                }
                .id(tab.id)
            }
        }
        ToolbarSpacer(.fixed)
    }
}
