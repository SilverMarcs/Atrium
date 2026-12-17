import SwiftUI

/// The strip of a chat's tabs under the toolbar, in the inspector or
/// expanded in the chat's place, with an icon pinned at the start: the
/// overview in the inspector, the chat expanded.
struct StageTabBar: View {
    let stage: ChatStage
    let shown: StageTab?
    /// Shown in the inspector rather than in the chat's place; decided by
    /// where it's drawn, as the inspector's strip stays a moment while it
    /// slides away on expanding.
    let isInInspector: Bool

    var body: some View {
        let pinned = isInInspector
            ? CapsuleTab(id: pinnedID, title: "Overview", icon: Image(systemName: "square.grid.2x2"), help: "Overview",
                         isPinned: true, isIconOnly: true)
            : CapsuleTab(id: pinnedID, title: "Chat", icon: Image(systemName: "bubble.left"), help: "Chat", isPinned: true)
        CapsuleTabBar(
            tabs: [pinned] + stage.tabs.map(\.capsuleTab),
            selected: shown?.id ?? pinnedID,
            select: { id in
                if id == pinnedID, !isInInspector { stage.showChat() } else { stage.select(tab(id)) }
            },
            close: { id in if let tab = tab(id) { stage.close(tab) } },
            // The strip's index counts the pinned tab, which the stage's tabs don't.
            move: { id, index in if let tab = tab(id) { stage.move(tab, to: index - 1) } },
            isSubdued: isInInspector
        ) {
            NewTabButton()
        }
    }

    private var pinnedID: ObjectIdentifier { ObjectIdentifier(stage) }

    private func tab(_ id: ObjectIdentifier) -> StageTab? {
        stage.tabs.first { $0.id == id }
    }
}

/// A chat's tab, in the inspector or expanded in the chat's place.
struct StageTabView: View {
    let tab: StageTab
    let project: Project?
    @AppStorage(ChatFontSize.key) private var chatFontSize = ChatFontSize.default

    var body: some View {
        Group {
            switch tab {
            case .files(let files):
                if let project { FilesTabView(tab: files, project: project) }
            case .changes(let changes):
                if let project { ChangesTabView(tab: changes, state: project.git) }
            case .commands(let commands):
                if let project { CommandsInspectorView(project: project, tab: commands) }
            case .pullRequests(let pullRequests):
                PullRequestsTabView(tab: pullRequests, project: project)
            case .subagents(let subagents):
                SubagentsTabView(tab: subagents, project: project)
            case .editor(let editor):
                EditorTabView(tab: editor)
            case .browser(let browser):
                let stream = browser.stream
                if !stream.target.isEmpty {
                    T3StreamView(stream: stream).id(ObjectIdentifier(stream))
                } else if let failure = stream.failure {
                    VStack {
                        Text(failure)
                        StreamSetup(host: stream.host)
                    }.padding()
                } else if stream.opening {
                    ProgressView()
                } else {
                    ContentUnavailableView("Enter an address", systemImage: "globe")
                }
            case .sideChat(let chat):
                if let item = chat.item {
                    ChatTabView(item: item, project: project)
                } else {
                    // Until its host lists the side chat just started.
                    ProgressView()
                }
            case .simulator(let simulator):
                SimulatorTabView(tab: simulator)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .environment(\.editorFontSize, EditorFontSize.matching(chat: chatFontSize))
        // What the project's tools ask to confirm, such as switching branch.
        .modifier(OptionalSourceControlAlerts(project: project))
    }
}

private struct OptionalSourceControlAlerts: ViewModifier {
    let project: Project?

    func body(content: Content) -> some View {
        if let project {
            content.sourceControlAlerts(project.git.model)
        } else {
            content
        }
    }
}

extension StageTab {
    var replacesTitle: Bool {
        switch self {
        case .browser, .simulator: true
        default: false
        }
    }

    /// The window's title while the tab shows.
    var title: String {
        switch self {
        case .files, .changes, .commands: projectKind?.title ?? ""
        case .pullRequests(let tab): tab.shown.map { "\($0.numberText) \($0.title)" } ?? NewTabKind.pullRequests.title
        case .subagents(let tab): tab.shown?.task.title ?? "Subagents"
        case .editor(let editor): editor.fileURL.lastPathComponent
        case .browser(let browser): browser.tabTitle
        case .sideChat(let chat): chat.item?.task.title ?? NewTabKind.sideChat.title
        case .simulator(let simulator): simulator.device?.name ?? NewTabKind.simulator.title
        }
    }

    /// The window's subtitle while the tab shows, such as where the file is.
    var subtitle: String {
        switch self {
        case .files(let files):
            return files.editor.map { StageTab.editor($0).subtitle } ?? ""
        case .changes, .commands:
            return ""
        case .simulator(let simulator):
            return simulator.device?.version ?? ""
        case .pullRequests(let tab):
            guard let pullRequest = tab.shown else { return "" }
            return [pullRequest.repository, pullRequest.base.map { "\(pullRequest.branch) → \($0)" }]
                .compactMap(\.self).joined(separator: " · ")
        case .editor(let editor):
            let path = editor.fileURL.relativePath(from: editor.project.root)
            return editor.project.isLocal ? path : "\(path) · Read Only"
        case .browser(let browser):
            return browser.url?.host() ?? ""
        case .subagents(let tab):
            return tab.shown.map(\.subagentDetail) ?? ""
        case .sideChat:
            return NewTabKind.sideChat.title
        }
    }

    var capsuleTab: CapsuleTab<ObjectIdentifier> {
        switch self {
        case .files, .changes, .commands:
            let kind = projectKind
            return CapsuleTab(id: id, title: title, icon: kind?.icon, help: title)
        case .pullRequests:
            let kind = NewTabKind.pullRequests
            return CapsuleTab(id: id, title: kind.title, icon: kind.icon, help: kind.title)
        case .editor(let editor):
            return CapsuleTab(id: id, title: title, icon: Image(nsImage: FileIcon.image(for: editor.fileURL)), help: subtitle,
                              status: editor.isDirty ? .unsaved : .none)
        case .browser(let browser):
            return browser.capsuleTab
        case .subagents(let tab):
            // Spinning while any of them works, as a chat's tab does.
            let isWorking = (tab.parent?.workingSubagents ?? 0) > 0
            return CapsuleTab(id: id, title: "Subagents", icon: Image(systemName: Subagents.systemImage), help: "Subagents",
                              status: isWorking ? .loading : .none)
        case .sideChat(let chat):
            let isWorking = chat.item?.task.status.isWorking == true
            return CapsuleTab(id: id, title: title, icon: Image(systemName: NewTabKind.sideChat.systemImage),
                              help: NewTabKind.sideChat.title, status: isWorking ? .loading : .none)
        case .simulator(let simulator):
            return CapsuleTab(id: id, title: title, icon: Image(systemName: simulator.device?.symbol ?? NewTabKind.simulator.systemImage),
                              help: [title, subtitle].filter { !$0.isEmpty }.joined(separator: " · "))
        }
    }
}

/// A file tab, or the Files tab's file, which asks about unsaved changes
/// before it shows another file or closes.
struct EditorTabView: View {
    let tab: EditorTab

    var body: some View {
        FileEditorPanel(fileURL: tab.fileURL, tab: tab)
            .alert("Unsaved Changes", isPresented: Binding(
                get: { tab.showUnsavedAlert },
                set: { if !$0 { tab.cancelDiscard() } }
            )) {
                Button("Save") {
                    tab.save()
                    tab.confirmDiscard()
                }
                Button("Don’t Save", role: .destructive) { tab.confirmDiscard() }
                Button("Cancel", role: .cancel) { tab.cancelDiscard() }
            } message: {
                Text("Do you want to save changes to “\(tab.fileURL.lastPathComponent)”?")
            }
            .alert("Couldn’t Save File", isPresented: Binding(
                get: { tab.saveError != nil },
                set: { if !$0 { tab.saveError = nil } }
            )) {
                Button("OK", role: .cancel) { tab.saveError = nil }
            } message: {
                Text(tab.saveError ?? "")
            }
    }
}

/// A side chat in its tab, or a subagent in the Subagents tab: the same
/// chat view as any chat's, read as it's shown, with the cursor in its
/// composer when it has one.
struct ChatTabView: View {
    let item: HostTask
    let project: Project?
    @Environment(AppModel.self) private var app

    var body: some View {
        ZStack {
            SessionChatView(item: item, project: project)
                // A replacement side chat is a new chat.
                .id(item.id)
        }
        .task(id: item.id) { await app.hosts.showTranscript(item.id) }
        .onAppear {
            if !item.task.isSubagent { app.hosts.composer(for: item.id).isFocused = true }
        }
    }
}
