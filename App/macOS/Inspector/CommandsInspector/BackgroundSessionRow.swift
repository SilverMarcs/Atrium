import SwiftUI

/// One running agent background shell session in the Commands inspector list.
struct BackgroundSessionRow: View {
    let session: WireBackgroundSession
    let provider: AgentProviderInfo
    let stop: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            ProviderIcon(provider: provider)
                .font(.callout)
                .frame(width: 18)
            Text(session.title)
                .font(.callout)
                .lineLimit(1)
            ProgressView()
                .controlSize(.mini)
                .frame(width: 14, height: 14)
            Spacer(minLength: 0)
            if session.canStop {
                Button("Stop", systemImage: "stop.fill", action: stop)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
            }
        }
        .padding(.horizontal, 5)
        .help(session.command)
        .contextMenu {
            if session.canStop {
                Button("Stop", systemImage: "stop.fill", action: stop)
            }
        }
    }
}
