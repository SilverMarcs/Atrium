import Foundation
import ImageIO

@main
enum MediaTests {
    static func main() async throws {
        try replies()
        await previews()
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
