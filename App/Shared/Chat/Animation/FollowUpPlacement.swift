import SwiftUI

/// Tells `PromptFlights` what it needs to place a prompt as it's sent.
struct FollowUpPlacement: ViewModifier {
    @Environment(PromptFlights.self) private var flights
    let anchorSpace: TimelineAnchorSpace
    /// The gap between the newest message and a prompt sent now.
    let endGap: CGFloat
    let footer: ConversationTurns.Footer?
    /// The chat's first message, if it's a prompt.
    let firstPromptID: String?

    func body(content: Content) -> some View {
        content
            .onChange(of: ObjectIdentifier(anchorSpace), initial: true) {
                flights.anchorSpace = anchorSpace
            }
            .onChange(of: endGap, initial: true) { flights.endGap = endGap }
            .onChange(of: footer, initial: true) { flights.footer = footer }
            .onChange(of: firstPromptID, initial: true) { anchorSpace.firstPromptID = firstPromptID }
    }
}
