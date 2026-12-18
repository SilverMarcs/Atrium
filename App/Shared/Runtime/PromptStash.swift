import Foundation
import WebKit
import Observation

/// The subset of a T3 prompt stash entry produced by the native composer.
struct StashedPrompt: Decodable, Identifiable {
    let id: String
    let prompt: String
    let attachments: [ImageAttachment]

    struct ImageAttachment: Decodable, Identifiable {
        let id: String
        let dataUrl: String
        var data: Data? {
            guard let comma = dataUrl.firstIndex(of: ",") else { return nil }
            return Data(base64Encoded: String(dataUrl[dataUrl.index(after: comma)...]))
        }
    }
}

/// T3's web stash uses localStorage on each device. A fixed, offline origin
/// keeps it independent of the selected host and its current loopback port.
@MainActor @Observable
final class PromptStash {
    #if os(macOS)
    static let shared = PromptStash(directory: HostStorage.directory)
    #else
    static let shared = PromptStash(directory: .applicationSupportDirectory)
    #endif

    private(set) var entries: [StashedPrompt] = []
    private(set) var warning: String?
    private let page: WebPage
    @ObservationIgnored private var loading: Task<Void, Error>!

    init(directory: URL, bundle: Bundle = .main, store: WKWebsiteDataStore? = nil) {
        var configuration = WebPage.Configuration()
        configuration.websiteDataStore = store ?? .default()
        page = WebPage(configuration: configuration)
        loading = Task {
            do {
                let request = URLRequest(url: URL(string: "https://stash.invalid/")!)
                for try await _ in page.load(simulatedRequest: request, responseHTML: "<!doctype html>") {}
                guard let url = bundle.url(forResource: "T3Stash", withExtension: "js") else {
                    throw Failure("The T3 stash is unavailable.")
                }
                let script = try String(contentsOf: url, encoding: .utf8)
                _ = try await page.callJavaScript(script + "\nwindow.stash = T3Stash;")
                let exists = try await page.callJavaScript("return localStorage.getItem(stash.key) !== null")
                if exists as? Bool == false {
                    let file = directory.appending(path: "prompt-stash-v2.json")
                    if FileManager.default.fileExists(atPath: file.path) {
                        let raw = try String(contentsOf: file, encoding: .utf8)
                        try await update("stash.migrate(raw)", ["raw": raw])
                    } else {
                        #if os(macOS)
                        try await importDrafts(directory.appending(path: "TaskWorkspace"))
                        #endif
                    }
                }
                try await update("")
            } catch {
                warning = error.localizedDescription
                throw error
            }
        }
    }

    func ready() async throws { try await loading.value }

    func stash(_ prompt: String, images: [Data] = []) async throws {
        try await ready()
        try await update("stash.add(id, prompt, images)", [
            "id": UUID().uuidString, "prompt": prompt, "images": images.map { $0.base64EncodedString() }
        ])
    }

    func remove(_ id: String) async throws {
        try await ready()
        try await update("stash.take(id)", ["id": id])
    }

    private func update(_ action: String, _ arguments: [String: Any] = [:]) async throws {
        guard let json = try await page.callJavaScript(action + "; return stash.entries()", arguments: arguments) as? String
        else { throw Failure("Could not read the prompt stash.") }
        entries = try JSONDecoder().decode([StashedPrompt].self, from: Data(json.utf8))
    }

    private struct Failure: LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }

    #if os(macOS)
    /// Import once without modifying the old workspace file or deleting its images.
    private func importDrafts(_ directory: URL) async throws {
        struct Draft: Decodable { let id: UUID; let text: String; let imageFiles: [String] }
        struct Project: Decodable { let scratchpad: [Draft] }
        struct Store: Decodable { let workspaces: [Project]; let archived: [Project]? }
        let old = directory.appending(path: "t3-workspaces.json")
        guard FileManager.default.fileExists(atPath: old.path) else { return }
        let store = try JSONDecoder().decode(Store.self, from: Data(contentsOf: old))
        let drafts = (store.workspaces + (store.archived ?? [])).flatMap(\.scratchpad)
        guard !drafts.isEmpty else { return }
        let folder = directory.appending(path: "Scratchpad")
        let rows = try drafts.reversed().map { draft -> [String: Any] in
            let images = try draft.imageFiles.map { filename in
                guard filename == (filename as NSString).lastPathComponent, filename.hasSuffix(".jpg") else {
                    throw Failure("Could not import the old scratchpad images.")
                }
                return try Data(contentsOf: folder.appending(path: filename)).base64EncodedString()
            }
            return ["id": draft.id.uuidString, "text": draft.text, "images": images]
        }
        try await update("stash.importDrafts(rows)", ["rows": rows])
    }
    #endif
}
