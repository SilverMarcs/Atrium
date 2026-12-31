import Foundation

nonisolated enum HostStorage {
    static let directory = URL(filePath: FileManager.default.currentDirectoryPath).appending(path: "test-host")
}

@main
enum DictationTests {
    static func main() async throws {
        precondition(!DictationModel.isInstalled)
        try await DictationModel.install()
        precondition(DictationModel.isInstalled)
        let host = HostTranscriber()
        let clip = try Data(contentsOf: URL(filePath: "test.m4a"))
        let transcript = try await host.transcribe(clip)
        precondition(transcript.lowercased().contains("settings") && transcript.lowercased().contains("update"), transcript)
        for invalid in [Data(), Data("invalid".utf8), Data(repeating: 0, count: 3 * 1024 * 1024 + 1)] {
            do {
                _ = try await host.transcribe(invalid)
                fatalError("Invalid recording was accepted")
            } catch {}
        }
        try await DictationModel.remove()
        precondition(!DictationModel.isInstalled)
        print("Dictation tests passed. Received “\(transcript)”")
    }
}
