import Foundation

extension HostDirectory {
    /// Adds a folder on this Mac as one of its projects, or finds the project
    /// it already is, and moves the new chat there.
    func openNewChat(inFolder url: URL, on host: HostClient) async {
        guard case .workspace(let id) = await host.perform(.addWorkspace(paths: [url.path(percentEncoded: false)])) else { return }
        openNewChat(in: WorkspaceRef(hostID: host.id, workspaceID: id))
    }
}
