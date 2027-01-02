import Observation
import SwiftUI

/// Caches per-provider usage and CLI update models across overview ↔ detail navigation
/// so pushing into a provider doesn't re-fetch or flash "Loading…".
@MainActor
@Observable
final class AgentProviderModels {
    private var usageByProvider: [AgentProvider: AgentUsageModel] = [:]
    private var updatesByProvider: [AgentProvider: AgentCLIUpdateModel] = [:]

    func usage(for provider: AgentProvider) -> AgentUsageModel {
        if let existing = usageByProvider[provider] { return existing }
        let created = AgentUsageModel()
        usageByProvider[provider] = created
        return created
    }

    func updates(for provider: AgentProvider, on mac: MacHost) -> AgentCLIUpdateModel {
        if let existing = updatesByProvider[provider] { return existing }
        let created = AgentCLIUpdateModel(mac: mac)
        updatesByProvider[provider] = created
        return created
    }

    func refresh(_ provider: AgentProvider, on mac: MacHost, read: (AgentProvider) async throws -> AgentUsageSnapshot) async {
        let usageModel = usage(for: provider)
        let updatesModel = updates(for: provider, on: mac)
        async let account: Void = usageModel.refresh(provider, read: read)
        async let version: Void = updatesModel.refresh(provider)
        _ = await (account, version)
    }
}

/// The agents this Mac's own host runs tasks with.
struct AgentsSettingsView: View {
    @Environment(AppModel.self) private var app
    @Bindable var globalAgents: GlobalAgentsStore
    @State private var models = AgentProviderModels()
    @State private var refreshToken = 0

    private var providers: [WireProvider] {
        app.localHost?.tasks?.providers ?? []
    }

    var body: some View {
        NavigationStack {
            overviewForm
                .navigationDestination(for: AgentProvider.self) { provider in
                    let isAvailable = providers.first { $0.provider == provider }?.isAvailable ?? false
                    AgentProviderDetailView(
                        provider: providers.info(of: provider),
                        isAvailable: isAvailable,
                        usage: models.usage(for: provider),
                        updates: models.updates(for: provider, on: app.mac),
                        globalAgents: globalAgents
                    ) {
                        app.refreshTasks()
                        globalAgents.refresh()
                        if isAvailable {
                            Task { await models.refresh(provider, on: app.mac, read: app.readUsage) }
                        }
                    }
                }
        }
        // Looks again for agents, which may have been installed since launch.
        .task {
            app.refreshTasks()
            globalAgents.refresh()
        }
        .task(id: refreshTaskKey) {
            let (mac, readUsage) = (app.mac, app.readUsage)
            await withTaskGroup(of: Void.self) { group in
                for provider in providers where provider.isAvailable {
                    group.addTask { await models.refresh(provider.provider, on: mac, read: readUsage) }
                }
            }
        }
    }

    private var refreshTaskKey: String {
        let available = providers.filter(\.isAvailable).map(\.provider.rawValue).joined(separator: ",")
        return "\(refreshToken):\(available)"
    }

    private var overviewForm: some View {
        @Bindable var settings = app.integrationSettings
        return Form {
            Section {
                Picker("Permissions for new chats", selection: $settings.defaultPermissionMode) {
                    ForEach(PermissionMode.allCases, id: \.self) { mode in
                        Label(mode.title, systemImage: mode.symbolName).tag(mode)
                    }
                }
            }

            Section {
                TextGenerationMenu(providers: providers, selection: $settings.textGenerationModel)
            } footer: {
                Text("Used for chat titles and branch names.")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            Section {
                ForEach(providers) { provider in
                    NavigationLink(value: provider.provider) {
                        AgentProviderSummaryRow(
                            provider: provider,
                            usage: models.usage(for: provider.provider),
                            updates: models.updates(for: provider.provider, on: app.mac),
                            canLink: !globalAgents.links(of: provider.provider).isEmpty,
                            unlinkedCount: globalAgents.unlinkedCount(for: provider.provider)
                        )
                    }
                }
            } header: {
                Text("Providers")
            } footer: {
                Text("Select a provider to inspect account usage, CLI updates, and ~/.agents symlinks.")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .sectionActions {
                if globalAgents.hasQuickLinkableTargets {
                    Button("Link All") {
                        globalAgents.linkAllSafe()
                    }
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Agents")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    refresh()
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .help("Re-detect installed agents, usage, CLI updates, and links")
            }
        }
    }

    private func refresh() {
        app.refreshTasks()
        globalAgents.refresh()
        refreshToken += 1
    }
}

private struct TextGenerationMenu: View {
    let providers: [WireProvider]
    @Binding var selection: TextGenerationModel

    private var selectedName: String {
        let provider = providers.first { $0.provider == selection.provider }
        let model = provider?.models?.model(running: selection.model)
        let name = model?.name ?? (selection == .luna ? "GPT-6 Luna" : selection.model)
        return "\(providers.info(of: selection.provider).name) · \(name)"
    }

    var body: some View {
        LabeledContent("Text generation model") {
            Menu(selectedName) {
                ForEach(providers) { provider in
                    Menu(provider.info.name) {
                        ForEach(provider.models ?? []) { model in
                            let choice = TextGenerationModel(provider: provider.provider, model: model.id)
                            Button {
                                selection = choice
                            } label: {
                                if selection == choice {
                                    Label(model.name, systemImage: "checkmark")
                                } else {
                                    Text(model.name)
                                }
                            }
                        }
                    }
                    .disabled(!provider.isAvailable || provider.models?.isEmpty != false)
                }
                Divider()
                Button("Use Default (GPT-6 Luna)") { selection = .luna }
                    .disabled(selection == .luna)
            }
            .fixedSize()
        }
    }
}

private struct AgentProviderSummaryRow: View {
    let provider: WireProvider
    let usage: AgentUsageModel
    let updates: AgentCLIUpdateModel
    /// Whether it has anything to link to `~/.agents`.
    let canLink: Bool
    let unlinkedCount: Int

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            ProviderIcon(provider: provider.info, isLive: provider.isAvailable)
                .frame(width: 18)

            VStack(alignment: .leading, spacing: 2) {
                Text(provider.info.name)
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if provider.isAvailable, canLink {
                if unlinkedCount > 0 {
                    Text("\(unlinkedCount) unlinked")
                        .foregroundStyle(.orange)
                } else {
                    Text("Linked")
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var subtitle: String {
        guard provider.isAvailable else { return "Not installed" }
        var parts: [String] = []
        if let plan = usage.snapshot.plan, !plan.isEmpty {
            parts.append(plan)
        } else if usage.snapshot.status != "Loading…" {
            parts.append(usage.snapshot.status)
        }
        if let primary = usage.snapshot.windows.first {
            let pct = primary.percent
            parts.append("\(pct) used")
        }
        if updates.updateAvailable {
            parts.append("Update available")
        }
        if parts.isEmpty {
            return usage.snapshot.status
        }
        return parts.joined(separator: " · ")
    }
}
