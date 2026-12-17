import * as Effect from 'effect/Effect'
import * as Option from 'effect/Option'
import * as Stream from 'effect/Stream'
import * as SubscriptionRef from 'effect/SubscriptionRef'
import { AtomRegistry } from 'effect/reactivity'
import { threadFamilyRead } from '../t3/packages/client-runtime/src/state/threadFamilies.ts'
import type { QueuedThreadMessage } from '../t3/apps/mobile/src/state/thread-outbox-model.ts'
import { scopedThreadKey } from '../t3/apps/mobile/src/lib/scopedEntities.ts'
import { createThreadOutboxManager } from '../t3/apps/mobile/src/state/thread-outbox-manager.ts'
import {
  resolveThreadOutboxDeliveryAction, resolveThreadOutboxDispatchStep,
  resolveThreadOutboxFailureAction, threadOutboxRetryDelayMs,
} from '../t3/apps/mobile/src/state/thread-outbox-model.ts'

// Swift retains pending requests across transport changes. Keep the T3 outbox
// session-local so a discarded WebKit client can never replay a second copy.
export function createOutbox({ registry, environmentId, source, status, config, supervisor, commands, request }) {
  const outbox = createThreadOutboxManager({
    registry,
    storage: {
      load: async () => ({ messages: [], errors: [] }),
      write: async () => {},
      remove: async () => {},
    },
  })
  const pending = new Map<string, Promise<unknown>>()

  function dispatch(message: QueuedThreadMessage, prepare) {
    return Effect.gen(function* () {
      const { threadId } = message
      const key = scopedThreadKey(environmentId, threadId)
      yield* AtomRegistry.toStream(registry, outbox.queuedMessagesByThreadKeyAtom).pipe(
        Stream.filter(queues => queues[key]?.[0] === message), Stream.runHead,
      )
      const isCreation = !!message.creation
      let input, mounted = false
      const find = () => registry.get(source.snapshot)?.threads.find(t => t.id === threadId)
      for (let attempt = 1; ; attempt++) {
        const serverConfig = registry.get(config)
        let thread = find(), familyRead
        if (!thread && !isCreation && serverConfig?.shellThreadFamilies) {
          if (!mounted) {
            const release = source.mountFamily(threadId)
            yield* Effect.addFinalizer(() => Effect.sync(release))
            mounted = true
          }
          familyRead = threadFamilyRead(registry.get(source.familyAtom(environmentId, threadId)))
          if (familyRead === 'failed') source.refreshFamily(threadId)
          thread = find()
        }
        const deliveryAction = resolveThreadOutboxDeliveryAction({
          isCreation, threadExists: !!thread, familyRead, shellStatus: registry.get(status),
          environmentConnected: Option.isSome(yield* SubscriptionRef.get(supervisor.session)),
        })
        // The picker accepts images only, which have separate T3 limits.
        const decision = resolveThreadOutboxDispatchStep({ deliveryAction, serverConfig, fileAttachments: [] })
        switch (decision.step) {
          case 'remove':
            if (isCreation) return
            return yield* Effect.fail(Error('Thread no longer available.'))
          case 'restore':
            return yield* Effect.fail(Error(decision.reason))
          case 'send': {
            // Prepare only at the head of this thread's queue. Reuse signed
            // attachment IDs and command IDs on every transport retry.
            input ??= yield* Effect.tryPromise({ try: () => prepare(message, thread, serverConfig), catch: e => e })
            const sent = yield* commands.startTurn.run(registry, { environmentId, input }).pipe(
              Effect.map(result => ({ result })),
              Effect.catch(error => resolveThreadOutboxFailureAction({ stage: 'start-turn', error, interrupted: false }) === 'retry'
                ? Effect.succeed(null) : Effect.fail(error)),
            )
            if (sent) return sent.result
          }
        }
        yield* Effect.sleep(threadOutboxRetryDelayMs(attempt))
      }
    }).pipe(Effect.scoped)
  }

  return (fields, prepare) => {
    const existing = pending.get(fields.messageId)
    if (existing) return existing
    // Images stay in the native request until the uploader prepares this turn.
    const message: QueuedThreadMessage = { ...fields, environmentId, createdAt: new Date().toISOString(), attachments: [] }
    const result = outbox.enqueue(message)
      .then(() => request(dispatch(message, prepare)))
      .finally(async () => {
        try { await outbox.remove(message) }
        finally { pending.delete(message.messageId) }
      })
    pending.set(message.messageId, result)
    return result
  }
}
