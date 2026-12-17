#!/usr/bin/env node
// Isolated app-server peer for smoke.test.cjs. Hold the first turn on a tool
// until two steers arrive, then emit its answer. No network or credentials.
const { randomUUID } = require('node:crypto')
const version = '0.159.0'
if (process.argv.includes('--version')) {
  console.log('codex-cli ' + version)
  process.exit()
}
let threadId, turnId
const model = 'gpt-5.4'
const cwd = process.cwd()
const time = Math.floor(Date.now() / 1000)
const turn = {
  get id() { return turnId },
  items: [],
  itemsView: 'notLoaded',
  status: 'inProgress',
  error: null,
  startedAt: time,
  completedAt: null,
  durationMs: null,
}
const command = {
  type: 'commandExecution',
  id: 'work',
  command: 'pwd',
  cwd,
  status: 'inProgress',
  processId: '1',
  source: 'unifiedExecStartup',
  commandActions: [],
  aggregatedOutput: null,
  exitCode: null,
  durationMs: null,
  pluginId: null,
  scriptPath: null,
}
const write = (data) => console.log(JSON.stringify({ jsonrpc: '2.0', ...data }))
const notify = (method, params) => write({ method, params: { threadId, turnId, ...params } })
let steers = 0
require('node:readline')
  .createInterface({ input: process.stdin })
  .on('line', (line) => {
    const { method, id, params } = JSON.parse(line)
    if (id == null) return
    const reply = (result) => write({ id, result })
    switch (method) {
      case 'initialize':
        return reply({
          userAgent: 'test/' + version,
          codexHome: process.env.HOME,
          platformFamily: 'unix',
          platformOs: 'macos',
        })
      case 'account/read':
        return reply({ account: { type: 'apiKey' }, requiresOpenaiAuth: false })
      case 'skills/list':
        return reply({ data: [] })
      case 'model/list':
        return reply({
          data: [
            {
              id: model,
              model,
              displayName: model,
              description: 'Test',
              hidden: false,
              isDefault: true,
              supportedReasoningEfforts: [{ reasoningEffort: 'medium', description: 'Standard' }],
              defaultReasoningEffort: 'medium',
              inputModalities: ['text', 'image'],
              supportsPersonality: false,
              upgrade: null,
            },
          ],
          nextCursor: null,
        })
      case 'thread/start':
      case 'thread/resume':
        threadId = params?.threadId ?? randomUUID()
        return reply({
          thread: {
            id: threadId,
            sessionId: threadId,
            preview: '',
            ephemeral: false,
            historyMode: 'legacy',
            modelProvider: 'openai',
            createdAt: time,
            updatedAt: time,
            recencyAt: time,
            status: { type: 'idle' },
            cwd,
            cliVersion: version,
            source: 'vscode',
            canAcceptDirectInput: true,
            turns: [],
            extra: null,
            forkedFromId: null,
            parentThreadId: null,
            projectId: null,
            path: null,
            threadSource: null,
            agentNickname: null,
            agentRole: null,
            gitInfo: null,
            name: null,
          },
          model,
          modelProvider: 'openai',
          serviceTier: 'default',
          cwd,
          runtimeWorkspaceRoots: [cwd],
          instructionSources: [],
          approvalPolicy: 'on-request',
          approvalsReviewer: 'user',
          sandbox: { type: 'readOnly' },
          activePermissionProfile: null,
          reasoningEffort: 'medium',
          multiAgentMode: 'explicitRequestOnly',
        })
      case 'turn/start':
        threadId = params.threadId
        turnId = randomUUID()
        reply({ turn })
        notify('turn/started', { turn })
        if (JSON.stringify(params.input).includes('Exercise streaming')) {
          const item = { type: 'agentMessage', id: 'streaming', phase: 'final_answer', text: '', memoryCitation: null }
          const stream = { threadId, turnId }
          notify('item/started', { item, startedAtMs: Date.now() })
          // T3's default streaming mode releases complete Markdown paragraphs.
          for (let i = 0; i < 8; i++) {
            setTimeout(() => notify('item/agentMessage/delta', {
              ...stream, itemId: item.id, delta: 'Chunk ' + i + '.\n\n',
            }), 250 * (i + 1))
          }
          return setTimeout(() => {
            notify('item/completed', { ...stream, item: { ...item, text: 'Stream finished.' }, completedAtMs: Date.now() })
            notify('turn/completed', { ...stream, turn: {
              ...turn, status: 'completed', completedAt: Math.floor(Date.now() / 1000),
            } })
          }, 2400)
        }
        if (JSON.stringify(params.input).includes('Exercise visits')) {
          const item = { type: 'agentMessage', id: 'visit', phase: 'final_answer', text: 'Finished.', memoryCitation: null }
          notify('item/started', { item: { ...item, text: '' }, startedAtMs: Date.now() })
          notify('item/completed', { item, completedAtMs: Date.now() })
          return notify('turn/completed', {
            turn: { ...turn, status: 'completed', completedAt: Math.floor(Date.now() / 1000) },
          })
        }
        if (JSON.stringify(params.input).includes('Exercise deferred work')) {
          // A completed tool anchors a turn beyond T3's 150 inline item limit.
          notify('item/started', { item: command, startedAtMs: Date.now() })
          notify('item/completed', {
            item: { ...command, status: 'completed', exitCode: 0, aggregatedOutput: cwd },
            completedAtMs: Date.now(),
          })
          for (let i = 0; i <= 155; i++) {
            const item = { type: 'agentMessage', id: 'step-' + i, memoryCitation: null,
              phase: i === 155 ? 'final_answer' : 'commentary', text: i === 155 ? 'Work ready.' : i === 70 ? '![step](hidden.png)' : 'Progress ' + i }
            notify('item/started', { item: { ...item, text: '' }, startedAtMs: Date.now() })
            notify('item/completed', { item, completedAtMs: Date.now() })
          }
          return notify('turn/completed', {
            turn: { ...turn, status: 'completed', completedAt: Math.floor(Date.now() / 1000) },
          })
        }
        if (JSON.stringify(params.input).includes('Exercise history')) {
          // Exceed the bounded snapshot byte budget in one completed run.
          for (let i = 0; i < 6; i++) {
            const item = { type: 'agentMessage', id: 'large-' + i, phase: 'commentary',
              text: (i === 0 ? '![old](old.png)\n' : '') + String(i).repeat(210000), memoryCitation: null }
            notify('item/started', { item: { ...item, text: '' }, startedAtMs: Date.now() })
            notify('item/completed', { item, completedAtMs: Date.now() })
          }
          const item = { type: 'agentMessage', id: 'end', phase: 'final_answer', text: 'History ready. ![recent](recent.png)', memoryCitation: null }
          notify('item/started', { item: { ...item, text: '' }, startedAtMs: Date.now() })
          notify('item/completed', { item, completedAtMs: Date.now() })
          return notify('turn/completed', {
            turn: { ...turn, status: 'completed', completedAt: Math.floor(Date.now() / 1000) },
          })
        }
        return notify('item/started', { item: command, startedAtMs: Date.now() })
      case 'turn/interrupt':
        reply({})
        return notify('turn/completed', {
          turn: { ...turn, status: 'interrupted', completedAt: Math.floor(Date.now() / 1000) },
        })
      case 'turn/steer':
        reply({ turnId })
        if (++steers === 2) {
          notify('item/completed', {
            item: { ...command, status: 'completed', exitCode: 0, aggregatedOutput: cwd },
            completedAtMs: Date.now(),
          })
          const answer = {
            type: 'agentMessage',
            id: 'result',
            phase: 'final_answer',
            text: 'Both steers arrived.',
            memoryCitation: null,
          }
          notify('item/started', { item: { ...answer, text: '' }, startedAtMs: Date.now() })
          notify('item/completed', { item: answer, completedAtMs: Date.now() })
          notify('turn/completed', {
            turn: { ...turn, status: 'completed', completedAt: Math.floor(Date.now() / 1000) },
          })
        }
        return
      default:
        reply({})
    }
  })
