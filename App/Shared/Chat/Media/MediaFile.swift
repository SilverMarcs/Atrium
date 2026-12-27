import Foundation
import ImageIO
import UniformTypeIdentifiers
#if os(iOS)
import BackgroundTasks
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

    /// Discover the length from the first reply. Keep at most three blocks
    /// ahead of the file, even if later replies arrive before the next write.
    @concurrent
    static func copyOriginal(
        to file: URL,
        fetch: @escaping @Sendable (Int64, Int) async throws -> MediaRange,
        progress: @MainActor @Sendable (Double) -> Void
    ) async throws {
        try Data().write(to: file, options: .withoutOverwriting)
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        let blockSize = Int64(min(HostProtocol.maxMediaRangeBytes, 1024 * 1024))
        try await withThrowingTaskGroup(of: (Int64, MediaRange).self) { group in
            var total: Int64?
            var requested: Int64 = 0
            var written: Int64 = 0
            var ready: [Int64: Data] = [:]
            repeat {
                try Task.checkCancellation()
                let limit = total ?? blockSize
                while requested < limit, requested - written < 3 * blockSize {
                    let offset = requested
                    let length = min(blockSize, limit - offset)
                    group.addTask {
                        try Task.checkCancellation()
                        return (offset, try await fetch(offset, Int(length)))
                    }
                    requested += length
                }

                guard let (offset, range) = try await group.next(),
                      range.totalLength > offset, total == nil || total == range.totalLength,
                      range.data.count == min(blockSize, range.totalLength - offset)
                else { throw SaveError.incomplete }
                total = range.totalLength
                ready[offset] = range.data
                while let data = ready.removeValue(forKey: written) {
                    try Task.checkCancellation()
                    try handle.write(contentsOf: data)
                    written += Int64(data.count)
                    await progress(Double(written) / Double(range.totalLength))
                }
            } while written != total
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
