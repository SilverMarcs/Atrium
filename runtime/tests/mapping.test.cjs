const test = require('node:test')
const assert = require('node:assert/strict')
const runtime = require('../../App/Shared/Runtime/Generated/T3Runtime.js')
const map = runtime.mapping
const { Atom, AtomRegistry } = require('effect/reactivity')

function sidebar(threads, environmentId, now) {
  const registry = AtomRegistry.make()
  try {
    const shells = runtime.threadShells(environmentId, Atom.make({ threads }), Atom.make({ status: 'live' }))
    return runtime.sidebar(registry.get(shells.threadShellsAtom), now)
  } finally {
    registry.dispose()
  }
}
const now = runtime.utc('2026-06-20T00:00:00Z')
const user = {
  type: 'user_message',
  messageId: 'user',
  inputIntent: 'turn_start',
  createdBy: 'user',
  text: 'Check this',
}
const tool = { type: 'command_execution', input: 'pwd', output: '', exitCode: 0 }
const answer = {
  type: 'assistant_message',
  messageId: 'answer',
  streaming: false,
  text: 'All done.',
  phase: 'final_answer',
}
const note = { ...answer, messageId: 'note', text: 'Running checks.', phase: 'commentary' }

const project = { id: 'non-uuid-project', title: 'Demo', workspaceRoot: '/tmp/Demo Project' }
const provider = { driver: 'codex', instanceId: 'work', models: [] }
const thread = {
  id: 'thread',
  providerInstanceId: 'work',
  modelSelection: { model: 'demo' },
  lineage: {},
  runtimeMode: 'approval-required',
  createdAt: now,
  updatedAt: now,
  latestRunId: null,
  latestUserMessageAt: null,
  pendingRuntimeRequest: null,
  archivedAt: null,
  deletedAt: null,
  settledAt: null,
}

test('custom T3 instance, linked worktree, timestamp and project identity', () => {
  const [row] = map.task({ ...thread, worktreePath: '/tmp/branch' }, project, provider)
  assert.deepEqual(row.provider, { driver: 'codex', instanceId: 'work', name: 'Work' })
  assert.equal(row.workspaceID, map.project(project).id)
  assert.equal(row.checkout.repository, 'file:///tmp/Demo%20Project')
  assert.equal(row.checkout.worktree, 'file:///tmp/branch')
  assert.equal(row.permissionMode, 'approval-required')
  assert.equal(row.updatedAt, Date.parse('2026-06-20T00:00:00Z') / 1000)
  // Even an uninstalled instance still has a readable transcript.
  assert.equal(map.task(thread, project)[0].provider.instanceId, 'work')
})

test('native question options and non-resumable approvals', () => {
  const projection = {
    thread,
    runs: [],
    providerSessions: [],
    providerThreads: [],
    messages: [],
    runtimeRequests: [
      {
        id: 'q',
        kind: 'user_input',
        createdAt: now,
        status: 'pending',
        responseCapability: { type: 'live' },
      },
      {
        id: 'a',
        kind: 'approval',
        createdAt: now,
        status: 'pending',
        responseCapability: { type: 'not_resumable' },
      },
    ],
    turnItems: [
      {
        type: 'user_input_request',
        requestId: 'q',
        questions: [{ id: '1', question: 'Which?', options: [{ label: 'First', description: 'Use first' }] }],
      },
      { type: 'approval_request', requestId: 'a', prompt: 'Allow?' },
    ],
  }
  Object.assign(projection, { attempts: [], providerTurns: [], visibleTurnItems: [] })
  projection.thread = { ...thread, activeProviderThreadId: 'active' }
  projection.providerThreads = [{ id: 'active', updatedAt: now, contextUsage: { usedTokens: 20, maxTokens: 100 } }]
  const [row] = map.task({ ...thread, pendingRuntimeRequest: { id: 'q', kind: 'user_input', createdAt: now } }, project, provider, projection)
  assert.deepEqual(row.contextUsage, { usedTokens: 20, maxTokens: 100 })
  assert.equal(row.status, 'Needs input')
  assert.equal(row.interactions[1].questions[0].options[0].label, 'First')
  assert.equal(row.interactions[1].supportsResponse, true)
  assert.equal(row.interactions[0].supportsResponse, false)
})

function projection(items, running = false) {
  const turnItems = items.map((item, ordinal) => ({
    id: 'item-' + ordinal,
    threadId: thread.id,
    runId: 'run',
    nodeId: null,
    providerThreadId: null,
    providerTurnId: null,
    parentItemId: null,
    ordinal,
    startedAt: now,
    completedAt: now,
    updatedAt: now,
    status: 'completed',
    ...item,
  }))
  return {
    thread: { ...thread, activeProviderThreadId: null },
    runs: [
      {
        id: 'run',
        activeAttemptId: 'attempt',
        userMessageId: 'user',
        ordinal: 0,
        status: running ? 'running' : 'completed',
        providerInstanceId: 'work',
        startedAt: now,
        requestedAt: now,
        completedAt: running ? null : now,
      },
    ],
    providerSessions: [],
    providerThreads: [],
    providerTurns: [],
    subagents: [],
    runtimeRequests: [],
    attempts: [],
    nodes: [],
    messages: [],
    turnItems,
    visibleTurnItems: turnItems.map((item, position) => ({
      item,
      position,
      sourceItemId: item.id,
      visibility: 'local',
      sourceThreadId: thread.id,
    })),
  }
}

test('streaming sends one complete replacement, with atomic baselines on writes and handoffs', () => {
  const timeline = runtime.createTimeline()
  const item = { ...answer, text: 'First', streaming: true, status: 'running', completedAt: null }
  const p = projection([user, item], true)
  const state = { projection: p, structure: {}, visibleTurnItems: p.visibleTurnItems, sequence: 7 }
  const first = timeline.render(state, assert.fail).page
  const update = timeline.render(state, id => {
    assert.equal(id, 'item-1')
    return 'Revised'
  })
  assert.equal(update.page, undefined)
  assert.equal(update.streamedMessages.length, 1)
  assert.equal(update.streamedMessages[0].id, first.messages.at(-1).id)
  assert.equal(update.streamedMessages[0].blocks[0].text.text, 'Revised')
  assert.equal(timeline.render(state, () => 'Revised'), undefined)

  timeline.written('sent', 8)
  assert.ok(!timeline.render(state, assert.fail).page.acknowledged.includes('sent'))
  assert.ok(timeline.render({ ...state, sequence: 8 }, assert.fail).page.acknowledged.includes('sent'))
  assert.deepEqual(timeline.render(state, assert.fail, true).page, first)
  const final = projection([user, answer])
  const complete = timeline.render({ projection: final, structure: {}, visibleTurnItems: final.visibleTurnItems }, assert.fail)
  assert.equal(complete.page.messages.at(-1).blocks[0].text.text, answer.text)
  assert.equal(timeline.render({ error: 'offline' }, assert.fail).error, 'offline')
  assert.deepEqual(timeline.render(state, assert.fail).page, first)
})

test('T3 settles live activity into a disclosure and retains the final answer', async () => {
  const present = runtime.createChatFeed()
  const active = map.transcript(
    projection([user, note, { ...tool, status: 'running', completedAt: null, exitCode: null }], true),
    present,
  )
  assert.ok(active.at(-1).t3.activity?.name)
  assert.equal(active[1].blocks[0].text.text, note.text)
  const p = projection([user, note, tool, tool, answer])
  const rows = map.transcript(p, present)
  assert.equal(rows.length, 3)
  assert.equal(rows[1].t3.folded, true)
  assert.deepEqual(rows[1].blocks, [])
  const steps = await map.loadSteps(rows[1].id, () => p, assert.fail, present)
  assert.equal(steps[0].text.text, note.text)
  assert.equal(steps[1].tools.count, 2)
  assert.ok(map.assistantMarkdown(p.visibleTurnItems).includes(note.text))
  await assert.rejects(map.loadSteps('gone', () => p, assert.fail), /changed/)
  assert.equal(rows[2].blocks[0].text.text, answer.text)
  assert.equal(rows.at(-1).t3.activity, undefined)
})

test('T3 separates work around a steer and omits queued inputs', async () => {
  for (const inputIntent of ['steer', 'promoted_queued_to_steer']) {
    const p = projection([
      user,
      tool,
      { ...user, messageId: 'steer', inputIntent },
      tool,
      answer,
      { ...user, messageId: 'later', inputIntent: 'queued_turn', status: 'pending' },
    ])
    const rows = map.transcript(p)
    for (const fold of rows.filter(m => m.t3.folded)) {
      const steps = await map.loadSteps(fold.id, () => p, assert.fail)
      assert.equal(steps.length, 1)
      assert.equal(steps[0].tools.count, 1)
    }
    assert.deepEqual(
      rows.map((m) => (m.t3.folded ? 'fold' : m.id)),
      ['user', 'fold', 'steer', 'fold', 'answer'],
    )
    assert.equal(rows[2].role, 'user')
    assert.equal(new Set(rows.map((m) => m.id)).size, rows.length)
  }
})

test('T3 queue follows queue position, provider capability and stop state', () => {
  const p = projection([user], true)
  for (const id of ['A', 'B']) {
    p.runs.push({ id, status: 'queued', userMessageId: id, queuePosition: id === 'A' ? 2 : 1 })
    p.messages.push({ id, role: 'user', text: id, attachments: [] })
  }
  assert.deepEqual(
    map.queue(p).map((q) => q.text),
    ['B', 'A'],
  )
  assert.equal(map.queue(p)[0].canSendNow, false)
  p.providerTurns.push({ runAttemptId: 'attempt', status: 'running' })
  p.providerSessions.push({ capabilities: { turns: { supportsActiveSteering: true } } })
  assert.equal(map.queue(p)[0].canSendNow, true)
  p.turnItems.push({ type: 'run_interrupt_request', runId: 'run', status: 'pending' })
  assert.equal(map.queue(p)[0].canSendNow, false)
})

test('composer resolves start, steer, queue and provider startup through T3', () => {
  const p = projection([user], true)
  assert.equal(runtime.dispatchMode(projection([user]), false), 'auto')
  // T3 web permits a steer while a session is still attaching.
  assert.equal(runtime.dispatchMode(p, false), 'steer')
  p.providerTurns.push({ runAttemptId: 'attempt', status: 'running' })
  p.providerSessions.push({ capabilities: { turns: { supportsActiveSteering: true } } })
  assert.equal(runtime.dispatchMode(p, false), 'steer')
  assert.equal(runtime.dispatchMode(p, true), 'queue')
  p.runtimeRequests.push({ id: 'a', kind: 'approval', createdAt: now, status: 'pending', responseCapability: { type: 'live' } })
  p.turnItems.push({ type: 'approval_request', requestId: 'a', prompt: 'Allow?' })
  assert.equal(runtime.dispatchMode(p, true), 'steer')
  p.runtimeRequests.pop()
  p.turnItems.pop()
  p.providerSessions[0].capabilities.turns.supportsActiveSteering = false
  assert.equal(runtime.dispatchMode(p, false), 'queue')
  p.providerSessions[0].capabilities.turns.supportsActiveSteering = true
  p.turnItems.push({ type: 'run_interrupt_request', runId: 'run', status: 'pending' })
  assert.equal(runtime.dispatchMode(p, false), 'queue')
  p.turnItems.pop()
  p.runs[0].status = 'preparing'
  assert.equal(runtime.dispatchMode(p, false), 'steer')
  assert.equal(runtime.dispatchMode(p, true), 'queue')
})

test('T3 groups consecutive personal messages and preserves an actively streaming answer', () => {
  const rows = map.transcript(
    projection(
      [
        user,
        { ...user, messageId: 'second', inputIntent: 'steer' },
        { ...answer, streaming: true, status: 'running', completedAt: null },
      ],
      true,
    ),
  )
  assert.equal(rows[0].t3.grouped, false)
  assert.equal(rows[1].t3.grouped, true)
  assert.equal(rows.at(-1).t3.streaming, true)
  assert.equal(rows.at(-1).t3.activity, undefined)
})

test('T3 supplies the latest GitHub pull request state and watches', () => {
  const link = {
    host: 'github.com',
    url: 'https://github.com/example/demo/pull/42',
    repository: 'example/demo',
    number: 42,
    watch: {},
    snapshot: {
      state: 'open',
      title: 'Example',
      headBranch: 'feature',
      baseBranch: 'main',
      isDraft: true,
      reviewDecision: 'changes-requested',
      checksState: 'pending',
    },
  }
  const pullRequests = [{ ...link, snapshot: null }, link]
  const [row] = map.task({ ...thread, pullRequests }, project, provider)
  assert.deepEqual(row.pullRequests, [{
    url: link.url, number: 42, repository: link.repository, title: 'Example',
    branch: 'feature', base: 'main', state: 'draft', checks: 'pending',
    review: 'changes-requested', isWatched: true,
  }])
})

test('provider identities survive duplicate drivers, unknown drivers, and unavailable instances', () => {
  const model = {
    slug: 'new', name: 'New', isDefault: true, capabilities: {
      optionDescriptors: [
        { id: 'thinking', type: 'select', role: 'reasoning', options: [{ id: 'xl', label: 'Very deep' }] },
        { id: 'fastMode', type: 'boolean' },
      ],
    },
  }
  const setup = {
    ...provider, installed: true, enabled: true, status: 'ready',
    models: [{ slug: 's', name: 'Small' }, model], supportedRuntimeModes: ['approval-required', 'auto'],
  }
  const custom = { ...setup, instanceId: 'other', displayName: 'My account' }
  const future = { ...setup, driver: 'future', instanceId: 'future-2', displayName: 'Future' }
  const disabled = { ...setup, instanceId: 'off', enabled: false }
  const rows = map.providers([setup, custom, future, disabled])
  assert.deepEqual(rows.map((row) => row.provider.instanceId), ['work', 'other', 'future-2', 'off'])
  assert.deepEqual(rows.map((row) => row.isAvailable), [true, true, true, false])
  assert.equal(rows[1].provider.name, 'My account')
  assert.equal(rows[1].draftTemplate.model, 'new')
  assert.deepEqual(rows[1].draftTemplate.actions, ['prompt', 'attachImages', 'selectModel'])
  assert.deepEqual(rows[3].draftTemplate.actions, [])
  assert.equal(rows[1].models[1].reasoningChoices.find(o => o.id === 'xl').label, 'Very deep')
  assert.equal(rows[1].models[1].supportsFastMode, true)
  assert.deepEqual(rows[1].models[1].permissionModes, ['approval-required', 'auto'])
  assert.equal(map.runtimeMode(custom, 'full-access'), 'approval-required')
  assert.throws(() => map.runtimeMode({ ...custom, supportedRuntimeModes: ['full-access'] }, 'approval-required'))
  assert.deepEqual(map.selection(custom, { reasoningEffort: 'xl' }), {
    instanceId: 'other', model: 'new', options: [{ id: 'thinking', value: 'xl' }],
  })
  assert.deepEqual(map.task({ ...thread, providerInstanceId: future.instanceId }, project, future)[0].provider,
    rows[2].provider)
})

test('T3 owns unread completions, interruptibility, and row status', () => {
  const task = (changes) => map.task({
    ...thread, status: 'completed', latestRunId: 'r',
    lastVisitedAt: runtime.utc('2026-06-19T00:00:00Z'), latestRunCompletedAt: now, ...changes,
  }, project, provider)[0]
  assert.equal(task({}).hasUnreadResult, true)
  assert.ok(task({}).actions.includes('markRead'))
  assert.ok(task({ lastVisitedAt: now }).actions.includes('markUnread'))
  assert.ok(!task({ status: 'cancelled' }).actions.includes('markUnread'))
  assert.ok(!task({ status: 'interrupted' }).actions.includes('markUnread'))
  assert.ok(!task({ status: 'running', activeRunId: 'r', lastVisitedAt: now }).actions.includes('markUnread'))
  assert.equal(task({ status: 'cancelled' }).hasUnreadResult, false)
  assert.equal(task({ status: 'interrupted' }).hasUnreadResult, false)
  assert.equal(task({ status: 'failed', lastVisitedAt: now }).status, 'Ready')
  assert.equal(task({ status: 'failed' }).status, 'Failed')
  assert.equal(task({ status: 'running', activeRunId: 'r' }).actions.includes('interrupt'), true)
  assert.equal(task({ status: 'waiting', activeRunId: null }).actions.includes('interrupt'), false)
  assert.equal(task({ pendingGuestMessageCount: 1 }).status, 'Needs input')
})

test('T3 notification gate ignores startup and silent completions, and keys alerts by pending request', () => {
  const alerts = []
  const observe = runtime.threadNotifications(event => alerts.push(event))
  const show = (changes) => observe(sidebar([{
    ...thread, projectId: project.id, title: 'Demo', latestRunId: 'r', status: 'completed',
    latestRunCompletedAt: now, ...changes,
  }], 'local').rows)
  show({})
  show({ latestRunCompletedAt: runtime.utc('2026-06-20T00:01:00Z'), latestRunStopRequested: true })
  show({ latestRunCompletedAt: runtime.utc('2026-06-20T00:01:00Z') })
  assert.deepEqual(alerts, [])
  show({ latestRunCompletedAt: runtime.utc('2026-06-20T00:02:00Z') })
  const pendingRuntimeRequest = { id: 'question', kind: 'user_input', createdAt: now }
  show({ pendingRuntimeRequest })
  show({ pendingRuntimeRequest, latestRunId: 'other' })
  show({ pendingRuntimeRequest: { ...pendingRuntimeRequest, id: 'second' } })
  show({ status: 'failed' })
  assert.deepEqual(alerts.map(event => event.body), ['Done', 'Needs your input', 'Needs your input', 'Failed'])
})

test('T3 notification and sidebar roll a user-only child question up to the visible parent', () => {
  const alerts = []
  const observe = runtime.threadNotifications(event => alerts.push(event))
  const parent = { ...thread, projectId: project.id, title: 'Parent', status: 'idle' }
  const child = { ...parent, id: 'child', title: 'Child', status: 'running', activeRunId: 'r',
    lineage: { relationshipToParent: 'subagent', parentThreadId: parent.id } }
  observe(sidebar([parent, child], 'local').rows)
  const pendingRuntimeRequest = { id: 'question', kind: 'user_input', createdAt: now, userOnly: true }
  const { rows } = sidebar([parent, { ...child, pendingRuntimeRequest }], 'local')
  assert.equal(rows.find(row => row.thread.id === parent.id).thread.pendingSubagentRequest, 'user_input')
  observe(rows)
  assert.deepEqual(alerts, [{ id: parent.id, body: 'Needs your input' }])
})

test('T3 offers forks on individual completed replies when their providers support them', () => {
  const p = projection([user, { ...answer, providerThreadId: 'p' }])
  const reply = () => map.transcript(p).at(-1).t3
  assert.equal(reply().forkRunID, 'run')
  p.providerThreads.push({ id: 'p', providerSessionId: 's' })
  const capabilities = { threads: {}, identity: {}, context: { supportsFullThreadHandoff: false } }
  p.providerSessions.push({ id: 's', capabilities })
  assert.equal(reply().forkRunID, undefined)
  capabilities.context.supportsFullThreadHandoff = true
  assert.equal(reply().forkRunID, 'run')
  p.turnItems[1].status = 'running'
  assert.equal(reply().forkRunID, undefined)
})

test('T3 hides prompt-only model traits and uses workspace-scoped invocation filters', () => {
  const p = {
    ...provider,
    models: [{ slug: 'model', name: 'Model', capabilities: { optionDescriptors: [
      { id: 'thought_level', type: 'select', promptInjectedValues: ['ultra'],
        options: [{ id: 'medium', label: 'Medium' }, { id: 'ultra', label: 'Ultra' }] },
    ] } }],
    skills: [{ name: 'global', enabled: true }],
    workspaceSnapshots: [{ cwd: '/repo', skills: [
      { name: 'project', enabled: true }, { name: 'Project', enabled: true },
      { name: 'agent', enabled: true, userInvocable: false },
    ] }],
  }
  assert.deepEqual(map.providers([p])[0].models[0].reasoningChoices.map(o => o.id), ['medium'])
  assert.throws(() => map.selection(p, { model: 'model', reasoningEffort: 'ultra' }))
  assert.deepEqual(runtime.skillMenu(p, '/repo').map(s => s.name), ['project'])
})

test('T3 mobile ranks exact skill names ahead of descriptions and respects invocation rules', () => {
  const provider = { skills: [
    { name: 'tests', enabled: true, description: 'build and test' },
    { name: 'build', enabled: true }, { name: 'build-only', userInvocable: false, enabled: true },
  ] }
  assert.deepEqual(runtime.skillMenu(provider, null, 'BUILD').map(s => s.name), ['build', 'tests'])
  assert.deepEqual(runtime.skillMenu(provider, null, 'unknown'), [])
})

test('T3 preserves provider values, initial answers, and minimum selection counts', () => {
  const questions = [
    { id: 'ids', options: [{ label: 'A', value: ' a ' }, { label: 'B', value: 'b' }],
      multiSelect: true, required: true, minSelections: 2, allowCustomAnswer: false },
    { id: 'text', options: [], initialAnswer: '  seeded  ' },
  ]
  const drafts = runtime.seedUserInputDraftAnswers(questions, { ids: { selectedOptionValues: [' a '] } })
  assert.equal(runtime.buildPendingUserInputAnswers(questions, drafts), null)
  drafts.ids.selectedOptionValues.push('b')
  assert.deepEqual(runtime.buildPendingUserInputAnswers(questions, drafts), { ids: [' a ', 'b'], text: '  seeded  ' })
})

test('T3 ranks pinned, active, snoozed and settled rows and decides when snoozes expire', () => {
  const id = 'local'
  const make = (key, extra = {}) => ({
    ...thread, id: key, title: key, projectId: project.id, status: 'idle', ...extra,
  })
  const wake = runtime.utc('2026-06-20T12:00:00Z')
  const threads = [
    make('settled', { settledAt: now, settledOverride: 'settled' }),
    make('later', { snoozedAt: now, snoozedUntil: wake }),
    make('active'), make('pinned', { pinnedAt: now }),
    make('hidden', { archivedAt: now }),
  ]
  const show = at => sidebar(threads, id, new Date(at))
  const { rows, nextWake } = show('2026-06-20T11:59:00Z')
  assert.deepEqual(rows.filter(r => r.listed).map(r => r.thread.id), ['pinned', 'active', 'later', 'settled'])
  assert.equal(Date.parse(nextWake), Date.parse('2026-06-20T12:00:00Z'))
  assert.equal(show('2026-06-20T12:01:00Z').nextWake, null)
  const projects = new Map([[project.id, project]])
  const hits = runtime.searchRows(rows, projects, 'pinned', [
    {environmentId: id, threadId: 'later', snippet: 'content'},
    {environmentId: id, threadId: 'hidden', snippet: 'archived'},
    {environmentId: 'other', threadId: 'active', snippet: 'other host'},
    {environmentId: id, threadId: 'pinned', snippet: 'also in body'},
  ], 'Mac')
  assert.deepEqual(hits, [{ id: 'pinned', snippet: 'also in body' }, { id: 'later', snippet: 'content' }])
})

test('T3 snooze presets resolve durations at selection, respecting custom settings', () => {
  const settings = { snoozePresets: [{kind:'after', minutes:45}] }
  const [preset] = runtime.snoozeChoices(settings, new Date('2026-06-20T08:00:00Z'))
  assert.equal(preset.id, 'after:45')
  assert.equal(runtime.snoozeWake(settings, preset, new Date('2026-06-20T08:10:00Z')), '2026-06-20T08:55:00.000Z')
})

function composerConfig() {
  const model = slug => ({ slug, name: slug })
  const instance = instanceId => ({
    instanceId, driver: 'codex', enabled: true, installed: true, status: 'ready',
    models: [model('machine'), model('hidden')], auth: { status: 'authenticated' },
  })
  const work = instance('work')
  work.workspaceSnapshots = [
    { cwd: project.workspaceRoot, models: [model('project'), model('other')] },
    { cwd: '/tmp/linked', models: [model('linked')] },
  ]
  return {
    providers: [instance('personal'), work],
    settings: {
      providerInstances: { work: { driver: 'codex', enabled: true }, personal: { driver: 'codex', enabled: true } },
      defaultRuntimeMode: 'approval-required', defaultThreadEnvMode: 'local',
      textGenerators: {}, textGenerationModelSelection: { instanceId: 'work', model: 'machine' },
      projectSettingsFolded: true, defaultProjectScripts: [],
      providerModelPreferences: { work: { hiddenModels: ['hidden'], modelOrder: ['other', 'project'] } },
      projectSettingsOverrides: { [project.id]: {
        defaultModelSelection: { instanceId: 'work', model: 'project' }, defaultThreadEnvMode: 'worktree',
      } },
    },
  }
}

function composerSnapshot(config, threads = []) {
  return map.createSidebarOutput('local')(config, new Map([[project.id, project]]), threads, [], null).event.snapshot
}

test('a session publishes its catalog once, then sends only changed sidebar state', () => {
  const output = map.createSidebarOutput('local')
  const start = Date.parse('2026-06-20T08:00:00Z')
  const config = composerConfig()
  const projects = new Map([[project.id, project]])
  const thread = { id: 't', projectId: project.id }
  const tasks = [{ id: thread.id, title: 'Updated' }]
  // A model getter catches redundant catalog computation even if output is deduplicated.
  const first = config.providers[0].models[0]
  let reads = 0
  Object.defineProperty(first, 'name', { enumerable: true, get() { reads++; return 'machine' } })
  assert.ok(output(config, projects, [thread], [], null, start).event.snapshot)
  assert.ok(reads > 0)
  reads = 0
  const update = output(config, projects, [{ ...thread, updatedAt: start + 1 }], tasks, 'available', start + 1)
  assert.deepEqual(Object.keys(update.event), ['sidebar'])
  assert.equal(update.event.sidebar.olderSettled, 'available')
  assert.deepEqual(update.event.sidebar.tasks, tasks)
  assert.equal(output(config, projects, [thread], [...tasks], 'available', start + 2).event, undefined)
  assert.equal(reads, 0)
  const linked = [{ ...thread, worktreePath: '/tmp/linked' }]
  const changed = output(config, projects, linked, tasks, null, start + 3).event.snapshot
  assert.equal(changed.providerOverrides['/tmp/linked'][0].models[0].id, 'linked')
  const unlinked = output(config, projects, [thread], tasks, null, start + 4).event.snapshot
  assert.equal(unlinked.providerOverrides['/tmp/linked'], undefined)
  const renamed = new Map([[project.id, { ...project, title: 'Renamed' }]])
  assert.equal(output(config, renamed, [thread], tasks, null, start + 5).event.snapshot.workspaces[0].name, 'Renamed')
  const changedMode = { ...config, settings: { ...config.settings, defaultRuntimeMode: 'full-access' } }
  assert.equal(output(changedMode, renamed, [thread], tasks, null, start + 6).event.snapshot.defaultPermissionMode, 'full-access')
})

test('a quiet sidebar follows T3 quota recovery and updates snooze times without resending providers', () => {
  const output = map.createSidebarOutput('local')
  const config = composerConfig()
  const start = Date.parse('2026-06-20T08:00:00Z')
  const reset = start + 12000
  config.providers[1].usageLimits = { windows: [{ usedPercent: 100, modelIds: ['project'], resetsAt: new Date(reset).toISOString() }] }
  config.settings.fallbackModelSelection = { instanceId: 'personal', model: 'machine' }
  config.settings.snoozePresets = [{ kind: 'after', minutes: 45 }]
  const read = now => output(config, new Map([[project.id, project]]), [], [], null, now)
  const initial = read(start)
  assert.equal(initial.wakeAt, reset)
  assert.equal(initial.event.snapshot.workspaces[0].defaultDraft.provider.instanceId, 'personal')
  assert.equal(read(reset - 1).event, undefined)
  const restored = read(reset)
  assert.equal(restored.event.snapshot.workspaces[0].defaultDraft.provider.instanceId, 'work')
  assert.equal(restored.wakeAt, start + 60000)
  const next = read(restored.wakeAt)
  assert.equal(next.event.sidebar.snoozePresets[0].snoozedUntil, '2026-06-20T08:46:00.000Z')
})

test('T3 scopes models to each checkout and shares the project default across preview and dispatch', () => {
  const config = composerConfig()
  const snapshot = composerSnapshot(config, [{ projectId: project.id, worktreePath: '/tmp/linked' }])
  const models = rows => rows.find(p => p.provider.instanceId === 'work').models.map(m => m.id)
  assert.deepEqual(models(snapshot.providers), ['machine'])
  assert.deepEqual(models(snapshot.providerOverrides[project.workspaceRoot]), ['other', 'project'])
  assert.equal(snapshot.providerOverrides[project.workspaceRoot].length, 1)
  assert.deepEqual(models(snapshot.providerOverrides['/tmp/linked']), ['linked'])
  const [workspace] = snapshot.workspaces
  assert.equal(workspace.defaultCheckout, 'worktree')
  assert.equal(workspace.defaultDraft.provider.instanceId, 'work')
  assert.equal(workspace.defaultDraft.model, 'project')
  const carry = { instanceId: 'personal', model: 'machine' }
  const start = map.newThreadSettings(project, config, {}, carry)
  const preview = map.previewDraft('local', project, { id: 'draft', checkout: 'worktree' }, start)
  assert.deepEqual(preview, { ...workspace.defaultDraft, id: 'draft' })
  assert.equal(start.modelSelection.model, preview.model)
  assert.throws(() => map.newThreadSettings(project, config, { settings: { model: 'linked' } }), /no longer available/)
  delete config.settings.projectSettingsOverrides[project.id]
  assert.deepEqual(map.newThreadSettings(project, config, {}, carry).modelSelection, carry)
})

test('T3 limits trigger fallback for implicit selections only and disabled project accounts cannot launch', () => {
  const config = composerConfig()
  const work = config.providers[1]
  work.usageLimits = { windows: [{ usedPercent: 100, modelIds: ['project'] }] }
  config.settings.fallbackModelSelection = { instanceId: 'personal', model: 'machine' }
  assert.equal(map.newThreadSettings(project, config, {}).provider.instanceId, 'personal')
  const explicit = { provider: { instanceId: 'work' } }
  const selected = map.newThreadSettings(project, config, explicit)
  assert.equal(selected.provider.instanceId, 'work')
  assert.equal(selected.modelSelection.model, 'project')
  config.settings.projectSettingsOverrides[project.id].providerInstances = { work: { enabled: false } }
  assert.throws(() => map.newThreadSettings(project, config, explicit), /available provider/)
  const snapshot = composerSnapshot(config)
  assert.equal(snapshot.providerOverrides[project.workspaceRoot][0].isAvailable, false)
  assert.equal(snapshot.workspaces[0].defaultDraft.provider.instanceId, 'personal')
})

test('workspace drafts are stable across snapshots and unavailable providers do not block the sidebar', () => {
  const config = composerConfig()
  const publish = () => composerSnapshot(config).workspaces[0]
  const current = publish()
  assert.equal(current.defaultDraft.updatedAt, 0)
  assert.deepEqual(publish(), current)
  config.providers[1].supportedRuntimeModes = ['full-access']
  assert.equal(publish().defaultDraft.provider.instanceId, 'personal')
  config.providers[0].models = []
  assert.equal(publish().defaultDraft, undefined)
  config.providers = []
  assert.equal(publish().name, project.title)
  assert.equal(publish().defaultDraft, undefined)
})

test('approval options stay provider-scoped and decisions are checked against pending requests', () => {
  const options = [
    { decision: 'acceptAlways', label: 'Always allow this path', warning: 'Applies to later threads too.' },
    { decision: 'cancel', label: 'Stop run' },
  ]
  const p = projection([{ type: 'approval_request', requestId: 'a', prompt: 'Read\u202efile?', options }])
  const request = { id: 'a', kind: 'approval', createdAt: now, status: 'pending', responseCapability: { type: 'live' } }
  p.runtimeRequests.push(request)
  const [row] = map.task(thread, project, provider, p)
  const interaction = row.interactions[0]
  assert.ok(interaction.supportsResponse)
  assert.deepEqual(interaction.options, options)
  assert.ok(!interaction.title.includes('\u202e'))
  const choose = decision => map.response(p, { interactionID: 'a', decision: { approval: { decision } } })
  assert.deepEqual(choose('acceptAlways'), ['respondToApproval', { requestId: 'a', decision: 'acceptAlways' }])
  assert.throws(() => choose('accept'), /no longer/)
  p.turnItems[0].options = []
  assert.throws(() => choose('cancel'), /no longer/)
  delete p.turnItems[0].options
  assert.throws(() => choose('acceptAlways'), /no longer/)
  assert.equal(choose('acceptForSession')[1].decision, 'acceptForSession')
  request.responseCapability.type = 'not_resumable'
  assert.throws(() => choose('accept'), /no longer/)
  p.runtimeRequests = []
  assert.throws(() => choose('decline'), /no longer/)
})

test('T3 accepts answer values, and only message-mode inputs may be dismissed', () => {
  const questions = [{ id: 'q', question: 'Where?', header: 'Place', options: [
    { label: 'Here', description: 'In this folder', value: 'cwd' },
  ] }]
  const p = projection([{ type: 'user_input_request', requestId: 'r', questions }])
  p.runtimeRequests.push({ id: 'r', kind: 'user_input', createdAt: now, status: 'pending', responseCapability: { type: 'live' } })
  const send = decision => map.response(p, { interactionID: 'r', decision })
  assert.throws(() => send({ dismiss: {} }), /no longer/)
  const [method, result] = send({ answers: { values: { q: { selectedOptionValues: ['cwd'] } } } })
  assert.equal(method, 'respondToUserInput')
  assert.equal(result.answers.q, 'cwd')
  p.turnItems[0].responseMode = 'message'
  assert.deepEqual(send({ dismiss: {} }), ['dismissUserInput', { requestId: 'r' }])
})

test('worktree setup follows T3 project defaults and supports tracked repositories', async () => {
  const { settings } = composerConfig()
  settings.projectSettingsOverrides[project.id].newWorktreesStartFromOrigin = true
  const tracked = { ...project, trackedFolders: [{ path: '/tmp/repo' }] }
  const api = {
    command: async (name, input) => {
      if (name === 'refreshStatus') {
        assert.equal(input.localOnly, true)
        return { isRepo: false }
      }
      assert.equal(name, 'listFolders')
      assert.deepEqual(input, { projectId: project.id })
      return { folders: [{ state: 'git' }] }
    },
  }
  const start = target => runtime.worktreeBootstrap(api, target, settings, 'worktree')
  const local = { workspaceMode: 'local', branch: null, startFromOrigin: false }
  assert.deepEqual(await runtime.worktreeBootstrap(null, tracked, settings, 'local'), local)
  assert.deepEqual(await start(project), local)
  // T3's turn builder defaults a missing base ref to HEAD for tracked folders.
  assert.deepEqual(await start(tracked), { workspaceMode: 'worktree', branch: null, startFromOrigin: true })
  api.command = async () => ({ isRepo: true, refName: 'feature' })
  assert.equal((await start(project)).branch, 'feature')
  api.command = async () => ({ isRepo: true, refName: null })
  await assert.rejects(start(project), /base branch/)
})
