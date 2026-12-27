import Foundation
import ImageIO
import UniformTypeIdentifiers
#if os(iOS)
import BackgroundTasks
import UIKit
#endif

nonisolated enum SaveError: LocalizedError {
    case permission, incomplete, invalidImage

    var errorDescription: String? {
        switch self {
        case .permission: "Allow Diffs to add photos and videos to Photos in Settings."
        case .incomplete: "The full file couldn’t be downloaded. Try again."
        case .invalidImage: "This file isn’t a supported image."
        }
    }
}

nonisolated enum MediaFile {
    /// Preserve the original bytes. A web image may have no extension, or a misleading one.
    @concurrent
    static func validatedName(_ name: String, video: Bool, file: URL) async throws -> String {
        if video {
            guard MediaPlayback(path: name) == .video else { throw SaveError.incomplete }
            return name
        }
        guard let image = CGImageSourceCreateWithURL(file as CFURL, nil),
              CGImageSourceGetCount(image) > 0,
              let identifier = CGImageSourceGetType(image) as String?,
              let type = UTType(identifier), type.conforms(to: .image),
              let ext = type.preferredFilenameExtension else { throw SaveError.invalidImage }
        let path = name as NSString
        if UTType(filenameExtension: path.pathExtension) == type { return name }
        return path.deletingPathExtension + "." + ext
    }
}

extension MediaSave {
    /// Host files travel over the existing paired connection in bounded chunks.
    /// Keep the offset through reconnects, without buffering the recording in memory.
    @concurrent
    func copyOriginal(_ path: String, from host: HostClient, to file: URL) async throws {
        try Data().write(to: file, options: .withoutOverwriting)
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        var offset: Int64 = 0
        var total: Int64?
        while true {
            try Task.checkCancellation()
            let range: MediaRange
            do {
                range = try await host.mediaRange(taskID: ref.taskID, path: path, offset: offset,
                                                  length: HostProtocol.maxMediaRangeBytes)
            } catch {
                #if os(iOS)
                if let failure = error as? HostClientError, failure == .disconnected || failure == .notConnected,
                   await UIApplication.shared.applicationState == .background {
                    // Retry this offset when the host reconnects or the app becomes active.
                    while await !host.isConnected, await UIApplication.shared.applicationState == .background {
                        try await Task.sleep(for: .seconds(1))
                    }
                    continue
                }
                #endif
                throw error
            }
            try Task.checkCancellation()
            let end = offset + Int64(range.data.count)
            guard !range.data.isEmpty, end <= range.totalLength,
                  total == nil || total == range.totalLength else { throw SaveError.incomplete }
            total = range.totalLength
            try handle.write(contentsOf: range.data)
            offset = end
            let progress = Double(end) / Double(range.totalLength)
            await MainActor.run {
                fraction = progress
                #if os(iOS)
                continuation.update(progress)
                #endif
            }
            if end == range.totalLength { return }
        }
    }
}

#if os(iOS)
/// Submit while the user is still in the app, before waiting for the first
/// host reply. BackgroundHold still covers short saves if iOS declines.
final class SaveContinuation {
    private var identifier: String?
    private var task: BGContinuedProcessingTask?

    func start(for save: MediaSave) {
        guard let bundle = Bundle.main.bundleIdentifier else { return }
        let id = bundle + ".media." + save.id.uuidString
        identifier = id
        let scheduler = BGTaskScheduler.shared
        guard scheduler.register(forTaskWithIdentifier: id, using: .main, launchHandler: { [weak self, weak save] task in
            MainActor.assumeIsolated {
                guard let self, self.identifier == id, let task = task as? BGContinuedProcessingTask else {
                    task.setTaskCompleted(success: false)
                    return
                }
                self.task = task
                task.progress.totalUnitCount = 1000
                self.update(save?.fraction ?? 0)
                task.expirationHandler = { [weak self, weak save] in
                    Task { @MainActor in
                        self?.end(success: false)
                        if let save, case .downloading = save.phase {
                            save.work?.cancel()
                            save.phase = .failed("The download was interrupted. Try again.")
                        }
                    }
                }
            }
        }) else { return }
        let request = BGContinuedProcessingTaskRequest(identifier: id, title: "Saving to Photos", subtitle: save.name)
        request.strategy = .fail
        try? scheduler.submit(request)
    }

    func update(_ fraction: Double) {
        task?.progress.completedUnitCount = Int64(fraction * 1000)
    }

    func end(success: Bool) {
        guard let identifier else { return }
        self.identifier = nil
        if let task { task.setTaskCompleted(success: success) }
        else { BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier) }
    }
}
#endif
