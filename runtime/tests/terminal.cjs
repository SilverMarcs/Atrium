const assert = require('node:assert/strict')

// Use the same requests and subscription shape as the native command views.
function commands(call, workspaceID) {
  const project = action => call({ workspace: { id: workspaceID, action } })
  const change = (commandID, action) => call({ command: { workspaceID, commandID, action } })
  const follow = (commandID, active = true) => call({
    [active ? 'subscribe' : 'unsubscribe']: { _0: commandID
      ? { commandOutput: { workspaceID, commandID } } : { commands: { workspaceID } } },
  })
  const type = (commandID, runID, data) => call({
    terminal: { workspaceID, commandID, runID: runID.toUpperCase(), action: data ? 'input' : 'clear', data },
  })
  return { project, change, follow, type }
}

module.exports = async function exerciseTerminal(call, until, events, workspaceID, directory, taskID) {
  const { project, change, follow, type } = commands(call, workspaceID.toUpperCase())
  const rows = () => events.findLast(e => e.commands)?.commands.commands
  await follow()
  await until(() => rows())
  const before = rows()
  const addCommand = { title: 'Diffs Test', script: 'echo test' }
  const replies = await Promise.all([project({ addCommand }), project({ addCommand })])
  const [first, second] = replies.map(reply => reply.command.id)
  assert.notEqual(first, second)
  await until(() => rows().length === before.length + 2)
  await change(second.toUpperCase(), { move: { toIndex: 0 } })
  await change(first, { update: { title: 'Build everything', script: 'make all' } })
  await until(() => rows().at(-1)?.title === 'Build everything')
  assert.equal(rows().find(c => c.isDefault)?.id, second)
  await change(first, { remove: {} })
  await change(second, { remove: {} })
  await until(() => rows().length === before.length)
  assert.deepEqual(rows(), before)

  let { command: { id } } = await project({ addCommand: { title: 'Terminal', script: '' } })
  const row = () => rows().find(c => c.id === id)
  const output = () => events.findLast(e => e.commandOutput?.commandID === id)?.commandOutput.output
  const text = () => output()?.lines.join('\n') ?? ''
  await follow(id)
  await change(id, { update: { title: 'Saved', script: 'echo saved' } })
  await until(() => row()?.script === 'echo saved')
  await assert.rejects(change(id, { run: { directory: '/' } }), /active chat/)
  async function launch(script) {
    await follow(id, false)
    await change(id, { remove: {} })
    id = (await project({ newTerminal: { taskID, script } })).command.id
    await follow(id)
  }

  // The Unicode scalar crosses the per-variable limit. Reattaching must
  // recover output without executing the command a second time.
  const script = '#' + 'x'.repeat(8190) + '🎨\n' +
    'echo once >> .terminal-runs\necho "$T3CODE_PROJECT_ROOT"\necho ready\nread answer\necho "received: $answer"\nexit 7'
  await launch(script)
  await until(() => text().includes('ready') && output()?.live)
  assert.ok(text().includes(directory))
  const old = output().live.runID
  await follow(id, false)
  await follow(id)
  await until(() => text().includes('ready') && output()?.live?.runID !== old)
  await assert.rejects(type(id, old, 'stale\r'), /no longer running/)
  await type(id, output().live.runID, 'hello\r')
  await until(() => row()?.exitCode === 7 && text().includes('received: hello'))

  await launch('cat .terminal-runs; echo waiting; read answer')
  await until(() => text().includes('waiting') && output()?.live)
  assert.equal(text().match(/once/g)?.length, 1)
  await type(id, output().live.runID)
  await until(() => !text().includes('waiting'))
  await change(id, { stop: {} })
  await until(() => row()?.exitCode === 130)
  await launch('printf "\\033[31mbusy\\033[0m\\rlive\\033[K\\033[?1h"; read answer')
  await until(() => text().includes('live'))
  assert.doesNotMatch(text(), /busy|\x1b/)
  assert.equal(output().usesApplicationCursorKeys, true)
  await change(id, { remove: {} })
  await until(() => !row())
  await follow(id, false)
  await follow(null, false)
}

// A remote start, another device detaching, and input from the phone all
// travel over each device's authenticated T3 socket.
module.exports.paired = async (host, phone, mac, workspaceID, taskID, workspace) => {
  const devices = [host, phone, mac].map(client => ({
    ...client, ...commands(client.call, workspaceID),
  }))
  const [local, mobile, other] = devices
  for (const client of devices) await client.follow()
  const script = 'echo started; read answer; echo "got $answer"; exit 9'
  const { command: { id } } = await mobile.project({ newTerminal: { taskID, script } })
  const row = s => s.commands?.commands.find(c => c.id === id)
  const output = s => s.commandOutput?.output
  const text = s => output(s)?.lines.join('\n') ?? ''
  await Promise.all(devices.map(async client => {
    await client.waitFor(s => row(s)?.isRunning && row(s)?.taskID === taskID)
    await client.follow(id)
    await client.waitFor(s => output(s)?.live && text(s).includes('started'))
  }))
  await other.follow(id, false)
  const { runID } = output(mobile.state).live
  await mobile.type(id, runID)
  await local.waitFor(s => !text(s).includes('started'))
  await mobile.type(id, runID, 'from phone\r')
  for (const client of [mobile, local]) {
    await client.waitFor(s => row(s)?.exitCode === 9 && text(s).includes('got from phone'))
    assert.doesNotMatch(text(client.state), /started/)
    await client.follow(id, false)
  }
  assert.match(text(other.state), /started/)
  await mobile.change(id, { remove: {} })
  const saved = (await local.project({ addCommand: { title: 'Root', script: 'echo ROOT_$((4+5)); pwd' } })).command.id
  await mobile.waitFor(s => s.commands?.commands.some(c => c.id === saved))
  const shell = (await mobile.change(saved, { run: { taskID } })).command.id
  await local.waitFor(s => s.commands?.commands.some(c => c.id === shell && c.taskID === taskID && c.directory === workspace))
  await local.follow(shell)
  await local.waitFor(s => text(s).includes('ROOT_9') && text(s).includes(workspace))
  await local.follow(shell, false)
  await local.change(shell, { remove: {} })
  await local.change(saved, { remove: {} })
  for (const client of devices) await client.follow(null, false)
}

module.exports.thread = async (call, until, events, workspaceID, taskID, cwd) => {
  const { project, change, follow, type } = commands(call, workspaceID)
  await follow()
  const rows = () => events.findLast(e => e.commands)?.commands.commands.filter(c => c.taskID === taskID)
  const open = async () => (await project({ newTerminal: { taskID } })).command.id
  const first = await open()
  const second = await open()
  assert.notEqual(first, second)
  await until(() => rows()?.length === 2 && rows().every(c => c.isRunning))
  assert.ok(rows().every(c => c.directory === cwd))
  const output = id => events.findLast(e => e.commandOutput?.commandID === id)?.commandOutput.output
  for (const id of [first, second]) await follow(id)
  await until(() => output(first)?.live && output(second)?.live)
  await type(first, output(first).live.runID, 'echo DIFFS_$((20+22))\r')
  await until(() => output(first)?.lines.join('').includes('DIFFS_42'))
  assert.ok(!output(second).lines.join('').includes('DIFFS_42'))
  const saved = (await project({ addCommand: { title: 'Check cwd', script: 'echo SAVED_$((40+2)); pwd' } })).command.id
  const result = await change(saved, { run: { taskID, activeCommandID: second, directory: '/' } })
  assert.equal(result.command.id, second)
  await until(() => output(second)?.lines.join('\n').includes('SAVED_42'))
  assert.ok(output(second).lines.join('\n').includes(cwd))
  await change(saved, { remove: {} })
  for (const id of [first, second]) {
    await follow(id, false)
    await change(id, { remove: {} })
  }
  await until(() => rows()?.length === 0)
}
