import Foundation
import WebKit

/// Exercise native persistence and both generations of stash imports in a disposable home.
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
    let legacyHome = home.appending(path: "legacy")
    try fm.createDirectory(at: legacyHome, withIntermediateDirectories: true)
    try Data(raw.utf8).write(to: legacyHome.appending(path: "prompt-stash-v2.json"))
    let migrated = PromptStash(directory: legacyHome, bundle: resources, store: .nonPersistent())
    try await migrated.ready()
    precondition(migrated.entries.first?.prompt == "Migrated")
    let original = try String(contentsOf: legacyHome.appending(path: "prompt-stash-v2.json"), encoding: .utf8)
    precondition(original == raw)

    var configuration = WebPage.Configuration()
    configuration.websiteDataStore = store
    let page = WebPage(configuration: configuration)
    let request = URLRequest(url: URL(string: "https://stash.invalid/")!)
    for try await _ in page.load(simulatedRequest: request, responseHTML: "<!doctype html>") {}
    _ = try await page.callJavaScript("localStorage.setItem('t3code:prompt-stash:v2', raw)", arguments: ["raw": raw])
    let webHome = home.appending(path: "web")
    let web = PromptStash(directory: webHome, bundle: resources, store: store)
    try await web.ready()
    precondition(web.entries.first?.id == "a")
    try await web.remove("a")
    async let first: Void = web.stash("First", images: [image])
    async let second: Void = web.stash("Second")
    _ = try await (first, second)
    let reopened = PromptStash(directory: webHome, bundle: resources, store: store)
    try await reopened.ready()
    precondition(Set(reopened.entries.map(\.prompt)) == ["First", "Second"])
    precondition(reopened.entries.first { $0.prompt == "First" }?.attachments.first?.data == image)
    let prior = try await page.callJavaScript("return localStorage.getItem('t3code:prompt-stash:v2')") as? String
    precondition(prior == raw)
}
