// T3 owns saved scripts, including inherited defaults and worktree hooks.
// Swift keeps a stable UUID for each console and only edits the exposed fields.
import type { Project, ProjectScript, ServerSettings } from '@t3tools/contracts'
import { resolveProjectScripts } from '@t3tools/shared/projectScripts'
import {
  buildProjectScript, nextProjectScriptId, primaryProjectScript, projectScriptIdsInEnvironment,
} from '../t3/apps/web/src/projectScripts.ts'
import { projectKey } from './runtime.ts'

type Draft = { title: string; script: string }
type Script = Draft & { id: string; primary?: boolean }
type Change = {
  workspaceID: string
  create?: Draft
  add?: Script[]
  primary?: string
  edit?: Script
  remove?: string
  move?: { id: string; index: number }
}

// New T3 ids allow 24 base-36 digits. Encode the 124 bits outside
// the fixed UUIDv4 version digit so imported consoles keep their identity.
function scriptId(uuid: string) {
  const hex = uuid.replaceAll('-', '')
  return BigInt('0x' + hex.slice(0, 12) + hex.slice(13)).toString(36).padStart(24, '0')
}

function consoleId(id: string) {
  if (/^[a-z0-9]{24}$/.test(id)) {
    const hex = [...id].reduce((n, c) => n * 36n + BigInt(parseInt(c, 36)), 0n).toString(16).padStart(31, '0')
    if (hex.length === 31) return hex.replace(/(.{8})(.{4})(.{3})(.{4})(.{12})/, '$1-$2-4$3-$4-$5')
  }
  // A native console can be cleared and later saved again with the same UUID.
  const key = projectKey(id)
  return key.slice(0, 14) + '4' + key.slice(15)
}

export function projectScripts(settings: ServerSettings, project: Project): Script[] {
  const scripts = resolveProjectScripts(settings, project)
  const primary = primaryProjectScript(scripts)
  return scripts.map(({ id, name, command }) => ({
    id: consoleId(id), title: name, script: command, primary: primary?.id === id,
  }))
}

function newScript(id: string, draft: Draft) {
  return buildProjectScript(id, {
    name: draft.title.trim(), command: draft.script.trim(), icon: 'play', runOnWorktreeCreate: false,
    waitForSetup: false, runOnSettle: false, previewUrl: null, autoOpenPreview: false,
  })
}

function changeScripts(current: readonly ProjectScript[], change: Change) {
  const scripts = [...current]
  const find = (id: string) => scripts.findIndex((s) => consoleId(s.id) === id.toLowerCase())
  if (change.add || change.primary) {
    // Old Diffs saves and promoted consoles keep their UUID across retries.
    for (const draft of change.add ?? []) {
      if (find(draft.id) === -1) scripts.push(newScript(scriptId(draft.id), draft))
    }
    if (change.primary) {
      const index = find(change.primary)
      if (index >= 0 && primaryProjectScript(scripts) !== scripts[index]) {
        const reordered = [...scripts]
        reordered.unshift(...reordered.splice(index, 1))
        if (primaryProjectScript(reordered) === reordered[0]) return reordered
      }
    }
    return scripts.length === current.length ? null : scripts
  }
  const id = change.edit?.id ?? change.remove ?? change.move?.id
  const index = id ? find(id) : -1
  if (index < 0) throw Error('This command is no longer available.')
  const [entry] = scripts.splice(index, 1)
  if (change.edit) {
    scripts.splice(index, 0, { ...entry, name: change.edit.title.trim(), command: change.edit.script.trim() })
  } else if (change.move) {
    scripts.splice(Math.max(0, change.move.index), 0, entry)
  }
  return scripts
}

// Project mutation replaces the full script array. Serialize concurrent edits
// from Diffs windows and companions, reading the effective list on each turn.
export function createScriptWriter(getAPI, projectFor, waitFor, getSettings, getProjects) {
  let pending = Promise.resolve()
  async function write(change: Change, commandId: string) {
    const api = getAPI()
    const settings = await api.call('server.getSettings')
    const project = projectFor(change.workspaceID)
    if (!project || project.archivedAt) throw Error('Project no longer available.')
    const current = resolveProjectScripts(settings, project)
    const created = change.create && newScript(
      nextProjectScriptId(change.create.title, projectScriptIdsInEnvironment(settings, getProjects())),
      change.create,
    )
    const scripts = created ? [...current, created] : changeScripts(current, change)
    if (!scripts) return
    await api.command('updateProject', { projectId: project.id, commandId, scripts })
    await waitFor(() => {
      const updated = projectFor(change.workspaceID)
      if (!updated) return false
      const actual = resolveProjectScripts(getSettings(), updated)
      return actual.length === scripts.length && actual.every((s, i) =>
        s.id === scripts[i].id && s.name === scripts[i].name && s.command === scripts[i].command)
    })
    if (created) return { command: { id: consoleId(created.id) } }
  }
  return (change: Change, key: string) => {
    const reply = pending.then(() => write(change, key))
    pending = reply.then(() => {}, () => {})
    return reply
  }
}
