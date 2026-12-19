import { htmlRenderFrameHeight, HTML_RENDER_COLUMN_WIDTH } from '@t3tools/shared/htmlRender'
import { resolveNewThreadEnvMode, resolveProjectSettings } from '@t3tools/shared/projectSettings'
import { pendingThreadCreationShell } from '../t3/packages/client-runtime/src/state/threadOutbox.ts'
import { resolveNewThreadModelSelection } from '@t3tools/shared/usageLimits'
import { resolveProvidersForCwd } from '../t3/packages/client-runtime/src/providerSkills.ts'
import { resolveNewThreadModelSelectionOverride } from '../t3/apps/web/src/lib/chatThreadActions.ts'
import { sortModelsForProviderInstance } from '../t3/apps/web/src/modelOrdering.ts'
import { providerInstanceEntriesFor, resolveProjectDefaultProviderModelSelection } from '../t3/apps/web/src/providerInstances.ts'
import { rowActions, snoozeChoices } from './sidebar.ts'
import { sameData } from '../t3/packages/client-runtime/src/state/sameData.ts'
import { approvalTextParts } from '../t3/packages/client-runtime/src/state/threadRequests.ts'
import { commandDisplayText, commandProgramName } from '../t3/packages/client-runtime/src/work-log/commandLabel.ts'
import type * as presentation from './presentation.ts'
import { RuntimeMode, isRuntimeModeAbove } from '@t3tools/contracts'
import { deriveLatestContextWindowSnapshot, keptProviderTurns, latestProviderTurnTokenUsage } from '../t3/packages/client-runtime/src/state/contextWindow.ts'
import type { Project } from '@t3tools/contracts'
import * as runtime from './runtime.ts'

const projectKey = runtime.projectKey
const epoch = (date: unknown) =>
  date == null ? undefined : Date.parse(String(date).replace(/^DateTime\.Utc\((.*)\)$/, '$1')) / 1000
function options(model, selections) {
  const fields = runtime.getProviderOptionDescriptors({ caps: model?.capabilities ?? {}, selections })
  const effort = fields.find(runtime.isReasoningSelect)
  return {
    effort,
    choices: effort ? runtime.selectableProviderOptionChoices(effort) : [],
    fast: fields.find((f) => f.id === 'fastMode' && f.type === 'boolean'),
  }
}
function selection(instance, settings, prior) {
  if (!instance) throw Error('Configure this provider in T3 Code first.')
  const model =
    settings?.model ?? prior?.model ?? runtime.getDefaultProviderInstanceModel([instance], instance.instanceId)
  if (!model) throw Error('No model is available for ' + instance.displayName + '. Check T3 Code settings.')
  const pick = runtime.pickModelSelection(prior, instance.instanceId, model)
  const { effort, choices, fast } = options(instance.models.find((m) => m.slug === model), pick.options)
  const values = new Map(pick.options?.map((f) => [f.id, f.value]))
  if (settings?.reasoningEffort != null) {
    if (!choices.some((o) => o.id === settings.reasoningEffort))
      throw Error('That reasoning effort is no longer available.')
    values.set(effort.id, settings.reasoningEffort)
  }
  if (fast && settings?.isFastMode != null) values.set(fast.id, settings.isFastMode)
  return runtime.createModelSelection(instance.instanceId, model, Array.from(values, ([id, value]) => ({ id, value })))
}
// Use the same accounts and model options in the picker, preview and first send.
// An explicit account must never silently switch to another one.
function defaults(project, config, entries, now, carry?, explicit?) {
  const resolved = resolveProjectSettings(config.settings, project.id, project, config.projectFiles?.[project.workspaceRoot] ?? null)
  const ready = entries.filter(e => e.isAvailable && e.permissionModes.some(
    mode => !isRuntimeModeAbove(mode, resolved.settings.defaultRuntimeMode),
  )).map(e => e.snapshot)
  const valid = pick => pick && ready.some(p => p.instanceId === pick.instanceId &&
    p.models.some(m => m.slug === pick.model)) ? pick : null
  const configured = valid(resolved.settings.defaultModelSelection)
  const carried = valid(carry)
  const preferred = resolveNewThreadModelSelectionOverride({
    projectDefaultSelection: configured, carrySelection: carried, carrySourceDraftId: null,
    destinationDraftId: project.id,
  })
  const { selection } = resolveNewThreadModelSelection({
    defaultSelection: preferred ?? resolveProjectDefaultProviderModelSelection(ready, config.settings, project.id),
    explicitSelection: !configured || explicit === preferred?.instanceId ? preferred : null,
    fallbackSelection: valid(config.settings.fallbackModelSelection),
    providers: ready, projectId: project.id, settings: config.settings, now,
  })
  return { resolved, selection, provider: ready.find(p => p.instanceId === selection?.instanceId) ?? ready[0] }
}

export function newThreadSettings(project, config, input, carry?) {
  const entries = catalog(resolveProvidersForCwd(config.providers, project.workspaceRoot), config.settings, project.id)
  const explicit = input.provider?.instanceId
  const { provider: preferred, selection: chosen, resolved } = defaults(project, config, entries, Date.now(), carry, explicit)
  const provider = explicit == null ? preferred : entries.find(e => e.isAvailable && e.snapshot.instanceId === explicit)?.snapshot
  if (!provider) throw Error('Choose an available provider for this project in T3 Code.')
  return threadStart(provider, chosen, resolved.settings, input.settings)
}

function threadStart(provider, chosen, defaults, settings?) {
  if (settings?.model && !provider.models.some(m => m.slug === settings.model))
    throw Error('That model is no longer available. Select another model.')
  const prior = chosen?.instanceId === provider.instanceId ? chosen : undefined
  return {
    provider, modelSelection: selection(provider, settings, prior),
    runtimeMode: runtimeMode(provider, settings?.permissionMode ?? defaults.defaultRuntimeMode),
  }
}

export function threadCreation(project, checkout) {
  return {
    projectId: project.id, projectCwd: project.workspaceRoot, branch: null, worktreePath: null,
    workspaceMode: checkout === 'worktree' ? 'worktree' : 'local',
  } as const
}

// Use the same shell and row projection as a submitted thread.
export function previewDraft(environmentId, project, input, { provider, modelSelection, runtimeMode }) {
  const shell = pendingThreadCreationShell({
    modelSelection, runtimeMode,
    // A template has no creation time. Keep it stable across unrelated shell events.
    environmentId, threadId: input.id, createdAt: new Date(0).toISOString(),
    creation: threadCreation(project, input.checkout),
  }, 'New Task')
  const [row] = task(shell.source, project, provider, undefined, { thread: shell, listed: false })
  return { ...row, status: 'Ready', actions: draftActions }
}

function identity(instance, fallbackID) {
  if (!instance) return { instanceId: fallbackID, driver: fallbackID, name: fallbackID }
  const { instanceId, driver } = instance
  return { instanceId, driver, name: runtime.resolveProviderInstanceDisplayName(instance) }
}
function supportedModes(instance) {
  return RuntimeMode.literals.filter(mode => instance.supportedRuntimeModes?.includes(mode) ?? true)
}
export function checkedMode(mode) {
  if (!RuntimeMode.literals.includes(mode)) throw Error('Choose a supported permission mode.')
  return mode
}
function runtimeMode(instance, preferred = 'approval-required') {
  if (!instance) throw Error('Choose a provider in T3 Code.')
  const allowed = supportedModes(instance)
  if (allowed.includes(checkedMode(preferred))) return preferred
  const lower = allowed.find(mode => !isRuntimeModeAbove(mode, preferred))
  if (!lower) throw Error('Choose a supported permission mode for this provider.')
  return lower
}
function catalog(instances, settings?, projectId = null) {
  const entries = settings ? providerInstanceEntriesFor(instances, settings, projectId)
    : runtime.deriveProviderInstanceEntries(instances)
  return entries.map(entry => {
    const p = entry.snapshot
    const unavailable = new Set(p.subProviders?.filter(sub => sub.unavailableReason).map(sub => sub.name))
    const preferences = settings?.providerModelPreferences?.[entry.instanceId]
    const models = sortModelsForProviderInstance(p.models.filter(m => !unavailable.has(m.subProvider)
      && (m.isCustom || !preferences?.hiddenModels?.includes(m.slug))), preferences)
    const permissionModes = supportedModes(p)
    const isAvailable = runtime.isProviderInstancePickerReady(entry) && !!models.length && !!permissionModes.length
    return { snapshot: { ...p, enabled: entry.enabled, models }, permissionModes, isAvailable }
  })
}

const draftActions = ['prompt', 'attachImages', 'selectModel']

function providers(instances, settings?) {
  return providerRows(catalog(instances, settings), settings)
}

function providerRows(entries, settings?) {
  return entries.map(({ snapshot: p, permissionModes, isAvailable }) => {
    const provider = identity(p)
    const models = p.models.map((m) => {
      const { choices, fast } = options(m)
      return {
        id: m.slug,
        name: m.name,
        family: m.subProvider,
        reasoningChoices: choices,
        supportsFastMode: !!fast,
        permissionModes,
      }
    })
    const model = runtime.getDefaultProviderInstanceModel([p], p.instanceId)
    return {
      provider,
      isAvailable,
      models,
      error: isAvailable ? undefined : p.unavailableReason || p.message || 'Set up ' + provider.name + ' in T3 Code.',
      // One template per provider keeps opening a composer synchronous even
      // when the project-specific preview is still crossing the native bridge.
      draftTemplate: {
        id: '', title: 'New Task', status: 'Ready', listed: false, provider, model,
        permissionMode: settings?.defaultRuntimeMode ?? permissionModes[0],
        projectName: '', path: '', directory: '', updatedAt: 0, hasUnreadResult: false,
        section: 'active', runningSubagentCount: 0, interactions: [], pullRequests: [], actions: isAvailable ? draftActions : [],
      },
      deletionMessage: 'Delete this thread from T3 Code?',
    }
  })
}
// The composer depends on where threads exist, not their messages, activity or order.
function composerInputs(config, projects, threads, now) {
  const { settings, providers, newProjectsRoot } = config
  const used = Object.create(null), worktrees = Object.create(null)
  for (const thread of threads) {
    used[thread.projectId] = true
    if (thread.worktreePath) worktrees[thread.worktreePath] = thread.projectId
  }
  // Both the preferred and fallback account can regain quota while the shell is idle.
  let reset = Infinity
  for (const provider of providers) {
    for (const window of provider.usageLimits?.windows ?? []) {
      if (!window.resetsAt) continue
      const at = Date.parse(window.resetsAt)
      if (at > now) reset = Math.min(reset, at)
    }
  }
  return { settings, providers, newProjectsRoot, projectFiles: Object.fromEntries(config.projectFiles ?? []), projects: [...projects.values()], used, worktrees, reset }
}

// Most checkouts use the machine catalog. Send only entries that differ.
function composerSnapshot(config, environmentId, now) {
  const { settings, projects, used, worktrees } = config
  const machine = catalog(config.providers, settings)
  const providerOverrides = Object.create(null)
  function forFolder(cwd, projectId) {
    const instances = resolveProvidersForCwd(config.providers, cwd)
    if (instances === config.providers && !settings.projectSettingsOverrides[projectId]?.providerInstances) return machine
    const local = catalog(instances, settings, projectId)
    const scoped = new Set(instances.filter((p, index) => p !== config.providers[index]).map(p => p.instanceId))
    const changed = local.filter((entry, index) => entry.isAvailable !== machine[index].isAvailable ||
      scoped.has(entry.snapshot.instanceId))
    if (changed.length) providerOverrides[cwd] = providerRows(changed, settings)
    return local
  }
  const workspaces = projects.map(p => {
    const { resolved, provider, selection } = defaults(p, config, forFolder(p.workspaceRoot, p.id), now)
    const mode = resolveNewThreadEnvMode({
      projectSettings: resolved, workspaceRoot: p.workspaceRoot,
      newProjectsRoot: config.newProjectsRoot, projectHasThreads: !!used[p.id],
    })
    const defaultCheckout = mode === 'worktree' ? 'worktree' : 'current'
    const defaultDraft = provider && previewDraft(environmentId, p, { id: '', checkout: defaultCheckout },
      threadStart(provider, selection, resolved.settings))
    return { ...project(p), defaultDraft, defaultCheckout }
  })
  for (const [cwd, projectId] of Object.entries(worktrees)) forFolder(cwd, projectId)
  return { workspaces, providers: providerRows(machine, settings), providerOverrides, defaultPermissionMode: settings.defaultRuntimeMode }
}

// A single WebKit session owns one catalog. Only a changed catalog requires a
// full snapshot. Task updates still carry paging and snooze controls atomically.
export function createSidebarOutput(environmentId) {
  let previousInputs, previousCatalog, previousSidebar
  return (config, projects, threads, tasks, olderSettled, now = Date.now()) => {
    const inputs = composerInputs(config, projects, threads, now)
    const minute = now - now % 60000
    const wakeAt = Math.min(inputs.reset, minute + 60000)
    const sidebar = {
      tasks, olderSettled, snoozePresets: snoozeChoices(config.settings, new Date(minute)),
      hostName: config.environment?.label,
    }
    if (!sameData(inputs, previousInputs)) {
      const next = composerSnapshot(inputs, environmentId, now)
      previousInputs = inputs
      if (!sameData(next, previousCatalog)) {
        previousCatalog = next
        previousSidebar = sidebar
        return { wakeAt, event: { snapshot: { ...next, ...sidebar } } }
      }
    }
    if (sameData(sidebar, previousSidebar)) return { wakeAt, event: undefined }
    previousSidebar = sidebar
    return { wakeAt, event: { sidebar } }
  }
}
// Same fallback as T3's ComposerPendingApprovalActions. An explicit option
// list, including an empty one, always takes precedence over these defaults.
const defaultApprovals = [
  { decision: 'cancel', label: 'Cancel' },
  { decision: 'decline', label: 'Decline' },
  { decision: 'acceptForSession', label: 'Always allow this session' },
  { decision: 'accept', label: 'Approve' },
]
function approvalText(value: string) {
  const { parts, tail, hiddenLength } = approvalTextParts(value)
  const visible = rows => rows.map(p => p.named ? '[' + p.text + ']' : p.text).join('')
  return visible(parts) + (hiddenLength ? '\n… ' + hiddenLength + ' characters hidden …\n' : '') + visible(tail)
}
function pending(projection, requests?) {
  if (!projection) return []
  const { approvals, userInputs } = requests ?? runtime.derivePendingThreadRequests(projection)
  return [...approvals, ...userInputs].map(item => {
    const questions = item.questions ?? []
    const options = item.questions ? [] : (item.options ?? defaultApprovals)
    return {
      id: item.requestId,
      taskID: item.taskID ?? projection.thread.id,
      title: item.questions ? 'Question' : approvalText(item.detail || 'Approve ' + item.requestKind + '?'),
      detail: [
        item.reason, item.appName,
        item.pushHooks?.commands?.map(hook => hook.command).join('\n'),
        item.pushHooks?.files?.join('\n'),
      ].filter(Boolean).map(approvalText).join('\n'),
      questions, options, dismissible: item.dismissible,
      supportsResponse: item.responseCapability !== 'not_resumable' && !!(questions.length || options.length),
    }
  })
}

export function response(projection, { interactionID: requestId, decision }) {
  const item = pending(projection).find(i => i.id === requestId)
  if (!item?.supportsResponse) throw Error('This request is no longer available.')
  if (decision.approval) {
    const value = decision.approval.decision
    if (item.options.some(o => o.decision === value))
      return ['respondToApproval', { requestId, decision: value }] as const
  } else if (decision.dismiss && item.dismissible) {
    return ['dismissUserInput', { requestId }] as const
  } else if (decision.answers && item.questions.length) {
    const drafts = runtime.seedUserInputDraftAnswers(item.questions, decision.answers.values)
    const answers = runtime.buildPendingUserInputAnswers(item.questions, drafts)
    if (!answers) throw Error('Please complete the required answers.')
    return ['respondToUserInput', { requestId, answers }] as const
  }
  throw Error('This option is no longer available.')
}
function project(p: Project) {
  return {
    id: projectKey(p.id),
    name: p.title,
    faviconPath: p.projectIcon ? undefined : p.faviconPath ?? undefined,
    folders: [p.workspaceRoot, ...(p.trackedFolders ?? []).map((f) => f.path)],
  }
}
function queue(projection, workflow?, pending?) {
  if (!projection) return []
  workflow ??= runtime.deriveThreadQueueWorkflowState(projection)
  if (!workflow.queuedRuns.length) return []
  const editBlocked = runtime.queuedRunEditBlockedReason({
    openQuestionCount: (pending ?? runtime.derivePendingThreadRequests(projection)).userInputs.length,
  })
  return workflow.queuedRuns.map((entry) => {
    const { messageId, message, run, text, attachments } = entry
    const mayPromote =
      workflow.canPromoteToSteer &&
      !entry.stopBlocksPromotion &&
      (!entry.startsOwnTurn || workflow.promoteSkipsCompaction)
    return {
      id: projectKey(messageId),
      runID: run.id,
      messageID: messageId,
      text,
      editBlocked,
      imageCount: attachments.filter((a) => a.type === 'image').length,
      isFromAgent: !!message?.senderThreadId || !!entry.context?.guest,
      canSendNow: workflow.canSendNow || mayPromote,
      targetRunID: workflow.canSendNow ? undefined : workflow.activeRun?.id,
    }
  })
}
// T3 owns PR discovery, refresh and watches.
function pullRequests(links = []) {
  return links.flatMap(({ host, url, number, repository, snapshot, watch }) => {
    if (host !== 'github.com' || !snapshot) return []
    return [{
      url, number, repository,
      title: snapshot.title,
      branch: snapshot.headBranch,
      base: snapshot.baseBranch,
      state: snapshot.isDraft && snapshot.state === 'open' ? 'draft' : snapshot.state,
      checks: snapshot.checksState,
      review: snapshot.reviewDecision ?? undefined,
      isWatched: !!watch,
    }]
  })
}
export function contextWindow(projection) {
  if (!projection) return
  const active = projection.providerThreads.find(t => t.id === projection.thread.activeProviderThreadId)
  const live = latestProviderTurnTokenUsage(keptProviderTurns(projection), projection, active)
  return deriveLatestContextWindowSnapshot(projection.visibleTurnItems, live, active)
}
function task(t, p, instance, projection, row?, requests?): (typeof presentation.task.Type)[] {
  if (!p || t.deletedAt || t.archivedAt || t.lineage.workflowStep) return []
  const provider = identity(instance, t.providerInstanceId)
  const shell = row?.thread ?? runtime.presentThreadShell('local', t)
  const { effort, fast } = options(instance?.models.find((m) => m.slug === t.modelSelection.model), t.modelSelection.options)
  const reported = projection && runtime.deriveReportedModelSelection(projection)
  const value = (field) => runtime.getProviderOptionCurrentValue(field, t.modelSelection, reported)
  const usage = contextWindow(projection)
  const folder = t.worktreePath ?? p.workspaceRoot
  // Map T3's list presentation to the smaller set of native status labels.
  const state = runtime.resolveThreadListRowStatus(shell)
  const status = {
    approval: 'Needs input', input: 'Needs input', request: 'Needs input',
    working: 'Processing', preparing: 'Processing', waiting: 'Processing',
    connecting: 'Processing', reconnecting: 'Processing', offline: 'Offline',
    failed: 'Failed', limited: 'Failed',
  }[state] ?? { completed: 'Done', cancelled: 'Stopped', interrupted: 'Stopped' }[shell.latestRun?.status] ?? 'Ready'
  const updatedAt = epoch(t.updatedAt)
  return [
    {
      id: t.id,
      title: shell.title,
      provider,
      status,
      workspaceID: projectKey(p.id),
      projectName: p.title,
      path: folder,
      directory: folder,
      updatedAt,
      contextUsage: usage?.maxTokens ? { usedTokens: usage.usedTokens, maxTokens: usage.maxTokens } : undefined,
      model: t.modelSelection.model,
      reasoningEffort: value(effort),
      isFastMode: fast ? (value(fast) ?? false) : undefined,
      permissionMode: t.runtimeMode,
      followUp: projection && runtime.followUpChoice(projection),
      interactions: pending(projection, requests),
      runningSubagentCount: shell.runningSubagentCount,
      pullRequests: pullRequests(t.pullRequests),
      lineage: t.lineage.parentThreadId ? t.lineage : undefined,
      listed: row?.listed ?? true,
      section: row?.settled ? 'settled' : row?.snoozed ? 'snoozed' : 'active',
      snoozedUntil: row?.snoozed === false ? undefined : epoch(t.snoozedUntil),
      actions: [...(row?.reorderable ? ['reorder'] : []), ...rowActions(shell, row?.settled ?? !!t.settledAt, row?.snoozed ?? !!t.snoozedUntil, t.lineage.relationshipToParent === 'subagent')],
      hasUnreadResult: runtime.hasUnseenCompletion(shell),
      checkout: {
        repository: runtime.fileURL(p.workspaceRoot),
        worktree: t.worktreePath ? runtime.fileURL(folder) : undefined,
      },
    },
  ]
}
// A sheet opens one T3 fold. The history controller owns paging, merging
// and caching. Read the feed again after the deferred items replace their anchors.
export async function loadSteps(foldID: string, read, loadEarlier, present = runtime.createChatFeed()) {
  const current = () => {
    const projection = read()
    if (!projection) throw Error('This conversation is no longer open.')
    const { collapsed, expand } = present(projection)
    const fold = collapsed.find(row => row.type === 'run-fold' && row.id === foldID)
    if (fold?.type !== 'run-fold') throw Error('This group of steps has changed. Reopen it in the chat.')
    return { projection, collapsed, expand, fold }
  }
  let state = current()
  if (state.fold.deferredWorkItemIds?.length) {
    await Promise.all(state.fold.deferredWorkItemIds.map(id => loadEarlier(id)))
    state = current()
    if (state.fold.deferredWorkItemIds?.length) throw Error('These steps are still loading. Try again.')
  }
  const visible = new Set(state.collapsed.map(row => row.id))
  const steps = state.expand(new Set([state.fold.runId])).filter(row => !visible.has(row.id))
  return renderRows(state.projection, steps).flatMap(message => message.blocks)
}

function transcript(projection, present = runtime.createChatFeed(), onStreaming?) {
  const { collapsed, replies } = present(projection)
  return renderRows(projection, collapsed, onStreaming, replies)
}

// T3's live label already names the program. Only add the rest of the
// visible command line, never the output or the body of a multi-line script.
function liveTool(name: string, item) {
  if (item?.type !== 'command_execution') return { name }
  const command = { name, isCommand: true }
  if (!item.input) return command
  const program = commandProgramName(item.input)
  const line = commandDisplayText(item.input).trim().split(/[\r\n]/, 1)[0]
  if (!program || !name.endsWith(program) || !line.startsWith(program)) return command
  const argument = line.slice(program.length).trim()
  return argument ? { ...command, argument: argument.length > 200 ? argument.slice(0, 200) + '…' : argument } : command
}

function renderRows(projection, entries, onStreaming?, replies?) {
  // Index once per update so checking every historical reply stays linear.
  const sessions = new Map(projection.providerSessions.map((s) => [s.id, s.capabilities]))
  const support = new Map(projection.providerThreads.map((t) => [t.id, sessions.get(t.providerSessionId)]))
  const messages = []
  let activity
  for (const [index, row] of entries.entries()) {
    const id = row.id
    if (row.type === 'html-render') {
      const { attachmentId, title } = row.render
      messages.push(assistant(id, [], { html: {
        attachmentId, title, height: htmlRenderFrameHeight(row.render, HTML_RENDER_COLUMN_WIDTH),
        compactHeight: htmlRenderFrameHeight(row.render, 375),
      } }))
      continue
    }
    if (row.type === 'run-fold') {
      messages.push(assistant(id, [], row.workingSince
        ? { workingSince: epoch(row.workingSince) }
        : { folded: true, label: row.label }))
      continue
    }
    if (row.type === 'thinking') {
      const label = row.providerStartingLabel ?? row.label
      if (label) activity = { name: label }
      continue
    }
    if (row.type === 'message') {
      const m = row.message
      const { text, attribution } = runtime.resolveUserMessagePresentation(m)
      const grouped =
        m.role === 'user' &&
        runtime.resolveUserMessageGrouping(m, entries[index - 1]?.message, entries[index + 1]?.message)
          .groupedWithPrevious
      const projectedItem = m.projectedItem
      const showReplyActions = !m.streaming && replies?.get(m.runId) === m.id
      const forkRunID = showReplyActions && projectedItem && runtime.canForkProjectedAssistantItem({
        projectedItem,
        capabilities: support.get(projectedItem.item.providerThreadId),
      }) ? projectedItem.item.runId : undefined
      const block = { text: { text, id } }
      messages.push({
        ...assistant(id, [block], { streaming: m.streaming, attribution, grouped, showReplyActions, forkRunID }),
        role: m.role,
        imageCount: m.attachments.filter((a) => a.type === 'image').length,
      })
      if (m.streaming && projectedItem) onStreaming?.(projectedItem.item.id, messages.at(-1))
      continue
    }
    const blocks = []
    if (row.type === 'work-toggle') {
      const latest = { name: row.summary, summary: row.summary, isCommand: row.summaryKind === 'command' }
      if (row.shimmer) {
        const last = projection.visibleTurnItems.findLast(({ item }) =>
          item.runId === row.runId && item.ordinal === row.historyEndOrdinal)
        activity = liveTool(row.summary, last?.item)
        // The native working footer already displays this live row.
        if (messages.length) continue
      }
      blocks.push({ tools: { id, count: row.hiddenCount, latest } })
    } else if (row.type === 'activity-group') {
      for (const a of row.activities) {
        const item = a.projectedItem.item
        const name = a.groupStandIn?.label ?? a.summary
        if (a.live || a.lifecycleStatus === 'inProgress') activity = liveTool(name, item)
        if (a.toolLike) {
          if (a.live && messages.length) continue
          const latest = { name, summary: name, isCommand: item.type === 'command_execution' }
          blocks.push({ tools: { id: a.id, count: 1, latest } })
        } else {
          const text =
            item.type === 'proposed_plan'
              ? item.markdown
              : item.type === 'error'
                ? item.failure.message
                : item.type === 'system_notice'
                  ? item.message
                  : name
          if (text) blocks.push({ text: { text, id: a.id } })
        }
      }
    } else if (row.type === 'sent-message') {
      blocks.push({ text: { text: row.text, id } })
    }
    if (blocks.length) messages.push(assistant(id, blocks))
  }
  if (activity && messages.length) messages.at(-1).t3.activity = activity
  return messages
}
function assistant(id: string, blocks: unknown[], t3 = {}) {
  return { id, role: 'assistant', blocks, t3 }
}
export { runtimeMode, projectKey, selection, providers, project, task, transcript, queue }
