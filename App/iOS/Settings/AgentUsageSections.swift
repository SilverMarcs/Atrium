import SwiftUI

struct AgentUsageSections: View {
    @Environment(HostDirectory.self) private var hosts

    var body: some View {
        ForEach(hosts.hosts) { host in
            if host.isConnected && !host.availableProviders.isEmpty {
                Section {
                    ForEach(host.availableProviders) { provider in
                        AgentUsageRow(host: host, provider: provider)
                    }
                } header: {
                    HStack {
                        Text(hosts.hosts.count > 1 ? "Usage · \(host.name)" : "Usage")
                        Spacer()
                        UsageColumns(fiveHour: "5 hours", weekly: "Weekly")
                            .padding(.trailing, 22) // NavigationLink disclosure indicator
                    }
                }
            }
        }
    }
}

private struct UsageColumns: View {
    let fiveHour: String
    let weekly: String

    var body: some View {
        HStack(spacing: 12) {
            Text(fiveHour).frame(width: 64, alignment: .trailing)
            Text(weekly).frame(width: 64, alignment: .trailing)
        }
        .monospacedDigit()
        .lineLimit(1)
        .minimumScaleFactor(0.7)
    }
}

private struct AgentUsageRow: View {
    let host: HostClient
    let provider: AgentProviderInfo
    @State private var usage = AgentUsageModel()

    var body: some View {
        let fiveHour = percent(.fiveHour)
        let weekly = percent(.weekly)
        NavigationLink {
            AgentUsageDetail(host: host, provider: provider, usage: usage)
                .refreshable { await usage.refresh(provider.id, read: host.usage(of:)) }
        } label: {
            HStack {
                Label { Text(provider.name) } icon: { ProviderIcon(provider: provider) }
                Spacer()
                if usage.hasLoaded {
                    UsageColumns(fiveHour: fiveHour ?? "—", weekly: weekly ?? "—")
                } else {
                    ProgressView()
                }
            }
        }
        .accessibilityLabel(provider.name)
        .accessibilityValue(usage.hasLoaded ? "5 hours, \(fiveHour ?? "unavailable"). Weekly, \(weekly ?? "unavailable")." : "Loading")
        .disabled(!usage.hasLoaded)
        .task {
            if !usage.hasLoaded { await usage.refresh(provider.id, read: host.usage(of:)) }
        }
    }

    private func percent(_ limit: AgentUsageWindow.Limit) -> String? {
        usage.snapshot.windows.first { $0.limit == limit }?.percent
    }
}

private struct AgentUsageDetail: View {
    @Environment(HostDirectory.self) private var hosts
    let host: HostClient
    let provider: AgentProviderInfo
    let usage: AgentUsageModel

    var body: some View {
        let snapshot = usage.snapshot
        let models = snapshot.windows.filter { $0.isModelLimit }
        Form {
            Section {
                if snapshot.windows.isEmpty {
                    Text(snapshot.usageMessage ?? snapshot.status)
                        .foregroundStyle(.secondary)
                }
                ForEach(snapshot.windows.filter { !$0.isModelLimit }) { window in
                    VStack(alignment: .leading, spacing: 9) {
                        LabeledContent(window.label, value: "\(window.percent) used")
                        ProgressView(value: window.usedPercent, total: 100).tint(provider.color)
                        if let reset = window.resetsAt {
                            resetTime(reset, for: window)
                        }
                    }
                    .padding(.vertical, 7)
                }
            }
            if !models.isEmpty {
                let commonReset = models.first?.resetsAt.flatMap { date in
                    models.allSatisfy { $0.resetsAt == date } ? date : nil
                }
                Section {
                    ForEach(models) { window in
                        VStack(alignment: .leading) {
                            LabeledContent(window.label, value: "\(window.percent) used")
                            if commonReset == nil, let reset = window.resetsAt {
                                resetTime(reset, for: window)
                            }
                        }
                    }
                } header: {
                    Text("Weekly limits by model")
                } footer: {
                    if let date = commonReset {
                        Text("Resets \(date, format: .dateTime.weekday(.wide).hour().minute())")
                    }
                }
            }
            Section {
                if let plan = snapshot.plan {
                    LabeledContent("Plan", value: plan)
                }
                if hosts.hosts.count > 1 {
                    LabeledContent("Host", value: host.name)
                }
            } footer: {
                if let updated = usage.updatedAt {
                    Text("Updated at \(updated, format: .dateTime.hour().minute())")
                }
            }
        }
        .contentMargins(.top, 10)
        .navigationTitle(provider.name)
    }

    private func resetTime(_ date: Date, for window: AgentUsageWindow) -> some View {
        Group {
            if window.limit == .fiveHour {
                TimelineView(.periodic(from: .now, by: 60)) { context in
                    let remaining = date.timeIntervalSince(context.date)
                    if remaining >= 60 {
                        Text("Resets in \(Duration.seconds(remaining).formatted(.units(allowed: [.hours, .minutes], width: .narrow)))")
                    } else {
                        Text("Resets at \(date, format: .dateTime.hour().minute())")
                    }
                }
            } else {
                Text("Resets \(date, format: .dateTime.weekday(.wide).hour().minute())")
            }
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
    }
}

private extension AgentUsageWindow {
    var isModelLimit: Bool {
        if case .weeklyModel = limit { return true }
        return false
    }

    var label: String {
        switch limit {
        case .fiveHour: "5-hour limit"
        case .weekly: "Weekly limit"
        case .weeklyModel(let model): model
        case .other(let title): title
        }
    }
}
