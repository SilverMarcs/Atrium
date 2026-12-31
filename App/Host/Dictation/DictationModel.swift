import CryptoKit
import Foundation
import TinyASR
import zlib

/// Only the host stores model data. Publish the directory in one move after
/// checking both files, so an interrupted download never enables the mic.
nonisolated enum DictationModel {
    static let directory = HostStorage.directory.appending(path: "TinyASR", directoryHint: .isDirectory)
    private static let revision = "0b8ad96c026b90e3d47e20fa2b3d7b0c87a68239"
    private static let speech = Asset(name: "en-ru-uk.tzf", size: 38_257_705,
        sha256: "78ab8bfdf294829dcc804ec9403283bb9ce4e69483ea59812c49ea5934b7ee69")
    private static let voice = Asset(name: "silero_vad.onnx", size: 2_204_103,
        sha256: "f6f4407b41e05e277e7f5cfd9b9ae957b1dfe763c6076a934734c0b448e09b31")

    static var isInstalled: Bool {
        [speech, voice].allSatisfy { asset in
            let file = directory.appending(path: asset.name)
            return (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) == asset.size
        }
    }

    @concurrent static func install() async throws {
        let manager = FileManager.default
        let staging = HostStorage.directory.appending(path: "TinyASR.download", directoryHint: .isDirectory)
        try? manager.removeItem(at: staging)
        try manager.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: staging) }
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        for asset in [speech, voice] {
            try await asset.download(to: staging, using: session)
        }
        tinyasr_free(try load(from: staging))
        try Task.checkCancellation()
        if manager.fileExists(atPath: directory.path) { try manager.removeItem(at: directory) }
        try manager.moveItem(at: staging, to: directory)
    }

    @concurrent static func remove() async throws {
        try FileManager.default.removeItem(at: directory)
    }

    static func load(from folder: URL = directory) throws -> OpaquePointer {
        guard let model = tinyasr_load_file(folder.appending(path: speech.name).path,
                                            folder.appending(path: voice.name).path, nil, 0) else {
            throw Failure.invalidModel
        }
        return model
    }

    private enum Failure: LocalizedError {
        case invalidModel, download

        var errorDescription: String? {
            switch self {
            case .invalidModel: "The dictation model couldn’t be verified. Download it again on the host Mac."
            case .download: "Couldn’t download TinyASR from Hugging Face. Try again later."
            }
        }
    }

    private struct Asset {
        let name: String
        let size: Int
        let sha256: String

        func download(to folder: URL, using session: URLSession) async throws {
            let url = URL(string: "https://huggingface.co/TelegramMessenger/TinyASR/resolve/\(revision)/models/\(name).gz")!
            let (file, response) = try await session.download(from: url)
            defer { try? FileManager.default.removeItem(at: file) }
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw Failure.download }
            guard let stream = gzopen(file.path, "rb") else { throw Failure.invalidModel }
            defer { gzclose(stream) }
            // Bound decompression even if a mirror returns unexpected data.
            var data = Data(count: size + 1)
            let count = data.withUnsafeMutableBytes { gzread(stream, $0.baseAddress, UInt32($0.count)) }
            guard count == size else { throw Failure.invalidModel }
            data.removeLast()
            guard SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == sha256 else {
                throw Failure.invalidModel
            }
            try data.write(to: folder.appending(path: name))
        }
    }
}
