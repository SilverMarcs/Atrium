import SwiftMarkdownView
import SwiftUI
#if os(iOS)
import Photos
#endif

/// The timeline owns the save so it can finish even if the reply scrolls away.
struct SaveVideoMenu: ViewModifier {
    @Environment(\.chatMedia) private var media
    @State private var saving = false
    @State private var saved = false
    @State private var failure: String?

    func body(content: Content) -> some View {
        content
            .markdownActions { target in
                guard !saving, case .image(let image) = target,
                      let source = MediaSource(image.source), source.playback == .video else { return [] }
                return [MarkdownAction("Save Video", systemImage: "square.and.arrow.down") {
                    Task { await save(source) }
                }]
            }
            .overlay {
                if saving || saved {
                    HStack {
                        if saving {
                            ProgressView().controlSize(.small)
                            Text("Saving Video…")
                        } else {
                            #if os(iOS)
                            Label("Saved to Photos", systemImage: "checkmark")
                            #else
                            Label("Saved to Downloads", systemImage: "checkmark")
                            #endif
                        }
                    }
                    .padding()
                    .glassEffect()
                    .allowsHitTesting(false)
                }
            }
            .task(id: saved) {
                guard saved else { return }
                try? await Task.sleep(for: .seconds(2))
                if !Task.isCancelled { saved = false }
            }
            .alert("Couldn’t Save Video", isPresented: Binding {
                failure != nil
            } set: {
                if !$0 { failure = nil }
            }) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(failure ?? "")
            }
    }

    private func save(_ source: MediaSource) async {
        guard !saving else { return }
        saved = false
        saving = true
        defer { saving = false }
        #if os(iOS)
        guard await PHPhotoLibrary.requestAuthorization(for: .addOnly) == .authorized else {
            failure = "Allow Diffs to add videos to Photos in Settings."
            return
        }
        #endif
        do {
            try await source.saveVideo(from: media)
            saved = true
        } catch {
            failure = error.localizedDescription
        }
    }
}

private extension MediaSource {
    /// Keep the original file and extension, without holding a whole recording in memory.
    @concurrent
    func saveVideo(from media: ChatMedia?) async throws {
        let files = FileManager.default
        let folder = URL.temporaryDirectory.appending(component: UUID().uuidString)
        try files.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: folder) }
        let file = folder.appending(component: URL(filePath: fileName).lastPathComponent)
        switch self {
        case .web(let url):
            let (download, response) = try await URLSession.shared.download(from: url)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                try? files.removeItem(at: download)
                throw IncompleteVideo()
            }
            try files.moveItem(at: download, to: file)
        case .host(let path):
            guard let media else { throw HostClientError.notConnected }
            try await media.downloadVideo(path: path, to: file)
        }
        #if os(iOS)
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetCreationRequest.forAsset().addResource(with: .video, fileURL: file, options: nil)
        }
        #else
        try files.moveItem(at: file, to: .chatDownload(named: file.lastPathComponent))
        #endif
    }
}

private extension ChatMedia {
    func downloadVideo(path: String, to file: URL) async throws {
        try Data().write(to: file, options: .withoutOverwriting)
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        var offset: Int64 = 0
        var total: Int64?
        while true {
            try Task.checkCancellation()
            let range = try await mediaRange(path: path, offset: offset, length: HostProtocol.maxMediaRangeBytes)
            // A recording may disappear or change while we're reading it.
            let end = offset + Int64(range.data.count)
            guard !range.data.isEmpty, end <= range.totalLength,
                  total == nil || total == range.totalLength else { throw IncompleteVideo() }
            total = range.totalLength
            try handle.write(contentsOf: range.data)
            offset = end
            if offset == range.totalLength { return }
        }
    }
}

private nonisolated struct IncompleteVideo: LocalizedError {
    var errorDescription: String? { "The full video couldn’t be downloaded. Try again." }
}
