import SwiftUI

/// What's being shared above a message field and Send, shaped like
/// the app's composer.
struct ShareComposer: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Bindable var model: ShareModel
    /// Whether the keyboard is up for the search field.
    let isSearchFocused: Bool
    @FocusState private var isFocused: Bool

    private var isAboveKeyboard: Bool { isFocused || isSearchFocused }
    /// Everything above the field starts where the field does.
    private var margin: CGFloat { ComposerMetrics.margin(isExpanded: isAboveKeyboard) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let error = model.errorMessage {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .padding(.horizontal, margin)
                    .padding(.top, 8)
            }
            if model.isLoadingContent {
                ProgressView()
                    .frame(width: ComposerAttachmentThumbnail.size, height: ComposerAttachmentThumbnail.size)
                    .padding(.horizontal, margin)
                    .padding(.top, 8)
            } else if !model.images.isEmpty || !model.files.isEmpty {
                ShareAttachmentStrip(model: model, margin: margin)
            }
            ComposerInlineBar(isFocused: $isFocused, isAboveKeyboard: isAboveKeyboard, growsIntoPanel: true) {
                TextField(placeholder, text: $model.text, axis: .vertical)
                    .lineLimit(1...4)
            } action: {
                ComposerInlineSendButton(isExpanded: isAboveKeyboard, isEnabled: model.canSend, isSending: model.isSending) {
                    Task { await model.send() }
                }
            }
        }
        .animation(ComposerMetrics.expansionAnimation(reduceMotion: reduceMotion), value: isAboveKeyboard)
    }

    private var placeholder: String {
        switch model.destination {
        case .chat(let ref): model.chat(ref).map { "Message \($0.task.title)" } ?? "Add a message"
        case .newChat:
            model.newChatDraft.flatMap { model.newChatHost?.workspace($0.workspaceID) }.map { "New chat in \($0.name)" } ?? "Start a new chat"
        case nil: "Add a message"
        }
    }
}

/// The attached images and files, each with a button to leave it out.
private struct ShareAttachmentStrip: View {
    let model: ShareModel
    let margin: CGFloat

    var body: some View {
        // Scrolls only when it has to, as a scroll view would take touches
        // meant for the list across the whole width.
        ViewThatFits(in: .horizontal) {
            attachments
            ScrollView(.horizontal) { attachments }
                .scrollIndicators(.hidden)
        }
        .padding(.top, 8)
        .disabled(model.isSending)
    }

    private var attachments: some View {
        HStack {
            ForEach(model.images) { image in
                Group {
                    if let preview = image.preview {
                        Image(decorative: preview, scale: 1)
                            .resizable()
                            .scaledToFill()
                    } else {
                        Color.secondary
                    }
                }
                .frame(width: ComposerAttachmentThumbnail.size, height: ComposerAttachmentThumbnail.size)
                .clipShape(.rect(cornerRadius: ComposerAttachmentThumbnail.cornerRadius))
                .accessibilityLabel("Attached image")
                .overlay(alignment: .topTrailing) {
                    ComposerAttachmentRemoveButton {
                        withAnimation { model.remove(image) }
                    }
                }
            }
            ForEach(model.files) { file in
                ComposerFileThumbnail(file: file) {
                    withAnimation { model.remove(file) }
                }
            }
        }
        .padding(.horizontal, margin)
    }
}
