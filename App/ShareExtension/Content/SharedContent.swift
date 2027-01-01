import CoreGraphics
import Foundation
import ImageIO

/// What the share sheet handed over, ready to send: images prepared as the
/// composer prepares them, other files as they are, and any text or links
/// to start the message with.
struct SharedContent {
    var images: [SharedImage] = []
    var files: [ComposerFile] = []
    var text = ""
    /// Why something shared was left out, such as it being too large.
    var problem: String?

    var fileBytes: Int { files.reduce(0) { $0 + $1.byteCount } }
}

/// An image to send, with a small preview to show. Decoding every full-size
/// image for its thumbnail would take more memory than an extension gets.
nonisolated struct SharedImage: Identifiable, Sendable {
    let id = UUID()
    let image: ComposerImage
    let preview: CGImage?

    init(_ image: ComposerImage) {
        self.image = image
        preview = Self.preview(of: image.data)
    }

    private static func preview(of data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 240,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}
