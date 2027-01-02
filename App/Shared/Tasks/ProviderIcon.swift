import SwiftUI

/// An agent's symbol in its color, or grayed out when its task has no live session.
struct ProviderIcon: View {
    let provider: AgentProviderInfo
    var isLive = true

    var body: some View {
        icon
            .foregroundStyle(isLive ? provider.iconColor : .secondary)
            .accessibilityLabel(provider.name)
    }

    @ViewBuilder
    private var icon: some View {
        if let image = provider.hostImage {
            // A picture takes the size and place a symbol has in the text around it.
            Image(systemName: "circle.fill")
                .hidden()
                .overlay { image.resizable().scaledToFit() }
                .accessibilityElement()
                .accessibilityAddTraits(.isImage)
        } else {
            provider.image
        }
    }
}
