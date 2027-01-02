import AVFoundation
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Images in chats: thumbnails of what a prompt attached, and the files agents
/// show and prompts' originals, read each time a client asks.
nonisolated enum TranscriptImage {
    /// The file extensions agents' tools show as images.
    static let fileExtensions: Set = ["png", "jpg", "jpeg", "gif", "webp", "heic", "heif", "tiff", "tif", "bmp"]
    /// The sizes clients may ask for, in pixels on the longer side.
    static let displaySizes = 64...4096

    /// Formats every client shows as they are, so a file in one that already
    /// fits is sent untouched, keeping animation and transparency.
    private static let clientTypes = Set([UTType.png, .jpeg, .gif, .heic, .webP].map(\.identifier))

    static func thumbnail(at url: URL) -> Data? {
        source(at: url).flatMap(thumbnail)
    }

    static func thumbnail(_ data: Data) -> Data? {
        guard data.count <= 20 * 1024 * 1024, let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return thumbnail(source)
    }

    /// Whether the file is an image clients can be sent.
    @concurrent
    static func isImage(at url: URL) async -> Bool {
        source(at: url).flatMap(properties) != nil
    }

    /// The image file for a client to show, no larger than `maxPixelSize` on
    /// its longer side: the file itself when it fits in a format clients show,
    /// or else a scaled copy. Nil for a file that isn't an image or is too large.
    @concurrent
    static func display(at url: URL, maxPixelSize: Int) async -> Data? {
        guard let source = source(at: url) else { return nil }
        let bytes = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize
        return display(source, bytes: bytes, maxPixelSize: maxPixelSize) { try? Data(contentsOf: url) }
    }

    /// The image for a client to show, as `display(at:maxPixelSize:)` makes it from a file.
    @concurrent
    static func display(_ data: Data, maxPixelSize: Int) async -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return display(source, bytes: data.count, maxPixelSize: maxPixelSize) { data }
    }

    /// Both sides share one preview budget, so even a base64 reply fits an older companion.
    @concurrent
    static func comparison(old: Data?, new: Data?) async -> (old: Data?, new: Data?) {
        let budget = Int(HostProtocol.maxPreviewImageBytes)
        guard (old?.count ?? 0) + (new?.count ?? 0) > budget else { return (old, new) }
        func preview(_ data: Data?) -> Data? {
            guard let data, data.count > budget / 2 else { return data }
            guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
            for limit in [2048, 1024, 512] {
                if let image = display(source, bytes: data.count, maxPixelSize: limit, maximumBytes: budget / 2, original: { data }) {
                    return image
                }
            }
            return nil
        }
        return (preview(old), preview(new))
    }

    /// `original` when it fits, at `bytes` long, in a format clients show, or else a scaled copy.
    private static func display(_ source: CGImageSource, bytes: Int?, maxPixelSize: Int,
                                maximumBytes: Int = Int(HostProtocol.maxPreviewImageBytes), original: () -> Data?) -> Data? {
        guard let (type, pixels) = properties(of: source) else { return nil }
        let size = Int(max(pixels.width, pixels.height))
        let limit = min(max(maxPixelSize, displaySizes.lowerBound), displaySizes.upperBound)
        if size <= limit, clientTypes.contains(type), let bytes, bytes <= maximumBytes { return original() }
        guard let image = scaled(source, to: min(size, limit)) else { return nil }
        let isOpaque = [.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo)
        guard let data = encode(image, as: isOpaque ? .jpeg : .png, quality: 0.85), data.count <= maximumBytes else { return nil }
        return data
    }

    private static func source(at url: URL) -> CGImageSource? {
        guard url.isFileURL else { return nil }
        return CGImageSourceCreateWithURL(url as CFURL, nil)
    }

    /// Read the header without creating a bitmap. Match the EXIF transform
    /// used when the host later produces a thumbnail.
    static func size(ofImageAt url: URL) -> CGSize? {
        source(at: url).flatMap(properties)?.1
    }

    private static func properties(of source: CGImageSource) -> (String, CGSize)? {
        guard CGImageSourceGetCount(source) > 0, let type = CGImageSourceGetType(source) as String?,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, [kCGImageSourceShouldCache: false] as CFDictionary) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int, width > 0, height > 0 else { return nil }
        let swapped = (5...8).contains(properties[kCGImagePropertyOrientation] as? Int ?? 1)
        return (type, swapped ? CGSize(width: height, height: width) : CGSize(width: width, height: height))
    }

    private static func thumbnail(_ source: CGImageSource) -> Data? {
        scaled(source, to: 320).flatMap { encode($0, as: .jpeg, quality: 0.7) }
    }

    /// The first frame, upright and scaled to fit `maxPixelSize`.
    private static func scaled(_ source: CGImageSource, to maxPixelSize: Int) -> CGImage? {
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                       kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
                                       kCGImageSourceCreateThumbnailWithTransform: true]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    private static func encode(_ image: CGImage, as type: UTType, quality: Double) -> Data? {
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, type.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }
}

extension TranscriptImage {
    /// A frame from early in a video, upright and scaled to fit `maxPixelSize`,
    /// for a client to show before it plays. Nil for a file that isn't a video.
    @concurrent
    static func poster(ofVideoAt url: URL, maxPixelSize: Int) async -> Data? {
        let limit = min(max(maxPixelSize, displaySizes.lowerBound), displaySizes.upperBound)
        guard let image = await AVURLAsset(url: url).posterFrame(maxPixelSize: limit) else { return nil }
        return encode(image, as: .jpeg, quality: 0.85)
    }

    /// A video's size in pixels as it plays, upright.
    @concurrent
    static func size(ofVideoAt url: URL) async -> CGSize? {
        guard let track = try? await AVURLAsset(url: url).loadTracks(withMediaType: .video).first,
              let (size, transform) = try? await track.load(.naturalSize, .preferredTransform) else { return nil }
        let upright = CGRect(origin: .zero, size: size).applying(transform)
        return CGSize(width: abs(upright.width).rounded(), height: abs(upright.height).rounded())
    }
}

extension TranscriptImage {
    @concurrent
    static func pdfMetadata(at url: URL) async -> PDFMetadata? {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true, let bytes = values.fileSize,
              let pdf = CGPDFDocument(url as CFURL), pdf.isUnlocked, pdf.numberOfPages > 0 else { return nil }
        return PDFMetadata(pages: pdf.numberOfPages, bytes: Int64(bytes))
    }

    /// Render just page one, bounded independently of the document's page size.
    @concurrent
    static func cover(ofPDFAt url: URL, maxPixelSize: Int) async -> Data? {
        guard let pdf = CGPDFDocument(url as CFURL), pdf.isUnlocked, let page = pdf.page(at: 1) else { return nil }
        let box = page.getBoxRect(.cropBox)
        guard box.width > 0, box.height > 0, box.width.isFinite, box.height.isFinite else { return nil }
        let rotated = page.rotationAngle % 180 != 0
        let scale = CGFloat(min(max(1, maxPixelSize), 512)) / max(box.width, box.height)
        let width = max(1, Int(((rotated ? box.height : box.width) * scale).rounded()))
        let height = max(1, Int(((rotated ? box.width : box.height) * scale).rounded()))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(rect)
        context.concatenate(page.getDrawingTransform(.cropBox, rect: rect, rotate: 0, preserveAspectRatio: true))
        context.drawPDFPage(page)
        guard let image = context.makeImage() else { return nil }
        return encode(image, as: .jpeg, quality: 0.85)
    }
}
