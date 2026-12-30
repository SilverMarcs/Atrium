import SwiftUI

struct TaskChatStatusFooter: View {
    let footer: ConversationTurns.Footer
    let promptID: String?
    @Environment(PromptFlights.self) private var flights
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var revealedID: String?

    var body: some View {
        // The old label may be offscreen, or the first tool may start mid-send.
        // Reserve its space but reveal it only once the new prompt is in place.
        let movingID = promptID.flatMap { flights.flight(for: $0)?.rowID }
        let hidden = movingID != nil && movingID != revealedID
        ZStack(alignment: .leading) { content }
            // Slides down to make room for the reply's first text. Other
            // moves, as below a prompt just sent, belong to the timeline.
            .animation(isBelowReply && !reduceMotion ? .smooth(duration: 0.4) : nil, value: isBelowReply)
            .opacity(hidden ? 0 : 1)
            .onChange(of: movingID, initial: true) {
                guard let movingID else { return }
                let speed = Double(PromptFlights.speed)
                withAnimation(.easeOut(duration: 0.18 / speed).delay(PromptFlights.slideDuration / speed)) {
                    revealedID = movingID
                }
            }
    }

    /// The reply above has the clock once it has something to show.
    private var isBelowReply: Bool {
        if case .activity(_, nil) = footer { true } else { false }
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
            Label("Needs input", systemImage: "questionmark.bubble")
                .font(.callout)
                .foregroundStyle(.secondary)
        case .activity(let name, let start):
            HStack(spacing: 4) {
                activity(name)
                if let start, start <= .now {
                    // Counts up by itself.
                    Text("· \(TimeDataSource<Duration>.durationOffset(to: start), format: .elapsed)")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .transition(.asymmetric(insertion: .identity, removal: .opacity.animation(.easeOut(duration: 0.15))))
                }
            }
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

extension AnyTransition {
    /// One status giving way to the next in the same place.
    static func replyStatus(reduceMotion: Bool) -> AnyTransition {
        (reduceMotion ? .opacity : AnyTransition(.blurReplace(.downUp))).animation(.smooth(duration: 0.4))
    }

    /// A live reply's first text, as the activity moves down to make room for it.
    static var replyArrival: AnyTransition {
        .asymmetric(insertion: .opacity.animation(.easeOut(duration: 0.2)), removal: .identity)
    }

    /// The activity below a reply, which fades as its turn ends.
    static var replyActivity: AnyTransition {
        .asymmetric(insertion: .identity, removal: .opacity.animation(.easeOut(duration: 0.18)))
    }
}
