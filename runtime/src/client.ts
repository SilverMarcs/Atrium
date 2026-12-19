import { T3_PROJECT_FILE_NAME } from '@t3tools/contracts'
import { parseT3ProjectFile } from '@t3tools/shared/t3ProjectFile'
import { resolveProjectSettings } from '@t3tools/shared/projectSettings'
import { htmlRenderFileName } from '@t3tools/shared/htmlRender'
import { earlierMedia } from './attachments.ts'
import { conversations } from './conversations.ts'
export { createTimeline } from './conversations.ts'
import { buildTemporaryWorktreeBranchName } from '@t3tools/shared/git'
import { buildProjectThreadStartTurnInput } from '../t3/apps/mobile/src/lib/projectThreadStartTurn.ts'
import { resolveQueuedThreadSettings } from '../t3/apps/mobile/src/state/thread-outbox-model.ts'
import { findProjectByPath, inferProjectTitleFromPath, resolveProjectPathForDispatch } from '../t3/packages/client-runtime/src/state/projects.ts'
import { appendTrackedFolders } from '../t3/packages/client-runtime/src/state/projectTrackedFolders.ts'
import { projectFaviconResource } from '../t3/packages/client-runtime/src/state/assets.ts'
import { resolveTrackedFolderInput } from '../t3/apps/web/src/components/settings/trackedFolders.logic.ts'
import { moveTasks, sidebar, searchRows, snoozeWake } from './sidebar.ts'
export { sidebar, searchRows, snoozeChoices, snoozeWake } from './sidebar.ts'
// All Apple clients run this entry point in WebKit.
// Only the transport, media loader and host-only services vary by environment.
import { deriveThreadTitleSeed } from '../t3/packages/client-runtime/src/operations/threadTitle.ts'
import * as runtime from './runtime.ts'
import { decode } from './http.ts'
import * as map from './mapping.ts'
import { resolveProvidersForCwd } from '../t3/packages/client-runtime/src/providerSkills.ts'
import { createProjectCommands } from './projectCommands.ts'
import { createScriptWriter } from './projectScripts.ts'
import { createGitFeeds, workspaceRequest, worktreeBootstrap } from './workspace.ts'
export * from './runtime.ts'
export { threadShells } from './sidebarSource.ts'
export { map as mapping, workspaceRequest, createGitFeeds, worktreeBootstrap }

export { threadNotifications } from './notifications.ts'

const reason = (error) => (error?.message || String(error)).slice(0, 650)

export function start(connection, platform) {
  const { emit, fatal, uuid, creationSource } = platform
  let api, config, shell, olderSettled
  let chats: ReturnType<typeof conversations>
  const lookup = (id) => shell.threads.find((t) => t.id === id)
  const projectFor = (id) => shell.projects.find((p) => map.projectKey(p.id) === id.toLowerCase())
  const writeScript = createScriptWriter(() => api, projectFor, waitFor, () => config.settings, () => shell.projects)
  const commands = createProjectCommands({
    environmentId: connection.environmentId,
    getAPI: () => api, projectFor, settings: () => config.settings, threads: () => shell.threads,
    writeScript, emit, uuid, configPath: () => config.keybindingsConfigPath,
  })
  const feeds = createGitFeeds(() => api, projectFor, emit, () => shell.threads)
  const instance = (id, cwd?) => resolveProvidersForCwd(config.providers, cwd).find(p => p.instanceId === id)
  const threadProvider = t => instance(t.providerInstanceId, t.worktreePath ?? projects.get(t.projectId)?.workspaceRoot)
  // A draft opens immediately. Refresh only its project, keeping the last
  // successful read across a transient failure as T3 does.
  const projectFiles = new Map()
  const sidebarOutput = map.createSidebarOutput(connection.environmentId)
  let wake, rows = [], projects = new Map()
  platform.signal?.addEventListener('abort', () => clearTimeout(wake), { once: true })
  function publish() {
    if (!shell || !config) return
    projects = new Map(shell.projects.filter(p => !p.archivedAt && p.workspaceRoot).map(p => [p.id, p]))
    const list = sidebar(api.presentedThreads())
    rows = list.rows
    const tasks = rows.flatMap(row => {
      const t = row.thread.source
      const detail = chats.read(t.id)
      return map.task(t, projects.get(t.projectId), threadProvider(t), detail?.projection, row, detail?.requests)
    })
    const { event, wakeAt } = sidebarOutput({ ...config, projectFiles }, projects, shell.threads, tasks, olderSettled)
    clearTimeout(wake)
    const nextWake = list.nextWake ? Math.min(wakeAt, Date.parse(list.nextWake)) : wakeAt
    wake = setTimeout(publish, Math.max(100, nextWake - Date.now()))
    wake.unref?.()
    if (event) emit({ ...event, version: connection.version, origin: connection.origin, environmentId: connection.environmentId })
  }
  const confirmations = new Set()
  function waitFor(predicate) {
    if (predicate()) return Promise.resolve()
    return new Promise((resolve, reject) => {
      const confirm = () => {
        if (!predicate()) return
        confirmations.delete(confirm)
        clearTimeout(timer)
        resolve()
      }
      const timer = setTimeout(() => {
        confirmations.delete(confirm)
        reject(Error('T3 Code did not confirm the change. Refresh to check its state.'))
      }, 5000)
      confirmations.add(confirm)
    })
  }
  async function image(attachment) {
    if (!attachment) throw Error('This image is no longer available.')
    const { relativeUrl } = await api.call('assets.createUrl', {
      resource: { _tag: 'attachment', attachmentId: attachment.id },
    })
    return platform.attachment(relativeUrl)
  }
  async function action(id, action, key) {
    const thread = lookup(id)
    if (!thread) throw Error('This thread is no longer available.')
    const [kind, arg] = Object.entries(action)[0]
    const send = (command, fields) => api.command(command, { threadId: id, commandId: key, ...fields })
    switch (kind) {
      case 'settle':
        await send('settle')
        break
      case 'restore':
        await send('unsettle', { reason: 'user' })
        break
      case 'snooze':
        await send('snooze', { snoozedUntil: arg.until == null ? snoozeWake(config.settings, arg.preset) : new Date(arg.until * 1000).toISOString() })
        break
      case 'unsnooze':
        await send('unsnooze', { reason: 'user' })
        break
      case 'markRead':
        await send('visit', { visitedAt: new Date().toISOString() })
        break
      case 'markUnread':
        await send('markUnread')
        break
      case 'rename':
        await send('updateMetadata', { title: arg.title })
        break
      case 'delete':
        await send('delete')
        break
      case 'setPermissionMode':
        await send('setRuntimeMode', { runtimeMode: map.checkedMode(arg._0) })
        break
      case 'setFastMode':
      case 'selectModel': {
        const settings =
          kind === 'selectModel'
            ? { model: arg.id, reasoningEffort: arg.reasoningEffort }
            : { isFastMode: arg._0 }
        const modelSelection = map.selection(
          threadProvider(thread),
          settings,
          thread.modelSelection,
        )
        await send('updateMetadata', { modelSelection })
        break
      }
      case 'sendQueued':
      case 'editQueued':
      case 'cancelQueued': {
        const detail = await chats.current(id)
        const p = detail.projection
        const queue = map.queue(p, detail?.queue, detail?.pending)
        const entry = queue.find((q) => q.runID === arg.runID)
        if (!entry || entry.isFromAgent) throw Error('That prompt is no longer in your queue.')
        const { runID: runId, targetRunID: targetRunId, messageID: messageId } = entry
        if (kind === 'sendQueued') {
          if (!entry.canSendNow) throw Error('This turn cannot take a queued message right now.')
          if (targetRunId) await send('promoteQueuedRun', { queuedRunId: runId, targetRunId })
          else await send('resumeThreadQueue', { runId })
        } else if (kind === 'cancelQueued') {
          await send('cancelQueuedRun', { runId })
        } else {
          if (entry.editBlocked) throw Error(entry.editBlocked)
          const original = p.messages.find((m) => m.id === messageId)
          if (!original) throw Error('The queued message is no longer available.')
          const edit = arg.images.length
            ? {
                messageId,
                context: original.context,
                attachments: [...original.attachments, ...await api.uploadImages(arg.images, original.attachments)],
              }
            : undefined
          await send('editQueuedRun', { runId, text: arg.text, edit })
        }
        break
      }
      case 'respond': {
        const { projection: p } = await chats.current(id)
        const [command, fields] = map.response(p, arg)
        await send(command, fields)
        break
      }
      case 'startSideChat':
      case 'fork': {
        const targetThreadId = key
        const fork = { sourceThreadId: id, targetThreadId, commandId: key, creationSource }
        if (kind === 'startSideChat') await api.command('forkSideChat', fork)
        else if (arg.runID) await api.command('forkFromRun', { ...fork, runId: arg.runID })
        else {
          // The sidebar has no selected reply. Ask T3 for its latest stable point.
          await api.call('orchestration.dispatchCommand', {
            ...fork,
            type: 'thread.fork',
            createdBy: 'user',
            sourcePoint: { type: 'latest_stable' },
          })
        }
        await waitFor(() => lookup(targetThreadId))
        return { task: { id: targetThreadId } }
      }
      default:
        throw Error('This action is unavailable for a T3 thread.')
    }
  }
  // Preview events only report changes. A companion may join after the host
  // opened a tab, or miss closes while asleep. Keep events newer than the list.
  const listing = new Map<string, Map<string, number>>()
  async function listPreviews(threadId: string) {
    const changed = new Map<string, number>()
    listing.set(threadId, changed)
    try {
      const { sessions, revision } = await api.call('preview.list', { threadId })
      if (listing.get(threadId) !== changed) return
      const newer = [...changed].filter(([, rev]) => rev > revision).map(([id]) => id)
      emit({ previewList: { threadId, sessions, newer } })
    } catch (error) {
      if (!platform.signal.aborted) console.error('Preview list:', reason(error))
    } finally {
      if (listing.get(threadId) === changed) listing.delete(threadId)
    }
  }

  async function handle(request, key) {
    const [method, input] = request.stage ? [request.stage.method, request.stage.fields] : Object.entries(request)[0]
    switch (method) {
      case 'follow':
        chats.follow(input.taskID)
        void listPreviews(input.taskID)
        break
      case 'loadSteps':
        return { steps: { _0: await chats.loadSteps(input.taskID, input.foldID) } }
      case 'loadEarlier':
        await chats.loadEarlier(input.taskID)
        break
      case 'unfollow':
        listing.delete(input.taskID)
        chats.unfollow(input.taskID)
        break
      case 'viewer':
        return { page: { html: await platform.viewer(input), origin: connection.origin } }
      case 'preview.open':
      case 'device.open':
      case 'device.list':
      case 'device.detail':
      case 'device.action':
        return { page: { html: JSON.stringify(await api.call(method, input)) } }
      case 'preview.close':
      case 'device.close':
      case 'device.shutdown':
        await api.call(method, input)
        break
      case 'command':
      case 'subscribe':
      case 'unsubscribe':
      case 'terminal':
        return commands.handle(request, key)
      case 'followGit':
        return feeds.follow(input)
      case 'unfollowGit':
        return feeds.unfollow(input)
      case 'git':
      case 'previewImage':
      case 'files':
      case 'pullRequest':
        return (await workspaceRequest(api, request, shell, platform, feeds, connection.origin)) ?? { unknown: {} }
      case 'moveTasks':
        await moveTasks(api, connection.environmentId, input)
        break
      case 'moreSettled':
        api.source.moreSettled()
        break
      case 'activity':
        api.activity(input._0)
        break
      case 'search': {
        const query = input.query.trim().slice(0, runtime.THREAD_SEARCH_QUERY_MAX_LENGTH)
        const result = await api.search(query, input.hostName)
        const hits = searchRows(rows, projects, query, result.matches, input.hostName)
        if (result.failed && !hits.length) throw Error('Couldn’t search messages.')
        return { search: { _0: hits } }
      }
      case 'requireDeviceApproval':
        if (!platform.host) throw Error('Configure T3 Connect on the host Mac.')
        await api.call('server.updateSettings', { patch: { requireConnectDeviceApproval: true } })
        break
      case 'defaultPermission': {
        const mode = map.checkedMode(input)
        if (!platform.host) throw Error('Change permissions on the host Mac.')
        await api.call('server.updateSettings', { patch: { defaultRuntimeMode: mode } })
        break
      }
      case 'addWorkspace':
      case 'workspace': {
        const action = input.action
        if (action?.addCommand || action?.newTerminal)
          return commands.handle(request, key)
        if (!platform.host && !action?.rename) throw Error('Change project folders on the host Mac.')
        const current = input.id && projectFor(input.id)
        if (input.id && !current) throw Error('Project no longer available.')
        const paths = (input.paths ?? action?.setFolders?._0)?.map(folder => {
          if (!folder.startsWith('/')) throw Error('Choose an absolute project path.')
          return resolveProjectPathForDispatch(folder, null, 'darwin')
        })
        const existing = !current && paths && findProjectByPath(shell.projects, paths[0])
        if (existing) {
          const id = map.projectKey(existing.id)
          if (existing.archivedAt) {
            await api.command('updateProject', { commandId: key, projectId: existing.id, archived: false })
            await waitFor(() => projectFor(id) && !projectFor(id).archivedAt)
          }
          return { workspace: { id } }
        }
        const projectId = current?.id ?? key
        const fields = { commandId: key, projectId }
        if (action?.remove) fields.archived = true
        if (paths) {
          const [root, ...extra] = paths
          fields.workspaceRoot = root
          const folders = extra.filter(path => path !== root).map(path => {
            const known = current?.trackedFolders?.find(folder => folder.path === path)
            const folder = known ?? resolveTrackedFolderInput({
              query: path, exactEntryPath: path, listedDirectoryPath: null, platform: 'darwin',
            })
            if (!folder) throw Error('Choose a valid project folder.')
            return folder
          })
          fields.trackedFolders = appendTrackedFolders([], folders)
          if (!fields.trackedFolders) throw Error('Too many tracked folders for this project.')
          if (!current) fields.title = inferProjectTitleFromPath(root)
        }
        if (action?.rename) fields.title = action.rename._0.trim() || inferProjectTitleFromPath(current.workspaceRoot)
        await api.command(current ? 'updateProject' : 'createProject', fields)
        await waitFor(() => {
          const p = projectFor(map.projectKey(projectId))
          return action?.remove
            ? !p || !!p.archivedAt
            : p && (!fields.title || p.title === fields.title) && (!paths || p.workspaceRoot === paths[0])
        })
        if (!current) return { workspace: { id: map.projectKey(projectId) } }
        break
      }
      case 'refreshProjectDefaults': {
        const project = projectFor(input.workspaceID)
        if (!project || resolveProjectSettings(config.settings, project.id, project).settings.defaultThreadEnvMode !== null) break
        const cwd = project.workspaceRoot
        const file = await api.command('readFile', { cwd, relativePath: T3_PROJECT_FILE_NAME, allowMissing: true })
        projectFiles.set(cwd, file.exists === false || file.truncated ? null : parseT3ProjectFile(file.contents))
        publish()
        break
      }
      case 'previewDraft':
      case 'compose': {
        const project = projectFor(input.workspaceID)
        if (!project) throw Error('Choose a T3 project first.')
        const source = input.settings?.sourceThreadID
        const start = map.newThreadSettings(project, config, input, source && lookup(source)?.modelSelection)
        if (method === 'previewDraft')
          return { draft: { _0: map.previewDraft(connection.environmentId, project, input, start) } }
        const { id: messageId, text, images } = input.initial
        await api.deliver({
          threadId: key, commandId: key, messageId, text, creation: map.threadCreation(project, input.checkout),
          modelSelection: start.modelSelection, runtimeMode: start.runtimeMode, interactionMode: 'default',
        }, async (message, _, server) => {
          const turn = buildProjectThreadStartTurnInput({
            ...message, ...message.creation,
            ...resolveQueuedThreadSettings(message, message, server.providers),
            ...await worktreeBootstrap(api, project, server.settings, message.creation.workspaceMode),
            worktreeBranchName: buildTemporaryWorktreeBranchName(n => key.replaceAll('-', '').slice(0, n * 2)),
            uploadedAttachments: await api.uploadImages(images),
          })
          return { ...turn, creationSource, resendAfterSocketLoss: false }
        })
        await waitFor(() => lookup(key))
        return { task: { id: key } }
      }
      case 'prompt': {
        const { taskID: id, text, images, queue } = input
        const messageId = queue ?? key
        const result = await api.deliver({ threadId: id, commandId: key, messageId, text }, async (message, thread, server) => {
          const attachments = await api.uploadImages(images)
          // A run may have started or entered compaction during upload.
          const current = lookup(id) ?? thread
          const detail = queue || current.activeRunId ? (await chats.current(id)).projection : chats.projection(id)
          return {
            threadId: id, commandId: key, createdAt: message.createdAt, creationSource,
            message: { messageId, role: 'user', text, attachments },
            ...resolveQueuedThreadSettings(message, current, server.providers),
            dispatchMode: runtime.dispatchMode(detail, !!queue),
            titleSeed: current.latestRunId ? undefined : deriveThreadTitleSeed({ text, attachments }),
            resendAfterSocketLoss: false,
          }
        })
        chats.written(id, messageId, result?.sequence)
        break
      }
      case 'interrupt':
        await api.command('interruptTurn', { threadId: input.taskID, commandId: key })
        break
      case 'task':
        return action(input.id, input.action, key)
      case 'skills': {
        const thread = lookup(input.taskID)
        const instanceId = thread?.providerInstanceId ?? input.provider.instanceId
        const project = thread
          ? shell.projects.find((p) => p.id === thread.projectId)
          : input.workspaceID && projectFor(input.workspaceID)
        const cwd = thread?.worktreePath ?? project?.workspaceRoot
        const provider = cwd && instance(instanceId)
          ? await api.workspaceProvider(instanceId, cwd)
          : instance(instanceId)
        return { skills: { _0: runtime.skillMenu(provider, cwd, input.query) } }
      }
      case 'projectIcon': {
        const project = projectFor(input.workspaceID)
        if (!project?.faviconPath || project.projectIcon) throw Error('Project image unavailable.')
        const { relativeUrl } = await api.call('assets.createUrl', {
          resource: projectFaviconResource(project.workspaceRoot, project.faviconPath),
        })
        return { asset: { url: connection.origin + relativeUrl } }
      }
      case 'htmlRender': {
        const { relativeUrl } = await api.call('assets.createUrl', {
          resource: { _tag: 'attachment', attachmentId: input.attachmentID,
            fileName: htmlRenderFileName(input.title), mimeType: 'text/html', disposition: 'inline' },
        })
        return { asset: { url: connection.origin + relativeUrl } }
      }
      case 'media': {
        const { relativeUrl } = await api.call('assets.createUrl', {
          resource: { _tag: 'media-file', threadId: input.taskID, path: input.path },
        })
        return { asset: { url: connection.origin + relativeUrl } }
      }
      case 'voiceOptions':
        return runtime.voiceOptions({ ...connection, descriptor: config.environment }, platform.signal, platform.fetch)
      case 'dictation':
        return runtime.dictate(
          { ...connection, descriptor: config.environment },
          input.destination, input.pcm == null ? undefined : decode(input.pcm),
          platform.signal, platform.fetch,
        )
      case 'promptImage': {
        const page = await chats.current(input.taskID)
        const find = rows => rows.find(({ item }) =>
          item.type === 'user_message' && item.messageId === input.messageID)?.item
        let message = page.projection.messages.find(m => m.id === input.messageID)
          ?? find(page.projection.visibleTurnItems)
        if (!message) {
          for await (const rows of earlierMedia(api, input.taskID, page)) {
            message = find(rows)
            if (message) break
          }
        }
        return {
          image: { data: await image(message?.attachments.filter((a) => a.type === 'image')[input.index]) },
        }
      }
      default:
        throw Error('Unsupported T3 request.')
    }
  }

  runtime.connect(
    connection,
    platform,
    (client) => {
      api = client
      chats = conversations(api, platform, publish)
      api.watch(
        'subscribePreviewEvents',
        {},
        (event) => {
          listing.get(event.threadId)?.set(event.tabId, event.revision)
          if (event.snapshot) emit({ preview: event.snapshot })
          else if (event.type === 'closed')
            emit({ preview: { threadId: event.threadId, tabId: event.tabId, closed: true } })
          else if (event.type === 'failed')
            emit({
              preview: { ...event, navStatus: { _tag: 'LoadFailed', url: event.url, title: event.title } },
            })
        },
        (error) => console.error('Preview events:', reason(error)),
      )
      api.watch('subscribeDeviceState', {}, (devices) => emit({ devices }),
        (error) => console.error('Device state:', reason(error)))
      api.subscribe((snapshot, settings, older) => {
        olderSettled = older
        shell = snapshot
        config = settings
        commands.sync()
        feeds.sync()
        publish()
        for (const confirm of confirmations) confirm()
      })
      platform.ready(async ({ id, request, key }) => {
        try {
          const reply = (await handle(request, key ?? uuid())) ?? { done: {} }
          if (id) emit({ id, reply })
        } catch (error) {
          emit({ id, reply: { failed: { message: reason(error) } } })
        }
      })
    },
  ).catch(fatal)
}
