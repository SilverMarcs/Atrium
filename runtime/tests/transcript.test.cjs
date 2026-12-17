const test = require('node:test')
const assert = require('node:assert/strict')
const { transcriptPage } =
  require('../../App/Shared/Runtime/Generated/T3Runtime.js')

test('a hidden prompt is acknowledged at the T3 commit sequence and promoted rows replace the queue atomically', () => {
  const writes = new Map([['hidden', 8], ['echo', 9]])
  const state = { sequence: 7, historyCursor: 'cursor', projection: { messages: [{ id: 'echo' }] } }
  const queue = [{ messageID: 'later' }, { messageID: 'promoted' }]
  const first = transcriptPage(state, [{ id: 'promoted', role: 'user' }], queue, writes)
  assert.deepEqual(first.queue, [{ messageID: 'later' }])
  assert.deepEqual(first.acknowledged, ['promoted', 'later', 'echo'])
  assert.equal(first.hasEarlier, true)
  assert.equal(writes.size, 1)
  const next = transcriptPage({ ...state, sequence: 8 }, [], [], writes)
  assert.deepEqual(next.acknowledged, ['hidden'])
  assert.equal(writes.size, 0)
})

test('opening a fold follows each deferred work anchor and renders the merged T3 rows only', async () => {
  const { mapping } = require('../../App/Shared/Runtime/Generated/T3Runtime.js')
  const loaded = []
  const p = { providerThreads: [], providerSessions: [] }
  const shown = { id: 'reply', type: 'sent-message', text: 'Final answer' }
  const fold = { id: 'fold', type: 'run-fold', runId: 'first', label: 'Worked' }
  const present = () => ({
    collapsed: [{ ...fold, deferredWorkItemIds: ['one', 'two'].filter(id => !loaded.includes(id)) }, shown],
    expand(runs) {
      assert.deepEqual([...runs], ['first'])
      return [fold, ...loaded.map(id => ({ id, type: 'sent-message', text: id })), shown]
    },
  })
  const load = () => mapping.loadSteps('fold', () => p, id => loaded.push(id), present)
  assert.deepEqual(mapping.transcript(p, present)[0].blocks, [])
  assert.deepEqual(loaded, [])
  const steps = await load()
  assert.deepEqual(steps.map(b => b.text.text), ['one', 'two'])
  assert.deepEqual(await load(), steps)
  assert.deepEqual(loaded, ['one', 'two'])
})
