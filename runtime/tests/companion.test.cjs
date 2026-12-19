// Each device runs a fresh WebKit client with its own saved DPoP session.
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
    if (event.reconnecting) state.snapshot = undefined
    if (event.streamedMessages) state.streamed.push(...event.streamedMessages)
    if (event.page) state.baselines++
    present(event)
    if (event.commandEvent) Object.assign(state, event.commandEvent)
    if (event.id) replies.set(event.id, event.reply)
    if (event.previewList) state.previewList = event.previewList
    if (event.devices) state.devices = event.devices
    if (event.presence) state.connected = event.presence.connected
    if (event.git) state.git = event.git
    if (event.snapshot) Object.assign(state, { snapshot: event.snapshot, origin: event.origin })
    if (event.page) Object.assign(state, event.page, { thread: event.transcript })
    if (event.failure || event.error) state.failed = event.failure || event.error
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
  const { child, exit } = await startHost(t, home)
  const host = endpoint((input) => child.stdin.write(JSON.stringify(input) + '\n'))
  child.once('exit', () => { host.state.failed = true })
  createInterface({ input: child.stdout }).on('line', (line) => host.receive(JSON.parse(line)))
  await host.waitFor((s) => s.snapshot, 120000)
  assert.match(host.state.origin, /^http:\/\/127\.0\.0\.1:\d+$/)
  host.close = async () => {
    child.stdin.end()
    assert.equal((await exit)[0], 0)
  }
  return host
}

// Preserve the original Host header for T3's DPoP proofs. The test proxy only
// observes traffic, injects upload/history errors and stubs cloud speech.
// WebKit exchanges the one-use code and opens T3's ticketed socket itself.
async function route(t, origin) {
  const http = require('node:http')
  const target = new URL(origin)
  const connections = new Set()
  const log = { tickets: 0, uploads: 0, history: [] }
  const proxy = http.createServer(async (req, res) => {
    function reply(status, value = {}) {
      req.resume()
      res.writeHead(status, { 'access-control-allow-origin': '*', 'content-type': 'application/json' })
      res.end(JSON.stringify(value))
    }
    try {
      const url = new URL(req.url, origin)
      if (req.method !== 'OPTIONS') {
        if (url.pathname.startsWith('/api/assets/')) {
          assert.equal(req.method, 'GET')
          assert.ok(!req.headers.authorization && !req.headers.dpop, 'signed asset URLs carry no session credentials')
        } else if (url.pathname === '/api/auth/websocket-ticket/rpc') {
          assert.ok(req.headers.authorization?.startsWith('DPoP ') && req.headers.dpop, 'expected a signed RPC ticket request')
        } else if (url.pathname.startsWith('/api/attachments/upload/')) {
          assert.equal(req.method, 'POST')
          assert.equal(req.headers['content-type'], 'image/png')
          log.uploads++
          await log.holdUpload
          if (log.uploads === log.failUpload) return reply(503)
        } else if (url.pathname === '/api/voice/cloud/keys') {
          assert.equal(req.method, 'GET')
          return reply(200, { openai: true, xai: false })
        } else if (url.pathname === '/api/voice/cloud/openai/transcribe') {
          assert.equal(req.method, 'POST')
          assert.equal(req.headers['content-type'], 'application/octet-stream')
          const length = Number(req.headers['content-length'])
          assert.ok(length > 32000 && length < 33000)
          return reply(200, { text: ' Companion voice ' })
        } else if (url.pathname.endsWith('/bounded')) {
          assert.equal(req.method, 'GET')
          assert.equal(url.searchParams.get('deferWork'), '1')
        } else if (url.pathname.endsWith('/history')) {
          assert.equal(req.method, 'GET')
          assert.ok(url.searchParams.get('cursor'))
          log.history.push(url.searchParams)
          if (log.failHistory && url.searchParams.get('view') === 'work') return reply(503)
        }
      }
      const upstream = http.request({ hostname: target.hostname, port: target.port, method: req.method,
        path: req.url, headers: req.headers }, response => {
        if (req.method === 'POST' && url.pathname === '/api/auth/websocket-ticket/rpc') {
          log.tickets++
          log.ticketStatus = response.statusCode
        }
        res.writeHead(response.statusCode, response.headers)
        response.pipe(res)
      })
      upstream.on('error', () => res.destroy())
      req.pipe(upstream)
    } catch (error) {
      log.error = error
      reply(500)
    }
  })
  proxy.on('upgrade', (req, socket, head) => {
    const upstream = require('node:net').connect(target.port, target.hostname, () => {
      const headers = Object.entries(req.headers).map(([k, v]) => k + ': ' + v)
      upstream.write(['GET ' + req.url + ' HTTP/1.1', ...headers, '', ''].join('\r\n'))
      upstream.write(head)
      socket.pipe(upstream).pipe(socket)
    })
    connections.add(socket)
    socket.on('close', () => { upstream.destroy(); connections.delete(socket) })
    socket.on('error', () => upstream.destroy())
    upstream.on('error', () => socket.destroy())
    upstream.on('close', () => socket.destroy())
  })
  proxy.listen(0, '127.0.0.1')
  await once(proxy, 'listening')
  t.after(() => {
    proxy.close()
    proxy.closeAllConnections()
    for (const socket of connections) socket.destroy()
    if (log.error) throw log.error
  })
  return { origin: 'http://127.0.0.1:' + proxy.address().port, log,
    drop() {
      assert.ok(connections.size)
      for (const socket of connections) socket.destroy()
    },
  }
}

async function connect(t, home, device, pairingCode) {
  const page = spawn(path.join(home, 'TestHost'), ['--companion'], {
    cwd: home, stdio: ['pipe', 'pipe', 'inherit'], env: { HOME: home, PATH: '/usr/bin:/bin' },
  })
  const exited = once(page, 'exit')
  const send = input => {
    if (!page.stdin.writableEnded) page.stdin.write(JSON.stringify(input) + '\n')
  }
  const client = endpoint(send)
  createInterface({ input: page.stdout }).on('line', json => client.receive(JSON.parse(json)))
  page.once('exit', () => { client.state.failed = true })
  client.close = async () => {
    if (!page.stdin.writableEnded) page.stdin.end()
    await exited
  }
  t.after(client.close)
  send({ ...device.options, pairingCode })
  await client.waitFor(s => s.snapshot)
  client.traffic = device.log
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
  // Pair in the host's existing page, then detach only that channel.
  const extra = await route(t, origin)
  const { pairingCode } = await host.call({ pairDevice: extra.origin })
  const sharedClient = { origin: extra.origin, pairingCode, environmentId, label: 'Diffs shared', deviceType: 'desktop' }
  assert.equal((await host.call({ sharedClient })).source, extra.origin)
  assert.equal(host.state.origin, origin)
  await host.call({ sharedClient: {} })
  async function pair(label, deviceType) {
    const device = await route(t, origin)
    device.options = { label, deviceType, origin: device.origin, environmentId }
    const { pairingCode } = await host.call({ pairDevice: device.origin })
    const client = await connect(t, home, device, pairingCode)
    const { sessions } = await host.call({ sessions: true })
    const record = sessions.find(s => s.label === label)
    assert.ok(record, 'expected T3 to register the device')
    return { device, client, id: record.sessionId }
  }
  assert.ok((await host.call({ requireDeviceApproval: {} })).done)
  const first = await pair('Diffs Phone • ABCDEF0123456789abcdef', 'mobile')
  const second = await pair('Diffs Mac', 'desktop')
  assert.notEqual(first.id, second.id)
  const phone = first.client
  await host.waitFor(s => s.connected?.includes(first.id) && s.connected.includes(second.id))
  const destination = { kind: 'cloud', provider: 'openai', environmentId }
  const mac = second.client
  for (const { client, device } of [first, second]) {
    await client.waitFor(s => Array.isArray(s.devices?.sessions))
    for (const fields of [{ threadId: 'test', tabId: 'tab' }, { deviceId: 'test', hostId: 'local', platform: 'ios' }]) {
      const { page } = await client.call({ stage: { method: 'viewer', fields } })
      assert.equal(page.origin, device.origin)
      assert.ok(page.html.includes(device.origin.replace(/^http/, 'ws')))
      assert.ok(page.html.includes(fields.tabId ? 'T3PreviewStream.start(' : 'T3DeviceStream.start('))
    }
  }
  await assert.rejects(phone.call({ requireDeviceApproval: {} }), /host Mac/)
  assert.ok((await phone.call({ dictation: { destination } })).done)
  const voice = await phone.call({ dictation: { destination, pcm: Buffer.alloc(32000).toString('base64') } })
  assert.equal(voice.dictation.text, 'Companion voice')
  const { workspace: { id: workspaceID } } = await host.call({ addWorkspace: { paths: [workspace] } })
  await mac.waitFor((s) => s.snapshot.workspaces.some((p) => p.id === workspaceID))
  await phone.waitFor(s => s.snapshot.workspaces.some(p => p.id === workspaceID))
  await phone.call({ workspace: { id: workspaceID, action: { rename: { _0: 'From phone' } } } })
  await mac.waitFor(s => s.snapshot.workspaces.some(p => p.id === workspaceID && p.name === 'From phone'))
  for (const client of [phone, mac]) {
    await assert.rejects(client.call({ workspace: { id: workspaceID, action: { remove: {} } } }), /host Mac/)
  }
  await companionWorkspace(host, mac, workspaceID, workspace, home)
  // The same WebKit client must recover without another code or Swift retry.
  const beforeDrop = phone.state.snapshot
  first.device.drop()
  await phone.waitFor(s => s.snapshot && s.snapshot !== beforeDrop && s.snapshot.workspaces.some(p => p.id === workspaceID))
  assert.ok((await phone.call({ dictation: { destination } })).done)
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
  assert.equal(mac.traffic.uploads, 1)
  await phone.waitFor((s) => s.snapshot.tasks.some((task) => task.id === taskID))
  await require('./terminal.cjs').paired(host, phone, mac, workspaceID, taskID, workspace)
  const launched = phone.state.snapshot.tasks.find(task => task.id === taskID)
  assert.equal(launched.model, draft._0.model)
  assert.equal(launched.path, draft._0.path)
  assert.equal(launched.projectName, draft._0.projectName)
  assert.equal(launched.reasoningEffort, draft._0.reasoningEffort)
  assert.equal(launched.isFastMode, draft._0.isFastMode)
  assert.equal(launched.permissionMode, draft._0.permissionMode)
  await Promise.all([phone, mac].map((c) => c.call({ follow: { taskID } })))
  await Promise.all([phone, mac].map(c => c.waitFor(s => s.previewList?.threadId === taskID)))
  const skills = await phone.call({ skills: { taskID, provider, workspaceID } })
  assert.ok(Array.isArray(skills.skills._0))
  await phone.waitFor((s) => s.messages?.at(-1)?.t3?.activity?.name?.includes('pwd'))
  assert.equal((await phone.call(launch, taskID)).task.id, taskID)
  assert.equal(phone.traffic.uploads, 0, "replaying a delivered creation must not upload again")
  assert.equal(phone.state.messages.filter(m => m.id === messageID).length, 1)
  const side = await phone.call({ task: { id: taskID, action: { startSideChat: {} } } })
  assert.ok(side.task.id)
  // Check what the isolated T3 server persisted for the same client role
  // on two different devices. Never read a user's T3 database.
  const { DatabaseSync } = require('node:sqlite')
  const db = new DatabaseSync(path.join(home, 'userdata/statev2.sqlite'), { readOnly: true })
  try {
    const source = db.prepare("SELECT json_extract(payload_json, '$.creationSource') AS source FROM orchestration_v2_projection_threads WHERE thread_id = ?")
    assert.equal(source.get(taskID).source, 'web')
    assert.equal(source.get(side.task.id).source, 'mobile')
  } finally {
    db.close()
  }
  const image = await phone.call({ promptImage: { taskID, messageID, index: 0, maxPixelSize: 1024 } })
  assert.equal(image.image.data, pixel)

  // Queue from one device and promote from another. Reconnect only after
  // the provider has acknowledged both steers and returned its answer.
  const queued = randomUUID()
  const queue = () => mac.state.queue
  const prompt = images => phone.call({ prompt: { taskID, text: 'One', images, queue: queued } }, queued)
  await assert.rejects(prompt([pixel, 'iQ==']), /Choose a PNG/)
  const before = phone.traffic.uploads
  phone.traffic.failUpload = before + 2
  await assert.rejects(prompt([pixel, pixel]), /Could not upload/)
  assert.equal(phone.traffic.uploads, before + 2)
  // Hold the image upload while a duplicate request and a later text-only
  // prompt reach the same client. The server should see two messages in order.
  const gate = Promise.withResolvers()
  phone.traffic.holdUpload = gate.promise
  const later = randomUUID()
  const sends = Promise.all([
    prompt([pixel]), prompt([pixel]),
    phone.call({ prompt: { taskID, text: 'Later', images: [], queue: later } }, later),
  ])
  await phone.waitFor(() => phone.traffic.uploads > before + 2)
  gate.resolve()
  await sends
  assert.equal(phone.traffic.uploads, before + 3)
  await mac.waitFor(() => queue().length === 2)
  assert.deepEqual(queue().map(entry => entry.messageID), [queued, later])
  await mac.call({ task: { id: taskID, action: { cancelQueued: { runID: queue()[1].runID } } } })
  await mac.waitFor(() => queue().length === 1)
  assert.equal(queue()[0].imageCount, 1)
  await mac.call({ task: { id: taskID, action: { editQueued: {
    runID: queue()[0].runID, text: 'One', images: [pixel],
  } } } })
  await phone.waitFor(s => s.queue[0]?.imageCount === 2)
  assert.equal(mac.traffic.uploads, 2)
  assert.ok(mac.state.acknowledged.includes(queued))
  assert.ok(!mac.state.messages.some(m => m.id === queued))
  await mac.call({ task: { id: taskID, action: { sendQueued: { runID: queue()[0].runID } } } })
  await mac.waitFor((s) => s.messages.some((m) => m.id === queued))
  assert.deepEqual(queue(), [])
  await phone.close()
  await host.waitFor(s => s.connected?.includes(second.id) && !s.connected.includes(first.id))
  await mac.call({ prompt: { taskID, text: 'Two', images: [pixel] } })
  assert.equal(mac.traffic.uploads, 3)
  const complete = (s) => s.messages?.some((m) => m.blocks[0]?.text?.text === 'Both steers arrived.')
  await mac.waitFor(complete)
  await mac.waitFor((s) => s.messages.some((m) => m.t3?.folded))
  const resumed = await connect(t, home, first.device)
  await resumed.call({ follow: { taskID } })
  await resumed.waitFor(complete)
  const results = await resumed.call({ search: { query: 'steers', hostName: 'Test Mac' } })
  assert.match(results.search._0.find(row => row.id === taskID).snippet, /steers/i)
  // Even when the host is not watching the thread, both devices can
  // request their own signed T3 asset URL without sharing credentials.
  const imagePath = path.join(workspace, 'Result #1.png')
  const bytes = Buffer.from(pixel, 'base64')
  await fs.writeFile(imagePath, bytes)
  for (const [client, expectedOrigin] of [[host, origin], [resumed, first.device.origin]]) {
    for (const request of [{ media: { taskID, path: imagePath } }, { previewImage: { workspaceID, path: imagePath } }]) {
      const { asset } = await client.call(request)
      const url = new URL(asset.url)
      assert.equal(url.origin, expectedOrigin)
      assert.ok(url.pathname.startsWith('/api/assets/'))
      const response = await fetch(url, { redirect: 'error' })
      assert.equal(response.status, 200)
      assert.deepEqual(Buffer.from(await response.arrayBuffer()), bytes)
    }
    await assert.rejects(client.call({ previewImage: { workspaceID, path: path.join(home, 'outside') } }),
      /outside this project/)
  }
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
  const active = s => s.snapshot.tasks.filter(t => t.actions.includes('reorder')).map(t => t.id)
  await resumed.waitFor(s => active(s).includes(large))
  const prior = active(resumed.state)
  assert.ok(prior.length >= 2)
  const last = prior.at(-1)
  await resumed.call({ moveTasks: { ids: [last], before: prior[0] } })
  await host.waitFor(s => active(s)[0] === last)
  await mac.call({ moveTasks: { ids: [last] } })
  await resumed.waitFor(s => active(s).at(-1) === last)
  // Retrieve an older prompt image before loading the full transcript.
  const oldImage = await mac.call({ promptImage: { taskID: large, messageID: initial.id, index: 0, maxPixelSize: 256 } })
  assert.equal(oldImage.image.data, pixel)
  for (const client of [resumed, host]) {
    if (client === resumed) await client.call({ unfollow: { taskID } })
    await client.call({ follow: { taskID: large } })
    await client.waitFor(s => s.thread === large)
    assert.equal(client.state.hasEarlier, true)
    await client.call({ loadEarlier: { taskID: large } })
    await client.waitFor(s => !s.hasEarlier)
    if (client === resumed) {
      assert.equal(client.traffic.history.at(-1).get('deferWork'), '1')
      assert.equal(client.traffic.history.at(-1).get('deferTurns'), '1')
      assert.equal(client.traffic.history.at(-1).get('compactItemBodies'), '1')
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
  const work = () => resumed.traffic.history.filter(query => query.get('view') === 'work')
  for (const client of [resumed, host]) {
    await client.call({ follow: { taskID: deferred } })
    await client.waitFor(s => s.thread === deferred && s.messages.at(-1)?.blocks[0]?.text?.text === 'Work ready.')
    const fold = client.state.messages.find(m => m.t3?.folded)
    assert.deepEqual(fold.blocks, [])
    const open = () => client.call({ loadSteps: { taskID: deferred, foldID: fold.id } })
    if (client === resumed) {
      assert.equal(work().length, 0)
      client.traffic.failHistory = true
      await assert.rejects(open(), /loadSteps/)
      client.traffic.failHistory = false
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
  await resumed.close()
  assert.equal(first.device.log.ticketStatus, 200)
  await host.call({ revoke: first.id })
  await assert.rejects(connect(t, home, first.device), /T3 connection failed/)
  assert.equal(first.device.log.ticketStatus, 401, 'T3 must reject the revoked credential')
  const { sessions: surviving } = await host.call({ sessions: true })
  assert.ok(!surviving.some(s => s.sessionId === first.id))
  assert.ok(surviving.some(s => s.sessionId === second.id))
  await mac.call({ task: { id: taskID, action: { rename: { title: 'Still connected' } } } })
  await host.waitFor((s) => s.snapshot.tasks.some((task) => task.title === 'Still connected'))

  // Closing the Mac frontend must leave both the turn and remote socket alive.
  const live = (await mac.call({ compose: { workspaceID, provider, checkout: 'current',
    initial: { id: randomUUID(), text: 'Exercise streaming', images: [] } } })).task.id
  await mac.call({ follow: { taskID: live } })
  await mac.waitFor(s => s.thread === live && s.messages.at(-1)?.blocks[0]?.text?.text.startsWith('Chunk'))
  const tickets = second.device.log.tickets
  await host.close()
  await mac.waitFor(s => s.thread === live && s.messages.at(-1)?.blocks[0]?.text?.text === 'Stream finished.')
  assert.equal(second.device.log.tickets, tickets)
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
  assert.deepEqual((await files({ resolveLink: { _0: 'readme.md:4', directory: workspace } })).location,
    { path: path.join(workspace, 'readme.md'), line: 4 })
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
