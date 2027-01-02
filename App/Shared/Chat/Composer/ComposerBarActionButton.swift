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
    let perform: () -> Void

    #if os(macOS)
    @ScaledMetric(relativeTo: .body) private var expandedDiameter = 26
    #else
    @ScaledMetric(relativeTo: .body) private var expandedDiameter = 34
    #endif

    private var diameter: CGFloat { isExpanded ? expandedDiameter : ComposerMetrics.restingButtonSize }

    var body: some View {
        Button(role: state == .stop ? .destructive : nil) {
            guard isEnabled, !state.isBusy else { return }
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
                    .opacity(isDimmed ? 0.45 : 1)
                }
                .font(symbolFont)
                .contentShape(.circle)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: state == .stop)
        }
        .buttonStyle(.plain)
        #if os(macOS)
        .disabled(!isEnabled || state.isBusy)
        #else
        .allowsHitTesting(isEnabled && !state.isBusy)
        #endif
        .accessibilityLabel(title)
        .accessibilityValue(isDimmed ? "Unavailable" : "")
        .help(title)
        #if os(macOS)
        .keyboardShortcut(state == .stop ? nil : KeyboardShortcut(.return, modifiers: .command))
        #endif
    }

    private var title: String {
        if state == .transcribing { return "Transcribing" }
        if state == .sending { return "Sending" }
        if state == .stop { return "Stop" }
        return isEditing ? "Save and Continue" : followUp?.title ?? "Send"
    }

    private var isDimmed: Bool { !isEnabled && !state.isBusy }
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

/// The arrow contracts to its tip, drawing a ring that fills in to become Stop.
private struct ComposerActionGlyph: View {
    let state: ComposerSendState
    let isEditing: Bool
    let followUp: SendMode?
    let diameter: CGFloat
    private var pointsRight: Bool { !isEditing && followUp == .steer }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var spin: (start: Date, origin: Double, end: Date?)?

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
        let showsSymbol = state == .send
        // A small overlap keeps the center solid through pixel rounding.
        let lineWidth = isStop ? stopSize / 2 + 0.25 : side * 0.11
        let ringSide = (isStop ? stopSize : side) - lineWidth
        let origin = pointsRight ? 0.0 : -90.0
        TimelineView(.animation(paused: !state.isBusy || reduceMotion)) { context in
            let elapsed = spin.map { ($0.end ?? context.date).timeIntervalSince($0.start) } ?? 0
            let turns = reduceMotion ? 0 : max(0, elapsed) / 0.86
            let angle = (spin?.origin ?? origin) + turns * 360
            // Carry the current momentum to the next upright square. On
            // failure, unwind only the shortest distance back to the tip.
            let rotation: Double = switch state {
            case .transcribing, .sending: angle
            case .stop: ceil(angle / 90) * 90
            case .send: origin + ((angle - origin) / 360).rounded() * 360
            }
            let arc = 0.71 - 0.09 * cos(turns * .pi)
            symbol
                .bold()
                .frame(width: side, height: side)
                .scaleEffect(showsSymbol ? 1 : 0, anchor: pointsRight ? .trailing : .top)
                // Keep the shrinking arrowhead attached to the moving stroke.
                .rotationEffect(.degrees(state.isBusy ? turns.remainder(dividingBy: 1) * 360 : 0))
                .overlay {
                    // Closing the gap and thickening this same stroke fills
                    // the square without crossfading two different symbols.
                    RoundedRectangle(cornerRadius: isStop ? 0 : ringSide / 2, style: .circular)
                        .trim(from: 0, to: showsSymbol ? 0 : isStop ? 1 : arc)
                        .stroke(style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round))
                        .frame(width: ringSide, height: ringSide)
                        .rotationEffect(.degrees(rotation))
                        .opacity(showsSymbol ? 0 : 1)
                }
                .animation(reduceMotion ? nil : .smooth(duration: 0.25), value: showsSymbol)
                .animation(reduceMotion ? nil : .spring(duration: 0.28, bounce: 0.1), value: isStop)
        }
        // Transcription and delivery share one clock, even if the keyboard
        // closes or the follow-up symbol changes while the ring is spinning.
        .onChange(of: state.isBusy, initial: true) {
            if state.isBusy { spin = (.now, origin, nil) }
            else { spin?.end = .now }
        }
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
