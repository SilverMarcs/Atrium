import { threadRuntimeCanArchive } from '../t3/packages/client-runtime/src/state/models.ts'
import { canMarkLatestRunUnread } from '../t3/apps/web/src/components/threadActionMenu.logic.ts'
import { threadSearchMatchKey } from '../t3/packages/client-runtime/src/state/threadSearch.ts'
// The shell keeps child threads available to inspectors. Only T3's listed
// threads become sidebar rows, in the same order as the upstream client.
import { partitionThreadList, searchThreadList } from '../t3/packages/client-runtime/src/state/threadList.ts'
import { canSnooze, resolveSnoozePresets, pickSnoozePreset } from '../t3/packages/client-runtime/src/state/threadSettled.ts'
import { threadRuntimeHasInterruptibleRun } from './chat.ts'
import { hasUnseenCompletion } from '../t3/packages/client-runtime/src/state/threadStatus.ts'

export function sidebar(presented, now = new Date()) {
  const list = partitionThreadList({ threads: presented, now: now.toISOString() })
  const settled = new Set(list.settledThreads)
  const snoozed = new Set(list.snoozedThreads)
  const listed = new Set(list.searchableThreads)
  const rows = list.searchableThreads.map(thread => ({
    thread, listed: true, settled: settled.has(thread), snoozed: snoozed.has(thread),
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
