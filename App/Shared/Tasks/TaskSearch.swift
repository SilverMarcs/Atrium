import SwiftUI

/// T3 ranks each host's local fields and transcript matches.
@MainActor @Observable
final class TaskSearch {
    struct Query: Equatable {
        let text: String
        let hosts: [String]
    }

    private var results: [String: [ThreadSearchHit]] = [:]
    private var query = ""
    private(set) var loading = false
    private(set) var failed = false

    func snippet(_ text: String, for item: HostTask) -> String? {
        guard query == text, let value = results[item.id.hostID]?.first(where: { $0.id == item.id.taskID })?.snippet,
              !value.isEmpty else { return nil }
        return value
    }

    func rows(_ text: String, in hosts: HostDirectory) -> [HostTask] {
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return hosts.listedTasks }
        guard query == text else { return [] }
        return hosts.visibleHosts.flatMap { host in
            (results[host.id] ?? []).compactMap { hit in
                hosts.task(TaskRef(hostID: host.id, taskID: hit.id))
            }
        }
    }

    func search(_ request: Query, in directory: HostDirectory) async {
        let hadQuery = !query.isEmpty
        query = request.text
        results.removeAll()
        failed = false
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        loading = !needle.isEmpty && !request.hosts.isEmpty
        // An empty query releases T3's search mount, including any older settled rows.
        guard loading || hadQuery else { return }
        if loading {
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
        }
        var answered = false
        await withTaskGroup(of: (String, [ThreadSearchHit]?).self) { group in
            for id in request.hosts {
                guard let host = directory.host(id) else { continue }
                let name = host.name
                group.addTask {
                    guard case .search(let hits) = try? await host.request(.search(query: needle, hostName: name)) else { return (id, nil) }
                    return (id, hits)
                }
            }
            for await (host, results) in group {
                guard !Task.isCancelled, let results else { continue }
                answered = true
                self.results[host] = results
            }
        }
        guard !Task.isCancelled, loading else { return }
        loading = false
        failed = !answered
    }
}

extension View {
    func conversationSearch(_ search: TaskSearch, text: String, hosts: HostDirectory) -> some View {
        let query = TaskSearch.Query(text: text, hosts: hosts.visibleHosts.filter(\.isConnected).map(\.id))
        return task(id: query) { await search.search(query, in: hosts) }
    }
}
