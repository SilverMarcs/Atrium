import Foundation
import ImageIO

@main
enum MediaTests {
    static func main() async throws {
        try replies()
        await previews()
        try await pdfPreview()
        print("Media tests passed")
    }

    private static func replies() throws {
        let bytes = Data(repeating: 0xff, count: HostProtocol.maxMediaRangeBytes)
        let reply = HostReply.mediaRange(data: bytes, totalLength: 5_000_000_000, contentType: "public.mpeg-4")
        let frame = ServerFrame.reply(id: 42, reply: reply)
        for binary in [true, false] {
            let payload = try HostCodec.encode(frame, binary: binary)
            if binary { precondition(payload.count < bytes.count + 1024) }
            else { precondition(payload.first == UInt8(ascii: "{")) }
            guard case .reply(42, .mediaRange(let data, 5_000_000_000, "public.mpeg-4")) =
                    try HostCodec.decode(ServerFrame.self, from: payload, binary: binary) else { fatalError("Missing media reply") }
            precondition(data == bytes)
        }
    }

    private static func pdfPreview() async throws {
        let folder = URL(filePath: CommandLine.arguments[0]).deletingLastPathComponent()
        let url = folder.appendingPathComponent("report \(UUID()).PDF")
        defer { try? FileManager.default.removeItem(at: url) }
        var rect = CGRect(x: 0, y: 0, width: 600, height: 800)
        let pdf = CGContext(url as CFURL, mediaBox: &rect, nil)!
        for _ in 0..<2 {
            pdf.beginPDFPage(nil)
            pdf.setFillColor(gray: 0, alpha: 1)
            pdf.fill(CGRect(x: 50, y: 50, width: 100, height: 100))
            pdf.endPDFPage()
        }
        pdf.closePDF()
        guard let metadata = await TranscriptImage.pdfMetadata(at: url),
              let data = await TranscriptImage.cover(ofPDFAt: url, maxPixelSize: 144),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { fatalError("No cover") }
        precondition(metadata.pages == 2 && metadata.bytes > 0)
        precondition(image.width == 108 && image.height == 144)
        precondition(PDFMetadata.parse(metadata.title) == metadata)
        precondition(PDFMetadata.parse("pdf:0:3") == nil)
        let path = url.path(percentEncoded: false)
        let embed = MediaSource.markdownImage(path: path, alt: "Notes", pdf: metadata)
        let references = MediaSource.markdownImages(in: "| ![Mac](/tmp/a b.png) | \(embed) |")
        precondition(references.map(\.source) == ["/tmp/a b.png", path])
        // A captioned path with spaces is invalid inline Markdown. It must
        // not absorb the next cell and hide that document from the host.
        let mixed = MediaSource.markdownImages(in: "| ![left](/tmp/a b.png) caption | ![right](/tmp/right.pdf) |")
        precondition(mixed.map(\.source) == ["/tmp/right.pdf"])
        precondition(MediaSource(path)?.isPDF == true)
        try Data("not a document".utf8).write(to: url)
        let invalid = await TranscriptImage.pdfMetadata(at: url)
        precondition(invalid == nil)
    }

    private static func previews() async {
        // Pad a small PNG so that the two originals cannot fit a legacy JSON reply.
        let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")!
        let large = png + Data(count: 6 * 1024 * 1024)
        let single = await TranscriptImage.comparison(old: nil, new: large)
        precondition(single.old == nil && single.new == large)
        let pair = await TranscriptImage.comparison(old: large, new: large)
        for image in [pair.old, pair.new] {
            guard let image, image.count <= HostProtocol.maxPreviewImageBytes / 2,
                  let source = CGImageSourceCreateWithData(image as CFData, nil),
                  CGImageSourceCreateImageAtIndex(source, 0, nil) != nil else { fatalError("Missing preview") }
        }
    }
}
