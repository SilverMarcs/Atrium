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

    private var diameter: CGFloat { isExpanded ? expandedDiameter : ComposerBarLayout.restingButtonSize }

    var body: some View {
        Button(role: state == .stop ? .destructive : nil) {
            guard isEnabled && !isBusy else { return }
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
        .disabled(!isEnabled || isBusy)
        #else
        .allowsHitTesting(isEnabled && !isBusy)
        #endif
        .accessibilityLabel(isBusy ? "Sending" : title)
        .accessibilityValue(!isEnabled && !isBusy ? "Unavailable" : "")
        .help(isBusy ? "Sending" : title)
        #if os(macOS)
        .keyboardShortcut(state == .stop ? nil : KeyboardShortcut(.return, modifiers: .command))
        #endif
    }

    private var isBusy: Bool { state == .sending }

    private var title: String {
        if state == .stop { return "Stop" }
        return isEditing ? "Save and Continue" : followUp?.title ?? "Send"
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
        return state == .stop ? 0.1 : isDimmed ? 0.12 : 0.18
    }
}

/// Draw the spinner from the symbol's tip, then close it into the Stop square.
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
        let showsSymbol = state == .send
        let isStop = state == .stop
        let lineWidth = isStop ? stopSize / 2 : side * 0.105
        let ringSide = (isStop ? stopSize : side) - lineWidth
        let spinning = state == .sending && !reduceMotion
        let origin = pointsRight ? 0.0 : -90.0
        TimelineView(.animation(paused: !spinning)) { context in
            let elapsed = spin.map { ($0.end ?? context.date).timeIntervalSince($0.start) } ?? 0
            let turns = reduceMotion ? 0 : elapsed / 0.85
            let angle = (spin?.origin ?? origin) + turns * 360
            // Keep rotation continuous across turns. Stop at the next upright
            // square, or return to the arrow's tip by the shortest arc.
            let rotation: Double = switch state {
            case .sending: angle
            case .stop: ceil(angle / 90) * 90
            case .send: origin + ((angle - origin) / 360).rounded() * 360
            }
            symbol
                .bold()
                .frame(width: side, height: side)
                .scaleEffect(showsSymbol ? 1 : 0, anchor: pointsRight ? .trailing : .top)
                .rotationEffect(.degrees(spinning ? turns.remainder(dividingBy: 1) * 360 : 0))
                .overlay {
                    // At Stop the stroke meets in the middle and fills the square.
                    RoundedRectangle(cornerRadius: isStop ? 0 : side / 2, style: .circular)
                        .trim(from: 0, to: isStop ? 1 : showsSymbol ? 0 : 0.76)
                        .stroke(style: StrokeStyle(
                            lineWidth: lineWidth,
                            lineCap: .round, lineJoin: .round
                        ))
                        .frame(width: ringSide, height: ringSide)
                        .rotationEffect(.degrees(rotation))
                        .scaleEffect(showsSymbol ? 0.8 : 1)
                        .opacity(showsSymbol ? 0 : 1)
                }
                .animation(reduceMotion ? nil : .easeInOut(duration: state == .sending ? 0.32 : 0.24), value: state)
        }
        .onChange(of: state, initial: true) {
            switch state {
            case .send: spin = nil
            case .sending: spin = (.now, origin, nil)
            case .stop: spin?.end = .now
            }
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
            .frame(width: isExpanded ? ComposerBarLayout.rowHeight : ComposerBarLayout.restingButtonSize,
                   height: isExpanded ? ComposerBarLayout.rowHeight : ComposerBarLayout.restingButtonSize)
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
