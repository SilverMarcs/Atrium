import Foundation
import JavaScriptCore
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

/// One stash per app installation, across projects and paired Macs. T3's
/// promptStashStore owns the entries, limits and serialized storage format.
/// All mutations are synchronous so a failed save leaves the composer intact.
@MainActor @Observable
final class PromptStash {
    #if os(macOS)
    static let shared = PromptStash(directory: HostStorage.directory)
    #else
    static let shared = PromptStash(directory: .applicationSupportDirectory)
    #endif

    private(set) var entries: [StashedPrompt] = []
    private(set) var warning: String?
    private let file: URL
    @ObservationIgnored private var context: JSContext?

    private struct Document: Decodable {
        struct State: Decodable { let entries: [StashedPrompt] }
        let version: Int
        let state: State
    }

    init(directory: URL, bundle: Bundle = .main) {
        file = directory.appending(path: "prompt-stash-v2.json")
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            guard let script = bundle.url(forResource: "T3Stash", withExtension: "js"),
                  let context = JSContext() else { throw Failure("The T3 stash is unavailable.") }
            let hasFile = FileManager.default.fileExists(atPath: file.path)
            if hasFile {
                let data = try Data(contentsOf: file)
                entries = try Self.decode(data)
                context.setObject(String(decoding: data, as: UTF8.self), forKeyedSubscript: "stashContents" as NSString)
            }
            context.evaluateScript(try String(contentsOf: script, encoding: .utf8))
            guard context.exception == nil else { throw Failure("The T3 stash could not load.") }
            self.context = context
            #if os(macOS)
            if !hasFile { try importDrafts(directory.appending(path: "TaskWorkspace")) }
            #endif
        } catch {
            warning = error.localizedDescription
        }
    }

    private static func decode(_ data: Data) throws -> [StashedPrompt] {
        let doc = try JSONDecoder().decode(Document.self, from: data)
        guard doc.version == 2 else { throw Failure("The saved stash needs a newer version of Diffs.") }
        return doc.state.entries
    }

    func stash(_ prompt: String, images: [Data] = []) throws {
        try commit(expectedCount: entries.count + 1) {
            try call("add", [UUID().uuidString, prompt, images.map { $0.base64EncodedString() }])
        }
    }

    func remove(_ id: String) throws {
        try commit(expectedCount: entries.count - 1) { try call("take", [id]) }
    }

    private func commit(expectedCount: Int, _ operation: () throws -> Void) throws {
        guard let context else { throw Failure(warning ?? "The stash is unavailable.") }
        let key = "stashContents" as NSString
        let previous = context.objectForKeyedSubscript(key)
        do {
            try operation()
            guard let value = context.objectForKeyedSubscript(key), value.isString else {
                throw Failure("Could not save the stash.")
            }
            let data = Data(value.toString().utf8)
            let next = try Self.decode(data)
            // The web store falls back to an empty stash if its schema rejects
            // a document. Never replace the original on a partial decode.
            guard next.count == expectedCount else { throw Failure("Could not read all saved prompts.") }
            try data.write(to: file, options: .atomic)
            entries = next
        } catch {
            context.setObject(previous, forKeyedSubscript: key)
            throw error
        }
    }

    private func call(_ name: String, _ arguments: [Any]) throws {
        guard let context else { throw Failure("The stash is unavailable.") }
        context.objectForKeyedSubscript("T3Stash")?.invokeMethod(name, withArguments: arguments)
        if let exception = context.exception {
            context.exception = nil
            throw Failure(exception.forProperty("message")?.toString() ?? "Could not update the stash.")
        }
    }

    private struct Failure: LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }

    #if os(macOS)
    /// Import once without modifying the old workspace file or deleting its images.
    private func importDrafts(_ directory: URL) throws {
        struct Draft: Decodable { let id: UUID; let text: String; let imageFiles: [String] }
        struct Project: Decodable { let scratchpad: [Draft] }
        struct Store: Decodable { let workspaces: [Project]; let archived: [Project]? }
        let old = directory.appending(path: "t3-workspaces.json")
        guard FileManager.default.fileExists(atPath: old.path) else { return }
        let store = try JSONDecoder().decode(Store.self, from: Data(contentsOf: old))
        let drafts = (store.workspaces + (store.archived ?? [])).flatMap(\.scratchpad)
        guard !drafts.isEmpty else { return }
        let folder = directory.appending(path: "Scratchpad")
        try commit(expectedCount: drafts.count) {
            for draft in drafts.reversed() {
                let images = try draft.imageFiles.map { filename in
                    guard filename == (filename as NSString).lastPathComponent, filename.hasSuffix(".jpg") else {
                        throw Failure("Could not import the old scratchpad images.")
                    }
                    return try Data(contentsOf: folder.appending(path: filename)).base64EncodedString()
                }
                try call("add", [draft.id.uuidString, draft.text, images])
            }
        }
    }
    #endif
}
