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

/// Keep T3's v2 document on this device, independent of any connected host.
@MainActor @Observable
final class PromptStash {
    #if os(macOS)
    static let shared = PromptStash(directory: HostStorage.directory)
    #else
    static let shared = PromptStash(directory: .applicationSupportDirectory)
    #endif

    private(set) var entries: [StashedPrompt] = []
    private(set) var warning: String?
    private static let empty = #"{"version":2,"state":{"entries":[]}}"#
    private let file: URL
    private let bundle: Bundle
    @ObservationIgnored private var loading: Task<Void, Error>!
    @ObservationIgnored private var pending: Task<Void, Error>?

    init(directory: URL, bundle: Bundle = .main, store: WKWebsiteDataStore? = nil) {
        self.bundle = bundle
        file = directory.appending(path: "t3-prompt-stash-v2.json")
        loading = Task {
            do {
                if FileManager.default.fileExists(atPath: file.path) {
                    entries = try decode(Data(contentsOf: file))
                    return
                }
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                let legacy = directory.appending(path: "prompt-stash-v2.json")
                if let saved = try await readWebStash(store ?? .default()) {
                    try save(Data(saved.utf8))
                } else if FileManager.default.fileExists(atPath: legacy.path) {
                    try save(Data(contentsOf: legacy))
                } else {
                    #if os(macOS)
                    try await importDrafts(directory.appending(path: "TaskWorkspace"))
                    #endif
                    if !FileManager.default.fileExists(atPath: file.path) {
                        try save(Data(Self.empty.utf8))
                    }
                }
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

    // Only the first launch needs the old persistent origin. Never delete its contents.
    private func readWebStash(_ store: WKWebsiteDataStore) async throws -> String? {
        var config = WebPage.Configuration()
        config.websiteDataStore = store
        let page = WebPage(configuration: config)
        let request = URLRequest(url: URL(string: "https://stash.invalid/")!)
        for try await _ in page.load(simulatedRequest: request, responseHTML: "<!doctype html>") {}
        return try await page.callJavaScript("return localStorage.getItem('t3code:prompt-stash:v2')") as? String
    }

    private func decode(_ data: Data) throws -> [StashedPrompt] {
        struct Document: Decodable {
            struct State: Decodable { let entries: [StashedPrompt] }
            let version: Int
            let state: State
        }
        let document = try JSONDecoder().decode(Document.self, from: data)
        guard document.version == 2 else { throw Failure("Unsupported prompt stash version.") }
        return document.state.entries
    }

    private func save(_ data: Data) throws {
        let next = try decode(data)
        try data.write(to: file, options: .atomic)
        entries = next
    }

    @ObservationIgnored private weak var installed: WKWebView?
    private let world = WKContentWorld.world(name: "DiffsPromptStash")

    private func engine() async throws -> WKWebView {
        let web: WKWebView
        if let runtime = T3WebClient.stashEngine {
            if installed === runtime { return runtime }
            web = runtime
        } else {
            // Before pairing or during a reconnect, release the temporary engine after the edit.
            let config = WKWebViewConfiguration()
            config.websiteDataStore = .nonPersistent()
            web = WKWebView(frame: .zero, configuration: config)
        }
        guard let url = bundle.url(forResource: "T3Stash", withExtension: "js") else {
            throw Failure("The T3 stash is unavailable.")
        }
        // Private storage adapter. Neither the page nor a host channel sees the document.
        let script = """
        const window = new EventTarget();
        const values = new Map();
        const localStorage = {
            getItem: key => values.get(key) ?? null,
            setItem: (key, value) => values.set(key, value),
            removeItem: key => values.delete(key)
        };
        \(try String(contentsOf: url, encoding: .utf8))
        globalThis.editStash = (raw, edit) => {
            try {
                if (raw !== null) T3Stash.migrate(raw);
                edit(T3Stash);
                return values.get(T3Stash.key);
            } finally {
                // Release images even after a failed edit. Swift owns the visible entries.
                values.set(T3Stash.key, '\(Self.empty)');
                window.dispatchEvent(new StorageEvent("storage", { key: T3Stash.key }));
                values.clear();
            }
        };
        """
        _ = try await web.callAsyncJavaScript(script, contentWorld: world)
        installed = web
        return web
    }

    private func update(_ action: String, _ arguments: [String: Any] = [:]) async throws {
        // Serialize read-modify-write across the await. A failed write leaves both
        // the previous document and the visible entries intact.
        let operation = Task { [pending] in
            _ = await pending?.result
            let web = try await engine()
            var input = arguments
            input["raw"] = try FileManager.default.fileExists(atPath: file.path)
                ? String(contentsOf: file, encoding: .utf8) : NSNull()
            let script = "return editStash(raw, stash => \(action))"
            guard let json = try await web.callAsyncJavaScript(script, arguments: input, contentWorld: world) as? String
            else { throw Failure("Could not read the prompt stash.") }
            try save(Data(json.utf8))
        }
        pending = operation
        try await operation.value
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
