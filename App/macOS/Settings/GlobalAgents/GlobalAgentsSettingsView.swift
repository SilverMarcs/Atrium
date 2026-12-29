import SwiftUI

enum GlobalAgentsRoute: Hashable {
    case instructions
    case skill(String)
}

/// Manages `~/.agents` (`AGENTS.md` and `skills/`) inside Settings.
/// Provider symlink controls live in each provider's detail view under `Agents`.
struct GlobalAgentsSettingsView: View {
    @Bindable var store: GlobalAgentsStore
    @State private var path: [GlobalAgentsRoute] = []
    @State private var showingNewSkill = false
    @State private var searchText = ""

    private var trimmedSearch: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var filteredSkills: [AgentFiles.Skill] {
        guard !trimmedSearch.isEmpty else { return store.skills }
        return store.skills.filter {
            $0.name.localizedCaseInsensitiveContains(trimmedSearch) ||
            $0.description.localizedCaseInsensitiveContains(trimmedSearch)
        }
    }

    var body: some View {
        NavigationStack(path: $path) {
            rootContent
                .navigationDestination(for: GlobalAgentsRoute.self) { route in
                    switch route {
                    case .instructions:
                        GlobalInstructionsEditorView(store: store)
                    case .skill(let folderName):
                        if let skill = store.skills.first(where: { $0.folderName == folderName }) {
                            GlobalSkillDetailView(store: store, skill: skill) {
                                if !path.isEmpty { path.removeLast() }
                            }
                        } else {
                            ContentUnavailableView(
                                "Skill Not Found",
                                systemImage: "wand.and.stars",
                                description: Text("“\(folderName)” is no longer in ~/.agents/skills.")
                            )
                        }
                    }
                }
        }
        .sheet(isPresented: $showingNewSkill) {
            NewGlobalSkillSheet(store: store) { created in
                path.append(GlobalAgentsRoute.skill(created.folderName))
            }
        }
        .onAppear {
            store.refresh()
        }
    }

    private var rootContent: some View {
        Group {
            if store.files == nil {
                if let error = store.readError {
                    ContentUnavailableView("Couldn’t Read ~/.agents", systemImage: "exclamationmark.triangle", description: Text(error))
                } else {
                    Color.clear
                }
            } else if !trimmedSearch.isEmpty && filteredSkills.isEmpty {
                ContentUnavailableView.search(text: searchText)
            } else {
                Form {
                    if trimmedSearch.isEmpty {
                        instructionsSection
                    }
                    skillsSection
                }
                .formStyle(.grouped)
            }
        }
        .navigationTitle("Skills & Rules")
        .searchable(text: $searchText, placement: .toolbar, prompt: "Search skills")
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    showingNewSkill = true
                } label: {
                    Label("New Skill", systemImage: "plus")
                }
                .disabled(store.files == nil)
                .help("Create a new skill in ~/.agents/skills")

                Button {
                    if let files = store.files { store.revealInFinder(files.folderURL) }
                } label: {
                    Label("Reveal in Finder", systemImage: "folder")
                }
                .disabled(store.files == nil)
                .help("Reveal ~/.agents in Finder")
            }

            ToolbarSpacer(.fixed, placement: .primaryAction)

            ToolbarItem(placement: .primaryAction) {
                Button {
                    store.refresh()
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .help("Rescan ~/.agents")
            }
        }
    }

    private var instructionsSection: some View {
        Section("Global Instructions") {
            if store.files?.instructions != nil {
                NavigationLink(value: GlobalAgentsRoute.instructions) {
                    LabeledContent {
                        EmptyView()
                    } label: {
                        Label("AGENTS.md", systemImage: "doc.text")
                        Text(instructionsSubtitle)
                    }
                }
            } else {
                LabeledContent {
                    Button("Create…") {
                        Task {
                            if await store.make(.saveInstructions("# Global instructions\n\n")) { path.append(GlobalAgentsRoute.instructions) }
                        }
                    }
                } label: {
                    Label("AGENTS.md", systemImage: "doc.text")
                    Text("Not created in ~/.agents yet")
                }
            }
        }
    }

    private var skillsSection: some View {
        Section {
            if store.skills.isEmpty {
                LabeledContent {
                    Button("New Skill…") { showingNewSkill = true }
                } label: {
                    Text("No global skills")
                    Text("Skills in ~/.agents/skills appear here.")
                }
            } else {
                ForEach(filteredSkills) { skill in
                    NavigationLink(value: GlobalAgentsRoute.skill(skill.folderName)) {
                        LabeledContent {
                            EmptyView()
                        } label: {
                            Text(skill.name)
                            if !skill.description.isEmpty {
                                Text(skill.description)
                                    .lineLimit(1)
                            }
                        }
                    }
                }
            }
        } header: {
            Text(store.skills.isEmpty ? "Skills" : "Skills (\(filteredSkills.count))")
        }
    }

    private var instructionsSubtitle: String {
        var parts = ["~/.agents/AGENTS.md", "\(store.instructionsLineCount) \(store.instructionsLineCount == 1 ? "line" : "lines")"]
        if let modified = store.files?.instructions?.modifiedAt {
            parts.append("Edited \(modified.formatted(.relative(presentation: .named)))")
        }
        return parts.joined(separator: " · ")
    }
}

/// One symlink row (Instructions or Skills) displayed in a provider's detail view under `Agents`.
struct ProviderLinkRow: View {
    let store: GlobalAgentsStore
    let link: AgentFiles.Link

    var body: some View {
        LabeledContent {
            trailingControl
        } label: {
            Text(link.target.kind.rawValue)
            Text(subtitle)
        }
    }

    private var subtitle: String {
        switch link.status {
        case .native, .linked, .notLinked:
            link.displayProviderPath
        case .existingFile(let lines, _):
            "\(link.displayProviderPath) · Existing file (\(lines) \(lines == 1 ? "line" : "lines"))"
        case .existingFolder(let items):
            items.isEmpty
                ? "\(link.displayProviderPath) · Empty folder"
                : "\(link.displayProviderPath) · \(items.count) existing \(items.count == 1 ? "item" : "items")"
        case .otherSymlink(let destination):
            "\(link.displayProviderPath) → \(destination)"
        case .brokenSymlink:
            "\(link.displayProviderPath) · Broken link"
        }
    }

    @ViewBuilder
    private var trailingControl: some View {
        switch link.status {
        case .native:
            Text("Built-in")
                .foregroundStyle(.secondary)

        case .linked:
            HStack(spacing: 8) {
                Text("Linked")
                    .foregroundStyle(.secondary)

                Menu {
                    Button("Copy Symlink Command", systemImage: "doc.on.doc") {
                        store.copySymlinkCommand(for: link)
                    }
                    Button("Reveal in Finder", systemImage: "folder") {
                        store.revealInFinder(link.providerURL)
                    }
                    Divider()
                    Button("Unlink", systemImage: "link.badge.minus", role: .destructive) {
                        store.unlink(link)
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .foregroundStyle(.secondary)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
            }

        case .notLinked:
            Button("Link") {
                store.requestLink(link)
            }

        case .brokenSymlink:
            Button("Repair") {
                store.requestLink(link)
            }

        case .existingFile, .existingFolder, .otherSymlink:
            Button("Link…") {
                store.requestLink(link)
            }
        }
    }
}
