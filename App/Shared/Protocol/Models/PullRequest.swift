import Foundation

nonisolated extension PullRequest: Identifiable {
    var id: URL { url }
}
