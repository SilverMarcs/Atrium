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

extension TranscriptMessage {
    /// Empty slots reserve geometry locally until a visible thumbnail loads.
    var previewSlots: [Data] {
        images ?? Array(repeating: Data(), count: max(0, min(attachmentCount, 256)))
    }
}

struct PromptPreview: View {
    let data: Data
    let host: HostClient?
    let taskID: String?
    let messageID: String?
    let index: Int
    @State private var preview: Data?

    var body: some View {
        PromptImageThumbnail(data: data.isEmpty ? preview ?? Data() : data)
            .background {
                if data.isEmpty && preview == nil {
                    RoundedRectangle(cornerRadius: PromptImageThumbnail.cornerRadius)
                        .fill(.quaternary).overlay { Image(systemName: "photo") }
                }
            }
            .task(id: messageID) {
                preview = nil
                guard data.isEmpty, let host, let taskID, let messageID else { return }
                let bytes = await host.promptImage(taskID: taskID, messageID: messageID, index: index, maxPixelSize: 320)
                if !Task.isCancelled { preview = bytes }
            }
    }
}
