import SwiftMediaViewer
import SwiftUI

/// Progress notes fold into the elapsed time above the answer.
struct AssistantMessageView: View {
    let blocks: [TranscriptBlock]
    let isStreaming: Bool
    let outline: ReplyOutline
    let isReading: Bool
    /// Forks the chat through this reply; nil where it can't be forked.
    var fork: (() -> Void)?
    @State private var showsSteps = false
    /// The notes already in the steps while the reply is live. As it finishes,
    /// the rest show once more, to fold up under the header.
    @State private var foldedWhileLive: Set<String>?
    @State private var keepNotesInline = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    #if os(macOS)
    /// Written here, read only by the actions, so hovering doesn't redraw the reply.
    @State private var hover = ReplyHover()
    #endif

    init(blocks: [TranscriptBlock], isStreaming: Bool, outline: ReplyOutline, isReading: Bool, fork: (() -> Void)? = nil) {
        self.blocks = blocks
        self.isStreaming = isStreaming
        self.outline = outline
        self.isReading = isReading
        self.fork = fork
        _foldedWhileLive = State(initialValue: isStreaming ? outline.progressIDs : nil)
    }

    var body: some View {
        let reply = AssistantReply(blocks: blocks, outline: outline, isLive: isStreaming)
        // Removing commentary above the reader moves the answer even at a
        // fixed scroll offset. Keep the live document together for this visit,
        // including the first layout before onChange. Copy still uses the answer.
        let inline = !isStreaming && (isReading || keepNotesInline) ? foldedWhileLive : nil
        let sections = reply.displaySections(blocks: blocks, outline: outline, keeping: inline)
        // Its photos and videos page together, even across pages and dividers.
        SMVGallery {
            VStack(alignment: .leading, spacing: 10) {
                ReplyProgressHeader(timing: outline.timing, noteCount: reply.steps.count) {
                    showsSteps = true
                }
                ForEach(sections) { section in
                    ReplyDivider(blocks: section.opening)
                    ForEach(section.content) { block in
                        VStack(alignment: .leading, spacing: 0) {
                            if inline == nil, let notes = foldingNotes(reply.stepsAbove[block.id]) {
                                // On its way out, so it isn't part of the reply's gallery.
                                SMVGallery { MarkdownText(text: notes) }
                                    .padding(.bottom, 10)
                                    .accessibilityHidden(true)
                                    .transition(FoldUp())
                            }
                            Group {
                                if let page = block.page {
                                    ChatPageView(page: page)
                                } else if let text = block.text {
                                    let live = isStreaming && section.id == sections.last?.id && block.id == section.content.last?.id
                                    MarkdownText(text: live ? LiveReplyMarkdown.display(text) : text)
                                        .fadeReplyAppends(isLive: live)
                                }
                            }
                            // Moves with the fold, though Markdown animates nothing itself.
                            .geometryGroup()
                        }
                        // The live text gives way to the notes and answer it held, in place.
                        .transition(.identity)
                    }
                }
                if !isStreaming, reply.text != nil || fork != nil {
                    #if os(macOS)
                    ReplyActions(text: reply.text, fork: fork, hover: hover)
                    #else
                    ReplyActions(text: reply.text, fork: fork)
                        // Once the activity that was there has faded.
                        .transition(.opacity.animation(.easeOut(duration: 0.25).delay(0.2)))
                    #endif
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .sheet(isPresented: $showsSteps) {
            AssistantStepsSheet(steps: reply.steps)
        }
        #if os(macOS)
        .contentShape(.rect)
        .onHover { [hover] in hover.isHovered = $0 }
        #endif
        .onChange(of: isStreaming) {
            if isStreaming {
                foldedWhileLive = outline.progressIDs
                keepNotesInline = false
            } else if isReading {
                keepNotesInline = true
            } else {
                var fold = Transaction(animation: reduceMotion ? nil : .smooth(duration: 0.5))
                fold.foldsReplyNotes = true
                withTransaction(fold) { foldedWhileLive = nil }
            }
        }
    }

    /// The notes to fold away, while the reply that showed them finishes.
    private func foldingNotes(_ steps: [TranscriptBlock]?) -> String? {
        guard !isStreaming, let foldedWhileLive, let steps else { return nil }
        let notes = steps.filter { !foldedWhileLive.contains($0.id) }.compactMap(\.text)
        return notes.isEmpty ? nil : notes.joined(separator: "\n\n")
    }
}

extension Transaction {
    /// Set while a finished reply's notes fold away, which animates even in
    /// rows that hold still for the timeline's other animations.
    @Entry var foldsReplyNotes = false
}

/// Slides a view up out of its own frame as it leaves, as if under what's above it.
private struct FoldUp: Transition {
    func body(content: Content, phase: TransitionPhase) -> some View {
        content
            .geometryGroup()
            .visualEffect { content, geometry in
                content.offset(y: phase.isIdentity ? 0 : -geometry.size.height)
            }
            .clipped()
            .opacity(phase.isIdentity ? 1 : 0)
    }
}
