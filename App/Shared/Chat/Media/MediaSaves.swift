import Foundation
import Observation
import SwiftMediaViewer
#if os(iOS)
import Photos
import UIKit
#endif

/// The app owns the transfers. Each window only observes the saves for its current host and task.
@Observable
final class MediaSave: Identifiable {
    enum Phase {
        case downloading, saving, failed(String)
        #if os(macOS)
        case saved(URL)
        #else
        case saved
        #endif
    }

    let id = UUID()
    let ref: TaskRef
    let source: MediaSource
    var phase = Phase.downloading
    var fraction: Double?
    #if os(iOS)
    @ObservationIgnored let continuation = SaveContinuation()
    #endif
    @ObservationIgnored var work: Task<Void, Never>?
    @ObservationIgnored var download: URLSessionDownloadTask?

    init(ref: TaskRef, source: MediaSource) {
        self.ref = ref
        self.source = source
    }

    var succeeded: Bool {
        if case .saved = phase { return true }
        return false
    }

    var active: Bool {
        switch phase {
        case .downloading, .saving: true
        case .saved, .failed: false
        }
    }

    var name: String {
        if case .web(let url) = source, url.scheme == "data" { return "Image" }
        let name = (source.fileName as NSString).lastPathComponent
        return name.isEmpty || name == "/" || name == ".." || name == "." ? "Image" : name
    }

    func copyOriginal(_ path: String, from host: HostClient, to file: URL) async throws {
        let original = SMVStream { [taskID = ref.taskID] offset, length in
            while true {
                try Task.checkCancellation()
                do {
                    return try await host.mediaRange(taskID: taskID, path: path, offset: offset, length: length)
                } catch {
                    #if os(iOS)
                    if let failure = error as? HostClientError, failure == .disconnected || failure == .notConnected,
                       await UIApplication.shared.applicationState == .background {
                        // Retry just this offset when reconnected or back in the foreground.
                        while await !host.isConnected, await UIApplication.shared.applicationState == .background {
                            try await Task.sleep(for: .seconds(1))
                        }
                        continue
                    }
                    #endif
                    throw error
                }
            }
        }
        do {
            try await original.copy(to: file) { progress in
                self.fraction = progress
                #if os(iOS)
                self.continuation.update(progress)
                #endif
            }
        } catch is SMVStream.IncompleteError {
            throw SaveError.incomplete
        }
    }
}

@Observable
final class MediaSaves: NSObject {
    static let shared = MediaSaves()
    private(set) var items: [MediaSave] = []

    // Keep successful rows (and Show in Finder) available while inspecting a batch.
    @ObservationIgnored private var viewers: [TaskRef: Int] = [:]

    func showDetails(for ref: TaskRef) { viewers[ref, default: 0] += 1 }

    func hideDetails(for ref: TaskRef) {
        viewers[ref, default: 0] -= 1
        if viewers[ref] == 0 {
            viewers[ref] = nil
            items.removeAll { $0.ref == ref && $0.succeeded }
        }
    }

    func saving(_ source: MediaSource, in ref: TaskRef) -> Bool {
        items.contains { $0.ref == ref && $0.source == source && $0.active }
    }

    func start(_ source: MediaSource, in ref: TaskRef, host: HostClient?) {
        guard !saving(source, in: ref) else { return }
        let save = MediaSave(ref: ref, source: source)
        items.removeAll { $0.ref == ref && $0.source == source }
        items.append(save)
        save.work = Task {
            do {
                #if os(iOS)
                guard await PHPhotoLibrary.requestAuthorization(for: .addOnly) == .authorized else {
                    throw SaveError.permission
                }
                #endif
                try Task.checkCancellation()
                if case .web(let url) = source, url.scheme != "data" {
                    let task = session.downloadTask(with: url)
                    task.taskDescription = try JSONEncoder().encode(ref).base64EncodedString()
                    save.download = task
                    task.resume()
                } else {
                    let hold = BackgroundHold("Save Media")
                    defer {
                        #if os(iOS)
                        save.continuation.end(success: save.succeeded)
                        #endif
                        hold.end()
                    }
                    let file = URL.temporaryDirectory.appending(component: save.id.uuidString)
                    defer { try? FileManager.default.removeItem(at: file) }
                    switch source {
                    case .host(let path):
                        guard let host, host.id == ref.hostID else { throw HostClientError.notConnected }
                        #if os(iOS)
                        save.continuation.start(for: save)
                        #endif
                        try await save.copyOriginal(path, from: host, to: file)
                    case .web(let url):
                        try await Self.copyInlineImage(url, to: file)
                    }
                    try await finish(save, file: file)
                }
            } catch {
                if !Task.isCancelled { save.phase = .failed(error.localizedDescription) }
            }
        }
    }

    @concurrent
    private static func copyInlineImage(_ url: URL, to file: URL) async throws {
        try Data(contentsOf: url).write(to: file)
    }

    func remove(_ save: MediaSave) {
        if case .saving = save.phase { return }
        save.work?.cancel()
        save.download?.taskDescription = nil
        save.download?.cancel()
        items.removeAll { $0 === save }
    }

    private func finish(_ save: MediaSave, file: URL) async throws {
        try Task.checkCancellation()
        save.phase = .saving
        let video = save.source.playback == .video
        let name = try await MediaFile.validatedName(save.name, video: video, file: file)
        #if os(iOS)
        let resource = file.appendingPathExtension((name as NSString).pathExtension)
        try FileManager.default.moveItem(at: file, to: resource)
        defer { try? FileManager.default.removeItem(at: resource) }
        try await PHPhotoLibrary.shared().performChanges {
            let options = PHAssetResourceCreationOptions()
            options.originalFilename = name
            PHAssetCreationRequest.forAsset().addResource(with: video ? .video : .photo, fileURL: resource, options: options)
        }
        save.phase = .saved
        #else
        // Pick and claim the name together, including for simultaneous downloads.
        let destination = URL.chatDownload(named: name)
        try FileManager.default.moveItem(at: file, to: destination)
        save.phase = .saved(destination)
        #endif
        Task {
            try? await Task.sleep(for: .seconds(2))
            if viewers[save.ref] == nil { items.removeAll { $0 === save } }
        }
    }

    // URLSession can outlive the app. Keep the task identity on each download so
    // a relaunch can finish the Photos write without needing an open conversation.
    static let sessionID = (Bundle.main.bundleIdentifier ?? "Diffs") + ".mediaDownloads"
    @ObservationIgnored private lazy var session: URLSession = {
        #if os(iOS)
        let configuration = URLSessionConfiguration.background(withIdentifier: Self.sessionID)
        #else
        let configuration = URLSessionConfiguration.default
        #endif
        return URLSession(configuration: configuration, delegate: self, delegateQueue: .main)
    }()

    #if os(iOS)
    @ObservationIgnored var backgroundCompletion: (() -> Void)?
    func restoreDownloads() {
        Task {
            for task in await session.allTasks where task.state == .running {
                if let download = task as? URLSessionDownloadTask { _ = item(for: download) }
            }
        }
    }
    #endif

    private func item(for task: URLSessionDownloadTask) -> MediaSave? {
        if let save = items.first(where: { $0.download?.taskIdentifier == task.taskIdentifier }) { return save }
        guard task.state != .canceling, let url = task.originalRequest?.url,
              let data = task.taskDescription.flatMap({ Data(base64Encoded: $0) }),
              let ref = try? JSONDecoder().decode(TaskRef.self, from: data) else { return nil }
        let save = MediaSave(ref: ref, source: .web(url))
        save.download = task
        items.append(save)
        return save
    }
}

// All delegate callbacks are delivered on the main queue.
extension MediaSaves: URLSessionDownloadDelegate {
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite total: Int64) {
        guard total > 0, let save = item(for: downloadTask) else { return }
        save.fraction = min(1, Double(totalBytesWritten) / Double(total))
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let save = item(for: downloadTask) else { return }
        guard (downloadTask.response as? HTTPURLResponse)?.statusCode == 200 else {
            save.phase = .failed(SaveError.incomplete.localizedDescription)
            return
        }
        let file = URL.temporaryDirectory.appending(component: save.id.uuidString)
        do {
            try FileManager.default.moveItem(at: location, to: file)
        } catch {
            save.phase = .failed(error.localizedDescription)
            return
        }
        save.phase = .saving
        save.work = Task {
            let hold = BackgroundHold("Save Download")
            defer {
                hold.end()
                try? FileManager.default.removeItem(at: file)
            }
            do { try await finish(save, file: file) }
            catch { save.phase = .failed(error.localizedDescription) }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error, let download = task as? URLSessionDownloadTask,
              let save = item(for: download) else { return }
        save.phase = .failed(error.localizedDescription)
    }

    #if os(iOS)
    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        let completion = backgroundCompletion
        backgroundCompletion = nil
        let writes = items.filter { $0.download != nil }.compactMap(\.work)
        Task {
            for write in writes { await write.value }
            completion?()
        }
    }
    #endif
}
