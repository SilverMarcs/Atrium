import { mFallback as m, msg } from 'gt-i18n'
import * as Option from 'effect/Option'
import { monitorHoldsWakeCompletion } from '@t3tools/shared/orchestrationV2PendingBackgroundWork'
import { threadKey } from '@t3tools/client-runtime/state/entities'
import { presentThreadShell } from '@t3tools/client-runtime/state/models'
import { isShownUnderParent } from '@t3tools/client-runtime/state/threads'
import { resolveThreadListStatus } from '@t3tools/client-runtime/state/thread-status'
import { resolveBackgroundThreadRequest } from '../t3/apps/web/src/components/backgroundThreadAnnouncement.ts'
import { createThreadNotificationGate, isSnoozedForNotification } from '../t3/apps/web/src/components/ThreadNotificationCoordinator.logic.ts'

// Diffs hosts all projects in one environment and has no web toasts to dismiss.
// build.ts includes T3's private observer, watcher and title from the pinned web client.
export function threadNotifications(registry, current, environmentThreadShells, environmentId, notify) {
  const environmentShell = { stateValueAtom: () => current }
  const inProjectScope = () => true
  const closeVisitedPending = () => {}
  function present(_, { thread, status }, kind) {
    if (registry.get(environmentThreadShells.hiddenThreadKeysAtom).has(threadKey({ environmentId, threadId: thread.id }))) return
    /* T3 title */
    notify({ id: thread.id, body: title })
  }
  /* T3 watcher */
  return watchEnvironment(environmentId).unsubscribe
}
