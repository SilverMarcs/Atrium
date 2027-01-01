import SwiftUI

struct TaskChatStatusFooter: View {
    let footer: ConversationTurns.Footer
    let promptID: String?
    @Environment(PromptFlights.self) private var flights
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.agentRequestReview) private var review
    @State private var revealedFlight: ObjectIdentifier?
    /// The growing prompt the status has already moved below.
    @State private var settledGrowth: ObjectIdentifier?

    var body: some View {
        // The old label may be offscreen, or the first tool may start mid-send.
        // Reserve its space but reveal it only once the new prompt is in place.
        let flight = promptID.flatMap { flights.flight(for: $0) }
        // One that stays below its prompt's copy moves with it instead.
        let moving = flight.flatMap { $0.footerShift == nil ? ObjectIdentifier($0) : nil }
        let hidden = moving != nil && moving != revealedFlight
        // The prompt's row has its final size already. Move down along with the edge of its copy.
        let growth = flight?.footerShift == nil ? nil : flight.map(ObjectIdentifier.init)
        let shift = growth == settledGrowth ? 0 : flight?.footerShift ?? 0
        ZStack(alignment: .leading) { content }
            // A refreshed transcript can insert several rows at once. Let the
            // timeline place the footer and keep label animations inside it.
            .geometryGroup()
            .opacity(hidden ? 0 : 1)
            .scaleEffect(hidden && flight?.status == nil ? 0.5 : 1, anchor: .leading)
            .offset(y: -shift)
            .background { TimelineMarker(flights: flights, view: \.statusMarker) }
            .onChange(of: growth, initial: true) {
                withAnimation(growth == nil ? nil : .spring(
                    response: PromptFlights.response / Double(PromptFlights.speed), dampingFraction: 1
                )) { settledGrowth = growth }
            }
            .onChange(of: moving, initial: true) {
                guard let moving else { return revealedFlight = nil }
                // Once the prompt has nearly landed, it grows in, as
                // Messages shows Delivered.
                let speed = Double(PromptFlights.speed)
                // One whose picture slid there takes over in place.
                let reveal: Animation = flight?.status == nil
                    ? .spring(response: 0.28 / speed, dampingFraction: 1).delay(0.35 / speed)
                    : .linear(duration: PromptFlights.statusFade / speed).delay(PromptFlights.statusHandoff / speed)
                withAnimation(reveal) {
                    revealedFlight = moving
                }
            }
    }

    @ViewBuilder private var content: some View {
        switch footer {
        case .starting:
            ProgressView()
                #if os(macOS)
                .controlSize(.small)
                #endif
                .accessibilityLabel("In progress")
                .transition(.replyStatus(reduceMotion: reduceMotion))
        case .waiting:
            // A request set aside opens again from here, where reading ends.
            if let review {
                // Text in the request's color, where the status was, rather than a chip.
                Button(review.kind.reviewLabel, systemImage: review.kind.symbolName, action: review.open)
                    .font(.callout)
                    .buttonStyle(.plain)
                    .foregroundStyle(review.kind.color)
                    .opacity(review.isEnabled ? 1 : 0.5)
                    .disabled(!review.isEnabled)
                    .transition(.replyStatus(reduceMotion: reduceMotion))
            } else {
                Label("Needs input", systemImage: "questionmark.bubble")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        case .activity(let name, let start):
            ActivityLabel(start: start) { activity(name) }
            // The time moves along as the name changes length.
            .animation(reduceMotion ? nil : .snappy(duration: 0.46, extraBounce: 0), value: name)
            .accessibilityElement(children: .combine)
            .transition(.replyStatus(reduceMotion: reduceMotion))
        }
    }

    @ViewBuilder private func activity(_ name: String) -> some View {
        if reduceMotion {
            Text(name).foregroundStyle(.secondary)
        } else {
            Text(name)
                .contentTransition(.numericText())
                .mask {
                    KeyframeAnimator(initialValue: -0.55, repeating: true) { x in
                        LinearGradient(colors: [.black.opacity(0.52), .black, .black.opacity(0.52)],
                                       startPoint: UnitPoint(x: x - 0.55, y: 0),
                                       endPoint: UnitPoint(x: x + 0.55, y: 0))
                    } keyframes: { _ in
                        LinearKeyframe(1.55, duration: 1.85)
                    }
                }
                .clipped()
        }
    }
}

/// What the agent is doing, and for how long.
struct ActivityLabel<Name: View>: View {
    let start: Date?
    @ViewBuilder let name: Name

    var body: some View {
        HStack(spacing: 4) {
            name
            if let start, start <= .now {
                // Counts up by itself.
                Text("· \(TimeDataSource<Duration>.durationOffset(to: start), format: .elapsed)")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .transition(.asymmetric(insertion: .identity, removal: .opacity.animation(.easeOut(duration: 0.15))))
            }
        }
    }
}

extension AnyTransition {
    /// One status giving way to the next in the same place.
    static func replyStatus(reduceMotion: Bool) -> AnyTransition {
        (reduceMotion ? .opacity : AnyTransition(.blurReplace(.downUp))).animation(.smooth(duration: 0.4))
    }

    /// A live reply's first text fades in above the activity.
    static var replyArrival: AnyTransition {
        .asymmetric(insertion: .opacity.animation(.easeOut(duration: 0.2)), removal: .identity)
    }
}

/// The activity below a reply fades as its turn ends. A send can move it to
/// another part of the timeline instead, where only the new one shows.
struct ReplyActivityTransition: Transition {
    let flights: PromptFlights

    func body(content: Content, phase: TransitionPhase) -> some View {
        content
            .opacity(phase == .didDisappear ? 0 : 1)
            .animation(flights.isSending ? nil : .easeOut(duration: 0.18), value: phase == .didDisappear)
    }
}
