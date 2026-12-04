import SwiftMarkdownView
import SwiftUI

/// An agent's reply. One chip above its text counts every tool call folded
/// behind it. While it's being written, all notes stay in the timeline.
/// Once finished, a reply from an agent whose replies fold keeps only its
/// closing text, and every step before it folds: the notes minimize into
/// the chip, then a closing text that wasn't on screen yet fades in under it.
/// The chip only opens when there is folded text to read or an agent
/// reported back. Pages the agent showed sit between the chip and the text. Once finished, Copy and Fork sit below it.
struct AssistantMessageView: View {
    let blocks: [TranscriptBlock]
    let isStreaming: Bool
    @Environment(\.foldsReplies) private var foldsReplies
    /// Forks the chat through this reply; nil where it can't be forked.
    var fork: (() -> Void)?
    /// The reply finishing in front of the reader, from the moment it ends
    /// until its notes have folded away.
    @State private var fold: ReplyFold?
    /// Counts folds of notes, to swell the chip as each one lands.
    @State private var absorbs = 0
    /// Where the chip is, for the notes to minimize into. Written without
    /// updating the reply, since only a fold starting reads it.
    @State private var chip = ChipSpot()
    #if os(macOS)
    /// Written here, read only by the actions, so hovering doesn't redraw the reply.
    @State private var hover = ReplyHover()
    #endif

    var body: some View {
        let reply = AssistantReply(blocks: blocks, folds: foldsReplies && !isStreaming)
        let phase = fold?.phase
        // Until the notes land, the chip stays as it was on screen as the reply ended.
        let chipReply = phase != nil && phase != .landed ? AssistantReply(blocks: blocks, folds: false) : reply
        let isFolding = phase == .folding || phase == .landed
        let notes = isFolding ? fold?.notes : nil
        let text = phase == .preparing ? fold?.shownText : reply.text
        VStack(alignment: .leading, spacing: 10) {
            // One chip for both states, so steps opened mid-turn stay open as it ends.
            if chipReply.hasStepsToRead || chipReply.toolCount > 0 {
                AssistantStepsButton(steps: chipReply.steps, opens: chipReply.hasStepsToRead, absorbs: absorbs)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(FoldingNotes.space)) } action: { [chip] in
                        chip.frame = $0
                    }
                    // The notes slip behind it.
                    .zIndex(1)
            }
            ForEach(reply.pages) { block in
                if let page = block.page {
                    ChatPageView(page: page)
                }
            }
            // The notes take the space between them and the text along as they close.
            if notes != nil || text != nil {
                VStack(alignment: .leading, spacing: 0) {
                    if let notes {
                        // The chip's leading symbols, which stay put as it grows into a button.
                        FoldingNotes(text: notes, target: CGPoint(x: chip.frame.minX + 24, y: chip.frame.midY))
                            .transition(.identity)
                    }
                    // The shown notes read as one document, so they select together.
                    if let text {
                        let hidden = phase == .folding && fold?.revealsClosing == true
                        MarkdownText(text: text)
                            .opacity(hidden ? 0 : 1)
                            .offset(y: hidden ? 8 : 0)
                            // Hides at once as the fold starts, then fades in as the notes land.
                            .animation(hidden ? nil : .smooth(duration: FoldingNotes.reveal), value: hidden)
                    }
                }
            }
            if !isStreaming, fold == nil, reply.text != nil || fork != nil {
                #if os(macOS)
                ReplyActions(text: reply.text, fork: fork, hover: hover)
                #else
                ReplyActions(text: reply.text, fork: fork)
                #endif
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .coordinateSpace(.named(FoldingNotes.space))
        #if os(macOS)
        .contentShape(.rect)
        .onHover { [hover] in hover.isHovered = $0 }
        #endif
        #if os(iOS)
        .animation(.default, value: isStreaming)
        #endif
        .onChange(of: ShownReply(text: isStreaming ? reply.text : nil, isStreaming: isStreaming)) { old, new in
            if new.isStreaming {
                fold = nil
            } else if old.isStreaming, foldsReplies {
                prepareFold(shownText: old.text, closingText: reply.text)
            }
        }
        // Formats what the fold shows first, so the notes and closing text
        // swap in on the frame it starts, not after a render.
        .markdownPrerender(phase == .preparing ? fold?.texts ?? [] : [], perform: startFold)
        // The style the notes and closing text show in, which the prerender must match.
        .chatMarkdownStyle()
        // The chip takes the notes in as they land, while it swells, so its
        // new symbols and chevron arrive with them; a closing text that just
        // arrived shows then, once the notes have cleared its spot.
        .task(id: isFolding) {
            guard let fold, fold.phase != .preparing else { return }
            if fold.phase == .folding {
                if fold.notes != nil {
                    try? await Task.sleep(for: .seconds(FoldingNotes.landing))
                    guard !Task.isCancelled else { return }
                }
                self.fold?.phase = .landed
            }
            try? await Task.sleep(for: .seconds(FoldingNotes.settling))
            guard !Task.isCancelled else { return }
            self.fold = nil
        }
    }

    /// Folds what this reply showed as it ended. A reply the turn's later
    /// replies merge into as it ends, after a steer, folds only its own
    /// notes: theirs left with their rows.
    private func prepareFold(shownText: String?, closingText: String?) {
        let showedClosing = closingText.map { shownText?.hasSuffix($0) == true } ?? false
        let notes = showedClosing
            ? shownText?.dropLast(closingText?.count ?? 0).trimmingCharacters(in: .whitespacesAndNewlines)
            : shownText
        let revealsClosing = closingText != nil && !showedClosing
        guard notes?.isEmpty == false || revealsClosing else { return }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            let notes = notes?.isEmpty == false ? notes : nil
            fold = ReplyFold(
                shownText: shownText, notes: notes, revealsClosing: revealsClosing,
                texts: [notes, closingText].compactMap(\.self))
        }
    }

    /// Swaps the notes and closing text in, then lets them animate: each
    /// animated view carries its own animation, since the Mac timeline's rows
    /// turn off the animations of transactions passing through them.
    private func startFold() {
        guard fold?.phase == .preparing else { return }
        fold?.phase = .folding
        if fold?.notes != nil { absorbs += 1 }
    }
}

/// What the reply shows while it runs, watched for the moment it ends.
private struct ShownReply: Equatable {
    let text: String?
    let isStreaming: Bool
}

extension EnvironmentValues {
    /// Whether the chat's finished replies fold their notes into their steps.
    @Entry var foldsReplies = true
}

/// A reply that just finished, folding the notes it showed into its chip.
private struct ReplyFold {
    /// All the reply showed as it ended, kept up until the fold starts.
    let shownText: String?
    /// The notes minimizing into the chip.
    let notes: String?
    /// Whether the closing text wasn't on screen yet, so it fades in.
    let revealsClosing: Bool
    /// What's formatted before the fold starts.
    let texts: [String]
    var phase = Phase.preparing

    enum Phase {
        /// Kept as it was on screen while the notes and closing text format.
        case preparing
        /// The notes minimize into the chip.
        case folding
        /// The chip has taken the notes in, and the closing text shows.
        case landed
    }
}

/// Where a reply's steps chip sits in the reply.
@MainActor private final class ChipSpot {
    var frame = CGRect.zero
}
