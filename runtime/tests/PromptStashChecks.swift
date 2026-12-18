import Foundation
import WebKit

/// Exercise T3 localStorage and the one-time import in the disposable test home.
@MainActor
func checkPromptStash(home: URL, resources: Bundle) async throws {
    let directory = home.appending(path: "stash-test")
    let legacy = directory.appending(path: "TaskWorkspace")
    let images = legacy.appending(path: "Scratchpad")
    let file = directory.appending(path: "prompt-stash-v2.json")
    let fm = FileManager.default
    try fm.createDirectory(at: images, withIntermediateDirectories: true)
    let image = Data([1, 2, 3])
    try image.write(to: images.appending(path: "test.jpg"))
    let fixture = """
    {"workspaces":[{"scratchpad":[{"id":"\(UUID())","text":"Imported","imageFiles":["test.jpg"]}]}]}
    """
    try Data(fixture.utf8).write(to: legacy.appending(path: "t3-workspaces.json"))
    let store = WKWebsiteDataStore.nonPersistent()
    let stash = PromptStash(directory: directory, bundle: resources, store: store)
    try await stash.ready()
    precondition(stash.entries.first?.attachments.first?.data == image)
    try await stash.remove(stash.entries[0].id)
    try await stash.stash("Keep me")
    try await stash.stash("Latest")
    let restored = PromptStash(directory: directory, bundle: resources, store: store)
    try await restored.ready()
    precondition(restored.entries.map(\.prompt) == ["Latest", "Keep me"])
    precondition(!fm.fileExists(atPath: file.path))
    let raw = """
    {"version":2,"state":{"entries":[{"id":"a","createdAt":"now","prompt":"Migrated","attachments":[],"droppedImageNames":[]}]}}
    """
    try Data(raw.utf8).write(to: file)
    let migrated = PromptStash(directory: directory, bundle: resources, store: .nonPersistent())
    try await migrated.ready()
    precondition(migrated.entries.first?.prompt == "Migrated")
    let original = try String(contentsOf: file, encoding: .utf8)
    precondition(original == raw)
}
