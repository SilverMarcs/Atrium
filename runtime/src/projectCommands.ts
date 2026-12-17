// All devices observe the same T3 terminal metadata. Attach to PTY output
// only while a native console is visible. No command state is saved in Swift.
import type { TerminalSummary } from '@t3tools/contracts'
import { applyTerminalMetadataStreamEvent } from '../t3/packages/client-runtime/src/state/terminalSession.ts'
import { projectScripts } from './projectScripts.ts'
import { createTerminals, exitStatus } from './terminal.ts'
import { resolveRoot } from './workspace.ts'

const validID = /^[a-f\d]{8}-(?:[a-f\d]{4}-){3}[a-f\d]{12}$/
const running = (t?: TerminalSummary) => t?.status === 'running' || t?.status === 'starting'
const scope = (workspaceID: string) => 'diffs-project-' + workspaceID

type Console = {
  workspaceID: string
  commandID: string
  runID: string
  pid?: number | null
  id: string
  history: string
}

export function createProjectCommands({ getAPI, projectFor, settings, threads, writeScript, emit, uuid, configPath }) {
  let terminals: readonly TerminalSummary[] = []
  const lists = new Map<string, string>()
  const consoles = new Map<string, Console>()
  const unsaved = new Map<string, Map<string, string>>()
  const interrupted = new Map<string, number>()
  const publish = commandEvent => emit({ commandEvent })
  const find = (workspaceID, commandID) =>
    terminals.find(t => t.threadId === scope(workspaceID) && t.terminalId === commandID)

  function rows(workspaceID: string) {
    const project = projectFor(workspaceID)
    if (!project || project.archivedAt) return []
    const commands = new Map(projectScripts(settings(), project).map(s => [s.id, s]))
    for (const [id, title] of unsaved.get(workspaceID) ?? []) {
      if (!commands.has(id)) commands.set(id, { id, title, script: '' })
    }
    for (const { threadId, terminalId: id } of terminals) {
      if (threadId === scope(workspaceID) && validID.test(id) && !commands.has(id))
        commands.set(id, { id, title: 'Terminal', script: '' })
    }
    return [...commands.values()].map(({ id, title, script, primary }) => {
      const t = find(workspaceID, id)
      return {
        id, title, script: script || undefined, isDefault: !!primary,
        directory: t?.cwd, isRunning: running(t), exitCode: t && !running(t) ? exitStatus(t) : undefined,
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
    void terminal({ action: 'resume', workspaceID, commandID, runID, pid: t.pid })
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
    const commands = rows(workspaceID)
    if (action.addCommand?.script?.trim()) return change({ create: action.addCommand })
    if (request.workspace) {
      const idle = action.addCommand ? undefined : commands.find(c => !c.script && !c.isRunning)
      commandID = idle?.id ?? uuid().toLowerCase()
      drafts.set(commandID, action.addCommand?.title || idle?.title || 'Terminal')
      sync()
      if (!action.runInTerminal) return { command: { id: commandID } }
    }
    const command = commands.find(c => c.id === commandID)
    const run = action.run ?? action.runInTerminal
    if (run) {
      const script = run.script ?? command?.script
      if (!script?.trim()) throw Error('Enter a command to run.')
      await resolveRoot(getAPI(), project, run.directory, false, threads())
      await terminal({ action: 'launch', workspaceID, commandID, directory: run.directory,
        projectRoot: project.workspaceRoot, script })
      return request.workspace ? { command: { id: commandID } } : undefined
    }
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
    const target = { threadId: scope(workspaceID), terminalId: commandID }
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
    if (t) await getAPI().command('closeTerminal', { ...target, deleteHistory: true })
    interrupted.delete(id)
    sync()
  }

  return { sync, handle }
}
