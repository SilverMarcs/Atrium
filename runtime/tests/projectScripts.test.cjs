const assert = require('node:assert/strict')
const test = require('node:test')
const runtime = require('../../App/Shared/Runtime/Generated/T3Runtime.js')

test('T3 project actions inherit defaults, skip setup as primary, and honor an empty override', () => {
  const project = { id: 'example', scripts: [] }
  const start = { id: 'dev-server', name: 'Start', command: 'dev', runOnWorktreeCreate: false }
  const settings = {
    projectSettingsFolded: true,
    defaultProjectScripts: [{ ...start, id: 'setup', runOnWorktreeCreate: true }, start],
    projectSettingsOverrides: {},
  }
  const scripts = runtime.projectScripts(settings, project)
  assert.equal(scripts[1].primary, true)
  assert.equal(scripts[0].primary, false)
  assert.notEqual(scripts[0].id, scripts[1].id)
  settings.projectSettingsOverrides.example = { defaultProjectScripts: [] }
  assert.deepEqual(runtime.projectScripts(settings, project), [])
})

test('terminal replay ignores duplicate sequences and distinguishes a window title from a bell', () => {
  const stream = runtime.terminalStream()
  const output = (sequence, data) => stream.receive({ type: 'output', data, sequence })
  output(1, '\x1b]0;window')
  output(2, '\x07hello\x1b[?1')
  assert.equal(stream.display().bell, false)
  output(3, 'h\x07')
  output(3, 'duplicate')
  assert.deepEqual(stream.display(), { history: 'hello', applicationCursorKeys: true, bell: true })
})

test('a full terminal snapshot resets input modes and never replays an old bell', () => {
  const stream = runtime.terminalStream()
  stream.receive({ type: 'output', data: '\x1b[?1h\x07' })
  stream.receive({ type: 'snapshot', snapshot: { pid: 31, history: 'new session', status: 'running' } })
  assert.deepEqual(stream.display(), { history: 'new session', applicationCursorKeys: false, bell: false })
})

test('T3 terminal splits large input on Unicode boundaries and interrupts pending chunks', async () => {
  const input = runtime.createTerminalPasteSession()
  input.reset(true)
  const prefix = 'x'.repeat(65535)
  const text = prefix + '🪴!'
  const writes = []
  const send = async (chunk, phase) => {
    writes.push([chunk, phase])
    return true
  }
  await input.write(text, send)
  assert.deepEqual(writes, [[prefix, 'start'], ['🪴!', 'end']])
  writes.length = 0
  await input.write(text, async (chunk, phase) => {
    await send(chunk, phase)
    if (phase === 'start') await input.write('\x03', send)
    return true
  })
  assert.deepEqual(writes, [[prefix, 'start'], ['\x03', undefined], ['', 'abort']])
})
