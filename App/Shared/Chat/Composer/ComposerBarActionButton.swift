import SwiftUI

/// One Send/Stop control travels above the composer's glass between its
/// resting circle and the smaller filled circle inside the expanded panel.
struct ComposerBarActionButton: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let state: ComposerSendState
    let isExpanded: Bool
    let isEditing: Bool
    let followUp: SendMode?
    let isEnabled: Bool
    /// Shows a spinner in place of the symbol while what it sent is on its way.
    var isBusy = false
    let perform: () -> Void

    #if os(macOS)
    @ScaledMetric(relativeTo: .body) private var expandedDiameter = 26
    #else
    @ScaledMetric(relativeTo: .body) private var expandedDiameter = 34
    #endif

    private var diameter: CGFloat { isExpanded ? expandedDiameter : ComposerMetrics.restingButtonSize }

    var body: some View {
        Button(role: state == .stop ? .destructive : nil) {
            guard isEnabled, !isBusy else { return }
            perform()
        } label: {
            Circle()
                .fill(state == .stop ? .red : .accentColor)
                .opacity(fillOpacity)
                .frame(width: diameter, height: diameter)
                .frame(width: cell, height: cell)
                .overlay {
                    ComposerActionGlyph(
                        state: state,
                        isEditing: isEditing, followUp: followUp,
                        diameter: diameter
                    )
                    .foregroundStyle(state == .stop && !isExpanded ? .red : .white)
                    .opacity(isBusy ? 0 : isDimmed ? 0.45 : 1)
                }
                .overlay {
                    if isBusy { ProgressView().tint(.white) }
                }
                .font(symbolFont)
                .contentShape(.circle)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: state == .stop)
        }
        .buttonStyle(.plain)
        #if os(macOS)
        .disabled(!isEnabled)
        #else
        .allowsHitTesting(isEnabled && !isBusy)
        #endif
        .accessibilityLabel(title)
        .accessibilityValue(isBusy ? "Sending" : isEnabled ? "" : "Unavailable")
        .help(title)
        #if os(macOS)
        .keyboardShortcut(state == .stop ? nil : KeyboardShortcut(.return, modifiers: .command))
        #endif
    }

    private var title: String {
        if state == .stop { return "Stop" }
        return isEditing ? "Save and Continue" : followUp?.title ?? "Send"
    }

    private var isDimmed: Bool { !isEnabled && !isBusy }
    private var cell: CGFloat { isExpanded ? ComposerMetrics.rowHeight : ComposerMetrics.restingButtonSize }

    private var symbolFont: Font {
        #if os(macOS)
        .body
        #else
        .title3
        #endif
    }

    private var fillOpacity: Double {
        if isExpanded { return isDimmed ? 0.3 : 1 }
        return state == .stop ? 0.1 : isDimmed ? 0.12 : 0.18
    }
}

/// The symbol, or the Stop square it closes into.
private struct ComposerActionGlyph: View {
    let state: ComposerSendState
    let isEditing: Bool
    let followUp: SendMode?
    let diameter: CGFloat
    private var pointsRight: Bool { !isEditing && followUp == .steer }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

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
        let stopSize = diameter * 0.4
        let isStop = state == .stop
        symbol
            .bold()
            .frame(width: side, height: side)
            .scaleEffect(isStop ? 0 : 1, anchor: pointsRight ? .trailing : .top)
            .overlay {
                RoundedRectangle(cornerRadius: stopSize / 4)
                    .frame(width: stopSize, height: stopSize)
                    .scaleEffect(isStop ? 1 : 0.4)
                    .opacity(isStop ? 1 : 0)
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.24), value: state)
    }
}

/// Only the resting material participates in the container's glass morph.
/// The button and its symbol are separate, overlaid above this material.
struct ComposerBarActionGlass: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let state: ComposerSendState
    let isExpanded: Bool
    /// Folded into a plain circle with the rest of the composer.
    let isCollapsed: Bool
    let isEnabled: Bool

    var body: some View {
        Color.clear
            .frame(width: isExpanded ? ComposerMetrics.rowHeight : ComposerMetrics.restingButtonSize,
                   height: isExpanded ? ComposerMetrics.rowHeight : ComposerMetrics.restingButtonSize)
            .glassEffect(glass, in: .circle)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: state == .stop)
            .accessibilityHidden(true)
    }

    private var glass: Glass {
        if isExpanded { return .identity }
        if isCollapsed { return .regular }
        if state == .stop { return .regular.interactive() }
        return .regular.tint(.accentColor.opacity(!isEnabled && state == .send ? 0.3 : 1))
            .interactive(isEnabled && state == .send)
    }
}
