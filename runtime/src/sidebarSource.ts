import * as Effect from 'effect/Effect'
import * as Option from 'effect/Option'
import * as Stream from 'effect/Stream'
import { createOrchestrationEnvironmentAtoms } from '../t3/packages/client-runtime/src/state/orchestration.ts'
import { createThreadSearchResultsAtomFamily, makeThreadSearchKey } from '../t3/packages/client-runtime/src/state/threadSearch.ts'
import { createThreadVisitTracker } from '../t3/packages/client-runtime/src/state/threadVisits.ts'
import { createEnvironmentThreadShellAtoms } from '../t3/packages/client-runtime/src/state/threadShell.ts'
import { AsyncResult, Atom, AtomRegistry } from 'effect/reactivity'
import { createThreadFamilyAtoms } from '../t3/packages/client-runtime/src/state/threadFamilies.ts'
import { createOlderSettledThreadAtoms, unloadedOlderSettledCount } from '../t3/packages/client-runtime/src/state/olderSettledThreads.ts'

// Shell deltas win over pages and search hits. T3 also discards family reads
// predating a delete or reconnect, so no second native thread cache is needed.
export function sidebarSource(runtime, registry, current, environmentId) {
  const shell = Atom.make(get => AsyncResult.success(get(current)))
  const families = createThreadFamilyAtoms(runtime, () => shell)
  const older = createOlderSettledThreadAtoms(runtime, () => shell)
  const scope = { environmentId, projectIds: null }
  const count = Atom.make(0)
  const pages = Atom.make(get => get(older.pagesAtom(scope, get(count))))
  const snapshot = families.snapshotAtom(environmentId)
  const status = Atom.make(get => {
    const page = get(pages)
    if (page.status !== 'ready') return page.status
    if (!page.frontier) return null
    const remaining = unloadedOlderSettledCount({
      olderSettled: id => get(older.olderSettledAtom(id)), scopes: [scope],
      threads: (get(snapshot)?.threads ?? []).map(source => ({ environmentId, source })),
    })
    return remaining > 0 ? 'available' : null
  })
  families.mountRows(registry, environmentId, 'settled', Atom.make(get => get(pages).reads))
  const orchestration = createOrchestrationEnvironmentAtoms(runtime)
  const before = Atom.make(get => get(older.olderSettledAtom(environmentId))?.before ?? null)
  const search = createThreadSearchResultsAtomFamily({
    getSearchAtom: (environmentId, input) => input.olderSettledBefore === undefined
      ? orchestration.threadSearch({ environmentId, input })
      : older.searchAtom(environmentId, input),
    olderSettledBefore: () => before,
    labelPrefix: 'diffs:thread-search',
  })
  const searchKey = Atom.make(null)
  families.mountRows(registry, environmentId, 'search', Atom.make(get => {
    const key = get(searchKey)
    return key ? get(search.rows(key, environmentId)) : []
  }))
  return {
    snapshot,
    familyAtom: families.familyAtom,
    status,
    refreshFamily: threadId => families.refresh(registry, environmentId, threadId),
    mountFamily: threadId => families.mount(registry, environmentId, threadId),
    search(query, hostName) {
      const key = query && makeThreadSearchKey([environmentId], query, {
        environmentLabels: { [environmentId]: hostName ?? environmentId },
      })
      registry.set(searchKey, key)
      if (!key) return Effect.succeed({ matches: [] })
      return AtomRegistry.toStream(registry, search.results(key)).pipe(
        Stream.filter(result => !result.isLoading), Stream.runHead, Effect.map(Option.getOrThrow),
      )
    },
    moreSettled() {
      const n = registry.get(count)
      switch (registry.get(status)) {
        case 'failed': older.retryPages(registry, scope, n); break
        case 'available': registry.set(count, n + 1); break
      }
    },
  }
}

// Each native client owns one environment. Read the same T3 shell atoms for
// rows, visits and child requests, including off-page thread families.
export function threadShells(environmentId, snapshot, current, familyAtom) {
  const connected = Atom.make('connected')
  const groups = Atom.make(true)
  const hiddenTags = Atom.make(null)
  return createEnvironmentThreadShellAtoms({
    catalogValueAtom: Atom.make({ isReady: true, entries: new Map([[environmentId, { enabled: true }]]) }),
    connectionPhaseAtom: () => connected,
    snapshotAtom: () => snapshot, shellStateAtom: () => current,
    threadFamilyAtom: familyAtom, hiddenThreadTagsAtom: () => hiddenTags,
    threadGroupsEnabledAtom: () => groups,
  })
}

export function trackVisits(registry, current, shells, environmentId, visit) {
  const activity = Atom.make({ isActive: false, viewing: [] })
  const generation = Atom.make(get => get(current).generation)
  const visible = Atom.family(id => Atom.make(get => {
    const shell = get(shells.threadShellAtom({ environmentId, threadId: id }))
    // 0.1.16 can stamp a metadata update on the mark-unread command.
    // Preserve T3's rewind marker across focus changes on this same open.
    const at = shell?.latestRun?.completedAt
    return at && Date.parse(shell.lastVisitedAt) === Date.parse(at) - 1
      ? { ...shell, updatedAt: at } : shell
  }))
  const tracker = createThreadVisitTracker({
    threadShellAtom: ref => visible(ref.threadId),
    sessionGenerationAtom: () => generation,
    viewingAtom: Atom.make(get => get(activity).isActive),
    visit,
  })
  registry.mount(Atom.make(get => {
    for (const threadId of get(activity).viewing ?? []) get(tracker({ environmentId, threadId }))
  }))
  return value => registry.set(activity, value)
}
