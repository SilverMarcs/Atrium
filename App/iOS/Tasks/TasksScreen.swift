import SwiftUI

/// Every connected host's tasks in one list: active tasks, then collapsible
/// Snoozed and Settled sections. The filter shows a single section instead,
/// and the title menu narrows the list to one host.
struct TasksScreen: View {
    @Environment(HostDirectory.self) private var hosts
    @Binding var selection: TaskRef?
    /// Whether a chat covers the list, as on iPhone from the moment one
    /// starts opening until going back starts.
    let isCoveredByChat: Bool
    let onEditHosts: () -> Void
    @State private var searchText = ""
    @State private var filter: TaskListFilter = .all
    @State private var isSnoozedExpanded = false
    @State private var search = TaskSearch()
    @State private var isSettledExpanded = false
    @State private var showingSettings = false
    @State private var taskToRename: HostTask?
    @State private var tasksToDelete: [HostTask] = []

    private var isPhone: Bool { UIDevice.current.userInterfaceIdiom == .phone }

    var body: some View {
        let tasks = search.rows(searchText, in: hosts)
        let sections = TaskSections(tasks, section: \.task.section)
        let isSearching = !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        // The same sections are always declared and only shown or hidden, so
        // changing the filter animates rows instead of rebuilding the list.
        List(selection: $selection) {
            if filter == .all || filter == .active {
                Section {
                    ActiveTaskRows(hosts: hosts.visibleHosts, tasks: sections.active, isSearching: isSearching, row: taskRow)
                }
            }
            if filter == .all || filter == .snoozed {
                collapsibleSection("Snoozed", tasks: sections.snoozed, isExpanded: $isSnoozedExpanded, isSearching: isSearching)
            }
            if filter == .all || filter == .settled {
                collapsibleSection("Settled", tasks: sections.settled, isExpanded: $isSettledExpanded, isSearching: isSearching, older: hosts.hasOlderSettled && !isSearching)
            }
        }
        .contentMargins(.top, isPhone ? 10 : 0)
        .listStyle(.sidebar)
        .conversationSearch(search, text: searchText, hosts: hosts)
        .animation(.default, value: [sections.active.map(\.id), sections.snoozed.map(\.id), sections.settled.map(\.id)])
        .animation(.default, value: filter)
        .refreshable {
            for host in hosts.visibleHosts where !host.isConnected { host.retryNow() }
        }
        .searchable(text: $searchText, placement: .toolbar, prompt: "Search tasks")
        .searchPresentationToolbarBehavior(.avoidHidingContent)
        .navigationTitle(hosts.filterTitle)
        .modifier(ConnectionStatusSubtitle(hosts: hosts.visibleHosts))
        .toolbarTitleDisplayMode(.inline)
        .toolbarTitleMenu {
            hostChoice(nil, title: "All Hosts", icon: "square.stack.3d.up")
            ForEach(hosts.hosts) { host in
                hostChoice(host.id, title: host.name,
                           icon: host.isConnected ? host.icon.symbolName : "exclamationmark.triangle")
            }
            Button("Edit Hosts…", systemImage: "pencil", action: onEditHosts)
            Divider()
            Button("Settings", systemImage: "gearshape") { showingSettings = true }
        }
        .toolbar {
            // iPad leaves out the filter; new chats start from the detail toolbar.
            if isPhone {
                ToolbarItem(placement: .topBarTrailing) {
                    TaskFilterMenu(filter: $filter)
                }
            }
            DefaultToolbarItem(kind: .search, placement: .bottomBar)
            if isPhone {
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
            if search.failed && visibleTasksAreEmpty(sections) {
                ContentUnavailableView("Conversation Search Unavailable", systemImage: "magnifyingglass")
            } else {
                TasksPlaceholder(isLoaded: hosts.hasLoadedTasks,
                                 connectingHostIDs: hosts.unconnectedHostIDsWithoutTasks,
                                 isLoadingResults: search.loading,
                                 isSearching: isSearching,
                                 isEmpty: visibleTasksAreEmpty(sections))
            }
        }
        .sheet(isPresented: $showingSettings) {
            CompanionSettingsSheet()
        }
        .taskConfirmations(rename: $taskToRename, delete: $tasksToDelete)
    }

    private func hostChoice(_ id: String?, title: String, icon: String) -> some View {
        Toggle(isOn: Binding(
            get: { hosts.filter == id },
            set: { if $0 { hosts.filter = id } }
        )) {
            Label(title, systemImage: icon)
        }
    }

    /// Searching, or filtering to this section alone, keeps it expanded, as the
    /// Mac's sidebar does while searching.
    @ViewBuilder
    private func collapsibleSection(_ title: String, tasks: [HostTask], isExpanded: Binding<Bool>, isSearching: Bool, older: Bool = false) -> some View {
        if older || !tasks.isEmpty {
            let isForcedOpen = isSearching || filter != .all
            Section(title, isExpanded: Binding(
                get: { isForcedOpen || isExpanded.wrappedValue },
                set: { isExpanded.wrappedValue = $0 }
            ).animation()) {
                rows(tasks)
                if older { MoreSettledButton(hosts: hosts) }
            }
        }
    }

    private func rows(_ tasks: [HostTask]) -> some View {
        ForEach(tasks, content: taskRow)
    }

    private func taskRow(_ item: HostTask) -> some View {
        TaskRow(item: item, snippet: search.snippet(searchText, for: item), showsHost: hosts.showsHostNames, isDictating: hosts.isDictating(in: item.id))
            .tag(item.id)
            .contextMenu {
                TaskContextMenu(state: item.menuState, presets: item.host.tasks?.snoozePresets ?? []) { perform($0, on: item) }
            }
            .taskSwipeActions(item.task.menuState) { perform($0, on: item) }
    }

    private func perform(_ action: TaskMenuAction, on item: HostTask) {
        switch action {
        case .rename: taskToRename = item
        case .delete: tasksToDelete = [item]
        default: hosts.perform(action, on: item)
        }
    }

    private func visibleTasksAreEmpty(_ sections: TaskSections<HostTask>) -> Bool {
        if hosts.hasOlderSettled && searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            (filter == .all || filter == .settled) { return false }
        return switch filter {
        case .all: sections.isEmpty
        case .active: sections.active.isEmpty
        case .snoozed: sections.snoozed.isEmpty
        case .settled: sections.settled.isEmpty
        }
    }
}
