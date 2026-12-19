const test = require('node:test')
const assert = require('node:assert/strict')
const fs = require('node:fs')
const vm = require('node:vm')
const source = fs.readFileSync(require.resolve('../../App/macOS/Host/T3/Generated/T3Preferences.js'), 'utf8')

const native = { mode: 'queue', voice: 'null', wrap: 'false', layout: 'split', size: '13.5' }

function windowFor(origin = 'http://127.0.0.1:1234') {
  const storage = new Map()
  const posted = []
  let handle
  const context = {
    location: { origin }, TextEncoder, TextDecoder, URL, setTimeout, clearTimeout, queueMicrotask,
    localStorage: { getItem: key => storage.get(key) ?? null, setItem: (key, value) => storage.set(key, value) },
    document: {
      addEventListener: (_, onLoad) => onLoad(),
      createElement: () => ({ contentWindow: { addEventListener: (_, listener) => { handle = listener } } }),
      body: { appendChild() {} },
    },
    webkit: { messageHandlers: { preferences: { postMessage: message => posted.push(message) } } },
    dispatchEvent() {}, StorageEvent: class {},
  }
  context.window = context
  vm.runInNewContext(source, context)
  context.T3Preferences.install(1234, native)
  return {
    storage, posted, apply: context.applyT3Preference,
    write(key, value) { storage.set(key, JSON.stringify(value)); handle({ key }) },
  }
}

test('T3 preferences stay in the paired window and retain unrelated settings', () => {
  const wrong = windowFor('http://127.0.0.1:4321')
  assert.equal(wrong.storage.size, 0)
  assert.equal(wrong.apply, undefined)
  const { storage, posted, apply, write } = windowFor()
  const key = 't3code:client-settings:v1'
  const initial = JSON.parse(storage.get(key))
  assert.equal(initial.followUpBehavior, 'queue')
  write(key, { ...initial, followUpBehavior: 'steer' })
  assert.equal(posted.at(-1).mode, 'steer')
  assert.equal(posted.at(-1).size, undefined)
  assert.equal(initial.fontSizeInterface, 14)
  assert.equal(initial.wordWrap, false)
  assert.equal(initial.diffLayout, 'split')
  write(key, { ...initial, wordWrap: true, diffLayout: 'stacked', fontSizeInterface: 16 })
  assert.deepEqual({ ...posted.at(-1) }, { mode: 'queue', wrap: 'true', layout: 'stacked', size: '16' })
  apply(native)
  assert.deepEqual(JSON.parse(storage.get(key)), initial)
})

test('only a confirmed T3 voice grant replaces the previous choice', () => {
  const { storage, posted, apply, write } = windowFor()
  const key = 't3code:voice-audio-grant:v1'
  const pending = { id: 'request', destination: { kind: 'cloud', provider: 'openai', environmentId: 'local' } }
  const grant = () => JSON.parse(posted.at(-1).voice)
  write(key, { previous: 'off', pending })
  assert.equal(grant(), 'off')
  apply({ ...native, mode: 'steer' })
  assert.deepEqual(JSON.parse(storage.get(key)).pending, pending)
  write(key + ':saved:request', true)
  assert.deepEqual(grant(), pending)
  write(key + ':saved:request', false)
  assert.equal(grant(), 'off')
  write(key, null)
  assert.equal(grant(), null)
})
