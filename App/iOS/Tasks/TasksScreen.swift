import SwiftUI

/// Every connected host's tasks in one list: active tasks, then collapsible
/// Snoozed and Settled sections. The filter shows a single section instead,
/// and the title menu narrows the list to one host.
struct TasksScreen: View {
    @Environment(\.chatSync) private var sync
    @Environment(HostDirectory.self) private var hosts
    @Environment(\.colorScheme) private var colorScheme
    @Binding var selection: TaskRef?
    /// Whether a chat covers the list, as on iPhone from the moment one
    /// starts opening until going back starts.
    let isCoveredByChat: Bool
    let onShowSettings: (SettingsSheet.Page) -> Void
    @State private var searchText = ""
    @State private var filter: TaskListFilter = .all
    @State private var isSnoozedExpanded = false
    @State private var isSettledExpanded = false
    @State private var listID = UUID()
    @State private var editMode: EditMode = .inactive
    @State private var selectedTasks: Set<TaskRef> = []
    @State private var taskToRename: HostTask?
    @State private var tasksToDelete: [HostTask] = []

    private var isPhone: Bool { UIDevice.current.userInterfaceIdiom == .phone }

    var body: some View {
        let matches = { (item: HostTask) in TaskSearch.matches(searchText, item) }
        let tasks = hosts.listedTasks.filter(matches)
        let sections = TaskSections(tasks, section: \.task.menuState.section)
        let isSearching = !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        let showActive = filter == .all || filter == .active
        let showSnoozed = filter == .all || filter == .snoozed
        let showSettled = filter == .all || filter == .settled
        let forceOpen = isSearching || filter != .all
        let snoozed = forceOpen ? .constant(true) : $isSnoozedExpanded.animation()
        let settled = forceOpen ? .constant(true) : $isSettledExpanded.animation()
        let shownIDs = sections.ids { section in
            switch section {
            case .active: showActive
            case .snoozed: showSnoozed && snoozed.wrappedValue
            case .settled: showSettled && settled.wrappedValue
            }
        }

        taskList {
            if showActive {
                Section {
                    rows(sections.active, in: .active)
                }
            }
            if showSnoozed && !sections.snoozed.isEmpty {
                Section("Snoozed", isExpanded: snoozed) {
                    rows(sections.snoozed, in: .snoozed)
                }
            }
            if showSettled && !sections.settled.isEmpty {
                Section("Settled", isExpanded: settled) {
                    rows(sections.settled, in: .settled)
                }
            }
        }
        .id(listID)
        .environment(\.editMode, $editMode)
        .contextMenu(forSelectionType: TaskRef.self) { refs in
            TaskSelectionMenu(items: tasks.filter { refs.contains($0.id) }, perform: perform)
        }
        // Hidden rows must never be included in a group action.
        .onChange(of: shownIDs) { _, ids in selectedTasks.formIntersection(ids) }
        .onChange(of: editMode) {
            if !editMode.isEditing { selectedTasks.removeAll() }
        }
        // When a fork or notification opens a chat, discard the editing list
        // so its automatic deselection cannot close the newly opened chat.
        .onChange(of: selection) { _, ref in
            if ref != nil && editMode.isEditing {
                listID = UUID()
                editMode = .inactive
            }
        }
        .contentMargins(.top, isPhone ? 10 : 0)
        .listStyle(.sidebar)
        .animation(.default, value: [sections.active.map(\.id), sections.snoozed.map(\.id), sections.settled.map(\.id)])
        .animation(.default, value: filter)
        .refreshable {
            await withDiscardingTaskGroup { group in
                for host in hosts.visibleHosts {
                    if host.isConnected {
                        group.addTask { await host.perform(.refreshTasks) }
                    } else {
                        host.retryNow()
                    }
                }
            }
        }
        .searchable(text: $searchText, placement: .toolbar, prompt: "Search tasks")
        .searchPresentationToolbarBehavior(.avoidHidingContent)
        .navigationTitle(hosts.filterTitle)
        .navigationSubtitle(sync.failure ?? "")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarTitleMenu {
            hostChoice(nil, title: "All Hosts", icon: "square.stack.3d.up")
            ForEach(hosts.hosts) { host in
                hostChoice(host.id, title: host.name,
                           icon: host.isConnected ? host.icon.symbolName : "exclamationmark.triangle")
            }
            Button("Edit Hosts…", systemImage: "pencil") { onShowSettings(.hosts) }
            if !editMode.isEditing {
                Divider()
                Button("Select", systemImage: "checkmark.circle") {
                    withAnimation { editMode = .active }
                }
            }
        }
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                if editMode.isEditing {
                    Menu("Actions", systemImage: "ellipsis") {
                        TaskSelectionMenu(items: tasks.filter { selectedTasks.contains($0.id) }, perform: perform)
                    }
                    .disabled(selectedTasks.isEmpty)
                } else {
                    settingsButton
                }
            }
            ChatSyncProgress(placement: .topBarTrailing)
            if editMode.isEditing {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done", systemImage: "checkmark", role: .confirm) {
                        withAnimation { editMode = .inactive }
                    }
                    .labelStyle(.iconOnly)
                }
            } else if isPhone {
                ToolbarItem(placement: .topBarTrailing) {
                    TaskFilterMenu(filter: $filter)
                }
            }
            DefaultToolbarItem(kind: .search, placement: .bottomBar)
            if isPhone && !editMode.isEditing {
                ToolbarSpacer(.fixed, placement: .bottomBar)
                ToolbarItem(placement: .bottomBar) {
                    Button("New Chat", systemImage: "square.and.pencil") {
                        // The bar keeps taking taps for most of a second while
                        // a chat slides over it, right where the chat's
                        // dictation button sits.
                        guard !isCoveredByChat else { return }
                        hosts.openNewChat()
                    }
                        .disabled(!hosts.canStartNewChat)
                }
            }
        }
        .overlay {
            TasksPlaceholder(isLoaded: hosts.hasLoadedTasks,
                             isRefreshing: hosts.isRefreshingTasks,
                             isSearching: isSearching,
                             isEmpty: visibleTasksAreEmpty(sections))
        }
        .taskConfirmations(rename: $taskToRename, delete: $tasksToDelete)
    }

    private var settingsButton: some View {
        let hasWarning = !hosts.overloadedHosts.isEmpty
        // The toolbar keeps a palette's colors as first drawn, so the gear's
        // follows the appearance from here rather than adapting by itself.
        let gear: Color = colorScheme == .dark ? .white : .black
        return Button("Settings", systemImage: hasWarning ? "gear.badge" : "gear") {
            onShowSettings(.settings)
        }
        .foregroundStyle(hasWarning ? Color.orange : gear, gear)
        .accessibilityValue(hasWarning ? "Host overload warning" : "")
    }

    private func taskList<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        editMode.isEditing
            ? List(selection: $selectedTasks, content: content)
            : List(selection: $selection, content: content)
    }

    private func hostChoice(_ id: String?, title: String, icon: String) -> some View {
        Toggle(isOn: Binding(
            get: { hosts.filter == id },
            set: { if $0 { hosts.filter = id } }
        )) {
            Label(title, systemImage: icon)
        }
    }

    /// Rows are identified by section as well as task, so a task that moves
    /// between sections leaves one and enters the other. Moved as one row, it
    /// would slide across the rows in between, without its background, while
    /// the section it joins waits with a gap.
    private func rows(_ tasks: [HostTask], in section: TaskSection) -> some View {
        ForEach(tasks.map { SectionedTask(id: .init(section: section, task: $0.id), item: $0) }) { row in
            let item = row.item
            TaskRow(item: item, showsHost: hosts.showsHostNames, isDictating: hosts.isDictating(in: item.id))
                .tag(item.id)
                .taskSwipeActions(item.task.menuState) { perform($0, on: [item]) }
        }
    }

    private func perform(_ action: TaskMenuAction, on items: [HostTask]) {
        switch action {
        case .rename: taskToRename = items.first
        case .delete: tasksToDelete = items
        default:
            for item in items { hosts.perform(action, on: item) }
        }
    }

    private func visibleTasksAreEmpty(_ sections: TaskSections<HostTask>) -> Bool {
        switch filter {
        case .all: sections.isEmpty
        case .active: sections.active.isEmpty
        case .snoozed: sections.snoozed.isEmpty
        case .settled: sections.settled.isEmpty
        }
    }
}

/// A task as a row of one section, identified by both.
private struct SectionedTask: Identifiable {
    struct ID: Hashable {
        let section: TaskSection
        let task: TaskRef
    }

    let id: ID
    let item: HostTask
}
