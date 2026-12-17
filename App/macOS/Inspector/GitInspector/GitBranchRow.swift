import SwiftUI

struct GitBranchRow: View {
    let name: String
    var subtitle: String?
    let icon: String
    let isCurrent: Bool

    var body: some View {
        HStack {
            Image(systemName: isCurrent ? "checkmark.circle.fill" : icon)
                .foregroundStyle(isCurrent ? Color.accentColor : .secondary)
            VStack(alignment: .leading) {
                Text(name)
                    .lineLimit(1)
                if let subtitle {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(subtitle)
                }
            }
            Spacer()
        }
        .contentShape(.rect)
        .padding(.vertical, 2)
    }
}
