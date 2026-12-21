import SwiftUI

/// Send and Stop share a filled circle inside the panel in both states.
struct ComposerBarActionButton: View {
    enum Action { case send, stop }

    let action: Action
    let isCompact: Bool
    let isEditing: Bool
    /// Whether Send runs the draft's command in the project's terminal.
    let runsInTerminal: Bool
    let followUp: SendMode?
    let isEnabled: Bool
    let isBusy: Bool
    let perform: () -> Void

    @ScaledMetric(relativeTo: .body) private var regularDiameter = ComposerBarLayout.actionDiameter
    @ScaledMetric(relativeTo: .body) private var compactDiameter: CGFloat = 22

    var body: some View {
        let diameter = isCompact ? compactDiameter : regularDiameter
        Button(role: action == .stop ? .destructive : nil) {
            guard isEnabled && !isBusy else { return }
            perform()
        } label: {
            Circle()
                .fill(action == .stop ? .red : .accentColor)
                .opacity(isDimmed ? 0.3 : 1)
                .frame(width: diameter, height: diameter)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay {
                    Group {
                        if action == .send, !isEditing, !runsInTerminal, let followUp {
                            Image(systemName: followUp.symbol)
                                .resizable()
                                .scaledToFit()
                                .frame(width: diameter / 2, height: diameter / 2)
                        } else {
                            Image(systemName: symbol)
                        }
                    }
                    .font(isCompact ? .subheadline : ComposerBarLayout.actionFont)
                    .bold(action == .send)
                    .foregroundStyle(.white)
                    .opacity(isBusy ? 0 : isDimmed ? 0.45 : 1)
                }
                .overlay {
                    if isBusy {
                        ProgressView()
                            .controlSize(.small)
                            .tint(.white)
                            // AppKit's spinner follows its appearance, ignoring tint.
                            .environment(\.colorScheme, .dark)
                    }
                }
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        #if os(macOS)
        .disabled(!isEnabled || isBusy)
        #else
        .allowsHitTesting(isEnabled && !isBusy)
        #endif
        .accessibilityLabel(isBusy ? "Sending" : title)
        .accessibilityValue(!isEnabled && !isBusy ? "Unavailable" : "")
        .help(isBusy ? "Sending" : title)
        #if os(macOS)
        .keyboardShortcut(action == .stop ? nil : KeyboardShortcut(.return, modifiers: .command))
        #endif
    }

    private var title: String {
        switch action {
        case .send: isEditing ? "Save and Continue" : runsInTerminal ? "Run in Terminal" : followUp?.title ?? "Send"
        case .stop: "Stop"
        }
    }

    private var symbol: String {
        switch action {
        case .send: isEditing ? "checkmark" : runsInTerminal ? "terminal" : "arrow.up"
        case .stop: "stop.fill"
        }
    }

    private var isDimmed: Bool { !isEnabled && !isBusy }
}
