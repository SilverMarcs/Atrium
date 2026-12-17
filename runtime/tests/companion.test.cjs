// Each device runs a fresh WebKit client. The client sees frames and
// attachment data, while the transport alone holds the per-device credential.
const test = require('node:test')
const assert = require('node:assert/strict')
const startHost = require('./host.cjs')
const { randomUUID } = require('node:crypto')
const fs = require('node:fs/promises')
const os = require('node:os')
const path = require('node:path')
const { createInterface } = require('node:readline')
const { setTimeout: sleep } = require('node:timers/promises')
const { spawn } = require('node:child_process')
const { once } = require('node:events')

function endpoint(send) {
  const state = { streamed: [], baselines: 0 }
  const present = require('./presentation.cjs')()
  const replies = new Map()
  function receive(event) {
    if (event.streamedMessages) state.streamed.push(...event.streamedMessages)
    if (event.page) state.baselines++
    present(event)
    if (event.terminal) state.terminal = event.terminal
    if (event.id) replies.set(event.id, event.reply)
    if (event.git) state.git = event.git
    if (event.snapshot) Object.assign(state, { snapshot: event.snapshot, origin: event.origin })
    if (event.page) Object.assign(state, event.page, { thread: event.transcript })
    if (event.failure || event.error) state.failed = true
  }
  async function waitFor(predicate, timeout = 15000) {
    const deadline = Date.now() + timeout
    while (!predicate(state)) {
      if (state.failed) throw Error('T3 connection failed', { cause: state.failed })
      if (Date.now() > deadline) throw Error('Timeout waiting for ' + predicate)
      await sleep(20)
    }
  }
  async function call(request, key = randomUUID()) {
    const id = randomUUID()
    send({ id, key, request })
    await waitFor(() => replies.has(id), 30000)
    const reply = replies.get(id)
    replies.delete(id)
    if (reply.failed) throw Error('T3 rejected ' + Object.keys(request)[0] + ': ' + reply.failed.message)
    return reply
  }
  return { state, receive, waitFor, call }
}

async function hostProcess(t, home) {
  const { child } = await startHost(t, home)
  const host = endpoint((input) => child.stdin.write(JSON.stringify(input) + '\n'))
  child.once('exit', () => { host.state.failed = true })
  createInterface({ input: child.stdout }).on('line', (line) => host.receive(JSON.parse(line)))
  await host.waitFor((s) => s.snapshot, 120000)
  assert.match(host.state.origin, /^http:\/\/127\.0\.0\.1:\d+$/)
  return host
}

async function connect(t, home, origin, token, environmentId) {
  const Socket = require('ws')
  const page = spawn(path.join(home, 'TestHost'), ['--companion'], {
    cwd: home, stdio: ['pipe', 'pipe', 'inherit'], env: { HOME: home, PATH: '/usr/bin:/bin' },
  })
  const exited = once(page, 'exit')
  const send = input => {
    if (!page.stdin.writableEnded) page.stdin.write(JSON.stringify(input) + '\n')
  }
  const client = endpoint(send)
  client.uploads = 0
  client.history = []
  let socket, protocol
  const fail = (error) => { client.state.failed ||= error || true }

  async function handle(json) {
    const event = JSON.parse(json)
    if (event.open) {
      protocol = event.open
      const address = origin.replace(/^http/, 'ws') + '/ws?orchestrationProtocol=' + encodeURIComponent(event.open) + "&frameParts=1&ackWindow=4"
      socket = new Socket(address, { headers: { Authorization: 'Bearer ' + token } })
      socket.on('open', () => send({ open: environmentId }))
      socket.on('message', (frame) => send({ frame: frame.toString() }))
      socket.on('error', fail)
      socket.on('close', fail)
    } else if (event.frame != null) {
      assert.doesNotMatch(event.frame, /data:image\/|iVBORw0KGgoAAAANSUhEU/)
      socket.send(event.frame)
    } else if (event.http) {
      const { id, path, method, contentType, body } = JSON.parse(event.http)
      const url = new URL(path, origin)
      assert.equal(url.origin, origin)
      assert.ok(!event.http.includes(token))
      const headers = contentType ? { 'Content-Type': contentType } : {}
      const data = body ? Buffer.from(body, 'base64') : undefined
      function reply(status, bytes, contentType) {
        send({ http: JSON.stringify({ id, status, contentType, body: bytes?.toString('base64') }) })
      }
      if (path.startsWith('/api/attachments/upload/')) {
        assert.match(path, /^\/api\/attachments\/upload\/[\w.-]+$/)
        assert.equal(method, 'POST')
        assert.equal(contentType, 'image/png')
        client.uploads++
        await client.holdUpload
        if (client.failUpload === client.uploads) return reply(0)
      } else if (path.startsWith('/api/assets/')) {
        assert.match(path, /^\/api\/assets\/[^/]+\/[^/?]+$/)
        assert.equal(method, 'GET')
      } else if (path === '/api/voice/cloud/keys') {
        assert.equal(method, 'GET')
        return reply(200, Buffer.from('{"openai":true,"xai":false}'), 'application/json')
      } else if (path === '/api/voice/cloud/openai/transcribe') {
        assert.equal(method, 'POST')
        assert.equal(contentType, 'application/octet-stream')
        assert.ok(data.length > 32000 && data.length < 33000, 'expected PCM16 upload')
        return reply(200, Buffer.from('{"text":" Companion voice "}'), 'application/json')
      } else {
        if (url.pathname.endsWith('/bounded')) {
          assert.match(url.pathname, /^\/api\/orchestration\/threads\/[^/]+\/bounded$/)
          assert.equal(url.searchParams.get('deferWork'), '1')
        } else if (path !== '/api/auth/session') {
          assert.match(url.pathname, /^\/api\/orchestration\/threads\/[^/]+\/history$/)
          assert.ok(url.searchParams.get('cursor'))
          client.history.push(url.searchParams)
          if (client.failHistory && url.searchParams.get('view') === 'work') return reply(503)
        }
        assert.equal(method, 'GET')
        assert.equal(data, undefined)
        Object.assign(headers, { Authorization: 'Bearer ' + token, 'x-t3-orchestration-protocol': protocol })
      }
      const response = await fetch(url, {
        method, headers, body: data, redirect: 'error', signal: AbortSignal.timeout(10000),
      })
      assert.ok(response.ok)
      const bytes = Buffer.from(await response.arrayBuffer())
      if (path === '/api/auth/session') {
        assert.ok(!bytes.includes(token))
        client.sessionId = JSON.parse(bytes).sessionId
      }
      reply(response.status, bytes, response.headers.get('content-type'))
    } else client.receive(event)
  }
  createInterface({ input: page.stdout }).on('line', json => handle(json).catch(fail))
  page.on('error', fail)
  client.close = async () => {
    socket?.terminate()
    page.stdin.end()
    await exited
  }
  t.after(client.close)
  await client.waitFor((s) => s.snapshot)
  return client
}

test('T3 companions pair independently, stream, load attachments, reconnect and revoke', {
  timeout: 180000,
}, async (t) => {
  const home = await fs.mkdtemp(path.join(os.tmpdir(), 'diffs-companion-'))
  const workspace = path.join(home, 'Project')
  await fs.mkdir(workspace)
  const host = await hostProcess(t, home)
  const origin = host.state.origin
  const environmentId = (await fs.readFile(path.join(home, 'userdata/environment-id'), 'utf8')).trim()
  const pair = async (name) => (await host.call({ companion: { name } })).session
  const first = await pair('Phone')
  const second = await pair('Mac')
  assert.ok(first.id !== second.id && first.token !== second.token)
  const phone = await connect(t, home, origin, first.token, environmentId)
  const mac = await connect(t, home, origin, second.token, environmentId)
  assert.ok((await phone.call({ dictation: {} })).done)
  const voice = await phone.call({ dictation: { pcm: Buffer.alloc(32000).toString('base64') } })
  assert.equal(voice.dictation.text, 'Companion voice')
  const { workspace: { id: workspaceID } } = await host.call({ addWorkspace: { paths: [workspace] } })
  await mac.waitFor((s) => s.snapshot.workspaces.some((p) => p.id === workspaceID))
  await companionWorkspace(host, mac, workspaceID, workspace, home)
  assert.equal(mac.sessionId, second.id)
  await require('./terminal.cjs').paired(host, phone, mac, workspaceID, home)
  const provider = mac.state.snapshot.providers.find((p) => p.provider.driver === 'codex').provider
  const pixel = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII='
  const messageID = randomUUID()
  const launch = { compose: { workspaceID, provider, checkout: 'current',
    initial: { id: messageID, text: 'Start', images: [pixel] } } }
  const draftID = 'draft-' + randomUUID()
  await mac.waitFor(s => s.snapshot.workspaces.find(p => p.id === workspaceID)?.defaultDraft)
  const workspaceDraft = mac.state.snapshot.workspaces.find(p => p.id === workspaceID).defaultDraft
  const implicit = await mac.call({ previewDraft: { id: draftID, workspaceID, checkout: 'current' } })
  assert.equal(implicit.draft._0.provider.instanceId, workspaceDraft.provider.instanceId)
  assert.equal(implicit.draft._0.model, workspaceDraft.model)
  const scan = { taskID: draftID, provider, workspaceID, query: '' }
  const menus = await Promise.all([mac.call({ skills: scan }), mac.call({ skills: scan })])
  assert.ok(Array.isArray(menus[0].skills._0))
  assert.deepEqual(menus[0], menus[1])
  const { draft } = await mac.call({ previewDraft: { id: draftID, provider, workspaceID, checkout: 'current' } })
  assert.equal(draft._0.id, draftID)
  assert.equal(draft._0.workspaceID, workspaceID)
  assert.equal(draft._0.provider.instanceId, provider.instanceId)
  assert.equal(draft._0.status, 'Ready')
  assert.equal(draft._0.listed, false)
  assert.deepEqual(draft._0.actions, ['prompt', 'attachImages', 'selectModel'])
  assert.ok(draft._0.model)
  assert.equal(mac.state.snapshot.tasks.length, 0)
  const taskID = randomUUID()
  assert.equal((await mac.call(launch, taskID)).task.id, taskID)
  assert.equal(mac.uploads, 1)
  await phone.waitFor((s) => s.snapshot.tasks.some((task) => task.id === taskID))
  const launched = phone.state.snapshot.tasks.find(task => task.id === taskID)
  assert.equal(launched.model, draft._0.model)
  assert.equal(launched.path, draft._0.path)
  assert.equal(launched.projectName, draft._0.projectName)
  assert.equal(launched.reasoningEffort, draft._0.reasoningEffort)
  assert.equal(launched.isFastMode, draft._0.isFastMode)
  assert.equal(launched.permissionMode, draft._0.permissionMode)
  await Promise.all([phone, mac].map((c) => c.call({ follow: { taskID } })))
  const skills = await phone.call({ skills: { taskID, provider, workspaceID } })
  assert.ok(Array.isArray(skills.skills._0))
  await phone.waitFor((s) => s.messages?.at(-1)?.t3?.activity?.name?.includes('pwd'))
  assert.equal((await phone.call(launch, taskID)).task.id, taskID)
  assert.equal(phone.uploads, 0, "replaying a delivered creation must not upload again")
  assert.equal(phone.state.messages.filter(m => m.id === messageID).length, 1)
  const side = await phone.call({ task: { id: taskID, action: { startSideChat: {} } } })
  assert.ok(side.task.id)
  const image = await phone.call({ promptImage: { taskID, messageID, index: 0, maxPixelSize: 1024 } })
  assert.equal(image.image.data, pixel)

  // Queue from one device and promote from another. Reconnect only after
  // the provider has acknowledged both steers and returned its answer.
  const queued = randomUUID()
  const queue = () => mac.state.queue
  const prompt = images => phone.call({ prompt: { taskID, text: 'One', images, queue: queued } }, queued)
  await assert.rejects(prompt([pixel, 'iQ==']), /Choose a PNG/)
  const before = phone.uploads
  phone.failUpload = before + 2
  await assert.rejects(prompt([pixel, pixel]), /Could not upload/)
  assert.equal(phone.uploads, before + 2)
  // Hold the image upload while a duplicate request and a later text-only
  // prompt reach the same client. The server should see two messages in order.
  const gate = Promise.withResolvers()
  phone.holdUpload = gate.promise
  const later = randomUUID()
  const sends = Promise.all([
    prompt([pixel]), prompt([pixel]),
    phone.call({ prompt: { taskID, text: 'Later', images: [], queue: later } }, later),
  ])
  await phone.waitFor(() => phone.uploads > before + 2)
  gate.resolve()
  await sends
  assert.equal(phone.uploads, before + 3)
  await mac.waitFor(() => queue().length === 2)
  assert.deepEqual(queue().map(entry => entry.messageID), [queued, later])
  await mac.call({ task: { id: taskID, action: { cancelQueued: { runID: queue()[1].runID } } } })
  await mac.waitFor(() => queue().length === 1)
  assert.equal(queue()[0].imageCount, 1)
  await mac.call({ task: { id: taskID, action: { editQueued: {
    runID: queue()[0].runID, text: 'One', images: [pixel],
  } } } })
  await phone.waitFor(s => s.queue[0]?.imageCount === 2)
  assert.equal(mac.uploads, 2)
  assert.ok(mac.state.acknowledged.includes(queued))
  assert.ok(!mac.state.messages.some(m => m.id === queued))
  await mac.call({ task: { id: taskID, action: { sendQueued: { runID: queue()[0].runID } } } })
  await mac.waitFor((s) => s.messages.some((m) => m.id === queued))
  assert.deepEqual(queue(), [])
  await phone.close()
  await mac.call({ prompt: { taskID, text: 'Two', images: [pixel] } })
  assert.equal(mac.uploads, 3)
  const complete = (s) => s.messages?.some((m) => m.blocks[0]?.text?.text === 'Both steers arrived.')
  await mac.waitFor(complete)
  await mac.waitFor((s) => s.messages.some((m) => m.t3?.folded))
  const resumed = await connect(t, home, origin, first.token, environmentId)
  await resumed.call({ follow: { taskID } })
  await resumed.waitFor(complete)
  // The host is not watching the thread. It must still be able to validate
  // assistant media requests from the companion against T3's projection.
  const results = await resumed.call({ search: { query: 'steers', hostName: 'Test Mac' } })
  assert.match(results.search._0.find(row => row.id === taskID).snippet, /steers/i)
  const media = async (id, history = false) =>
    (await host.call({ assistantMarkdown: { taskID: id, history } })).assistantMarkdown
  await assert.rejects(resumed.call({ assistantMarkdown: { taskID } }), /host Mac/)
  assert.deepEqual((await media(taskID))._0, [])
  for (const id of [messageID, queued]) {
    assert.equal(resumed.state.messages.filter((m) => m.id === id).length, 1)
  }

  const reply = resumed.state.messages.find((m) => m.blocks[0]?.text?.text === 'Both steers arrived.')
  assert.ok(reply.t3.forkRunID)
  const fork = await mac.call({ task: { id: taskID, action: { fork: { runID: reply.t3.forkRunID } } } })
  assert.ok(fork.task.id)
  const initial = { id: randomUUID(), text: 'Exercise history ![user](private.png)', images: [pixel] }
  const large = (await mac.call({ compose: { workspaceID, provider, checkout: 'current', initial } })).task.id
  await mac.call({ unfollow: { taskID } })
  await mac.waitFor(s => s.snapshot.tasks.find(t => t.id === large)?.status === 'Done')
  // A cold host starts with a bounded snapshot. A partial, mounted host
  // can validate an older link without scrolling its own timeline.
  const oldImage = await mac.call({ promptImage: { taskID: large, messageID: initial.id, index: 0, maxPixelSize: 256 } })
  assert.equal(oldImage.image.data, pixel)
  const recent = await media(large)
  assert.equal(recent.incomplete, true)
  assert.deepEqual(recent._0, ['History ready. ![recent](recent.png)'])
  for (const client of [resumed, host]) {
    if (client === resumed) await client.call({ unfollow: { taskID } })
    await client.call({ follow: { taskID: large } })
    await client.waitFor(s => s.thread === large)
    assert.equal(client.state.hasEarlier, true)
    if (client === host) {
      assert.deepEqual(await media(large), recent)
      const earlier = await media(large, true)
      assert.ok(earlier._0.some(text => text.includes('![old](old.png)')))
      assert.ok(!earlier._0.some(text => text.includes('private.png')))
      assert.equal(client.state.hasEarlier, true)
    }
    await client.call({ loadEarlier: { taskID: large } })
    await client.waitFor(s => !s.hasEarlier)
    if (client === resumed) {
      assert.equal(client.history.at(-1).get('deferWork'), '1')
      assert.equal(client.history.at(-1).get('deferTurns'), '1')
      assert.equal(client.history.at(-1).get('compactItemBodies'), '1')
    }
    assert.equal(client.state.messages.filter(m => m.id === initial.id).length, 1)
    await client.call({ unfollow: { taskID: large } })
    // The resumed subscription should retain the earlier page.
    client.state.messages = []
    await client.call({ follow: { taskID: large } })
    await client.waitFor(s => s.messages.some(m => m.id === initial.id))
    assert.equal(client.state.hasEarlier, false)
    await client.call({ unfollow: { taskID: large } })
  }
  // Produce several real T3 streaming updates. Re-follow without an
  // intervening unsubscribe, as during a native window handoff.
  const streaming = (await mac.call({ compose: { workspaceID, provider, checkout: 'current',
    initial: { id: randomUUID(), text: 'Exercise streaming', images: [] } } })).task.id
  await resumed.call({ follow: { taskID: streaming } })
  await resumed.waitFor(s => s.thread === streaming && s.messages.at(-1)?.blocks[0]?.text?.text === 'Stream finished.')
  const deltas = resumed.state.streamed.filter(m => m.blocks[0]?.text?.text.startsWith('Chunk'))
  assert.ok(deltas.length, 'expected streamed assistant row replacements')
  const baselines = resumed.state.baselines
  await resumed.call({ follow: { taskID: streaming } })
  await resumed.waitFor(s => s.baselines > baselines)
  assert.equal(resumed.state.messages.at(-1).blocks[0].text.text, 'Stream finished.')
  await resumed.call({ unfollow: { taskID: streaming } })

  const deferred = (await mac.call({ compose: { workspaceID, provider, checkout: 'current',
    initial: { id: randomUUID(), text: 'Exercise deferred work', images: [] } } })).task.id
  await mac.waitFor(s => s.snapshot.tasks.find(t => t.id === deferred)?.status === 'Done', 60000)
  const foldedMedia = await media(deferred)
  assert.equal(foldedMedia.incomplete, true)
  assert.deepEqual(foldedMedia._0, [])
  assert.deepEqual((await media(deferred, true))._0, ['![step](hidden.png)'])
  const work = () => resumed.history.filter(query => query.get('view') === 'work')
  for (const client of [resumed, host]) {
    await client.call({ follow: { taskID: deferred } })
    await client.waitFor(s => s.thread === deferred && s.messages.at(-1)?.blocks[0]?.text?.text === 'Work ready.')
    const fold = client.state.messages.find(m => m.t3?.folded)
    assert.deepEqual(fold.blocks, [])
    const open = () => client.call({ loadSteps: { taskID: deferred, foldID: fold.id } })
    if (client === resumed) {
      assert.equal(work().length, 0)
      client.failHistory = true
      await assert.rejects(open(), /loadSteps/)
      client.failHistory = false
      assert.ok(work().at(-1)?.get('throughEntryId'))
    }
    const steps = (await open()).steps._0
    assert.ok(steps.some(block => block.tools))
    assert.ok(steps.some(block => block.text?.text === 'Progress 100'))
    assert.ok(!steps.some(block => block.text?.text === 'Work ready.'))
    const requests = work().length
    assert.deepEqual((await open()).steps._0, steps)
    assert.equal(work().length, requests)
    await client.call({ unfollow: { taskID: deferred } })
  }
  await host.call({ companion: { revoke: first.id } })
  const authenticated = async (session) => {
    const response = await fetch(origin + '/api/auth/session', {
      headers: { Authorization: 'Bearer ' + session.token }, redirect: 'error', signal: AbortSignal.timeout(5000),
    })
    if (response.status === 401) return false
    assert.ok(response.ok)
    return (await response.json()).authenticated
  }
  assert.ok(!(await authenticated(first)))
  assert.ok(await authenticated(second))
  await mac.call({ task: { id: taskID, action: { rename: { title: 'Still connected' } } } })
  await host.waitFor((s) => s.snapshot.tasks.some((task) => task.title === 'Still connected'))
})

async function companionWorkspace(host, client, workspaceID, workspace, home) {
  const git = (...args) => require('node:child_process').execFileSync('/usr/bin/git', args, {
    cwd: workspace, env: { HOME: home, PATH: '/usr/bin:/bin', GIT_CONFIG_NOSYSTEM: '1' },
  })
  git('init', '-q', '--initial-branch=main')
  git('config', 'user.name', 'Test')
  git('config', 'user.email', 'test@example.invalid')
  git('commit', '-q', '--allow-empty', '-m', 'Initial')
  await client.call({ workspace: { id: workspaceID, action: { rename: { _0: 'From companion' } } } })
  await host.waitFor(s => s.snapshot.workspaces.some(p => p.id === workspaceID && p.name === 'From companion'))
  const file = path.join(workspace, 'note #1.txt')
  await fs.writeFile(file, 'Hello from the host')
  const files = async request => (await client.call({ files: { workspaceID, request } })).files._0
  assert.equal((await files({ read: { path: file } })).preview._0.text._0, 'Hello from the host')
  assert.equal((await files({ search: { root: workspace, query: 'Hello' } })).matches._0[0].path, file)
  await assert.rejects(files({ write: { path: file, text: 'blocked' } }), /host Mac/)
  await assert.rejects(files({ read: { path: path.join(home, 'other') } }), /outside this project/)
  const repository = require('node:url').pathToFileURL(workspace).href
  const scope = { workspaceID, worktrees: [] }
  await client.call({ followGit: scope })
  await client.waitFor(s => s.git?.repositories[0]?.branchName === 'main')
  const status = client.state.git.repositories[0]
  assert.equal(status.files[0].repositoryRelativePath, 'note #1.txt')
  const operation = { diff: { _0: { ...status.files[0], repositoryRootURL: repository, stage: { workingTree: {} } } } }
  const diff = await client.call({ git: { workspaceID, repository, operation } })
  assert.equal(diff.git._0.diff._0.hunks[0].lines[0].content, 'Hello from the host')
  await client.call({ unfollowGit: scope })
  const commit = { branch: 'main', paths: ['note #1.txt'], message: 'From companion' }
  await client.call({ git: { workspaceID, repository, operation: { commit } } })
  assert.equal(git('show', 'HEAD:note #1.txt').toString(), 'Hello from the host')
  const folder = path.join(workspace, 'nested')
  await fs.mkdir(folder)
  const nested = path.join(folder, 'hello.txt')
  await fs.writeFile(nested, 'Nested')
  const entries = (await files({ list: { path: folder } })).entries._0
  assert.deepEqual(entries, [{ name: 'hello.txt', path: nested, isDirectory: false }])
  await fs.symlink(file, path.join(folder, 'inside'))
  await fs.writeFile(path.join(home, 'outside'), 'Private')
  await fs.symlink(path.join(home, 'outside'), path.join(folder, 'outside'))
  assert.equal((await files({ read: { path: path.join(folder, 'inside') } })).preview._0.text._0, 'Hello from the host')
  await assert.rejects(files({ read: { path: path.join(folder, 'outside') } }), /outside this project/)
}
