const test = require('node:test')
const assert = require('node:assert/strict')
const fs = require('node:fs')
const vm = require('node:vm')

const source = fs.readFileSync(require.resolve('../../App/Shared/Runtime/Generated/T3Stash.js'), 'utf8')
function open(stashContents) {
  const context = { stashContents, localStorage: {
    getItem: key => key === 't3code:prompt-stash:v2' ? context.stashContents ?? null : null,
    setItem(key, value) {
      if (key === 't3code:prompt-stash:v2') context.stashContents = value
    },
    removeItem() {},
  } }
  vm.runInNewContext(source, context)
  return context
}

test('T3 prompt stash survives relaunch and takes each prompt once', () => {
  const first = open()
  first.T3Stash.add('1', 'First', [])
  first.T3Stash.add('2', 'Second 🧪', ['ZGVtbw=='])
  const { version, state } = JSON.parse(first.stashContents)
  assert.equal(version, 2)
  assert.deepEqual(state.entries.map(e => e.prompt), ['Second 🧪', 'First'])
  const [image] = state.entries[0].attachments
  assert.equal(image.dataUrl, 'data:image/jpeg;base64,ZGVtbw==')
  assert.equal(image.sizeBytes, 4)
  const second = open(first.stashContents)
  second.T3Stash.take('2')
  assert.throws(() => second.T3Stash.take('2'), /no longer/)
  assert.deepEqual(JSON.parse(second.stashContents).state.entries.map(e => e.id), ['1'])
})

test('T3 stash capacity and attachment errors preserve earlier prompts', () => {
  const store = open()
  assert.throws(() => store.T3Stash.add('image', '', ['a'.repeat(2_700_000)]), /large/)
  assert.equal(store.stashContents, undefined)
  for (let i = 0; i < 100; i++) store.T3Stash.add(String(i), 'draft', [])
  const full = store.stashContents
  assert.throws(() => store.T3Stash.add('overflow', 'draft', []), /full/)
  assert.equal(store.stashContents, full)
})
