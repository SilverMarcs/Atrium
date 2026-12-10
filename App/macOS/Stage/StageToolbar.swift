import SwiftUI

/// A tab's own toolbar items: a file's actions, also for the file the
/// Files tab shows; a page's address, Safari-like, with reload inside it
/// and the page's size after it; how big a simulator shows; the Changes
/// tab's scope and diff controls; or, for the pull request whose page the
/// Pull Requests tab shows, its diff layout, refresh and link; adding a
/// command, and what the output the Commands tab shows can do. A side chat
/// or subagent has none.
struct StageToolbar: ToolbarContent {
    let tab: StageTab
    /// In the inspector's narrow toolbar: leading rather than centred, a
    /// narrower address field, and the simulator's zoom in one menu.
    var isCompact = false
    @Environment(AppModel.self) private var app
    @AppStorage(DiffLayout.key) private var preferredLayout = DiffLayout.standard

    var body: some ToolbarContent {
        // In the inspector, the way back from a tab's detail to its list, first.
        if isCompact, let back = tab.backToList(in: app.selectedProject) {
            ToolbarItem {
                Button(back.title, systemImage: "chevron.left", action: back.action)
                    .help("Back to \(back.title)")
            }
            // In glass of its own, as a window's back button is.
            ToolbarSpacer(.fixed)
        }
        if case .editor(let editor) = tab {
            fileItems(in: editor)
        } else if case .files(let files) = tab, let editor = files.editor, showsDetail(files.showsDetail) {
            fileItems(in: editor)
        } else if case .browser(let browser) = tab {
            // Back and forward first; expanded, they're the window's leading
            // navigation item instead, which the inspector's toolbar leaves out.
            if isCompact {
                ToolbarItem {
                    BrowserNavigationButtons(browser: browser)
                }
            }
            // Among the chat area's own items, centered between equal
            // spacers: as the principal item, it's centered in the window,
            // and left out when the chat area is narrow. The toolbar gives it
            // its ideal width, so that's what fits a narrow chat area.
            if !isCompact { ToolbarSpacer(.flexible) }
            ToolbarItem {
                StageAddressBar(browser: browser)
                    .frame(idealWidth: isCompact ? 150 : 312)
            }
            // The page's size right after the field, in glass of its own.
            ToolbarSpacer(.fixed)
            ToolbarItem {
                Menu {
                    BrowserSizeOptions(browser: browser)
                } label: {
                    Label("Page Size", systemImage: browser.viewport?.device?.symbol ?? "iphone")
                }
                .menuIndicator(.hidden)
                .help("Page Size")
            }
            if !isCompact { ToolbarSpacer(.flexible) }
        } else if case .changes(let changes) = tab, let state = app.selectedProject?.git {
            changesItems(state, showsChanges: !state.listsFolders || showsDetail(changes.showsDetail))
        } else if case .commands(let commands) = tab, let project = app.selectedProject {
            commandsItems(commands, in: project)
        } else if case .pullRequests(let pullRequests) = tab, let pullRequest = pullRequests.shown,
                  !pullRequests.showsList || showsDetail(pullRequests.showsDetail) {
            // The page shown's actions are on it, by its state. Folding its
            // files in glass of its own, after the diff and page controls.
            let model = pullRequests.model(for: pullRequest)
            ToolbarItemGroup {
                sideBySideToggle
                Button("Refresh", systemImage: "arrow.clockwise", action: model.refresh)
                    .help("Refresh")
                Button("Open on GitHub", systemImage: "arrow.up.right.square") {
                    pullRequests.host.openOnGitHub([pullRequest], of: pullRequests.taskID)
                }
                    .help("Open on GitHub")
            }
            ToolbarSpacer(.fixed)
            ToolbarItem {
                collapseAllButton(model.diffs)
            }
        } else if case .simulator(let simulator) = tab {
            if isCompact {
                // The inspector has no title to pick it from, so a picker
                // takes its place, and the zoom fits in one menu.
                ToolbarItem {
                    SimulatorToolbarPicker(tab: simulator)
                        .frame(idealWidth: 200)
                }
                ToolbarItem {
                    Menu("Zoom", systemImage: "plus.magnifyingglass") { zoomControls(simulator) }
                        .menuIndicator(.hidden)
                        .help("Zoom")
                }
            } else {
                // Which one is picked in the title's place; the zoom at the trailing edge.
                ToolbarSpacer(.flexible)
                ToolbarItemGroup { zoomControls(simulator) }
            }
        }
    }

    /// What the Changes tab shows, then, while a repository's changes show,
    /// how its diffs show, and reading them again.
    @ToolbarContentBuilder
    private func changesItems(_ state: GitInspectorState, showsChanges: Bool) -> some ToolbarContent {
        ToolbarItem {
            GitScopeMenu(state: state, showsTitle: !isCompact)
        }
        if !isCompact { ToolbarSpacer(.flexible) }
        ToolbarItemGroup {
            if showsChanges {
                collapseAllButton(state.diffs)
                sideBySideToggle
            }
            Button("Refresh", systemImage: "arrow.clockwise") { Task { await state.refresh() } }
                .help("Refresh")
        }
    }

    /// A terminal to type in, or a saved command, while the list shows;
    /// then, for the output shown, running or stopping its command, and on
    /// their own, keys to press in it and clearing it; or stopping an
    /// agent's shell.
    @ToolbarContentBuilder
    private func commandsItems(_ commands: CommandsTab, in project: Project) -> some ToolbarContent {
        if !isCompact || !commands.showsDetail {
            ToolbarItem {
                Menu("New Terminal", systemImage: "plus") {
                    Button("New Terminal", systemImage: "apple.terminal") { openTerminal(commands, in: project) }
                    Button("New Command…", systemImage: "square.and.pencil") { commands.editing = .new }
                } primaryAction: {
                    openTerminal(commands, in: project)
                }
                .help("New Terminal")
            }
        }
        if !isCompact { ToolbarSpacer(.flexible) }
        if showsDetail(commands.showsDetail) {
            if case .command(let id)? = project.selectedCommand,
               let command = project.commands.first(where: { $0.id == id }) {
                let console = project.console(for: command)
                // A terminal has nothing of its own to run, only what's typed in it.
                if command.canToggle {
                    ToolbarItem {
                        Button(command.isRunning ? "Stop" : "Run", systemImage: command.isRunning ? "stop.fill" : "play.fill") {
                            project.toggle(command)
                        }
                        .contentTransition(.symbolEffect(.replace))
                        .help(command.isRunning ? "Stop, and again to force it" : "Run")
                    }
                    ToolbarSpacer(.fixed)
                }
                ToolbarItemGroup {
                    CommandKeysMenu { console.perform(.key($0)) }
                        .menuIndicator(.hidden)
                        .disabled(!command.isRunning)
                    Button("Clear", systemImage: "delete.left") { console.perform(.clear) }
                        .help("Clear the Output")
                }
            } else if case .background(let id)? = project.selectedCommand,
                      let session = app.selectedTask?.task.backgroundSessions.first(where: { $0.id == id }),
                      session.canStop, let host = app.selectedTask?.host {
                ToolbarItem {
                    Button("Stop", systemImage: "stop.fill") { host.stop(session) }
                        .help("Stop")
                }
            }
        }
    }

    /// Shows a terminal that isn't running anything, a new one if each is,
    /// with its input ready to type a command in.
    private func openTerminal(_ commands: CommandsTab, in project: Project) {
        Task {
            do {
                let id = try await project.host.idleTerminal(in: project.workspaceID)
                project.selectedCommand = .command(id)
                commands.focusesInput = id
                app.showCommandOutput(in: project)
            } catch {
                project.host.actionError = error.localizedDescription
            }
        }
    }

    /// Whether a tab's detail is on screen: always beside its list while
    /// expanded; in the inspector, while it's in the list's place.
    private func showsDetail(_ inListsPlace: Bool) -> Bool {
        !isCompact || inListsPlace
    }

    /// The app's one choice of diff layout, as Settings has it too.
    private var sideBySideToggle: some View {
        Toggle("Side by Side", systemImage: "rectangle.split.2x1", isOn: Binding {
            preferredLayout == .sideBySide
        } set: {
            preferredLayout = $0 ? .sideBySide : .unified
        })
        .help("Side by Side, Where There’s Room")
    }

    /// Folds every file to its header, or unfolds them all.
    private func collapseAllButton(_ diffs: FileDiffStackModel) -> some View {
        Button(diffs.foldsAll ? "Expand All" : "Collapse All",
               systemImage: diffs.foldsAll ? "rectangle.expand.vertical" : "rectangle.compress.vertical") {
            diffs.setFoldsAll(!diffs.foldsAll)
        }
        .help(diffs.foldsAll ? "Expand All Files" : "Collapse All Files")
    }

    @ViewBuilder
    private func zoomControls(_ simulator: SimulatorTab) -> some View {
        Button("Zoom Out", systemImage: "minus.magnifyingglass", action: simulator.zoomOut)
            .help("Zoom Out")
        Toggle("Zoom to Fit", systemImage: "arrow.up.left.and.down.right.magnifyingglass", isOn: Binding {
            simulator.zoom == .fit
        } set: { _ in
            simulator.zoom(.fit)
        })
        .help("Zoom to Fit")
        Toggle("Actual Size", systemImage: "1.magnifyingglass", isOn: Binding {
            simulator.zoom == .scale(1)
        } set: { _ in
            simulator.zoom(.scale(1))
        })
        .help("Actual Size")
        Button("Zoom In", systemImage: "plus.magnifyingglass", action: simulator.zoomIn)
            .help("Zoom In")
    }

    @ToolbarContentBuilder
    private func fileItems(in editor: EditorTab) -> some ToolbarContent {
        let project = editor.project
        let url = editor.fileURL
        // Where the file is, then on its own, saving it.
        ToolbarItemGroup {
            if ["md", "markdown"].contains(url.pathExtension.lowercased()) {
                Toggle("Preview", systemImage: "doc.richtext", isOn: Binding {
                    editor.showsMarkdownPreview
                } set: {
                    editor.showsMarkdownPreview = $0
                })
                .help(editor.showsMarkdownPreview ? "Show Editor" : "Show Preview")
            }
            Button("Show in File Tree", systemImage: "folder") {
                project.reveal(url)
                app.openProjectTab(.files, in: project)
            }
            .keyboardShortcut("j", modifiers: [.command, .shift])
            .help("Show in File Tree")
            // Only this Mac's files have a default app to open them here, and can be saved.
            if project.isLocal {
                Button("Open in Default App", systemImage: "macwindow") { NSWorkspace.shared.open(url) }
                    .help("Open in Default App")
            }
        }
        if project.isLocal {
            ToolbarSpacer(.fixed)
            // There while the file is clean too, so the first edit doesn't
            // add an item to the toolbar.
            ToolbarItem {
                Button("Save", systemImage: "square.and.arrow.down", action: editor.save)
                    .disabled(!editor.isDirty)
                    .help("Save")
            }
        }
    }
}

/// The shown page's address in the toolbar.
private struct StageAddressBar: View {
    let browser: AgentBrowser
    @Environment(AppModel.self) private var app

    var body: some View {
        let focus = app.chatStage?.addressFocus
        BrowserAddressBar(browser: browser, focusTrigger: focus?.tab == ObjectIdentifier(browser) ? focus?.count ?? 0 : 0)
    }
}

extension StageTab {
    /// Whether the tab puts items of its own in the toolbar.
    var hasToolbarItems: Bool {
        switch self {
        case .editor, .browser, .simulator: true
        case .files(let files): files.editor != nil
        case .pullRequests(let pullRequests): pullRequests.shown != nil
        case .changes, .commands: true
        case .subagents, .sideChat: false
        }
    }

    /// In the inspector, while the tab's detail shows in its list's place:
    /// the list's name and the way back to it. `project` is the chat's.
    func backToList(in project: Project?) -> (title: String, action: () -> Void)? {
        switch self {
        case .files(let files) where files.showsDetail:
            ("Files", { files.showsDetail = false })
        // A project with just one folder has no list to go back to.
        case .changes(let changes) where changes.showsDetail && project?.git.listsFolders == true:
            ("Changes", { changes.showsDetail = false })
        case .commands(let commands) where commands.showsDetail:
            ("Commands", { commands.showsDetail = false })
        // A chat with just one pull request has no list to go back to.
        case .pullRequests(let pullRequests) where pullRequests.showsList && pullRequests.showsDetail:
            ("Pull Requests", { pullRequests.showsDetail = false })
        // Nor a chat with just one subagent.
        case .subagents(let subagents) where subagents.showsList && subagents.showsDetail:
            ("Subagents", { subagents.showsDetail = false })
        default:
            nil
        }
    }
}
