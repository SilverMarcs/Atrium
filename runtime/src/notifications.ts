import { mFallback } from 'gt-i18n'
import { monitorHoldsWakeCompletion } from '@t3tools/shared/orchestrationV2PendingBackgroundWork'
import { THREAD_STATUS_TEXT } from '../t3/packages/client-runtime/src/state/threadActivityAnnouncement.ts'
import { resolveThreadListStatus } from '../t3/packages/client-runtime/src/state/threadStatus.ts'
import { resolveBackgroundThreadRequest } from '../t3/apps/web/src/components/backgroundThreadAnnouncement.ts'
import { createThreadNotificationGate, isSnoozedForNotification } from '../t3/apps/web/src/components/ThreadNotificationCoordinator.logic.ts'

// Adapt the same observations as T3's web coordinator. Its gate owns first
// sighting, request deduplication, stop suppression and delayed monitor wakes.
export function threadNotifications(notify, signal?) {
  let previous = new Map()
  const gate = createThreadNotificationGate((id, kind) => {
    const status = previous.get(id)?.status
    const label = kind === 'completion' ? 'done'
      : status === 'limited' ? 'failed' : status === 'request' ? 'input' : status
    notify({ id, body: mFallback(THREAD_STATUS_TEXT[label]) })
  })
  signal?.addEventListener('abort', () => gate.clear(), { once: true })
  return (rows, now = Date.now()) => {
    const prior = previous
    previous = new Map()
    for (const { thread, listed } of rows) {
      if (!listed) continue
      const raw = thread.source
      const run = thread.latestRun
      let status = resolveThreadListStatus(thread)
      if (status === 'ready' && run?.status === 'failed') status = 'failed'
      const needsAttention = ['input', 'approval', 'request', 'failed', 'limited'].includes(status)
      const requestId = needsAttention ? resolveBackgroundThreadRequest(thread).requestId : null
      const settled = status === 'ready' && run?.status === 'completed' && !monitorHoldsWakeCompletion(raw)
      const at = Date.parse(run?.completedAt ?? '')
      const state = {
        status, requestId,
        attention: !needsAttention ? null : requestId !== null ? status + ':' + requestId : (run?.runId ?? '') + ':' + status,
        settled, completedAt: settled && Number.isFinite(at) ? at : null,
        backgroundWake: raw.latestRunBackgroundWake === true,
      }
      previous.set(thread.id, state)
      gate.observe(thread.id, prior.get(thread.id), state, {
        archived: thread.archivedAt !== null,
        quiet: raw.latestRunStopRequested === true,
        snoozed: isSnoozedForNotification(thread, state.completedAt, now),
      })
    }
    gate.retain(new Set(previous.keys()))
  }
}
