import Foundation

struct ProjectScriptChange: Encodable {
    struct Draft: Encodable {
        let title: String
        let script: String
    }

    struct Move: Encodable {
        let id: UUID
        let index: Int
    }

    let workspaceID: UUID
    var create: Draft?
    var primary: UUID?
    var add: [WireProjectScript]?
    var edit: WireProjectScript?
    var remove: UUID?
    var move: Move?
}

extension Workspace {
    func writeScripts(_ change: ProjectScriptChange) async -> HostReply {
        guard let backend = store?.terminalBackend else { return .failed(message: "T3 Code is unavailable.") }
        return await backend.send(["projectScript": change])
    }
}
