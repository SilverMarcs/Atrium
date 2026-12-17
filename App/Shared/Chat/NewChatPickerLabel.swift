import SwiftUI

/// Compact labels wrap together while retaining full-size touch targets.
struct NewChatPickerLabel<Icon: View>: View {
    @ScaledMetric(relativeTo: .body) private var iconSize = 17
    @Environment(\.isEnabled) private var isEnabled
    let title: String
    @ViewBuilder let icon: () -> Icon

    var body: some View {
        HStack(spacing: 6) {
            icon()
                .frame(width: iconSize, height: iconSize)
                .accessibilityHidden(true)
            Text(title)
                .lineLimit(1)
                .truncationMode(.middle)
            if isEnabled {
                Image(systemName: "chevron.down")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
        }
        .font(.body.weight(.medium))
        #if os(macOS)
        .frame(minHeight: 30)
        #else
        .frame(minHeight: 44)
        #endif
        .contentShape(.rect)
    }
}
