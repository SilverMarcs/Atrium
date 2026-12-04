import AVFoundation

/// Streams an audio or video file from a task's host to AVFoundation, in
/// the pieces it asks for as it plays and seeks, so a recording of any size
/// plays without first arriving whole.
nonisolated final class HostMediaLoader: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    /// Where the asset's requests arrive; `loads` is only touched here.
    let queue = DispatchQueue(label: "com.SilverMarcs.Atrium.HostMediaLoader")
    private let fileName: String
    private let fetch: @Sendable (_ offset: Int64, _ length: Int) async throws -> MediaRange
    private var loads: [ObjectIdentifier: Task<Void, Never>] = [:]

    /// `fetch` reads part of the file, as `ChatMedia.mediaRange` does from a host.
    init(fileName: String, fetch: @escaping @Sendable (_ offset: Int64, _ length: Int) async throws -> MediaRange) {
        self.fileName = fileName
        self.fetch = fetch
    }

    /// The file as an asset that reads through this loader, which it must outlive.
    func asset() -> AVURLAsset {
        // Any URL in a scheme AVFoundation doesn't know comes to the delegate.
        var components = URLComponents()
        components.scheme = "atrium-media"
        components.host = "media"
        components.path = "/" + fileName
        let asset = AVURLAsset(url: components.url ?? URL(string: "atrium-media://media/file")!)
        asset.resourceLoader.setDelegate(self, queue: queue)
        return asset
    }

    func resourceLoader(
        _ resourceLoader: AVAssetResourceLoader,
        shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest
    ) -> Bool {
        let id = ObjectIdentifier(loadingRequest)
        let request = LoadingRequest(value: loadingRequest)
        loads[id] = Task { [weak self] in
            guard let self else { return }
            await load(request.value)
            queue.async { [weak self] in self?.loads[id] = nil }
        }
        return true
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader, didCancel loadingRequest: AVAssetResourceLoadingRequest) {
        loads.removeValue(forKey: ObjectIdentifier(loadingRequest))?.cancel()
    }

    /// Answers what the request asks: the file's type and length, and the
    /// bytes it wants, fetched a piece at a time.
    private func load(_ request: AVAssetResourceLoadingRequest) async {
        let dataRequest = request.dataRequest
        var offset = dataRequest?.requestedOffset ?? 0
        let end: Int64 = if let dataRequest, !dataRequest.requestsAllDataToEndOfResource {
            dataRequest.requestedOffset + Int64(dataRequest.requestedLength)
        } else {
            .max
        }
        do {
            var total = Int64.max
            repeat {
                try Task.checkCancellation()
                // A request for only the type and length needs just a byte.
                let length = dataRequest == nil ? 1 : Int(min(Int64(HostProtocol.maxMediaRangeBytes), end - offset))
                let range = try await fetch(offset, length)
                try Task.checkCancellation()
                if total == .max, let information = request.contentInformationRequest {
                    information.contentType = range.contentType
                    information.contentLength = range.totalLength
                    information.isByteRangeAccessSupported = true
                }
                total = range.totalLength
                guard let dataRequest, !range.data.isEmpty else { break }
                dataRequest.respond(with: range.data)
                offset += Int64(range.data.count)
            } while offset < min(end, total)
            request.finishLoading()
        } catch is CancellationError {
            // AVFoundation cancelled it, and needs no answer.
        } catch {
            request.finishLoading(with: error)
        }
    }

    private struct LoadingRequest: @unchecked Sendable {
        let value: AVAssetResourceLoadingRequest
    }
}
