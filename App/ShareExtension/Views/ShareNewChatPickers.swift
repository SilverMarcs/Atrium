import SwiftUI

/// Sends to a new chat instead of a listed one, and opens where it starts.
/// Filled while a new chat is what's picked.
struct ShareNewChatButton: View {
    let model: ShareModel
    @State private var showsPickers = false

    var body: some View {
        let isPicked = model.destination == .newChat
        Button("New Chat", systemImage: "square.and.pencil") {
            withAnimation { model.destination = .newChat }
            showsPickers = true
        }
        .tint(isPicked ? .accentColor : nil)
        .modifier(ProminentWhilePicked(isPicked: isPicked))
        .disabled(model.hosts.isEmpty || model.isSending)
        .accessibilityAddTraits(isPicked ? .isSelected : [])
        .popover(isPresented: $showsPickers) {
            ShareNewChatPickers(model: model)
                .padding(.horizontal, 20)
                .padding(.vertical, 8)
                .frame(width: 250, alignment: .leading)
                .environment(\.usesCompactNewChatPickers, true)
                .presentationCompactAdaptation(.popover)
        }
    }
}

private struct ProminentWhilePicked: ViewModifier {
    let isPicked: Bool

    func body(content: Content) -> some View {
        if isPicked {
            content.buttonStyle(.glassProminent)
        } else {
            content
        }
    }
}

/// Makes a picker's whole row open its menu.
private struct PickerRowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect)
            .opacity(configuration.isPressed ? 0.5 : 1)
    }
}

/// Where the new chat starts, as the app's new chat shows above its
/// composer: the host, the project, the checkout and the agent.
private struct ShareNewChatPickers: View {
    let model: ShareModel

    var body: some View {
        if let host = model.newChatHost, let draft = model.newChatDraft {
            VStack(alignment: .leading, spacing: 0) {
                if model.hosts.count > 1 {
                    NewChatHostPicker(hosts: model.hosts, host: host) { model.openNewChat(in: $0) }
                }
                NewChatProjectPicker(host: host, draft: draft) { model.openNewChat(in: $0) }
                NewChatCheckoutPicker(host: host, draft: draft)
                NewChatAgentPicker(host: host, draft: draft)
            }
            .menuStyle(.button)
            .buttonStyle(PickerRowButtonStyle())
            .menuIndicator(.hidden)
            // The project folder's checkout, which the checkout picker reads.
            .task(id: GitScope(workspaceID: draft.workspaceID)) {
                await host.follow(.git(GitScope(workspaceID: draft.workspaceID)))
            }
        } else {
            Text(unavailableReason)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, 8)
                .foregroundStyle(.secondary)
        }
    }

    private var unavailableReason: String {
        if model.hosts.contains(where: { $0.state == .connecting }) { return "Connecting…" }
        if !model.hosts.contains(where: \.isConnected) { return "None of your Macs can be reached right now." }
        return "Install Claude Code or Codex on your Mac and add a project to start a chat."
    }
}
