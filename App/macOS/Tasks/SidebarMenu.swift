import SwiftUI

/// The sidebar's toolbar control, in place of the system sidebar toggle:
/// clicking it shows or hides the sidebar. Its menu picks the host whose
/// tasks are listed, when there are several, and opens projects. The copy
/// that stands in for a hidden sidebar also lists the newest chats of each
/// listed host, so one opens without bringing the sidebar back.
struct SidebarMenu: View {
    /// Whether it lists chats, as the copy that stands in for a hidden sidebar.
    var listsChats = false
    @Environment(AppModel.self) private var app
    /// What the menu showed when it opened, kept until it closes: a new
    /// identity would close it under the pointer as chats change.
    @State private var held: SidebarMenuContent?

    var body: some View {
        let content = SidebarMenuContent(app.hosts, recents: listsChats ? RecentChats.of(app.hosts) : [])
        let shown = held ?? content
        // A toolbar menu with a primary action keeps the items it was first
        // built with, so the host picker's checkmark stayed where it was when
        // the window opened. A new identity rebuilds them. Wrapping the menu
        // in a stack would keep the toolbar item, but its rebuilt control
        // then missed the window's inactive styling.
        SidebarMenuControl(listsChats: listsChats, recents: shown.recents)
            .id(shown)
            .onReceive(NotificationCenter.default.publisher(for: NSMenu.didBeginTrackingNotification)) { note in
                if (note.object as? NSMenu)?.supermenu == nil { held = content }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSMenu.didEndTrackingNotification)) { note in
                if (note.object as? NSMenu)?.supermenu == nil { held = nil }
            }
    }
}

private struct SidebarMenuControl: View {
    let listsChats: Bool
    let recents: [RecentChats]
    @Environment(AppModel.self) private var app

    var body: some View {
        // With one host there's nothing to narrow the list to.
        let picksHost = app.hosts.hosts.count > 1
        Menu {
            if listsChats {
                Group {
                    ForEach(recents) { group in
                        Section {
                            ForEach(group.chats) { chat in
                                Button { app.selection = chat.id } label: {
                                    MenuItemLabel(text: chat.title, detail: chat.detail, icon: Image(chat.provider.symbolName))
                                }
                            }
                        } header: {
                            if app.hosts.showsHostNames { Text(group.hostName) }
                        }
                    }
                    // The chats take the menu's top, so the host picker
                    // steps into a menu of its own.
                    if picksHost {
                        Menu {
                            hostPicker
                        } label: {
                            Label("Hosts", systemImage: "square.stack.3d.up")
                        }
                    }
                }
                // Mac menus leave out item icons unless asked.
                .labelStyle(.titleAndIcon)
            } else if picksHost {
                hostPicker
            }
            if picksHost || !recents.isEmpty {
                Divider()
            }
            Button("Projects", systemImage: "folder") { app.showingProjects = true }
                .disabled(!app.hosts.hosts.contains(where: \.isConnected))
        } label: {
            Label("Sidebar", systemImage: "sidebar.leading")
        } primaryAction: {
            withAnimation {
                app.sidebarVisibility = app.sidebarVisibility == .detailOnly ? .automatic : .detailOnly
            }
        }
        .help("Show or hide the sidebar")
    }

    private var hostPicker: some View {
        HostFilterPicker(hosts: app.hosts)
            .pickerStyle(.inline)
            .labelsHidden()
    }
}

/// A host's newest active chats, as the top of its part of the sidebar.
private struct RecentChats: Hashable, Identifiable {
    struct Chat: Hashable, Identifiable {
        let id: TaskRef
        let title: String
        let provider: AgentProvider
        /// Its project's name, then what it's waiting on.
        let detail: String?
    }

    static let limit = 5

    let id: String
    let hostName: String
    let chats: [Chat]

    /// Each listed host's, from the sidebar's own list, leaving out hosts
    /// with no active chats.
    @MainActor static func of(_ directory: HostDirectory) -> [RecentChats] {
        let active = TaskSections(directory.listedTasks, section: \.task.menuState.section).active
        let byHost = Dictionary(grouping: active, by: \.host.id)
        return directory.visibleHosts.compactMap { host in
            guard let items = byHost[host.id] else { return nil }
            let chats = items.prefix(limit).map { item in
                let waiting = item.listedStatus == .waiting
                    ? item.pendingRequests.first?.kind.waitingLabel ?? "Needs input"
                    : nil
                let parts = [item.task.projectName, waiting].compactMap(\.self).filter { !$0.isEmpty }
                let detail = parts.isEmpty ? nil : parts.joined(separator: " · ")
                return Chat(id: item.id, title: item.task.title, provider: item.task.provider, detail: detail)
            }
            return RecentChats(id: host.id, hostName: host.name, chats: chats)
        }
    }
}

/// What the sidebar menu's items show.
private struct SidebarMenuContent: Hashable {
    struct Host: Hashable {
        let id: String
        let name: String
        let icon: HostIcon
        let isConnected: Bool
    }

    let filter: String?
    let hosts: [Host]
    let recents: [RecentChats]

    init(_ directory: HostDirectory, recents: [RecentChats]) {
        filter = directory.filter
        hosts = directory.hosts.map { Host(id: $0.id, name: $0.name, icon: $0.icon, isConnected: $0.isConnected) }
        self.recents = recents
    }
}
