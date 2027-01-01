import SwiftUI
#if os(macOS)
import AppKit
#endif

/// A prominent menu label that keeps its indicator beside the selected value.
struct NewChatPickerLabel<Icon: View>: View {
    #if os(macOS)
    @ScaledMetric(relativeTo: .body) private var iconSize = 16 * 1.2
    @ScaledMetric(relativeTo: .body) private var textSize = NSFont.systemFontSize * 1.2
    #else
    @Environment(\.usesCompactNewChatPickers) private var isCompact
    @ScaledMetric(relativeTo: .title3) private var regularIconSize = 24
    @ScaledMetric(relativeTo: .body) private var compactIconSize = 20
    private var iconSize: CGFloat { isCompact ? compactIconSize : regularIconSize }
    #endif
    let title: String
    @ViewBuilder let icon: () -> Icon

    var body: some View {
        HStack {
            Label {
                Text(title)
                    .lineLimit(1)
                    .truncationMode(.middle)
            } icon: {
                icon()
                    .frame(width: iconSize, height: iconSize)
                    .accessibilityHidden(true)
            }
            .labelStyle(.titleAndIcon)
            Image(systemName: "chevron.up.chevron.down")
                .font(.footnote)
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
        }
        #if os(macOS)
        .font(.system(size: textSize))
        .padding(.vertical, 7)
        #else
        .font(isCompact ? .body : .title3)
        .frame(minHeight: isCompact ? 44 : 53)
        #endif
        .contentShape(.rect)
    }
}

#if os(iOS)
extension EnvironmentValues {
    /// Shows the new chat's pickers at the size of a menu's rows, as in a
    /// popover, rather than as the new chat's own content.
    @Entry var usesCompactNewChatPickers = false
}
#endif
