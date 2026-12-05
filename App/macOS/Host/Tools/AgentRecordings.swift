import AVFoundation

/// What the browser and simulator tools share about the files they make for
/// agents: how long a recording may run, where files go, and what a record
/// tool says about its movie.
enum AgentRecordings {
    static let limitMinutes = 2
    static var limit: Duration { .seconds(limitMinutes * 60) }

    /// A new file in a folder of the system's temporary folder, beside the agent's downloads.
    static func temporaryFile(in folder: String, extension pathExtension: String) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: folder, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appending(path: "\(UUID().uuidString.prefix(8)).\(pathExtension)")
    }

    /// Where the movie is, how long it runs and how big it is.
    static func summary(of movie: URL) async -> String {
        let seconds = (try? await AVURLAsset(url: movie).load(.duration)).map(\.seconds) ?? 0
        let bytes = (try? movie.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        let size = ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
        return "Saved \(movie.path(percentEncoded: false)) (\(Int(seconds.rounded())) s, \(size))."
    }
}
