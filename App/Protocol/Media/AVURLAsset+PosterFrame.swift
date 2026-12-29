import AVFoundation

extension AVURLAsset {
    /// A frame from early in the video, upright and scaled down to fit
    /// `maxPixelSize`, for showing it before it plays. Nil if it has no video.
    nonisolated func posterFrame(maxPixelSize: Int) async -> CGImage? {
        guard let duration = try? await load(.duration), duration.seconds > 0 else { return nil }
        let generator = AVAssetImageGenerator(asset: self)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxPixelSize, height: maxPixelSize)
        // The very first frame of a recording is often blank.
        let time = CMTime(seconds: min(1, duration.seconds / 3), preferredTimescale: 600)
        return try? await generator.image(at: time).image
    }
}
