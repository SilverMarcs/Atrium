import SwiftUI

/// Says in the chat list's toolbar that a listed host's CPU is saturated, and
/// what that means for its chats.
struct HostLoadButton: View {
    let hosts: [HostClient]
    @State private var isExplaining = false

    var body: some View {
        Button {
            isExplaining.toggle()
        } label: {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .accessibilityLabel(title)
        }
        .help(title)
        .popover(isPresented: $isExplaining) {
            VStack(alignment: .leading, spacing: 8) {
                Text(title).font(.headline)
                Text("Chats may respond slowly. Agents’ commands run at lower priority until CPU usage drops.")
                    .foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(width: 260, alignment: .leading)
            .padding()
            .presentationCompactAdaptation(.popover)
        }
    }

    private var title: String {
        "\(hosts.map(\.name).formatted(.list(type: .and))) \(hosts.count == 1 ? "is" : "are") overloaded"
    }
}
