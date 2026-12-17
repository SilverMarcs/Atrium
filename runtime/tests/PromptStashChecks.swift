import Foundation

/// Exercise JavaScriptCore and the real disk adapter in the disposable test home.
@MainActor
func checkPromptStash(home: URL, resources: Bundle) throws {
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
    let stash = PromptStash(directory: directory, bundle: resources)
    precondition(stash.entries.first?.attachments.first?.data == image)
    try stash.remove(stash.entries[0].id)
    try stash.stash("Keep me")

    // Simulate an unwritable destination. A failed take or add must not
    // change what the next save persists, even after relaunch.
    let backup = file.appendingPathExtension("backup")
    try fm.moveItem(at: file, to: backup)
    try fm.createDirectory(at: file, withIntermediateDirectories: false)
    precondition((try? stash.remove(stash.entries[0].id)) == nil)
    precondition((try? stash.stash("Failed")) == nil)
    try fm.removeItem(at: file)
    try fm.moveItem(at: backup, to: file)
    try stash.stash("Latest")
    let restored = PromptStash(directory: directory, bundle: resources)
    precondition(restored.entries.map(\.prompt) == ["Latest", "Keep me"])
}
