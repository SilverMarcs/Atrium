import SwiftUI

struct TaskChatStatusFooter: View {
    let footer: ConversationTurns.Footer
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        switch footer {
        case .starting:
            ProgressView()
                #if os(macOS)
                .controlSize(.small)
                #endif
                .accessibilityLabel("In progress")
        case .waiting:
            Label("Needs input", systemImage: "questionmark.bubble")
                .font(.callout)
                .foregroundStyle(.secondary)
        case .activity(let name):
            if reduceMotion {
                Text(name).foregroundStyle(.secondary)
            } else {
                Text(name)
                    .fontWeight(.medium)
                    .contentTransition(.numericText())
                    .animation(.snappy(duration: 0.46, extraBounce: 0), value: name)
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
}
