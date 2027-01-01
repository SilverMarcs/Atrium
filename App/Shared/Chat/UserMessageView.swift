import SwiftUI

/// A prompt in the timeline, including the images that fly in with its bubble
/// and the files it was sent with.
struct UserMessageView: View {
    static let imageGap: CGFloat = 6
    #if os(macOS)
    static let bubbleInset: CGFloat = 160
    #else
    static let bubbleInset: CGFloat = 60
    #endif

    let text: String
    var questionAnswers: [TranscriptQuestionAnswer]?
    var images: [Data] = []
    /// The prompt in its task's transcript, whose images open as they were
    /// sent from its host, rather than as the previews the transcript carries.
    /// Nil for a prompt still on its way, whose images are the ones it sends.
    var messageID: String?
    var isFromAgent = false
    var edit: PromptAction?
    var fork: PromptAction?
    /// The timeline row of a prompt sent from here, whose bubble can fly in.
    var flightRowID: String?
    /// Shown in place of text still on its way, such as dictation.
    var placeholder: String?
    @Environment(\.chatMedia) private var media
    @Environment(PromptFlights.self) private var flights: PromptFlights?
    @State private var viewedImages: ViewedImages?
    /// Names a sending prompt's images for the viewer, which zooms out of their thumbnails.
    @State private var imagesID = UUID()
    @Namespace private var namespace

    var body: some View {
        // Files sent with the prompt are references in its text.
        let attached = PromptReference.files(in: text)
        // Dictation that's ready shows once its bubble opens around it.
        let held = flightRowID.flatMap { flights?.held[$0] }
        let shownText = held?.text ?? attached.text
        let placeholder = held == nil ? placeholder : PromptBubble.dictationPlaceholder
        VStack(alignment: .trailing, spacing: Self.imageGap) {
            if !images.isEmpty {
                HStack(spacing: PromptImageThumbnail.spacing) {
                    let originals = originalURLs
                    let urls = originals ?? PromptImageLoan.urls(id: imagesID, count: images.count)
                    ForEach(images.enumerated(), id: \.offset) { index, data in
                        Button {
                            viewedImages = originals.map { ViewedImages(urls: $0, startIndex: index, previews: images) }
                                ?? ViewedImages(prompt: images, id: imagesID, startIndex: index)
                        } label: {
                            PromptPreview(data: data, host: media?.host, taskID: media?.taskID,
                                          messageID: messageID, index: index)
                        }
                        .buttonStyle(.plain)
                        #if os(iOS)
                        .matchedTransitionSource(id: urls[index], in: namespace) {
                            $0.clipShape(.rect(cornerRadius: PromptImageThumbnail.cornerRadius))
                        }
                        #endif
                    }
                }
                .contextMenu { PromptContextMenu(text: attached.text, edit: edit, fork: fork) }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
            if !attached.paths.isEmpty {
                PromptFileChips(paths: attached.paths, isFromAgent: isFromAgent)
                    .contextMenu { PromptContextMenu(text: attached.text, edit: edit, fork: fork) }
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.leading, Self.bubbleInset)
            }
            if shownText.isEmpty, let placeholder {
                PromptBubble(text: placeholder, isPlaceholder: true)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.leading, Self.bubbleInset)
            } else if !shownText.isEmpty {
                PromptBubble(text: shownText, questionAnswers: questionAnswers, isFromAgent: isFromAgent)
                // Menu sits on the bubble itself so iOS lifts just the bubble, not the full-width row.
                #if os(iOS)
                .contentShape(.contextMenuPreview, .rect(cornerRadius: PromptBubble.cornerRadius))
                #endif
                .contextMenu { PromptContextMenu(text: attached.text, edit: edit, fork: fork) }
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.leading, Self.bubbleInset)
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .modifier(PromptFlightTarget(rowID: flightRowID))
        .textSelection(.enabled)
        .imageViewer($viewedImages, namespace: namespace)
    }

    /// The images as the host has them, for a prompt in its task's transcript.
    private var originalURLs: [URL]? {
        guard let messageID, let media else { return nil }
        let urls = images.indices.compactMap { media.url(of: .prompt(messageID: messageID, index: $0)) }
        return urls.count == images.count ? urls : nil
    }
}

/// Editing a prompt, or forking the chat before it, from its bubble's menu.
/// Whether it's allowed is read when the menu shows, so a send elsewhere in
/// the chat doesn't update every bubble that offers it.
struct PromptAction {
    let isEnabled: @MainActor () -> Bool
    let perform: @MainActor () -> Void
}

private struct PromptContextMenu: View {
    let text: String
    let edit: PromptAction?
    let fork: PromptAction?

    var body: some View {
        if let edit {
            Button("Edit", systemImage: "pencil", action: edit.perform)
                .disabled(!edit.isEnabled())
        }
        if let fork {
            Button("Fork from Here", systemImage: "arrow.triangle.branch", action: fork.perform)
                .disabled(!fork.isEnabled())
        }
        if !text.isEmpty {
            Button("Copy", systemImage: "doc.on.doc") { Pasteboard.copy(text) }
        }
    }
}
