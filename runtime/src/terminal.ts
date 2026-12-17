// Each client observes the same T3 PTY under its own paired session. Only
// the Mac installs the one-shot runner and owns start/stop across viewers.
import type { TerminalAttachStreamEvent } from '@t3tools/contracts'
import { createTerminalPasteSession } from '../t3/apps/mobile/src/features/terminal/terminalPaste.ts'
import { TERMINAL_SEQUENCE_GROUND, terminalSequenceStateAfter } from '@t3tools/contracts'
import {
  appendTerminalOutputScreen,
  EMPTY_TERMINAL_OUTPUT_SCREEN,
  formatTerminalOutput,
  terminalOutputPlainText,
} from '@t3tools/shared/terminalOutput'
import { projectScriptCwd, projectScriptRuntimeEnv } from '@t3tools/shared/projectScripts'
import {
  applyTerminalAttachStreamEvent,
  INITIAL_TERMINAL_OUTPUT_CURSOR,
  nextTerminalAttachSeedState,
  readTerminalOutputUpdate,
  type TerminalOutputCursor,
} from '../t3/packages/client-runtime/src/state/terminalSession.ts'

// T3 applies session generations, sequence checks, ANSI controls and redraws.
// Only the keyboard mode and audible bell are specific to the Diffs console.
export function terminalStream() {
  let state = nextTerminalAttachSeedState()
  let cursor: TerminalOutputCursor = INITIAL_TERMINAL_OUTPUT_CURSOR
  let screen = EMPTY_TERMINAL_OUTPUT_SCREEN
  let applicationCursorKeys = false
  let bell = false
  function receive(event: TerminalAttachStreamEvent) {
    state = applyTerminalAttachStreamEvent(state, event)
    const output = readTerminalOutputUpdate(state.output, cursor)
    cursor = output.cursor
    if (event.type === 'cleared') {
      screen = EMPTY_TERMINAL_OUTPUT_SCREEN
      bell = false
    } else if (output.type !== 'none') {
      if (output.type === 'reset') {
        screen = EMPTY_TERMINAL_OUTPUT_SCREEN
        applicationCursorKeys = false
        bell = false
      }
      const text = screen.pending + output.data
      for (const m of text.matchAll(/\x1b\[\?1([hl])|\x1b(c)|\x07/g)) {
        if (m[1] || m[2]) applicationCursorKeys = m[1] === 'h'
        else if (!bell && event.type === 'output' &&
          terminalSequenceStateAfter(TERMINAL_SEQUENCE_GROUND, text, 0, m.index) === TERMINAL_SEQUENCE_GROUND) bell = true
      }
      screen = appendTerminalOutputScreen(screen, output.data)
    }
    return state.pid
  }
  function display() {
    const history = terminalOutputPlainText(formatTerminalOutput(screen).text)
    const update = { history, applicationCursorKeys, bell }
    bell = false
    return update
  }
  return { receive, display }
}

type ConsoleSession = {
  runID: string
  pid?: number | null
  input: ReturnType<typeof createTerminalPasteSession>
  cancel?: () => void
}
type Update = Partial<ReturnType<ReturnType<typeof terminalStream>['display']>> & {
  error?: string
  exitCode?: number
  cleared?: boolean
}

// Terminal environment values are limited to 8192 UTF-16 units. Keep scalars intact.
function runnerEnvironment(runner: string, script: string) {
  const env: Record<string, string> = { T3CODE_TERMINAL_SHELL: runner }
  let parts = 0
  while (script.length) {
    let end = 8192
    if (/[\uD800-\uDBFF]/.test(script.charAt(end - 1))) end--
    env['DIFFS_SCRIPT_' + parts++] = script.slice(0, end)
    script = script.slice(end)
  }
  env.DIFFS_PARTS = String(parts)
  return env
}

function exitStatus({ exitCode, exitSignal }) {
  return exitSignal ? 128 + exitSignal : (exitCode ?? -1)
}

export function createTerminals(getAPI, emit: (event: unknown) => void, installRunner?: () => Promise<string>) {
  const sessions = new Map<string, ConsoleSession>()
  const pending = new Map<string, Promise<unknown>>()
  let runner: string | undefined

  async function perform({ action, workspaceID, commandID, runID, directory, projectRoot, script, data, pid: expectedPid }) {
    const api = getAPI()
    // Project consoles outlive individual chats. T3 accepts a client-chosen
    // thread scope for terminals without a corresponding orchestration thread.
    const key = { threadId: 'diffs-project-' + workspaceID, terminalId: commandID }
    const id = workspaceID + '/' + commandID
    const current = sessions.get(id)
    if (action === 'detach') {
      if (current?.runID === runID) {
        current.cancel?.()
        sessions.delete(id)
      }
      return
    }
    if (!installRunner && (action === 'run' || action === 'close' || (action === 'resume' && !expectedPid))) {
      throw Error('Use the host to start or stop a command.')
    }
    const close = () => api.command('closeTerminal', { ...key, deleteHistory: true })
    if (action !== 'run' && action !== 'resume') {
      if (action === 'close' && !current) return close()
      if (current?.runID !== runID) throw Error('This command is no longer running.')
      if (action === 'close') return close()
      if (action === 'clear') {
        if (!current.pid) throw Error('This command is still connecting.')
        return api.command('clearTerminal', key)
      }
      if (action !== 'input') throw Error('Unknown terminal operation.')
      if (!current.pid) throw Error('This command is still connecting.')
      const expectedPid = current.pid
      return current.input.write(data, async (chunk, plainWrite) => {
        if (sessions.get(id) !== current) return false
        await api.command('writeTerminal', { ...key, data: chunk, ...(plainWrite && { plainWrite }), expectedPid })
        return true
      })
    }

    current?.cancel?.()
    sessions.delete(id)
    let pid
    if (action === 'run') {
      if (!installRunner) throw Error('The command runner is unavailable.')
      runner ??= await installRunner()
      // Clear any previous execution before opening a fresh session. A
      // resumed observation must never open a shell or execute the script.
      await close()
      const root = projectRoot ?? directory
      const location = { project: { cwd: root }, worktreePath: directory === root ? null : directory }
      const result = await api.command('openTerminal', {
        ...key,
        cwd: projectScriptCwd(location),
        env: projectScriptRuntimeEnv({ ...location, extraEnv: runnerEnvironment(runner, script) }),
        cols: 120,
        rows: 32,
      })
      pid = result.pid
    }

    const session: ConsoleSession = { runID, pid, input: createTerminalPasteSession() }
    session.input.reset(true)
    sessions.set(id, session)
    function publish(update: Update) {
      if (sessions.get(id) !== session) return
      emit({ terminal: { workspaceID, commandID, runID, pid: session.pid, ...update } })
      if (update.exitCode != null) {
        session.cancel?.()
        sessions.delete(id)
      }
    }
    const failed = (error) =>
      publish({ error: error.message || error._tag || 'Terminal connection lost.', exitCode: -1 })
    const stream = terminalStream()
    let flush: ReturnType<typeof setTimeout> | undefined
    const cancel = api.watch('terminal.observe', key, (event) => {
      session.pid = stream.receive(event)
      // A companion may receive the previous run's metadata after a restart.
      // Never attach its pending keystrokes to the replacement process.
      if (expectedPid && session.pid && session.pid !== expectedPid) {
        failed(Error('The terminal has restarted.'))
        return
      }
      if (event.type === 'activity') return
      if (event.type === 'output') {
        flush ??= setTimeout(() => {
          flush = undefined
          publish(stream.display())
        }, 32)
        return
      }
      clearTimeout(flush)
      flush = undefined
      const update: Update = stream.display()
      if (event.type === 'cleared') update.cleared = true
      if (event.snapshot) {
        const s = event.snapshot
        if (s.error) update.error = s.error
        if (s.status === 'exited' || s.status === 'error') update.exitCode = exitStatus(s)
      } else if (event.type === 'exited') update.exitCode = exitStatus(event)
      else if (event.type === 'closed') update.exitCode = -1
      else if (event.type === 'error') Object.assign(update, { error: event.message, exitCode: -1 })
      publish(update)
    }, failed)
    session.cancel = () => { session.input.reset(false); clearTimeout(flush); cancel() }
    // A cached exit snapshot can finish the session during subscribe.
    if (sessions.get(id) !== session) session.cancel()
  }

  // T3 orders keystrokes and allows Ctrl+C to interrupt a paste. Only wait
  // for prior lifecycle changes (for example a shell that is still starting).
  return (input) => {
    const id = input.workspaceID + '/' + input.commandID
    const next = (pending.get(id) ?? Promise.resolve()).then(() => perform(input))
    if (input.action === 'input') return next
    const tail = next.catch(() => {})
    pending.set(id, tail)
    return next.finally(() => {
      if (pending.get(id) === tail) pending.delete(id)
    })
  }
}
