import SwiftUI

/// One Send/Stop control travels above the composer's glass between its
/// resting circle and the smaller filled circle inside the expanded panel.
struct ComposerBarActionButton: View {
    enum Action { case send, stop }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let action: Action
    let isExpanded: Bool
    let isEditing: Bool
    let followUp: SendMode?
    let isEnabled: Bool
    let isBusy: Bool
    let perform: () -> Void

    #if os(macOS)
    @ScaledMetric(relativeTo: .body) private var expandedDiameter = 26
    #else
    @ScaledMetric(relativeTo: .body) private var expandedDiameter = 34
    #endif

    private var diameter: CGFloat { isExpanded ? expandedDiameter : ComposerBarLayout.restingButtonSize }

    var body: some View {
        Button(role: action == .stop ? .destructive : nil) {
            guard isEnabled && !isBusy else { return }
            perform()
        } label: {
            Circle()
                .fill(action == .stop ? .red : .accentColor)
                .opacity(fillOpacity)
                .frame(width: diameter, height: diameter)
                .frame(width: cell, height: cell)
                .overlay {
                    if action == .stop {
                        Image(systemName: "stop.fill")
                            .foregroundStyle(isExpanded ? .white : .red)
                            .transition(.scale(scale: 0.55).combined(with: .opacity))
                    } else {
                        ComposerSendGlyph(isEditing: isEditing, followUp: followUp, isBusy: isBusy, diameter: diameter)
                            .opacity(isDimmed ? 0.45 : 1)
                            .transition(.scale(scale: 0.55).combined(with: .opacity))
                    }
                }
                .font(symbolFont)
                .contentShape(.circle)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: action)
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
        case .send: isEditing ? "Save and Continue" : followUp?.title ?? "Send"
        case .stop: "Stop"
        }
    }

    private var isDimmed: Bool { !isEnabled && !isBusy }
    private var cell: CGFloat { isExpanded ? ComposerBarLayout.rowHeight : ComposerBarLayout.restingButtonSize }

    private var symbolFont: Font {
        #if os(macOS)
        .body
        #else
        .title3
        #endif
    }

    private var fillOpacity: Double {
        if isExpanded { return isDimmed ? 0.3 : 1 }
        return action == .stop ? 0.1 : isDimmed ? 0.12 : 0.18
    }
}

/// Draw the spinner from the symbol's tip as the symbol folds into it.
private struct ComposerSendGlyph: View {
    let isEditing: Bool
    let followUp: SendMode?
    let isBusy: Bool
    let diameter: CGFloat
    private var pointsRight: Bool { !isEditing && followUp == .steer }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var startedAt: Date?

    @ViewBuilder private var symbol: some View {
        if !isEditing, let followUp {
            let size = min(diameter / 2, 20)
            Image(systemName: followUp.symbol)
                .resizable()
                .scaledToFit()
                .frame(width: size, height: size)
        } else {
            Image(systemName: isEditing ? "checkmark" : "arrow.up")
        }
    }

    var body: some View {
        let side = diameter * 0.48
        let spinning = isBusy && !reduceMotion
        TimelineView(.animation(paused: !spinning)) { context in
            // Return by the shorter arc when the send finishes mid-turn.
            let elapsed = startedAt.map { context.date.timeIntervalSince($0) } ?? 0
            let turns = (elapsed / 0.85).remainder(dividingBy: 1)
            symbol
                .bold()
                .foregroundStyle(.white)
                .frame(width: side, height: side)
                .scaleEffect(isBusy ? 0 : 1, anchor: pointsRight ? .trailing : .top)
                .overlay {
                    Circle()
                        .trim(from: 0, to: isBusy ? 0.76 : 0)
                        .stroke(.white, style: StrokeStyle(lineWidth: side * 0.14, lineCap: .round))
                        .rotationEffect(.degrees(pointsRight ? 0 : -90))
                        .scaleEffect(isBusy ? 1 : 0.8)
                        .opacity(isBusy ? 1 : 0)
                }
                .rotationEffect(.degrees(spinning ? turns * 360 : 0))
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.32), value: isBusy)
        }
        .onChange(of: isBusy, initial: true) { startedAt = isBusy ? .now : nil }
    }
}

/// Only the resting material participates in the container's glass morph.
/// The button and its symbol are separate, overlaid above this material.
struct ComposerBarActionGlass: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let action: ComposerBarActionButton.Action
    let isExpanded: Bool
    /// Folded into a plain circle with the rest of the composer.
    let isCollapsed: Bool
    let isEnabled: Bool
    let isBusy: Bool

    var body: some View {
        Color.clear
            .frame(width: isExpanded ? ComposerBarLayout.rowHeight : ComposerBarLayout.restingButtonSize,
                   height: isExpanded ? ComposerBarLayout.rowHeight : ComposerBarLayout.restingButtonSize)
            .glassEffect(glass, in: .circle)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: action)
            .accessibilityHidden(true)
    }

    private var glass: Glass {
        if isExpanded { return .identity }
        if isCollapsed { return .regular }
        if action == .send {
            return .regular.tint(.accentColor.opacity(!isEnabled && !isBusy ? 0.3 : 1))
                .interactive(isEnabled && !isBusy)
        }
        return .regular.interactive()
    }
}
