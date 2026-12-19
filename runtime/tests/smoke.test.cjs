// Exercise the shipping adapter against a real server with disposable storage.
// No credentials or provider binaries are inherited from the developer's shell.
const test = require('node:test')
const assert = require('node:assert/strict')
const startHost = require('./host.cjs')
const { ORCHESTRATION_PROTOCOL_VERSION } = require('../../App/Shared/Runtime/Generated/T3Runtime.js')
const receive = require('./presentation.cjs')()
const { randomUUID } = require('node:crypto')
const fs = require('node:fs/promises')
const path = require('node:path')
const os = require('node:os')
const { createInterface } = require('node:readline')
const { setTimeout: sleep } = require('node:timers/promises')

test(
  'T3 project, native thread commands, subscription, media and process ownership',
  { timeout: 180000 },
  async (t) => {
    const home = await fs.mkdtemp(path.join(os.tmpdir(), 'diffs-test-'))
    const workspace = path.join(home, 'Project')
    const repo = process.env.DIFFS_TEST_REPOSITORY
    if (repo) {
      assert.ok(path.isAbsolute(repo))
      require('node:child_process').execFileSync('/usr/bin/git', [
        'clone',
        '--local',
        '--quiet',
        repo,
        workspace,
      ])
    } else await fs.mkdir(workspace)
    const { child, exit, server } = await startHost(t, home)
    const replies = new Map()
    const terminalEvents = []
    const gitEvents = []
    let snapshot, failure, messages, page, origin
    createInterface({ input: child.stdout }).on('line', (line) => {
      const event = receive(JSON.parse(line))
      if (event.id) replies.set(event.id, event.reply)
      if (event.snapshot) {
        snapshot = event.snapshot
        origin = event.origin
      }
      if (event.page) {
        page = event.page
        messages = page.messages
      }
      if (event.commandEvent) terminalEvents.push(event.commandEvent)
      if (event.git) gitEvents.push(event.git)
      if (event.failure || event.error) failure = event.failure || event.error
    })
    async function until(predicate, limit = 10000) {
      const start = Date.now()
      while (!predicate()) {
        if (failure) throw Error(failure)
        if (child.exitCode != null) throw Error('Unexpected client exit')
        if (Date.now() - start > limit) throw Error('Timeout waiting for ' + String(predicate))
        await sleep(25)
      }
    }
    async function call(request, key = randomUUID()) {
      const id = randomUUID()
      child.stdin.write(JSON.stringify({ id, key, request }) + '\n')
      await until(() => replies.has(id), 30000)
      const reply = replies.get(id)
      if (reply.failed) throw Error(Object.keys(request)[0] + ': ' + reply.failed.message)
      return reply
    }
    await until(() => snapshot, 120000)
    assert.match(origin, /^http:\/\/127\.0\.0\.1:\d+$/)
    assert.equal(snapshot.olderSettled, null)
    assert.ok(snapshot.snoozePresets.some(p => p.id && p.whenLabel && p.snoozedUntil))
    const mode = snapshot.defaultPermissionMode === 'approval-required' ? 'auto-accept-edits' : 'approval-required'
    await call({ defaultPermission: mode })
    await until(() => snapshot.defaultPermissionMode === mode)
    // The disposable T3 home has no cloud speech key. Never send audio here.
    const { voiceOptions } = await call({ voiceOptions: {} })
    assert.ok(voiceOptions.options.every(option => option.destination.kind !== 'cloud'))
    const pixel =
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII='
    // A custom icon can live outside the repository. T3 signs and serves
    // the configured file to the native client, including on a companion.
    const iconPath = path.join(home, 'project.png')
    await fs.writeFile(iconPath, Buffer.from(pixel, 'base64'), { flag: 'wx' })
    const {
      workspace: { id: workspaceID },
    } = await call({ addWorkspace: { paths: [workspace + '/.'] } })
    await until(() => snapshot.workspaces.length === 1)
    const { version } = require(path.join(home, 'Resources', 'T3Release.json'))
    const session = (...args) => require('node:child_process').execFileSync(
      path.join(home, 'runtime', version, 't3'), ['auth', 'session', ...args, '--base-dir', home, '--log-level', 'error'])
    const grant = JSON.parse(session('issue', '--label', 'Icon test', '--scope', 'orchestration:operate', '--ttl', '1m', '--json'))
    try {
      const saved = await fetch(origin + '/api/projects/mutate', {
        method: 'POST',
        headers: {
          Authorization: 'Bearer ' + grant.token,
          'Content-Type': 'application/json',
          'x-t3-orchestration-protocol': String(ORCHESTRATION_PROTOCOL_VERSION),
        },
        body: JSON.stringify({ type: 'project.update', commandId: randomUUID(), projectId: workspaceID, faviconPath: iconPath }),
      })
      assert.equal(saved.status, 200)
      assert.equal((await saved.json()).faviconPath, iconPath)
    } finally {
      session('revoke', grant.sessionId)
    }
    await until(() => snapshot.workspaces[0]?.faviconPath === iconPath)
    const icon = await call({ projectIcon: { workspaceID } })
    const response = await fetch(icon.asset.url)
    assert.equal(response.status, 200)
    assert.equal(Buffer.from(await response.arrayBuffer()).toString('base64'), pixel)
    await call({ workspace: { id: workspaceID, action: { rename: { _0: 'Renamed' } } } })
    await until(() => snapshot.workspaces[0]?.name === 'Renamed')
    await call({ workspace: { id: workspaceID, action: { remove: {} } } })
    await until(() => snapshot.workspaces.length === 0)
    const restored = await call({ addWorkspace: { paths: [workspace] } })
    assert.equal(restored.workspace.id, workspaceID)
    await until(() => snapshot.workspaces.length === 1)
    const defaultsFile = path.join(workspace, 't3.json')
    const prior = await fs.readFile(defaultsFile, 'utf8').catch(() => null)
    await fs.writeFile(defaultsFile, JSON.stringify({ defaultThreadEnvMode: 'worktree' }))
    await call({ refreshProjectDefaults: { workspaceID } })
    await until(() => snapshot.workspaces[0]?.defaultCheckout === 'worktree')
    if (prior === null) await fs.unlink(defaultsFile)
    else await fs.writeFile(defaultsFile, prior)
    await call({ refreshProjectDefaults: { workspaceID } })
    if (prior === null) await until(() => snapshot.workspaces[0]?.defaultCheckout === 'current')
    // No provider account. The real server still accepts and projects the user message.
    const messageID = randomUUID()
    const {
      task: { id },
    } = await call({
      compose: {
        initial: { id: messageID, text: 'Hello from Diffs', images: [pixel] },
        workspaceID,
        provider: snapshot.providers.find((p) => p.provider.driver === 'codex').provider,
        checkout: repo ? 'worktree' : 'current',
        settings: { permissionMode: 'approval-required' },
      },
    })
    if (repo) await until(() => snapshot.tasks.some((t) => t.id === id && t.checkout.worktree))
    const worktree = snapshot.tasks.find(t => t.id === id)?.checkout.worktree
    await require('./terminal.cjs')(call, until, terminalEvents, workspaceID, workspace, id)
    await require('./terminal.cjs').thread(call, until, terminalEvents, workspaceID, id,
      worktree ? require('node:url').fileURLToPath(worktree) : workspace)
    const action = (action) => call({ task: { id, action } })
    await call({ follow: { taskID: id } })
    await until(() => messages?.some(m => m.id === messageID))
    const current = () => snapshot.tasks.find(t => t.id === id)
    if (current().actions.includes('interrupt')) await call({ interrupt: { taskID: id } })
    await until(() => !current().actions.includes('interrupt'))
    await action({ rename: { title: 'Native thread' } })
    await until(() => snapshot.tasks.some((t) => t.title === 'Native thread'))
    const found = await call({ search: { query: 'Native thread', hostName: 'Test Mac' } })
    assert.equal(found.search._0[0].id, id)
    await action({ setPermissionMode: { _0: 'approval-required' } })
    const model = snapshot.providers.find((p) => p.provider.driver === 'codex').models[0]
    await action({ selectModel: { id: model.id, reasoningEffort: model.reasoningChoices[0]?.id } })
    await action({ settle: {} })
    await until(() => snapshot.tasks[0]?.section === 'settled')
    await action({ restore: {} })
    await until(() => snapshot.tasks[0]?.section === 'active')
    await action({ snooze: { preset: snapshot.snoozePresets[0] } })
    await until(() => snapshot.tasks[0]?.snoozedUntil)
    await action({ unsnooze: {} })
    await action({ markRead: {} })
    await until(() => snapshot.tasks[0]?.section === 'active' && !snapshot.tasks[0]?.snoozedUntil)
    const devices = JSON.parse((await call({ 'device.list': { inspectOnly: true } })).page.html)
    assert.ok(Array.isArray(devices.devices))
    const html = (await call({ viewer: { threadId: id, tabId: 'test' } })).page.html
    assert.ok(html.includes('T3PreviewStream.start('))
    const device = (
      await call({ viewer: { threadId: id, deviceId: 'test', hostId: 'local', platform: 'ios' } })
    ).page.html
    assert.ok(device.includes('T3DeviceStream.start('))
    const link = new URL((await call({ pair: true })).paired.token)
    assert.equal(link.origin, origin)
    assert.equal(link.pathname, '/pair')
    await until(() => messages.some((m) => m.blocks[0]?.text?.text === 'Hello from Diffs'))
    const accepted = messages.find((m) => m.id === messageID)
    assert.equal(accepted.role, 'user')
    assert.equal(accepted.t3.grouped, false)
    assert.equal(accepted.imageCount, 1)
    assert.deepEqual(page.queue, [])
    assert.ok(page.acknowledged.includes(messageID))
    const original = await call({ promptImage: { taskID: id, messageID, index: 0, maxPixelSize: 1024 } })
    assert.equal(original.image.data, pixel)
    await call({ unfollow: { taskID: id } })

    // A real T3 server with a scripted provider. Check delivery and the
    // presentation returned over the very same pipe the Mac app consumes.
    const created = await call({ compose: { workspaceID,
      provider: snapshot.providers.find((p) => p.provider.driver === 'codex').provider,
      checkout: 'current', initial: { id: randomUUID(), text: 'Start', images: [] } } })
    const taskID = created.task.id
    const queue = () => page.queue
    const change = (action) => call({ task: { id: taskID, action } })
    const submit = (text, key, queued = false) =>
      call({ prompt: { taskID, text, images: [], queue: queued ? key : undefined } }, key)
    await call({ follow: { taskID } })
    await until(() => messages.at(-1)?.t3?.activity?.name?.includes('pwd'))
    const a = randomUUID(),
      b = randomUUID(),
      c = randomUUID()
    await submit('A', a, true)
    await submit('B', b, true)
    await until(() => queue().length === 2)
    assert.deepEqual(
      queue().map((q) => q.text),
      ['A', 'B'],
    )
    assert.ok(!messages.some((m) => m.id === a || m.id === b))
    const runID = queue()[1].runID
    await change({ editQueued: { runID, text: 'Edited B', images: [] } })
    await until(() => queue()[1]?.text === 'Edited B')
    await change({ sendQueued: { runID } })
    await until(() => messages.some((m) => m.id === b && m.blocks[0]?.text?.text === 'Edited B'))
    await change({ cancelQueued: { runID: queue()[0].runID } })
    await until(() => !queue().length)
    await submit('C', c)
    await until(() => messages.at(-1)?.blocks[0]?.text?.text === 'Both steers arrived.')
    await until(() => messages.some((m) => m.t3.folded))
    assert.equal(messages.at(-1).t3.activity, undefined)
    assert.deepEqual(
      messages.filter((m) => m.role === 'user').slice(1).map((m) => m.id),
      [b, c],
    )
    // Selection and transcript subscriptions don't imply visibility. A live
    // foreground visit clears a completion, but a manual unread stays sticky.
    await call({ unfollow: { taskID } })
    const visitThread = (await call({ compose: { workspaceID,
      provider: snapshot.providers.find((p) => p.provider.driver === 'codex').provider,
      checkout: 'current', initial: { id: randomUUID(), text: 'Exercise visits', images: [] } } })).task.id
    const task = () => snapshot.tasks.find(t => t.id === visitThread)
    const triage = action => call({ task: { id: visitThread, action } })
    await call({ follow: { taskID: visitThread } })
    await until(() => messages.at(-1)?.blocks[0]?.text?.text === 'Finished.')
    await until(() => task()?.status === 'Done')
    const activity = isActive => call({ activity: { _0: { taskID: visitThread, isActive, viewing: [visitThread] } } })
    // Finish any title generation before checking that a mark stays
    // unread across a focus cycle with no newer shell update.
    await triage({ rename: { title: 'Test visits' } })
    await until(() => task()?.title === 'Test visits')
    await activity(false)
    await until(() => task()?.hasUnreadResult)
    await activity(true)
    await until(() => task()?.actions.includes('markUnread'))
    await triage({ markUnread: {} })
    await until(() => task()?.hasUnreadResult)
    await activity(false)
    await activity(true)
    await call({ search: { query: 'steers', hostName: 'Test Mac' } })
    assert.ok(task().hasUnreadResult)
    await triage({ markRead: {} })
    await until(() => task()?.actions.includes('markUnread'))
    await call({ activity: { _0: { isActive: true } } })
    await call({ unfollow: { taskID: visitThread } })
    const files = async (request) => (await call({ files: { workspaceID, request } })).files._0
    const root = path.join(workspace, randomUUID())
    await fs.mkdir(root)
    const name = 'Diffs #é.txt'
    const file = path.join(root, name)
    const text = 'Hello from Diffs\n'
    await files({ write: { path: file, text } })
    assert.equal((await files({ read: { path: file } })).preview._0.text._0, text)
    assert.deepEqual((await files({ list: { path: root } })).entries._0, [
      { name, path: file, isDirectory: false },
    ])
    assert.deepEqual((await files({ find: { root, query: 'Diffs' } })).found._0, [name])
    const { matches } = await files({ search: { root, query: 'diffs' } })
    assert.equal(matches._0[0].path, file)
    assert.deepEqual(matches._0[0].matches[0].columns, [11, 16])
    if (repo) {
      const repository = require('node:url').pathToFileURL(workspace).href
      const git = async (operation) => (await call({ git: { workspaceID, repository, operation } })).git._0
      assert.ok((await git({ status: {} })).status._0.files.length > 0)
      assert.ok((await git({ branches: {} })).branches._0.branches.length)
    }
    await require('./git.cjs')(call, until, gitEvents, home)
    child.stdin.end()
    const [code] = await exit
    assert.equal(code, 0)
    assert.equal(server.exitCode, null)
    assert.equal(JSON.parse(await fs.readFile(path.join(home, 'userdata/server-runtime.json'))).pid, server.pid)
    assert.ok((await fetch(origin)).ok)
  },
)
