import Foundation

typealias TaskActions = Set<TaskCapability>

nonisolated extension WireTask {
    var isSubagent: Bool { lineage?.relationshipToParent == "subagent" }
    var isSideChat: Bool { lineage?.sideChat == true }
    var isSettled: Bool { section == .settled }

    static func newestFirst(_ lhs: WireTask, _ rhs: WireTask) -> Bool {
        lhs.updatedAt == rhs.updatedAt ? lhs.id < rhs.id : lhs.updatedAt > rhs.updatedAt
    }
}
