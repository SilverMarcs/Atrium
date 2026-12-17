import Foundation
import Observation
import SwiftUI

/// Keeps native project preferences alongside T3 projects and scripts.
@MainActor
@Observable
final class WorkspaceStore {
    private(set) var workspaces: [Workspace] = []

    @ObservationIgnored weak var terminalBackend: T3Backend?
    @ObservationIgnored private var reconnectingTerminals = false

    func terminalDisconnected() {
        reconnectingTerminals = true
    }

    func receive(_ update: TerminalUpdate) {
        let project = workspaces.first { $0.id == update.workspaceID }
        project?.commands.first { $0.id == update.commandID }?.receive(update)
    }

    @ObservationIgnored private var archived: [Workspace] = []
    @ObservationIgnored private let fileURL: URL
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    /// Saves are gated until a successful load. If the file is missing we set
    /// this to `true` immediately (an empty store is a valid initial state);
    /// if the file exists but fails to decode we move it aside and start
    /// fresh — but never silently overwrite the user's data without rescuing
    /// it first.
    @ObservationIgnored private var didLoad = false

    init() {
        let dir = HostStorage.directory.appending(path: "TaskWorkspace", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.fileURL = dir.appendingPathComponent("t3-workspaces.json")

        load()
    }

    // MARK: - Load / Save

    private func load() {
        let fm = FileManager.default
        guard fm.fileExists(atPath: fileURL.path) else {
            didLoad = true
            return
        }
        do {
            let data = try Data(contentsOf: fileURL)
            let payload = try JSONDecoder().decode(StorePayload.self, from: data)
            for ws in payload.workspaces { ws.store = self }
            workspaces = payload.workspaces
            archived = payload.archived ?? []
            didLoad = true
        } catch {
            // Move the unreadable file aside so the user can recover it
            // manually, then start with an empty store.
            print("WorkspaceStore: failed to decode \(fileURL.lastPathComponent): \(error)")
            let stamp = Int(Date().timeIntervalSince1970)
            let backup = fileURL.appendingPathExtension("corrupt-\(stamp)")
            try? fm.moveItem(at: fileURL, to: backup)
            didLoad = true
        }
    }

    func save() {
        guard didLoad else { return }
        do {
            let payload = StorePayload(version: 1, workspaces: workspaces, archived: archived.isEmpty ? nil : archived)
            let data = try JSONEncoder().encode(payload)
            try data.write(to: fileURL, options: [.atomic])
        } catch {
            print("WorkspaceStore: failed to write \(fileURL.lastPathComponent): \(error)")
        }
    }

    func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            if Task.isCancelled { return }
            self?.save()
        }
    }

    /// T3 owns project identity, paths and scripts. Diffs keeps the icon,
    /// scratchpad, project order and one-off consoles.
    func syncT3(_ projects: [WireWorkspace]) {
        let remote = Dictionary(uniqueKeysWithValues: projects.map { ($0.id, $0) })
        let existing = Set(workspaces.map(\.id))
        if !existing.isSubset(of: remote.keys) {
            for workspace in workspaces where remote[workspace.id] == nil {
                for command in workspace.commands { command.terminate() }
                archived.append(workspace)
            }
            workspaces.removeAll { remote[$0.id] == nil }
            scheduleSave()
        }
        for workspace in workspaces {
            guard let project = remote[workspace.id] else { continue }
            if workspace.name != project.name {
                workspace.name = project.name
                scheduleSave()
            }
            if workspace.folders != project.folders { workspace.setFolders(project.folders) }
        }
        for project in projects where !existing.contains(project.id) {
            if let index = archived.firstIndex(where: { $0.id == project.id }) {
                let workspace = archived.remove(at: index)
                workspace.name = project.name
                workspace.setFolders(project.folders)
                addWorkspace(workspace)
                continue
            }
            let workspace = Workspace(name: project.name, folders: project.folders)
            workspace.id = project.id
            workspace.detectProjectType()
            addWorkspace(workspace)
        }
        for workspace in workspaces {
            if let scripts = remote[workspace.id]?.scripts {
                workspace.syncScripts(scripts, reconnecting: reconnectingTerminals)
            }
        }
        if reconnectingTerminals {
            reconnectingTerminals = false
            for workspace in workspaces {
                for command in workspace.commands { command.resume() }
            }
        }
    }

    private func addWorkspace(_ workspace: Workspace) {
        workspace.store = self
        workspaces.insert(workspace, at: 0)
        scheduleSave()
    }

    func moveWorkspaces(from source: IndexSet, to destination: Int) {
        workspaces.move(fromOffsets: source, toOffset: destination)
        scheduleSave()
    }
}

private struct StorePayload: Codable {
    let version: Int
    let workspaces: [Workspace]
    let archived: [Workspace]?
}
