import { toServerClock } from '@t3tools/client-runtime/clock'
import { createChatFeed, transcriptPage } from './chat.ts'
import * as map from './mapping.ts'

// T3 separates the timeline structure from a streaming item's text. Keep just
// the live rows here. The T3 registry retains thread history and resume state.
export function createTimeline(environmentId?) {
  const present = createChatFeed()
  let structure, cursor
  const live = new Map()
  const writes = new Map()
  const visible = state => state.projection && { ...state.projection, visibleTurnItems: state.visibleTurnItems }

  function render(state, text, reset = false) {
    if (!state.projection) {
      structure = undefined
      live.clear()
      if (state.error) return { error: state.error }
      return
    }

    if (!reset && structure && structure === state.structure && cursor === state.historyCursor && !writes.size) {
      const streamedMessages = []
      for (const [itemId, row] of live) {
        const next = text(itemId)
        if (next == null || next === row.blocks[0].text.text) continue
        const replacement = { ...row, blocks: [{ text: { id: row.id, text: next } }] }
        live.set(itemId, replacement)
        streamedMessages.push(replacement)
      }
      if (streamedMessages.length) return { streamedMessages }
      return
    }

    // Every structural change is atomic, including queued messages becoming
    // visible, approval changes, and writes whose acknowledgements just arrived.
    live.clear()
    const messages = map.transcript(visible(state), present, (itemId, row) => live.set(itemId, row))
    const offset = environmentId ? toServerClock(environmentId, 0) / 1000 : 0
    if (offset) for (const { t3 } of messages) if (t3.workingSince != null) t3.workingSince -= offset
    const queue = map.queue(state.projection, state.queue, state.pending)
    const page = transcriptPage(state, messages, queue, writes)
    structure = state.structure
    cursor = state.historyCursor
    return { page }
  }

  return {
    render,
    written: (id, sequence) => writes.set(id, sequence),
    steps: (foldID, detail) => map.loadSteps(foldID, () => visible(detail.read()), detail.loadEarlier, present),
  }
}

// One subscription per visible thread on this device. Commands always read the
// live registry. Coalescing applies only to delivery to the native views.
export function conversations(api, platform, publish) {
  const streams = new Map()
  const read = id => streams.get(id)?.read()
  const projection = id => read(id)?.projection
  const current = id => {
    const state = read(id)
    return state?.projection ? state : api.boundedThread(id)
  }

  function follow(threadId) {
    const existing = streams.get(threadId)
    if (existing) return existing.refresh()
    const timeline = createTimeline(api.environmentId)
    const releaseFamily = api.source.mountFamily(threadId)
    let timer
    let reset = true
    function schedule() {
      if (timer) return
      timer = setTimeout(() => {
        timer = null
        try {
          const state = detail.read()
          const change = timeline.render(state, detail.text, reset)
          if (!change) return
          platform.emit({ transcript: threadId, ...change })
          reset = false
          // Requests, context and provider-reported model options all live
          // in the detail projection. The sidebar selector suppresses equal output.
          if (change.page) publish()
        } catch (error) {
          reset = true
          platform.emit({ transcript: threadId, error: String(error?.message ?? error).slice(0, 650) })
        }
      }, 32)
    }
    const detail = api.followThread(threadId, schedule)
    streams.set(threadId, {
      read: detail.read,
      refresh() { reset = true; schedule() },
      written(id, sequence) { timeline.written(id, sequence); schedule() },
      loadEarlier: detail.loadEarlier,
      loadSteps: foldID => timeline.steps(foldID, detail),
      release() {
        clearTimeout(timer)
        detail.release()
        releaseFamily()
      },
    })
  }

  function unfollow(id) {
    streams.get(id)?.release()
    streams.delete(id)
  }
  platform.signal?.addEventListener('abort', () => {
    for (const id of streams.keys()) unfollow(id)
  }, { once: true })

  return {
    follow, unfollow, read, projection, current,
    written(threadId, messageId, sequence) {
      if (sequence > 0) streams.get(threadId)?.written(messageId, sequence)
    },
    async loadEarlier(id) {
      const stream = streams.get(id)
      try { await stream?.loadEarlier() }
      catch (error) {
        // Closing the last window interrupts T3's in-flight history scope.
        if (streams.get(id) === stream) throw error
      }
    },
    loadSteps(id, foldID) {
      const stream = streams.get(id)
      if (!stream) throw Error('This conversation is no longer open.')
      return stream.loadSteps(foldID)
    },
  }
}
