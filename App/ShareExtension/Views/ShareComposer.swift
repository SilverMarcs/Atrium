import SwiftUI

/// What's being shared above a message field and Send, in the glass of the
/// app's composer.
struct ShareComposer: View {
    @Bindable var model: ShareModel

    private static let rowHeight: CGFloat = 48

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let error = model.errorMessage {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .padding(.horizontal, 20)
                    .padding(.top, 8)
            }
            if model.isLoadingContent {
                ProgressView()
                    .frame(width: ComposerAttachmentThumbnail.size, height: ComposerAttachmentThumbnail.size)
                    .padding(.horizontal, 12)
                    .padding(.top, 8)
            } else if !model.images.isEmpty || !model.files.isEmpty {
                ShareAttachmentStrip(model: model)
            }
            GlassEffectContainer(spacing: 0) {
                HStack(alignment: .bottom, spacing: 8) {
                    TextField(placeholder, text: $model.text, axis: .vertical)
                        .textFieldStyle(.plain)
                        .lineLimit(1...6)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 13)
                        .frame(minHeight: Self.rowHeight)
                        .frame(maxWidth: .infinity)
                        .glassEffect(.regular, in: .rect(cornerRadius: Self.rowHeight / 2))
                    ShareSendButton(isSending: model.isSending, canSend: model.canSend, size: Self.rowHeight) {
                        Task { await model.send() }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }
        }
    }

    private var placeholder: String {
        switch model.destination {
        case .chat(let ref): model.chat(ref).map { "Message \($0.task.title)" } ?? "Add a message"
        case .newChat: "Start a new chat"
        case nil: "Add a message"
        }
    }
}

/// The attached images and files, each with a button to leave it out.
private struct ShareAttachmentStrip: View {
    let model: ShareModel

    var body: some View {
        ScrollView(.horizontal) {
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
            .padding(.horizontal, 12)
        }
        .scrollIndicators(.hidden)
        .padding(.top, 8)
        .disabled(model.isSending)
    }
}

/// The app's Send circle, with a spinner while sending.
private struct ShareSendButton: View {
    let isSending: Bool
    let canSend: Bool
    let size: CGFloat
    let send: () -> Void

    var body: some View {
        Button(action: send) {
            Circle()
                .fill(.tint)
                .opacity(canSend || isSending ? 1 : 0.3)
                .frame(width: size - 8, height: size - 8)
                .overlay {
                    if isSending {
                        ProgressView()
                            .tint(.white)
                    } else {
                        Image(systemName: "arrow.up")
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(.white)
                    }
                }
                .frame(width: size, height: size)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .disabled(!canSend)
        .accessibilityLabel(isSending ? "Sending" : "Send")
    }
}
