import SwiftUI

/// The strip of the chat area's tabs under the toolbar: the chat, pinned
/// at the start, then each file, diff, page and other chat.
struct StageTabBar: View {
    let stage: ChatStage
    let tabs: [StageTab]
    let shown: StageTab?
    @Environment(AppModel.self) private var app

    var body: some View {
        CapsuleTabBar(
            tabs: [CapsuleTab(id: chatID, title: "Chat", icon: Image(systemName: "bubble.left"), help: "Chat",
                              isPinned: true)]
                + tabs.map(\.capsuleTab),
            selected: shown?.id ?? chatID,
            select: { stage.select(tab($0)) },
            close: { id in if let tab = tab(id) { stage.close(tab) } },
            // The strip's index counts the chat, which the stage's tabs don't.
            move: { id, index in if let tab = tab(id) { stage.move(tab, to: index - 1) } },
            openTab: { id in if case .editor(let editor) = tab(id) { editor.pin() } }
        ) {
            if !app.newTabKinds.isEmpty {
                NewTabButton()
            }
        }
    }

    private var chatID: ObjectIdentifier { ObjectIdentifier(stage) }

    private func tab(_ id: ObjectIdentifier) -> StageTab? {
        tabs.first { $0.id == id }
    }
}

/// A tab of the chat area, in the chat's place.
struct StageTabView: View {
    let tab: StageTab
    let project: Project?
    @AppStorage(ChatFontSize.key) private var chatFontSize = ChatFontSize.default

    var body: some View {
        Group {
            switch tab {
            case .editor(let editor):
                EditorTabView(tab: editor)
            case .browser(let browser):
                // A new tab shows the window's background, not a blank white page.
                if browser.url != nil || browser.isLoading {
                    BrowserWebView(browser: browser)
                }
            case .chat(let chat):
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
    }
}

extension StageTab {
    /// Whether the toolbar shows what the tab holds in the title's place: a
    /// page's address, or which simulator.
    var replacesTitle: Bool {
        switch self {
        case .browser, .simulator: true
        case .editor, .chat: false
        }
    }

    /// The window's title while the tab shows.
    var title: String {
        switch self {
        case .editor(let editor): editor.fileURL.lastPathComponent
        case .browser(let browser): browser.tabTitle
        case .chat(let chat): chat.item?.task.title ?? chat.source.title
        case .simulator(let simulator): simulator.device?.name ?? NewTabKind.simulator.title
        }
    }

    /// The window's subtitle while the tab shows: where the file is, or which
    /// changes a diff shows.
    var subtitle: String {
        switch self {
        case .editor(let editor):
            switch editor.content {
            case .file(let url):
                let path = url.relativePath(from: editor.project.root)
                return editor.project.isLocal ? path : "\(path) · Read Only"
            case .diff(let reference):
                let changes = "\(reference.repositoryRelativePath) · \(reference.stage.title)"
                guard case .text(let presentation, _) = editor.diff.phase, !presentation.lineKinds.isEmpty else { return changes }
                let kinds = presentation.lineKinds.values
                return "\(changes) · +\(kinds.count { $0 == .added }) −\(kinds.count { $0 == .removed })"
            }
        case .browser(let browser):
            return browser.url?.host() ?? ""
        case .chat(let chat):
            return chat.source.title
        case .simulator(let simulator):
            return simulator.device?.runtime ?? ""
        }
    }

    var capsuleTab: CapsuleTab<ObjectIdentifier> {
        switch self {
        case .editor(let editor):
            let icon: Image = switch editor.content {
            case .file(let url): Image(nsImage: FileIcon.image(for: url))
            case .diff: Image(systemName: "plus.forwardslash.minus")
            }
            return CapsuleTab(id: id, title: title, icon: icon, isItalic: editor.isPreview, help: subtitle,
                              status: editor.isDirty ? .unsaved : .none)
        case .browser(let browser):
            return browser.capsuleTab
        case .chat(let chat):
            let isWorking = chat.item?.task.status.isWorking == true
            return CapsuleTab(id: id, title: title, icon: Image(systemName: chat.source.systemImage),
                              help: chat.source.title, status: isWorking ? .loading : .none)
        case .simulator(let simulator):
            let device = simulator.device
            return CapsuleTab(id: id, title: title, icon: Image(systemName: device?.symbol ?? NewTabKind.simulator.systemImage),
                              help: device.map { "\($0.name) · \($0.runtime)" } ?? title,
                              status: simulator.isAgentUsing ? .agentUsing : .none)
        }
    }
}

private extension ChatTab.Source {
    /// What kind of chat it is, until its own title is known and after.
    var title: String {
        switch self {
        case .sideChat: "Side Chat"
        case .subagent: "Subagent"
        }
    }

    /// As the + and the toolbar's menus show each.
    var systemImage: String {
        switch self {
        case .sideChat: NewTabKind.sideChat.systemImage
        case .subagent: "rectangle.stack"
        }
    }
}

/// A file or diff tab, which asks about unsaved changes before it shows
/// something else or closes, whichever it shows now.
private struct EditorTabView: View {
    let tab: EditorTab

    var body: some View {
        Group {
            switch tab.content {
            case .file(let url): FileEditorPanel(fileURL: url, tab: tab)
            case .diff(let reference): DiffPanel(reference: reference, tab: tab)
            }
        }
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

/// A side chat or subagent in its tab: the same chat view as any chat's,
/// read as it's shown, with the cursor in its composer when it has one.
private struct ChatTabView: View {
    let item: HostTask
    let project: Project?
    @Environment(AppModel.self) private var app
    /// The chat last read here, so a change to it isn't taken as opening it.
    @State private var readRef: TaskRef?

    var body: some View {
        ZStack {
            SessionChatView(item: item, project: project)
                // A replacement side chat is a new chat.
                .id(item.id)
        }
        .task(id: TaskReadTrigger(item)) {
            app.hosts.read(item, opening: readRef != item.id)
            readRef = item.id
        }
        .onAppear {
            if !item.task.isSubagent { app.hosts.composer(for: item.id).isFocused = true }
        }
    }
}

extension EditorTab {
    /// The file shown, or whose changes are.
    var fileURL: URL {
        switch content {
        case .file(let url): url
        case .diff(let reference): reference.fileURL
        }
    }
}

private extension GitDiffStage {
    var title: String {
        switch self {
        case .unstaged: "Changes"
        case .staged: "Staged Changes"
        case .commit(let hash): "Commit \(hash.prefix(7))"
        case .comparison: "Branch Changes"
        }
    }
}
