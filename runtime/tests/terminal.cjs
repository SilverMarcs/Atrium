const assert = require('node:assert/strict')
const { randomUUID } = require('node:crypto')

// A project console doesn't need a chat. Re-observing the same PTY must
// recover output without executing the script again.
module.exports = async function exerciseTerminal(call, until, events, workspaceID, directory, snapshot) {
  const change = (fields) => call({ projectScript: { workspaceID, ...fields } })
  const effective = () => snapshot().workspaces.find((p) => p.id === workspaceID)?.scripts ?? []
  const scripts = () => effective().map(({ id, title, script }) => ({ id, title, script }))
  const before = scripts()
  const first = { id: randomUUID(), title: 'Build', script: 'make' }
  const second = { id: randomUUID(), title: 'Test', script: 'make test' }
  await Promise.all([change({ add: [first] }), change({ add: [second] })])
  await change({ add: [first, second], primary: first.id.toUpperCase() })
  await until(() => effective().find((s) => s.primary)?.id === first.id)
  await change({ add: [first, second], primary: first.id }) // retry after disconnect
  assert.deepEqual(scripts(), [first, ...before, second])
  await change({ move: { id: first.id, index: before.length } })
  await change({ move: { id: second.id.toUpperCase(), index: 0 } })
  const edit = { ...first, title: 'Build everything', script: 'make all' }
  await change({ edit })
  await until(() => scripts().at(-1)?.title === edit.title)
  assert.deepEqual(scripts(), [second, ...before, edit])
  assert.equal(effective().find((s) => s.primary)?.id, second.id)
  await change({ remove: edit.id })
  await change({ remove: second.id })
  await until(() => scripts().length === before.length)
  assert.deepEqual(scripts(), before)

  // Newly created scripts follow T3 shortcut naming, including collisions.
  const create = { title: 'Diffs Test', script: 'echo test' }
  const replies = await Promise.all([change({ create }), change({ create })])
  const ids = replies.map(reply => reply.command.id)
  assert.notEqual(ids[0], ids[1])
  await until(() => scripts().length === before.length + 2)
  assert.deepEqual(scripts().slice(-2), ids.map(id => ({ id, ...create })))
  for (const id of ids) await change({ remove: id })
  await until(() => scripts().length === before.length)
  assert.deepEqual(scripts(), before)

  const commandID = randomUUID()
  let runID = randomUUID()
  const send = (action, fields) =>
    call({ terminal: { action, workspaceID, commandID, runID, directory, ...fields } })
  const updates = () => events.filter((e) => e.commandID === commandID && e.runID === runID)
  const output = () => updates().at(-1)?.history ?? ''

  // The Unicode scalar crosses the per-variable length limit.
  const script = '#' + 'x'.repeat(8190) + '🎨\n' +
    'echo once >> .terminal-runs\necho "$T3CODE_PROJECT_ROOT"\necho ready\nread answer\necho "received: $answer"\nexit 7'
  await send('run', { script })
  await until(() => output().includes('ready'))
  assert.ok(output().includes(directory))
  const count = updates().length
  await send('resume')
  await until(() => updates().length > count && output().includes('ready'))
  await send('input', { data: 'hello\r' })
  await until(() => updates().some((e) => e.exitCode === 7))
  assert.match(output(), /received: hello/)

  runID = randomUUID()
  await send('run', { script: 'cat .terminal-runs; echo waiting; read answer' })
  await until(() => output().includes('waiting'))
  assert.equal(output().match(/once/g)?.length, 1)
  await send('clear')
  await until(() => updates().some((e) => e.cleared))
  await send('input', { data: '\x03' })
  await until(() => updates().some((e) => e.exitCode != null))
  assert.equal(updates().at(-1).exitCode, 130)

  runID = randomUUID()
  await send('run', { script: 'printf "\\033[31mbusy\\033[0m\\rlive\\033[K\\033[?1h"; read answer' })
  await until(() => output().includes('live'))
  assert.doesNotMatch(output(), /busy|\x1b/)
  assert.equal(updates().at(-1).applicationCursorKeys, true)
  await send('close')
  await until(() => updates().some((e) => e.exitCode != null))
}

// Both devices attach over their own T3 socket. Detaching must never stop
// the command, and a stale observation cannot write to a different PID.
module.exports.paired = async (host, phone, mac, workspaceID, directory) => {
  const session = { workspaceID, commandID: randomUUID(), runID: randomUUID() }
  const send = (client, action, fields) => client.call({ terminal: { ...session, action, ...fields } })
  await send(host, 'run', { directory, script: 'echo started; read answer; echo "got $answer"; exit 9' })
  const ready = s => s.terminal?.history?.includes('started')
  await host.waitFor(ready)
  const pid = host.state.terminal.pid
  assert.ok(pid > 0)
  await send(phone, 'resume', { pid: pid + 1 })
  await phone.waitFor(s => s.terminal?.error?.includes('restarted'))
  await assert.rejects(send(phone, 'input', { data: 'stale\r' }), /no longer running/)
  await Promise.all([phone, mac].map(async client => {
    await send(client, 'resume', { pid })
    await client.waitFor(ready)
  }))
  await send(mac, 'detach')
  await send(phone, 'clear')
  await host.waitFor(s => s.terminal?.cleared)
  await send(phone, 'input', { data: 'from phone\r' })
  for (const client of [phone, host]) {
    await client.waitFor(s => s.terminal?.exitCode === 9)
    assert.match(client.state.terminal.history, /got from phone/)
    assert.doesNotMatch(client.state.terminal.history, /started/)
  }
  assert.equal(mac.state.terminal.exitCode, undefined)
}
