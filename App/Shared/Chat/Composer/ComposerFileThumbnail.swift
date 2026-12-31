import SwiftUI

/// A file attached to the draft, as a card with its kind's symbol, name and
/// size, beside the composer's other attachments.
struct ComposerFileThumbnail: View {
    let file: ComposerFile
    let remove: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Spacer(minLength: 0)
            Text(file.name)
                .font(.caption2.weight(.medium))
                .lineLimit(2)
                .truncationMode(.middle)
            if file.byteCount > 0 {
                Text(file.byteCount.formatted(.byteCount(style: .file)))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 8)
        .padding(.top, 24)
        .padding(.bottom, 6)
        .frame(width: ComposerAttachmentThumbnail.size, height: ComposerAttachmentThumbnail.size, alignment: .leading)
        .overlay(alignment: .topLeading) {
            Image(systemName: ComposerFile.symbolName(for: file.name))
                .resizable()
                .scaledToFit()
                .frame(width: 14, height: 14)
                .foregroundStyle(.secondary)
                .padding(7)
        }
        .background(.background.secondary, in: .rect(cornerRadius: ComposerAttachmentThumbnail.cornerRadius))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Attached file")
        .accessibilityValue(file.name)
        .overlay(alignment: .topTrailing) {
            ComposerAttachmentRemoveButton(action: remove)
                .padding(3)
        }
        .accessibilityElement(children: .contain)
        .help(file.name)
    }
}
