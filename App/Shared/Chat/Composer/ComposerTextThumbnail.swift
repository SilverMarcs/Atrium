import SwiftUI

/// A short preview, so the composer never lays out the full paste.
struct ComposerTextThumbnail: View {
    let attachment: ComposerTextAttachment
    let open: () -> Void
    let remove: () -> Void

    var body: some View {
        let isPaste = attachment.kind == .paste
        let preview = attachment.preview.prefix(200).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        Button(action: open) {
            Text(preview)
                .font(.caption2.weight(.regular))
                .padding(.horizontal, 8)
                .padding(.top, 24)
                .padding(.bottom, 4)
                .frame(
                    width: ComposerAttachmentThumbnail.size,
                    height: ComposerAttachmentThumbnail.size,
                    alignment: .topLeading
                )
                .overlay(alignment: .topLeading) {
                    Image(systemName: isPaste ? "doc.text" : "quote.opening")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 14, height: 14)
                        .foregroundStyle(.secondary)
                        .padding(7)
                }
                .background(.background.secondary, in: .rect(cornerRadius: ComposerAttachmentThumbnail.cornerRadius))
                .contentShape(.rect(cornerRadius: ComposerAttachmentThumbnail.cornerRadius))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isPaste ? "Pasted text" : "Quote")
        .accessibilityValue(preview)
        .accessibilityHint(isPaste ? "Edits the pasted text" : "Edits the quote")
        .overlay(alignment: .topTrailing) {
            ComposerAttachmentRemoveButton(action: remove)
                .padding(3)
        }
        .accessibilityElement(children: .contain)
    }
}
