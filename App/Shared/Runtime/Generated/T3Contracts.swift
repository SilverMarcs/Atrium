// Generated from T3 contracts by runtime/swift.ts. Run npm --prefix runtime run build.
import Foundation

nonisolated enum PermissionMode: String, Codable, Sendable, CaseIterable {
    case approvalRequired = "approval-required"
    case autoAcceptEdits = "auto-accept-edits"
    case auto = "auto"
    case fullAccess = "full-access"
}

nonisolated enum ProviderApprovalDecision: String, Codable, Sendable, CaseIterable {
    case accept = "accept"
    case acceptForSession = "acceptForSession"
    case acceptAlways = "acceptAlways"
    case decline = "decline"
    case cancel = "cancel"
}

nonisolated enum AgentThreadStatus: String, Codable, Sendable, CaseIterable {
    case processing = "Processing"
    case waiting = "Needs input"
    case done = "Done"
    case idle = "Ready"
    case failed = "Failed"
    case stopped = "Stopped"
    case unknown = "Offline"
}

nonisolated enum TaskStartCheckout: String, Codable, Sendable, CaseIterable {
    case worktree = "worktree"
    case current = "current"
}

nonisolated enum FollowUpChoice: String, Codable, Sendable, CaseIterable {
    case steer = "steer"
    case queue = "queue"
    case preference = "preference"
}

nonisolated enum TaskCapability: String, Codable, Sendable, CaseIterable {
    case reorder = "reorder"
    case settle = "settle"
    case restore = "restore"
    case snooze = "snooze"
    case unsnooze = "unsnooze"
    case fork = "fork"
    case rename = "rename"
    case markRead = "markRead"
    case markUnread = "markUnread"
    case delete = "delete"
    case prompt = "prompt"
    case interrupt = "interrupt"
    case selectModel = "selectModel"
    case sideChat = "sideChat"
    case attachImages = "attachImages"
}

nonisolated enum TaskSection: String, Codable, Sendable, CaseIterable {
    case active = "active"
    case snoozed = "snoozed"
    case settled = "settled"
}

nonisolated enum SettledPage: String, Codable, Sendable, CaseIterable {
    case available = "available"
    case pending = "pending"
    case failed = "failed"
}

nonisolated enum MessageRole: String, Codable, Sendable, CaseIterable {
    case user = "user"
    case assistant = "assistant"
}

nonisolated enum PullRequestState: String, Codable, Sendable, CaseIterable {
    case open = "open"
    case closed = "closed"
    case merged = "merged"
    case draft = "draft"
}

nonisolated enum PullRequestChecks: String, Codable, Sendable, CaseIterable {
    case passing = "passing"
    case failing = "failing"
    case pending = "pending"
}

nonisolated enum PullRequestReview: String, Codable, Sendable, CaseIterable {
    case approved = "approved"
    case changesRequested = "changes-requested"
    case reviewRequired = "review-required"
}

nonisolated enum PullRequestMergeMethod: String, Codable, Sendable, CaseIterable {
    case merge = "merge"
    case squash = "squash"
    case rebase = "rebase"
    case fastForward = "fast-forward"
}

nonisolated struct ProviderOptionChoice: Codable, Sendable, Hashable, Identifiable {
    var id: String
    var label: String
    var description: String?
    var isDefault: Bool?
}

nonisolated struct ThreadTokenUsage: Codable, Sendable, Hashable {
    var usedTokens: Int
    var maxTokens: Int?
}

nonisolated struct ProviderApprovalOption: Codable, Sendable, Hashable {
    var decision: ProviderApprovalDecision
    var label: String
    var warning: String?
}

nonisolated struct AgentQuestionOption: Codable, Sendable, Hashable {
    var label: String
    var description: String
    var value: String?
    var preview: String?
}

nonisolated struct AgentQuestion: Codable, Sendable, Hashable, Identifiable {
    var id: String
    var header: String
    var question: String
    var options: [AgentQuestionOption]
    var multiSelect: Bool
    var minSelections: Int?
    var allowCustomAnswer: Bool?
    var initialAnswer: String?
    var required: Bool?
}

nonisolated struct ThreadLineage: Codable, Sendable, Hashable {
    var parentThreadId: String?
    var relationshipToParent: String?
    var rootThreadId: String
    var sideChat: Bool?
    var workflowStep: Bool?
}

nonisolated struct ThreadSearchHit: Codable, Sendable, Hashable, Identifiable {
    var id: String
    var snippet: String
}

nonisolated struct AgentInteraction: Codable, Sendable, Hashable, Identifiable {
    var id: String
    var taskID: String
    var title: String
    var detail: String
    var questions: [AgentQuestion]
    var options: [ProviderApprovalOption]
    var dismissible: Bool?
    var supportsResponse: Bool
}

nonisolated struct AgentProvider: Codable, Sendable, Hashable {
    var instanceId: String
    var driver: String
    var name: String
}

nonisolated struct AgentSkill: Codable, Sendable, Hashable {
    var name: String
    var description: String
}

nonisolated struct AgentModel: Codable, Sendable, Hashable, Identifiable {
    var id: String
    var name: String
    var family: String?
    var reasoningChoices: [ProviderOptionChoice]
    var supportsFastMode: Bool
    var permissionModes: [PermissionMode]?
}

nonisolated struct TaskCheckout: Codable, Sendable, Hashable {
    var repository: URL
    var worktree: URL?
}

nonisolated struct PullRequest: Codable, Sendable, Hashable {
    var url: URL
    var number: Int
    var title: String
    var repository: String
    var branch: String
    var base: String?
    var state: PullRequestState
    var checks: PullRequestChecks?
    var review: PullRequestReview?
    var isWatched: Bool?
}

nonisolated struct WireTask: Codable, Sendable, Hashable, Identifiable {
    var id: String
    var title: String
    var provider: AgentProvider
    var status: AgentThreadStatus
    var projectName: String
    var path: String
    var directory: String
    var workspaceID: UUID?
    var updatedAt: Date
    var hasUnreadResult: Bool
    var runningSubagentCount: Int
    var section: TaskSection
    var snoozedUntil: Date?
    var followUp: FollowUpChoice?
    var listed: Bool
    var actions: TaskActions
    var model: String?
    var reasoningEffort: String?
    var isFastMode: Bool?
    var permissionMode: PermissionMode?
    var contextUsage: ThreadTokenUsage?
    var interactions: [AgentInteraction]
    var checkout: TaskCheckout?
    var pullRequests: [PullRequest]
    var lineage: ThreadLineage?
}

nonisolated struct WireProvider: Codable, Sendable, Hashable {
    var provider: AgentProvider
    var isAvailable: Bool
    var error: String?
    var models: [AgentModel]?
    var draftTemplate: WireTask?
    var deletionMessage: String
}

nonisolated struct WireWorkspace: Codable, Sendable, Hashable, Identifiable {
    var id: UUID
    var name: String
    var folders: [String]
    var faviconPath: String?
    var defaultDraft: WireTask?
    var defaultCheckout: TaskStartCheckout?
}

nonisolated struct SnoozePreset: Codable, Sendable, Hashable, Identifiable {
    var id: String
    var label: String
    var whenLabel: String
    var snoozedUntil: String
}

nonisolated struct WireTasksSnapshot: Codable, Sendable, Hashable {
    var tasks: [WireTask]
    var workspaces: [WireWorkspace]
    var providers: [WireProvider]
    var providerOverrides: [String: [WireProvider]]?
    var snoozePresets: [SnoozePreset]
    var olderSettled: SettledPage?
    var hostName: String?
    var defaultPermissionMode: PermissionMode?
}

nonisolated struct T3Sidebar: Codable, Sendable, Hashable {
    var tasks: [WireTask]
    var snoozePresets: [SnoozePreset]
    var olderSettled: SettledPage?
    var hostName: String?
}

nonisolated struct TranscriptToolCall: Codable, Sendable, Hashable {
    var name: String
    var argument: String?
    var summary: String?
    var isCommand: Bool?
}

nonisolated struct T3HTMLRender: Codable, Sendable, Hashable {
    var attachmentId: String
    var title: String
    var height: Int
    var compactHeight: Int
}

nonisolated struct T3Presentation: Codable, Sendable, Hashable {
    var html: T3HTMLRender?
    var streaming: Bool?
    var showReplyActions: Bool?
    var forkRunID: String?
    var folded: Bool?
    var label: String?
    var workingSince: Date?
    var activity: TranscriptToolCall?
    var attribution: String?
    var grouped: Bool?
}

nonisolated struct TranscriptMessage: Codable, Sendable, Hashable, Identifiable {
    var id: String
    var role: MessageRole
    var blocks: [TranscriptBlock]
    var imageCount: Int?
    var t3: T3Presentation?
}

nonisolated struct QueuedPrompt: Codable, Sendable, Hashable, Identifiable {
    var id: UUID
    var runID: String
    var messageID: String
    var text: String
    var imageCount: Int
    var canSendNow: Bool
    var editBlocked: String?
    var isFromAgent: Bool
}

nonisolated struct T3TranscriptPage: Codable, Sendable, Hashable {
    var messages: [TranscriptMessage]
    var queue: [QueuedPrompt]
    var acknowledged: [String]
    var hasEarlier: Bool
}

nonisolated struct T3Device: Codable, Sendable, Hashable, Identifiable {
    var hostId: String
    var id: String
    var platform: String
    var name: String
    var version: String
    var booted: Bool
    var physical: Bool
}

nonisolated struct T3DeviceSession: Codable, Sendable, Hashable {
    var threadId: String
    var hostId: String
    var deviceId: String
    var openedAs: String?
    var platform: String
    var openedAt: String
}

nonisolated struct T3DeviceList: Codable, Sendable, Hashable {
    var devices: [T3Device]
    var sessions: [T3DeviceSession]
    var hostStatus: String
    var hostStatusDetail: String?
    var onboardingCompleted: Bool
}

nonisolated struct T3DeviceSettings: Codable, Sendable, Hashable {
    var appearance: String?
}

nonisolated struct T3DeviceDetail: Codable, Sendable, Hashable {
    var settings: T3DeviceSettings
}

nonisolated struct T3Navigation: Codable, Sendable, Hashable {
    var _tag: String
    var url: String?
    var title: String?
}

nonisolated struct T3Preview: Codable, Sendable, Hashable {
    var threadId: String
    var tabId: String
    var navStatus: T3Navigation?
    var canGoBack: Bool?
    var canGoForward: Bool?
    var closed: Bool?
    var runtime: String?
}
