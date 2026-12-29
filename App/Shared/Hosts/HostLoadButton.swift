import SwiftUI

/// Explains what a listed host's sustained CPU load means for its chats.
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
                Text(title).fontWeight(.semibold)
                Text("Chats may respond slowly. Agents’ commands run at lower priority until CPU usage drops.")
                    .foregroundStyle(.secondary)
            }
            .font(.callout)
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
