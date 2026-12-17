import * as Effect from 'effect/Effect'
import * as Layer from 'effect/Layer'
import * as Option from 'effect/Option'
import { Atom } from 'effect/reactivity'
import { createChildThreadApprovalsAtom } from '../t3/packages/client-runtime/src/state/threadRequests.ts'
import {
  createEnvironmentThreadStateAtoms,
  createEnvironmentThreadDetailAtoms,
  threadErrorText,
  ThreadHistoryController,
  BoundedThreadSnapshotLoader,
} from '../t3/packages/client-runtime/src/state/threads.ts'

export const threadSource = Effect.fn('Diffs.threadSource')(function* (
  services, registry, environmentId, shells,
) {
  const controller = yield* ThreadHistoryController.ThreadHistoryController.pipe(
    Effect.provide(ThreadHistoryController.layer),
  )
  const runtime = Atom.runtime(Layer.merge(
    BoundedThreadSnapshotLoader.layer.pipe(Layer.provideMerge(services)),
    Layer.succeed(ThreadHistoryController.ThreadHistoryController, controller),
  ))
  const threads = createEnvironmentThreadStateAtoms(runtime)
  const details = createEnvironmentThreadDetailAtoms(threads.stateAtom)
  const approvals = createChildThreadApprovalsAtom({
    childThreadInputsAtom: shells.childThreadInputsAtom,
    pendingRequestsAtom: details.pendingRequestsAtom,
  })
  return (threadId, render) => {
    const ref = { environmentId, threadId }
    const state = details.stateAtom(ref)
    const requests = Atom.make(get => {
      const own = get(details.pendingRequestsAtom(ref))
      const children = get(shells.childThreadInputsAtom(ref))
      if (!own || !children.length) return own
      const childApprovals = get(approvals(ref)).map(({ thread, approval }) =>
        ({ ...approval, taskID: thread.threadId }))
      const childInputs = children.flatMap(child => {
        if (!child.hasPendingUserInput) return []
        const pending = get(details.pendingRequestsAtom({ environmentId, threadId: child.id }))
        return (pending?.userInputs ?? []).map(item => ({ ...item, taskID: child.id }))
      })
      return { approvals: [...own.approvals, ...childApprovals], userInputs: [...own.userInputs, ...childInputs] }
    })
    // T3 keeps these identities stable across assistant text deltas. Reading
    // live text separately avoids constructing a second diff of the transcript.
    const structure = Atom.make(get => ({
      thread: get(details.quietThreadAtom(ref)),
      timeline: get(details.timelineVisibleTurnItemsAtom(ref)),
      queue: get(details.queueWorkflowAtom(ref)),
      pending: get(details.pendingRequestsAtom(ref)),
      requests: get(requests),
    }))
    const view = Atom.make(get => {
      const value = get(state)
      const projection = Option.getOrUndefined(value.data)
      if (!projection) return { error: Option.isSome(value.error) ? threadErrorText(value.error.value) : undefined }
      const layout = get(structure)
      return {
        projection,
        structure: layout,
        sequence: value.sequence,
        historyCursor: value.history.historyCursor,
        visibleTurnItems: get(details.visibleTurnItemsAtom(ref)),
        queue: layout.queue,
        pending: layout.pending,
        requests: layout.requests,
      }
    })
    const release = registry.subscribe(view, render, { immediate: true })
    return {
      release,
      read: () => registry.get(view),
      text: itemId => registry.get(details.assistantMessageTextAtom(ref, itemId)),
      async loadEarlier(workAnchorId?: string) {
        const result = await Effect.runPromise(controller.loadEarlier(environmentId, threadId, undefined, workAnchorId))
        if (result._tag === 'error') throw Error(threadErrorText(result.message))
      },
    }
  }
})
