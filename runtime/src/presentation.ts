// The native subset of T3's presentation. The generator and the runtime
// contract tests read these same schemas. No schema traversal on a UI update.
import * as S from 'effect/Schema'
import {
  DeviceServiceState, PreviewSessionSnapshot, PullRequestChecksState, PullRequestReviewDecision, PullRequestState,
  OrchestrationV2AppThreadLineage, OrchestrationV2UserInputQuestion, ProviderApprovalDecision, ProviderApprovalOption,
  ProviderOptionChoice, RuntimeMode, ServerProviderSkill, ThreadPullRequestLink, ThreadPullRequestSnapshot,
  ThreadTokenUsageSnapshot,
} from '@t3tools/contracts'

const { String: text, Boolean: bool, Array: list, Struct: struct } = S
const named = <T extends S.Top>(identifier: string, schema: T) => schema.annotate({ identifier })
const opt = <T extends S.Top>(field: T) => S.optional(S.NullOr(field))
const uuid = named('UUID', text.check(S.isPattern(/^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i)))
const date = named('Date', S.Finite)
const mode = named('PermissionMode', RuntimeMode)
const usage = named('ThreadTokenUsage', struct({
  usedTokens: ThreadTokenUsageSnapshot.fields.usedTokens,
  maxTokens: ThreadTokenUsageSnapshot.fields.maxTokens,
}))
const choice = named('ProviderOptionChoice', ProviderOptionChoice)
const approval = named('ProviderApprovalOption', struct({
  ...ProviderApprovalOption.fields, decision: named('ProviderApprovalDecision', ProviderApprovalDecision),
}))
const questionFields = OrchestrationV2UserInputQuestion.fields
const option = named('AgentQuestionOption', questionFields.options.value)
const question = named('AgentQuestion', struct({
  ...questionFields, options: list(option),
  // derivePendingThreadRequests normalizes this optional provider flag.
  multiSelect: bool,
}))
const interaction = named('AgentInteraction', struct({
  id: text, taskID: text, title: text, detail: text, questions: list(question),
  options: list(approval), dismissible: opt(bool), supportsResponse: bool,
}))
const provider = named('AgentProvider', struct({ instanceId: text, driver: text, name: text }))
const skill = named('AgentSkill', struct({ name: ServerProviderSkill.fields.name, description: text }))
const model = named('AgentModel', struct({
  id: text, name: text, family: opt(text), reasoningChoices: list(choice),
  supportsFastMode: bool, permissionModes: opt(list(mode)),
}))
export const statusLabels = {
  processing: 'Processing', waiting: 'Needs input', done: 'Done', idle: 'Ready',
  failed: 'Failed', stopped: 'Stopped', unknown: 'Offline',
} as const
const status = named('AgentThreadStatus', S.Literals(Object.values(statusLabels)))
export const TaskStartCheckout = S.Literals(['worktree', 'current'])
const lineage = named('ThreadLineage', OrchestrationV2AppThreadLineage)
const hit = named('ThreadSearchHit', struct({ id: text, snippet: text }))
export const TaskCapability = S.Literals([
  'reorder', 'settle', 'restore', 'snooze', 'unsnooze', 'fork', 'rename', 'markRead', 'markUnread', 'delete',
  'prompt', 'interrupt', 'selectModel', 'sideChat', 'attachImages',
])
export const FollowUpChoice = S.Literals(['steer', 'queue', 'preference'])
export const TaskSection = S.Literals(['active', 'snoozed', 'settled'])
export const SettledPage = S.Literals(['available', 'pending', 'failed'])
export const MessageRole = S.Literals(['user', 'assistant'])
const url = named('URL', text.check(S.isPattern(/^[a-z][a-z0-9+.-]*:/i)))
const checkout = named('TaskCheckout', struct({ repository: url, worktree: opt(url) }))
const link = ThreadPullRequestLink.fields
const pr = ThreadPullRequestSnapshot.fields
// The native badge distinguishes an open draft from a ready pull request.
export const pullRequestStates = S.Literals([...PullRequestState.literals, 'draft'])
const pullRequest = named('PullRequest', struct({
  url, number: link.number, title: pr.title, repository: link.repository, branch: pr.headBranch, base: opt(pr.baseBranch),
  state: named('PullRequestState', pullRequestStates), checks: opt(named('PullRequestChecks', PullRequestChecksState)),
  review: opt(named('PullRequestReview', PullRequestReviewDecision)), isWatched: opt(bool),
}))
export const task = named('WireTask', struct({
  id: text, title: text, provider, status,
  projectName: text, path: text, directory: text, workspaceID: opt(uuid), updatedAt: date,
  hasUnreadResult: bool, runningSubagentCount: S.Int, section: named('TaskSection', TaskSection), snoozedUntil: opt(date),
  followUp: opt(named('FollowUpChoice', FollowUpChoice)),
  listed: bool, actions: named('TaskActions', list(TaskCapability)), model: opt(text),
  reasoningEffort: opt(text), isFastMode: opt(bool), permissionMode: opt(mode),
  contextUsage: opt(usage), interactions: list(interaction), checkout: opt(checkout),
  pullRequests: list(pullRequest), lineage: opt(lineage),
}))
const catalog = named('WireProvider', struct({
  provider, isAvailable: bool, error: opt(text), models: opt(list(model)), draftTemplate: opt(task),
  deletionMessage: text,
}))
const workspace = named('WireWorkspace', struct({
  id: uuid, name: text, folders: list(text), faviconPath: opt(text),
  defaultDraft: opt(task), defaultCheckout: opt(named('TaskStartCheckout', TaskStartCheckout)),
}))
const preset = named('SnoozePreset', struct({ id: text, label: text, whenLabel: text, snoozedUntil: text }))
const sidebarFields = {
  tasks: list(task), snoozePresets: list(preset), olderSettled: S.NullOr(named('SettledPage', SettledPage)),
  hostName: opt(text),
}
export const sidebar = named('T3Sidebar', struct(sidebarFields))
export const snapshot = named('WireTasksSnapshot', struct({
  tasks: sidebarFields.tasks, workspaces: list(workspace), providers: list(catalog),
  providerOverrides: opt(S.Record(text, list(catalog))), snoozePresets: sidebarFields.snoozePresets,
  olderSettled: sidebarFields.olderSettled, hostName: sidebarFields.hostName, defaultPermissionMode: opt(mode),
}))
const tool = named('TranscriptToolCall', struct({
  name: text, argument: opt(text), summary: opt(text), isCommand: opt(bool),
}))
// Swift's tagged enum is also used by the local pending-message animation.
const block = named('TranscriptBlock', S.Union([
  struct({ text: struct({ text, id: text }) }),
  struct({ tools: struct({ count: S.Int, latest: opt(tool), id: text }) }),
]))
const htmlRender = named('T3HTMLRender', struct({ attachmentId: text, title: text, height: S.Int, compactHeight: S.Int }))
const presentation = named('T3Presentation', struct({
  html: opt(htmlRender),
  streaming: opt(bool), showReplyActions: opt(bool), forkRunID: opt(text), folded: opt(bool), label: opt(text),
  workingSince: opt(date), activity: opt(tool), attribution: opt(text), grouped: opt(bool),
}))
const message = named('TranscriptMessage', struct({
  id: text, role: named('MessageRole', MessageRole), blocks: list(block),
  imageCount: opt(S.Int), t3: opt(presentation),
}))
const queued = named('QueuedPrompt', struct({
  id: uuid, runID: text, messageID: text, text: text, imageCount: S.Int, canSendNow: bool,
  editBlocked: opt(text), isFromAgent: bool,
}))
export const page = named('T3TranscriptPage', struct({
  messages: list(message), queue: list(queued), acknowledged: list(text), hasEarlier: bool,
}))

// Use T3's actual device records. The device picker only needs three of the
// service's other fields, so leave tool versions and host setup data in T3.
const devices = DeviceServiceState.from.fields
const device = named('T3Device', devices.devices.value)
const session = named('T3DeviceSession', devices.sessions.value)
const deviceSettings = named('T3DeviceSettings', struct({ appearance: opt(text) }))
const deviceDetail = named('T3DeviceDetail', struct({ settings: deviceSettings }))
const deviceList = named('T3DeviceList', struct({
  devices: list(device), sessions: list(session),
  hostStatus: text, hostStatusDetail: devices.hostStatusDetail, onboardingCompleted: devices.onboardingCompleted,
}))
// Besides full preview snapshots, client.ts sends partial close and failure events.
const tab = PreviewSessionSnapshot.fields
const states = tab.navStatus.members.map(s => s.fields)
const loaded = states.find(state => 'url' in state && 'title' in state)!
const navigation = named('T3Navigation', struct({
  _tag: S.Literals(states.map(state => state._tag.schema.literal)),
  url: opt(loaded.url), title: opt(loaded.title),
}))
const preview = named('T3Preview', struct({
  threadId: tab.threadId, tabId: tab.tabId, navStatus: opt(navigation),
  canGoBack: opt(tab.canGoBack), canGoForward: opt(tab.canGoForward), closed: opt(bool), runtime: tab.runtime,
}))
export const records = [
  choice, usage, approval, option, question, lineage, hit, interaction, provider, skill, model, checkout, pullRequest,
  task, catalog, workspace, preset, snapshot, sidebar, tool, htmlRender, presentation, message, queued, page,
  device, session, deviceList, deviceSettings, deviceDetail, navigation, preview,
]
