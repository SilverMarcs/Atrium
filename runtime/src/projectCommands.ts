// All devices observe the same T3 terminal metadata. Attach to PTY output
// only while a native console is visible. No command state is saved in Swift.
import { nextTerminalId, getTerminalLabel } from '@t3tools/shared/terminalLabels'
import { projectKey } from './runtime.ts'
import type { TerminalSummary } from '@t3tools/contracts'
import { applyTerminalMetadataStreamEvent } from '../t3/packages/client-runtime/src/state/terminalSession.ts'
import { projectScripts } from './projectScripts.ts'
import { createTerminals, exitStatus } from './terminal.ts'
import { closingTerminalIds, holdTerminalIdWhileClosing } from '../t3/apps/web/src/components/terminal/closingTerminals.ts'
import { findReusableProjectScriptTerminal } from '../t3/apps/web/src/lib/projectScriptTerminal.ts'

const running = (t?: TerminalSummary) => t?.status === 'running' || t?.status === 'starting'
// Chat terminals use the actual
// T3 pair, with a stable UUID only for the native command list.
const nativeID = (t: Pick<TerminalSummary, 'threadId' | 'terminalId'>) =>
  projectKey(JSON.stringify([t.threadId, t.terminalId]))
type Console = {
  workspaceID: string
  commandID: string
  runID: string
  pid?: number | null
  id: string
  history: string
}

export function createProjectCommands({ environmentId, getAPI, projectFor, settings, threads, writeScript, emit, uuid, configPath }) {
  let terminals: readonly TerminalSummary[] = []
  const lists = new Map<string, string>()
  const consoles = new Map<string, Console>()
  const unsaved = new Map<string, Map<string, string>>()
  const interrupted = new Map<string, number>()
  const publish = commandEvent => emit({ commandEvent })
  const targets = new Map<string, TerminalSummary>()
  function find(workspaceID, commandID) {
    const t = targets.get(commandID)
    if (t && threads().some(row => row.id === t.threadId && row.projectId === projectFor(workspaceID)?.id)) return t
  }

  function rows(workspaceID: string) {
    const project = projectFor(workspaceID)
    if (!project || project.archivedAt) return []
    const commands = new Map(projectScripts(settings(), project).map(s => [s.id, s]))
    for (const [id, title] of unsaved.get(workspaceID) ?? []) {
      if (!commands.has(id)) commands.set(id, { id, title, script: '' })
    }
    const owners = new Set(threads().filter(t => t.projectId === project.id).map(t => t.id))
    for (const [id, t] of targets) {
      if (owners.has(t.threadId))
        commands.set(id, { id, title: t.label || getTerminalLabel(t.terminalId), script: '' })
    }
    return [...commands.values()].map(({ id, title, script, primary }) => {
      const t = find(workspaceID, id)
      return {
        id, title, script: script || undefined, isDefault: !!primary,
        taskID: targets.get(id)?.threadId, directory: t?.cwd, isRunning: running(t), exitCode: t && !running(t) ? exitStatus(t) : undefined,
      }
    })
  }

  function display(view: Console, update) {
    const { workspaceID, commandID, runID } = view
    const text = (update.history ?? '').slice(-300_000)
    const lines = text ? text.split('\n').slice(-3000) : []
    // The Mac text view appends to the previously rendered prefix. Invalidate
    // that prefix whenever the bounded tail rolls over or a redraw replaces it.
    const history = lines.join('\n')
    if (!history.startsWith(view.history) || update.cleared) view.id = uuid()
    view.history = history
    if (update.error) lines.push(update.error)
    const output = {
      id: view.id, lines, usesApplicationCursorKeys: !!update.applicationCursorKeys,
      live: update.pid && update.exitCode == null ? { runID } : undefined,
    }
    publish({ commandOutput: { workspaceID, commandID, output } })
  }
  const terminal = createTerminals(getAPI, t => {
    const view = consoles.get(t.workspaceID + '/' + t.commandID)
    if (view?.runID === t.runID) display(view, t)
  }, configPath)

  function observe(view: Console) {
    const { workspaceID, commandID } = view
    const t = find(workspaceID, commandID)
    if (!t || t.status === 'starting') {
      if (!view.runID) return
      void terminal({ action: 'detach', workspaceID, commandID, runID: view.runID })
      view.runID = ''
      display(view, {})
      return
    }
    if (view.runID && (!t.pid || t.pid === view.pid)) return
    const runID = view.runID = uuid().toLowerCase()
    view.pid = t.pid
    void terminal({ action: 'resume', target: t, workspaceID, commandID, runID, pid: t.pid })
      .catch(error => { if (view.runID === runID) display(view, { error: error.message }) })
  }

  function sync() {
    for (const [workspaceID, previous] of lists) {
      const commands = rows(workspaceID)
      const next = JSON.stringify(commands)
      if (previous === next) continue
      lists.set(workspaceID, next)
      publish({ commands: { workspaceID, commands } })
    }
    for (const view of consoles.values()) observe(view)
  }

  let watching = false
  function watch() {
    if (watching) return
    watching = true
    getAPI().watch('subscribeTerminalMetadata', {}, event => {
      terminals = applyTerminalMetadataStreamEvent(terminals, event)
      targets.clear()
      for (const t of terminals) {
        targets.set(nativeID(t), t)
      }
      sync()
    }, error => {
      watching = false
      console.error('Terminal metadata:', error.message)
    })
  }

  async function handle(request, key) {
    if (request.terminal) {
      const { workspaceID, commandID, runID, ...input } = request.terminal
      if (input.action !== 'clear' && input.action !== 'input') throw Error('Unknown terminal operation.')
      await terminal({ ...input, workspaceID: workspaceID.toLowerCase(),
        commandID: commandID.toLowerCase(), runID: runID.toLowerCase() })
      return
    }
    watch()
    const topic = (request.subscribe ?? request.unsubscribe)?._0
    const input = topic?.commands ?? topic?.commandOutput ?? request.command ?? request.workspace
    const workspaceID = (input.workspaceID ?? input.id).toLowerCase()
    let commandID = input.commandID?.toLowerCase()
    const id = workspaceID + '/' + commandID
    if (topic?.commands) {
      if (request.subscribe) lists.set(workspaceID, '')
      else lists.delete(workspaceID)
      return sync()
    }
    if (topic?.commandOutput) {
      const old = consoles.get(id)
      if (old?.runID) void terminal({ action: 'detach', workspaceID, commandID, runID: old.runID })
      consoles.delete(id)
      if (request.subscribe) {
        const view = { workspaceID, commandID, runID: '', id: uuid(), history: '' }
        consoles.set(id, view)
        display(view, {})
        observe(view)
      }
      return
    }

    const project = projectFor(workspaceID)
    if (!project || project.archivedAt) throw Error('Project no longer available.')
    const action = input.action
    const change = fields => writeScript({ workspaceID, ...fields }, key)
    const drafts = unsaved.get(workspaceID) ?? new Map()
    unsaved.set(workspaceID, drafts)
    if (action.addCommand?.script?.trim()) return change({ create: action.addCommand })
    const open = action.newTerminal ?? action.run
    if (open) {
      const thread = threads().find(t => t.id === open.taskID && t.projectId === project.id)
      if (!thread) throw Error('Choose an active chat in this project to run a command.')
      const saved = action.run && projectScripts(settings(), project).find(s => s.id === commandID)
      if (action.run && !saved) throw Error('This command is no longer available.')
      const sessions = terminals.filter(t => t.threadId === thread.id)
      const ids = sessions.map(t => t.terminalId)
      const closing = closingTerminalIds({ environmentId, threadId: thread.id })
      const active = targets.get(open.activeCommandID?.toLowerCase())
      const reuse = saved && !saved.stopOnSettle ? findReusableProjectScriptTerminal({
        drawerTerminalIds: ids,
        activeTerminalId: active?.threadId === thread.id ? active.terminalId : '',
        runningTerminalIds: sessions.filter(t => t.hasRunningSubprocess || t.status === 'starting').map(t => t.terminalId),
        panelTerminalIds: new Set(), closingTerminalIds: closing,
      }) : null
      const target = { threadId: thread.id, terminalId: reuse ?? nextTerminalId([...ids, ...closing], uuid()) }
      commandID = nativeID(target)
      await terminal({ action: 'launch', workspaceID, commandID, target,
        worktreePath: thread.worktreePath ?? null, projectRoot: project.workspaceRoot,
        saved, reuse: reuse !== null, script: action.newTerminal?.script })
      return { command: { id: commandID } }
    }
    if (request.workspace) {
      if (!action.addCommand) throw Error('Choose a chat to open a terminal.')
      commandID = uuid().toLowerCase()
      drafts.set(commandID, action.addCommand?.title || 'Terminal')
      sync()
      return { command: { id: commandID } }
    }
    const command = rows(workspaceID).find(c => c.id === commandID)
    if (!command) throw Error('This command is no longer available.')
    if (action.move) {
      if (command.script) await change({ move: { id: commandID, index: action.move.toIndex } })
      return
    }
    if (action.update) {
      const draft = { id: commandID, ...action.update }
      if (draft.script?.trim()) {
        await change(command.script ? { edit: draft } : { promote: draft })
        drafts.delete(commandID)
      } else {
        if (command.script) await change({ remove: commandID })
        drafts.set(commandID, draft.title)
      }
      return sync()
    }
    const t = find(workspaceID, commandID)
    const target = { threadId: t?.threadId, terminalId: t?.terminalId }
    if (action.stop) {
      if (!t?.pid || !running(t)) return
      if (interrupted.get(id) !== t.pid) {
        await getAPI().command('writeTerminal', { ...target, expectedPid: t.pid, data: '\x03' })
        interrupted.set(id, t.pid)
        return
      }
    } else if (action.remove) {
      if (command.script) await change({ remove: commandID })
      drafts.delete(commandID)
    } else if (action.clear && running(t)) {
      await getAPI().command('clearTerminal', target)
      return
    } else if (!action.clear) throw Error('Unknown command action.')
    if (t) await holdTerminalIdWhileClosing({ environmentId, threadId: t.threadId }, t.terminalId,
      () => getAPI().command('closeTerminal', { ...target, deleteHistory: true }))
    interrupted.delete(id)
    sync()
  }

  return { sync, handle }
}
