import SwiftUI

struct PromptImageThumbnail: View {
    static let defaultSize: CGFloat = 96
    static let spacing: CGFloat = 8
    static let cornerRadius: CGFloat = 14

    let data: Data
    var size: CGFloat = Self.defaultSize

    var body: some View {
        // Share the row equally when the thumbnails don't fit at full size.
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .frame(maxWidth: size, maxHeight: size)
            .overlay {
                if let image = Image(data: data) {
                    image.resizable().scaledToFill()
                }
            }
            .clipShape(.rect(cornerRadius: Self.cornerRadius * size / Self.defaultSize))
            .accessibilityLabel("Attached image")
    }
}
