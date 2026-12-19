import { threadHasCaughtUpTo } from '../t3/packages/client-runtime/src/state/threadState.ts'
import {
  buildThreadFeed,
  createThreadFeedCache,
  deriveThreadFeedPresentation,
  threadFeedRunIsUnsettled,
} from '../t3/packages/client-runtime/src/work-log/threadFeed.ts'
import {
  deriveThreadActivityRun,
  deriveRunlessWorkStartedAt,
  deriveThreadStructureRuntime,
} from '../t3/packages/client-runtime/src/state/threadExecution.ts'
import {
  resolveThreadWorkingStartedAt,
  threadRuntimeIsActive,
} from '../t3/packages/client-runtime/src/state/models.ts'
import { isCompactionCommandMessage, type OrchestrationV2ThreadProjection, type RunId } from '@t3tools/contracts'
import { resolveComposerDispatchMode } from '../t3/packages/client-runtime/src/state/composerDispatch.ts'
import {
  deriveThreadQueueWorkflowState,
  resolveActiveThreadRun,
  threadCanSteer,
} from '../t3/packages/client-runtime/src/state/threadWorkflows.ts'
export { deriveThreadQueueWorkflowState }
export { canForkProjectedAssistantItem } from '../t3/packages/client-runtime/src/state/threadWorkflows.ts'
export { presentThreadShell } from '../t3/packages/client-runtime/src/state/models.ts'
export { hasUnseenCompletion, resolveThreadListRowStatus } from '../t3/packages/client-runtime/src/state/threadStatus.ts'
export { deriveReportedModelSelection, threadRuntimeHasInterruptibleRun } from '../t3/packages/client-runtime/src/state/threadExecution.ts'
export { isReasoningSelect, selectableProviderOptionChoices } from '../t3/packages/client-runtime/src/modelTraits.ts'
export {
  createModelSelection,
  getProviderOptionCurrentValue,
  getProviderOptionDescriptors,
  pickModelSelection,
} from '@t3tools/shared/model'
import { scoreSlashSkillQuery } from '../t3/apps/mobile/src/features/threads/composerSlashSkillSearch.ts'
import { getProviderSkillsForSlashMenu, resolveProviderSkillsForCwd } from '../t3/packages/client-runtime/src/providerSkills.ts'
export { queuedRunEditBlockedReason } from '../t3/packages/client-runtime/src/queuedRunEdit.ts'
export { buildPendingUserInputAnswers } from '../t3/packages/client-runtime/src/state/pendingUserInput.ts'
import { derivePendingThreadRequests } from '../t3/packages/client-runtime/src/state/threadRequests.ts'
export { derivePendingThreadRequests, seedUserInputDraftAnswers } from '../t3/packages/client-runtime/src/state/threadRequests.ts'
export {
  resolveUserMessageGrouping,
  resolveUserMessagePresentation,
} from '../t3/packages/client-runtime/src/userMessage.ts'

export function skillMenu(provider, cwd, query = '') {
  if (!provider) return []
  const skills = getProviderSkillsForSlashMenu(resolveProviderSkillsForCwd(provider, cwd), true)
  return skills.flatMap(skill => {
    const score = scoreSlashSkillQuery(skill, query)
    return score == null ? [] : [{ skill, score }]
  }).sort((a, b) => a.score - b.score)
    .map(({ skill }) => ({ name: skill.name, description: skill.shortDescription ?? skill.description ?? '' }))
}

// Resolve against the latest projection at submission, including provider
// capability, startup, stop requests and compaction. When no run is attached
// the server resolves "auto" against its authoritative state.
export function dispatchMode(projection: OrchestrationV2ThreadProjection | undefined, queue: boolean) {
  if (!projection) return queue ? 'queue' : 'auto'
  return followUpChoice(projection, queue ? 'queue' : 'steer') ?? 'auto'
}

// The same T3 decision drives the glyph and the send, rechecked after uploads.
export function followUpChoice(projection: OrchestrationV2ThreadProjection, preference?: 'steer' | 'queue') {
  const runtime = deriveThreadStructureRuntime(projection)
  if (!threadRuntimeIsActive(runtime)) return undefined
  const activeRun = resolveActiveThreadRun(projection)
  const prompt = projection.messages.find((m) => m.id === activeRun?.userMessageId)
  const compactions = projection.visibleTurnItems.filter(
    ({ item }) => item.runId === activeRun?.id && item.type === 'compaction',
  )
  const canSteer = threadCanSteer(projection, {
    activeRunId: activeRun?.id,
    compactCommandIsActive: !!prompt && isCompactionCommandMessage(prompt) &&
      !compactions.some(({ item }) => ['completed', 'failed', 'interrupted', 'cancelled'].includes(item.status)),
    compactionRunning: compactions.some(({ item }) => item.status === 'running'),
  })
  // A response to a visible approval belongs to the active turn.
  const approval = derivePendingThreadRequests(projection).approvals.length > 0
  const mode = (activeTurnDefault: 'queue' | 'steer') => resolveComposerDispatchMode({
    running: true, canSteer, alternateModifier: false, activeTurnDefault: approval ? 'steer' : activeTurnDefault,
  })
  if (preference) return mode(preference)
  return mode('steer') === mode('queue') ? mode('steer') : 'preference'
}

// Keep the timeline collapsed. Only a request for steps needs the expanded rows.
export function createChatFeed() {
  const cache = createThreadFeedCache()
  return (projection: OrchestrationV2ThreadProjection) => {
    const { visibleTurnItems, attempts, nodes } = projection
    const feed = buildThreadFeed(visibleTurnItems, { attempts, nodes, cache })
    const latestRun = deriveThreadActivityRun(projection)
    const runtime = deriveThreadStructureRuntime(projection)
    const runless = deriveRunlessWorkStartedAt(projection)
    const started = resolveThreadWorkingStartedAt({ latestRun, runtime }) ?? runless
    const rows = (runs: ReadonlySet<RunId>) => deriveThreadFeedPresentation(
      feed, latestRun, runs, new Set(), started, runless !== null, cache,
    )
    // T3 mobile shows actions only on the last assistant message of a
    // settled run. A progress update can finish streaming long before that.
    const active = threadFeedRunIsUnsettled(latestRun) ? latestRun.runId : null
    const replies = new Map<RunId, string>()
    for (const entry of feed) {
      if (entry.type !== 'message' || entry.message.role !== 'assistant') continue
      const { runId, id, projectedItem } = entry.message
      const item = projectedItem?.item
      if (runId && runId !== active && !(item?.type === 'assistant_message' && item.delivery === 'async'))
        replies.set(runId, id)
    }
    return { collapsed: rows(new Set()), expand: rows, replies }
  }
}

// Each native window receives one timeline update. A queued prompt and its
// replacement must never be published on separate subscriptions.
export function transcriptPage(state, messages, queue, writes: Map<string, number>) {
  const rendered = new Set(messages.filter(m => m.role === 'user').map(m => m.id))
  const acknowledged = new Set(rendered)
  const visibleQueue = queue.filter(entry => !rendered.has(entry.messageID))
  for (const entry of visibleQueue) acknowledged.add(entry.messageID)
  // As in T3 mobile, an acknowledged write can already be outside this
  // snapshot, rolled back, or hidden in a fold when the stream catches up.
  for (const [messageId, sequence] of writes) {
    if (threadHasCaughtUpTo({ messageId, sequence }, {
      sequence: state.sequence, messages: state.projection.messages,
    })) {
      acknowledged.add(messageId)
      writes.delete(messageId)
    }
  }
  return { messages, queue: visibleQueue, acknowledged: [...acknowledged], hasEarlier: !!state.historyCursor }
}
