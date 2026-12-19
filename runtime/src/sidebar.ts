import { threadRuntimeCanArchive } from '../t3/packages/client-runtime/src/state/models.ts'
import { canMarkLatestRunUnread } from '../t3/apps/web/src/components/threadActionMenu.logic.ts'
import { threadSearchMatchKey } from '../t3/packages/client-runtime/src/state/threadSearch.ts'
// The shell keeps child threads available to inspectors. Only T3's listed
// threads become sidebar rows, in the same order as the upstream client.
import { partitionThreadList, searchThreadList } from '../t3/packages/client-runtime/src/state/threadList.ts'
import { canSnooze, resolveSnoozePresets, pickSnoozePreset } from '../t3/packages/client-runtime/src/state/threadSettled.ts'
import { threadRuntimeHasInterruptibleRun } from './chat.ts'
import { hasUnseenCompletion } from '../t3/packages/client-runtime/src/state/threadStatus.ts'

import { createThreadMovePlanner } from '../t3/packages/client-runtime/src/state/threadOrder.ts'
import { scopedThreadKey, parseScopedThreadKey } from '../t3/packages/client-runtime/src/environment/scoped.ts'

export async function moveTasks(api, environmentId, { ids, before }) {
  const key = threadId => scopedThreadKey({ environmentId, threadId })
  // Each accepted move updates T3's optimistic shell before the next selected row.
  for (const id of ids) {
    const allThreads = api.presentedThreads()
    const { activeThreads } = partitionThreadList({ threads: allThreads, now: new Date().toISOString() })
    if (!activeThreads.some(t => t.id === id) || (before && !activeThreads.some(t => t.id === before)))
      throw Error('The active chat list changed. Try moving the chat again.')
    const plan = createThreadMovePlanner({
      ordered: activeThreads, allThreads, section: 'active', reorderableEnvironmentIds: new Set([environmentId]),
    })
    const assignments = plan(key(id), { section: 'active', targetId: before ? key(before) : null,
      placement: before ? 'before' : 'after' })
    for (const assignment of assignments ?? []) {
      const { threadId } = parseScopedThreadKey(assignment.id)!
      await api.command('reorderActive', { threadId, orderKey: assignment.orderKey })
    }
  }
}

export function sidebar(presented, now = new Date()) {
  const list = partitionThreadList({ threads: presented, now: now.toISOString() })
  const active = new Set(list.activeThreads)
  const settled = new Set(list.settledThreads)
  const snoozed = new Set(list.snoozedThreads)
  const listed = new Set(list.searchableThreads)
  const rows = list.searchableThreads.map(thread => ({
    thread, listed: true, reorderable: active.has(thread), settled: settled.has(thread), snoozed: snoozed.has(thread),
  }))
  for (const thread of presented) {
    if (!listed.has(thread)) rows.push({ thread, listed: false, settled: false, snoozed: false })
  }
  return { rows, nextWake: list.nextSnoozeWakeAt }
}

export function rowActions(thread, settled, snoozed, subagent, now = new Date()) {
  const actions = ['rename', 'delete', settled ? 'restore' : 'settle']
  if (hasUnseenCompletion(thread)) actions.push('markRead')
  else if (canMarkLatestRunUnread(thread.latestRun) && threadRuntimeCanArchive(thread.runtime)) actions.push('markUnread')
  if (snoozed) actions.push('unsnooze')
  else if (!settled && canSnooze(thread, { now: now.toISOString() })) actions.push('snooze')
  if (threadRuntimeHasInterruptibleRun(thread.runtime)) actions.push('interrupt')
  if (!subagent) actions.push('prompt', 'attachImages', 'selectModel', 'fork', 'sideChat')
  return actions
}

export function searchRows(rows, projects, query, matches, hostName) {
  const snippets = new Map(matches.map(hit => [threadSearchMatchKey(hit), hit.snippet]))
  const { titleMatches, contentMatches } = searchThreadList(
    rows.filter(r => r.listed).map(r => r.thread), query, new Set(snippets.keys()), Date.now(),
    { projectTitleOf: t => projects.get(t.projectId)?.title, environmentLabelOf: () => hostName },
  )
  return [...titleMatches, ...contentMatches].map(thread => ({
    id: thread.id,
    snippet: snippets.get(threadSearchMatchKey({ environmentId: thread.environmentId, threadId: thread.id })) ?? '',
  }))
}

export function snoozeChoices(settings, now = new Date()) {
  return resolveSnoozePresets(now, { presets: settings.snoozePresets })
}

export function snoozeWake(settings, choice, now = new Date()) {
  const shown = choice ? [choice] : snoozeChoices(settings, now)
  const id = shown[0]?.id
  const preset = id && pickSnoozePreset({ shown, id, now, presets: settings.snoozePresets })
  if (!preset) throw Error('Choose a new snooze time.')
  return preset.snoozedUntil
}
