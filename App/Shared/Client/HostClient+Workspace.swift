import Foundation

extension HostClient {
    func git(_ operation: GitOperation, in repository: URL, workspace workspaceID: UUID) async throws -> GitReply {
        let result: HostReply
        if case .diff(let reference) = operation, case .pullRequest(let url) = reference.stage {
            result = try await request(.pullRequest(url: url, action: .diff(reference)))
        } else {
            result = try await request(.git(workspaceID: workspaceID, repository: repository, operation: operation))
        }
        if case .deleteWorktree = operation {
            _ = try? await request(.git(workspaceID: workspaceID, repository: repository, operation: .refreshStatus(localOnly: true)))
        }
        guard case .git(let reply) = result else { throw HostClientError.unexpectedReply }
        return reply
    }

    func files(_ file: FileRequest, in workspaceID: UUID) async throws -> FileReply {
        let result: HostReply
        switch file {
        case .read(let path) where FileTypes.isImage(path):
            guard case .asset(let url) = try await request(.previewImage(workspaceID: workspaceID, path: path))
            else { throw HostClientError.unexpectedReply }
            let (temp, response) = try await URLSession.shared.download(from: url)
            defer { try? FileManager.default.removeItem(at: temp) }
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { return .notFound }
            let size = try temp.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size <= HostProtocol.maxPreviewImageBytes else { return .preview(.tooLarge(bytes: Int64(size))) }
            return .preview(.image(try Data(contentsOf: temp)))
        case .read(let path) where FileTypes.isKnownBinary(path):
            return .preview(.binary)
        case .list, .read, .find, .search:
            result = try await request(.files(workspaceID: workspaceID, request: file))
        default:
            result = try await request(.localFile(workspaceID: workspaceID, request: file))
        }
        guard case .files(let reply) = result else { throw HostClientError.unexpectedReply }
        if case .entries(let entries) = reply {
            return .entries(entries.filter { !FileEntry.ignoredNames.contains($0.name) }.sorted(by: FileEntry.precedes))
        }
        return reply
    }
}
