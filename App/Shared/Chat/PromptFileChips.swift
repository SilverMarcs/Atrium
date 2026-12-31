import SwiftUI

/// The files a prompt was sent with, by name, above its bubble and tinted
/// like it.
struct PromptFileChips: View {
    let paths: [String]
    var isFromAgent = false

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            ForEach(paths, id: \.self) { path in
                let name = URL(fileURLWithPath: path).lastPathComponent
                Label(name, systemImage: ComposerFile.symbolName(for: name))
                    .font(.callout)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .padding(.horizontal, PromptBubble.inset)
                    .padding(.vertical, 6)
                    .background(isFromAgent ? AnyShapeStyle(.background.secondary) : AnyShapeStyle(Color.accentColor.quinary),
                                in: .rect(cornerRadius: PromptImageThumbnail.cornerRadius))
                    .help(path)
            }
        }
    }
}
