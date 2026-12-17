// T3 operations used by the native file browser and source-control views.
// Resolve paths from the same T3 project snapshot used by the sidebar.
import type {
  ProjectListEntriesResult,
  ProjectReadFileResult,
  ProjectSearchContentsResult,
  ProjectSearchEntriesResult,
  PullRequestActivity,
  PullRequestDetail,
  ReviewDiffPreviewResult,
  ReviewBranchCommitsResult,
  ReviewDiffFileStat,
  VcsStatusResult,
  VcsListRefsResult,
  WorkspaceTaskFolderResult,
} from '@t3tools/contracts'

import { allowedMergeMethods, canPerformPullRequestAction } from '../t3/apps/mobile/src/features/pull-requests/pullRequestActions.ts'
import { mergeBranchRefPages } from '../t3/packages/client-runtime/src/state/vcsRef.ts'
import { buildMenuItems } from '../t3/packages/client-runtime/src/state/gitActions.ts'
import { pullRequestDiff, reviewDiff, reviewPages } from './review.ts'
import { fileURL, projectKey } from './runtime.ts'
import { project as presentation } from './mapping.ts'
import { resolveMarkdownFileLink } from '@t3tools/shared/markdownLinks'
import { resolveProjectSettings, resolveSendEnvMode } from '@t3tools/shared/projectSettings'

type Client = {
  call(name: string, input: unknown): Promise<any>
  observeStatus(cwd: string, receive: (value: VcsStatusResult | null) => void): () => void
  command(name: string, input: unknown): Promise<any>
}
const join = (folder: string, path: string) => folder.replace(/\/$/, '') + '/' + path

async function files(api: Client, request: any, root: string) {
  if (request.list) {
    const directoryPath = request.list.path.slice(root.length).replace(/^\//, '')
    // Omitting directoryPath asks for a recursive listing of the whole project.
    const result: ProjectListEntriesResult = await api.command('listEntries', { cwd: root, directoryPath })
    if (result.truncated) throw Error('This directory has too many entries to display.')
    return { entries: { _0: result.entries.map(({ path, kind }) => ({
      name: path.split('/').at(-1), path: join(root, path), isDirectory: kind === 'directory',
    })) } }
  }
  if (request.find) {
    const { root: cwd, query } = request.find
    const result: ProjectSearchEntriesResult = await api.command('searchEntries', {
      cwd, query, kind: 'file', limit: 200,
    })
    return { found: { _0: result.entries.map((entry) => entry.path), isTruncated: result.truncated } }
  }
  if (request.search) {
    const { root: cwd, query } = request.search
    const result: ProjectSearchContentsResult = await api.command('searchContents', {
      cwd, query, caseSensitive: false, wholeWord: false, useRegex: false, limit: 500,
    })
    const grouped = new Map()
    let isTruncated = result.truncated
    for (const { path, lineContent, lineNumber, matchRanges } of result.matches) {
      const match = matchRanges[0]
      if (!match) continue
      if (!grouped.has(path)) {
        if (grouped.size === 100) { isTruncated = true; break }
        grouped.set(path, { path: join(cwd, path), relativePath: path, matches: [] })
      }
      const start = Math.max(0, match.start - 100)
      const line = lineContent.slice(start, start + 500)
      grouped.get(path).matches.push({
        line, lineNumber, columns: [match.start - start, Math.min(match.end - start, line.length)],
      })
    }
    return { matches: { _0: [...grouped.values()], isTruncated } }
  }
  const target = request.read ?? request.write
  if (!target) throw Error('Unsupported project file operation.')
  const relativePath = target.path.slice(root.length).replace(/^\//, '')
  if (!relativePath || relativePath.startsWith('~/') || relativePath.startsWith('~\\')) throw Error('Invalid file path.')
  const file = { cwd: root, relativePath }
  if (request.write) {
    await api.command('writeFile', { ...file, contents: target.text })
    return { done: {} }
  }
  try {
    const result: ProjectReadFileResult = await api.command('readFile', file)
    if (result.readOnly) throw Error('That file is outside this project.')
    const preview = result.truncated || result.byteLength > 524288
      ? { tooLarge: { bytes: result.byteLength } } : { text: { _0: result.contents } }
    return { preview: { _0: preview } }
  } catch (error) {
    if (error?.reason === 'binary_file' || error?.failure === 'binary_file') return { preview: { _0: { binary: {} } } }
    throw error
  }
}

async function stackedAction(api: Client, cwd: string, op, actionId: string) {
  const expectedBranch = (op.commit ?? op.push).branch
  if (!expectedBranch) throw Error('Check out a branch first.')
  if (op.commit && !op.commit.paths?.length) throw Error('Select files to commit.')
  if (op.commit && !op.commit.message?.trim()) throw Error('Enter a commit message.')
  const input = {
    actionId, cwd, expectedBranch,
    ...(op.commit
      ? { action: 'commit', filePaths: op.commit.paths, commitMessage: op.commit.message }
      : { action: 'push' }),
  }
  const result = await api.command('runStackedAction', input)
  if (op.commit && result.commit.status !== 'created') throw Error('No changes to commit.')
}

function checkout(url: string) {
  if (!url.startsWith('file:///')) throw Error('Expected a local Git checkout.')
  return decodeURIComponent(url.slice('file://'.length)).replace(/\/$/, '') || '/'
}

const encodedPath = (path: string) => path.split('/').map(encodeURIComponent).join('/')
// Darwin and Foundation may use either spelling of these symlinked roots.
const canonical = (path: string) => path.replace(/^\/private\/(var|tmp|etc)(?=\/|$)/, '/$1').replace(/\/$/, '') || '/'
const same = (a: string, b: string) => canonical(a) === canonical(b)
const contains = (root: string, path: string) => same(path, root) || canonical(path).startsWith(join(canonical(root), ''))

async function listRefs(api: Client, cwd: string, localOnly = false, main = cwd) {
  const branches = [], worktrees = []
  const pages: VcsListRefsResult[] = []
  let cursor = 0
  while (true) {
    const page: VcsListRefsResult = await api.command('readRefs', {
      cwd, cursor, refKind: localOnly ? 'local' : 'all', includeMatchingRemoteRefs: !localOnly,
      refresh: !localOnly && cursor === 0,
    })
    if (page.isAtRepositoryRoot === false) throw Error('Choose a repository root.')
    pages.push(page)
    if (page.nextCursor == null || page.nextCursor <= cursor) break
    cursor = page.nextCursor
  }
  for (const ref of mergeBranchRefPages(pages)) {
    branches.push({
      name: ref.name, isCurrent: ref.current, isRemote: !!ref.isRemote,
      upstream: ref.upstreamRef?.replace(/^refs\/remotes\//, ''),
    })
    if (!ref.isRemote && ref.worktreePath) {
      const path = same(ref.worktreePath, cwd) ? cwd : same(ref.worktreePath, main) ? main : ref.worktreePath
      worktrees.push({ path: fileURL(path), branch: ref.name, isCurrent: same(path, cwd), isMain: same(path, main) })
    }
  }
  // Detached checkouts have no branch ref.
  for (const path of same(main, cwd) ? [cwd] : [main, cwd]) {
    if (!worktrees.some(tree => tree.path === fileURL(path)))
      worktrees.push({ path: fileURL(path), isCurrent: same(path, cwd), isMain: same(path, main) })
  }
  return { branches, worktrees }
}

function changedFile(repository: string, { path, previousPath, changeType, additions, deletions }: ReviewDiffFileStat) {
  return {
    fileURL: join(repository, encodedPath(path)), repositoryRelativePath: path, previousPath,
    kind: { new: 'added', deleted: 'deleted', 'rename-pure': 'renamed', 'rename-changed': 'renamed' }[changeType] ?? 'modified',
    lines: { added: additions, removed: deletions },
  }
}

async function preview(api: Client, cwd: string, stage, reference?) {
  const kind = stage.commit ? 'commit' : stage.comparison ? 'branch-range' : 'working-tree'
  const input = {
    cwd,
    ...(stage.commit ? { commitSha: stage.commit.hash } : { sourceKind: kind }),
    ...(stage.comparison?.base && { baseRef: stage.comparison.base }),
    ...(stage.comparison?.mergeBase && { mergeBase: stage.comparison.mergeBase }),
  }
  if (reference) {
    const file = { path: reference.repositoryRelativePath, previousPath: reference.previousPath ?? null, sourceKind: kind }
    const request = { ...input, file }
    const source = await api.command('diffFilePatch', { request, cacheKey: JSON.stringify(request) })
    if (source.truncated) throw Error('The diff preview is incomplete.')
    return source
  }
  const result: ReviewDiffPreviewResult = await api.command('diffPreview', { ...input, metadataOnly: true })
  const source = result.sources.find(s => s.kind === kind)
  if (!source || source.truncated || result.incomplete) throw Error('The diff preview is incomplete.')
  return source
}

async function readStatus(api: Client, cwd: string, refresh?: { localOnly?: boolean }): Promise<VcsStatusResult> {
  return api.command('refreshStatus', { cwd, ...(refresh?.localOnly && { localOnly: true }) })
}

// T3 also supports a plain project folder with tracked repositories.
// Leave the tracked repository selection and setup script to the server.
export async function worktreeBootstrap(api: Client, project, settings, checkout) {
  const local = { workspaceMode: 'local', branch: null, startFromOrigin: false } as const
  if (checkout !== 'worktree') return local
  const cwd = project.workspaceRoot
  const status = await readStatus(api, cwd, { localOnly: true })
  const folders = !status.isRepo && project.trackedFolders?.length
    ? (await api.command('listFolders', { projectId: project.id })).folders
    : []
  const mode = resolveSendEnvMode({
    requestedEnvMode: checkout, isGitRepo: status.isRepo,
    tracksGitRepositories: folders.some(f => f.state === 'git'),
  })
  if (mode !== 'worktree') return local
  if (status.isRepo && !status.refName) throw Error('Choose a base branch for this worktree in T3 Code.')
  const { newWorktreesStartFromOrigin } = resolveProjectSettings(settings, project.id, project).settings
  return {
    workspaceMode: mode, branch: status.isRepo ? status.refName : null,
    startFromOrigin: newWorktreesStartFromOrigin,
  }
}

async function status(api: Client, cwd: string, main: string, value: VcsStatusResult | null) {
  if (!value?.isRepo || (value.workingTree.rootPath && !same(cwd, value.workingTree.rootPath))) return null
  const { workingTree, refName } = value
  const actions = buildMenuItems(value, false, value.hasPrimaryRemote)
  const repositoryRootURL = fileURL(cwd)
  // Review includes untracked line counts, change kinds and the old side of renames.
  const [{ branches, worktrees }, source] = await Promise.all([
    listRefs(api, cwd, true, main),
    value.hasWorkingTreeChanges ? preview(api, cwd, { workingTree: {} }).catch(() => null) : null,
  ])
  const files = source?.files ?? workingTree.files.map(({ path, insertions, deletions }) => ({
    path, additions: insertions, deletions, previousPath: null,
  }))
  return {
    projectFolder: main, repositoryRootURL, branchName: refName, worktrees,
    canCommit: refName != null && actions.some(a => a.id === 'commit' && !a.disabled),
    canPush: actions.some(a => a.id === 'push' && !a.disabled),
    digest: source?.diffHash ?? workingTree.filesDigest,
    localBranches: branches.filter(b => !b.isRemote).map(b => b.name),
    upstreamBranch: branches.find(b => b.isCurrent)?.upstream,
    files: files.map(file => changedFile(repositoryRootURL, file)),
    uncommittedLines: source?.files ? {
      added: files.reduce((sum, f) => sum + f.additions, 0),
      removed: files.reduce((sum, f) => sum + f.deletions, 0),
    } : { added: workingTree.insertions, removed: workingTree.deletions },
    aheadCount: value.aheadCount, remoteAheadCount: value.behindCount, hasTrackingBranch: value.hasUpstream,
  }
}

async function git(api: Client, { repository, operation: op }, main: string, uuid, refresh) {
  const cwd = checkout(repository)
  if (op.status) {
    const result = await status(api, cwd, main, await readStatus(api, cwd))
    return result ? { status: { _0: result } } : { done: {} }
  }
  if (op.initialize) await api.command('initializeGit', { cwd, kind: 'git' })
  else if (op.commit || op.push) await stackedAction(api, cwd, op, uuid())
  else if (op.deleteWorktree) {
    const path = checkout(op.deleteWorktree._0)
    if (same(cwd, path) || same(main, path)) throw Error('Switch to another worktree before deleting this one.')
    // T3 can remove an entire task folder. Diffs confirms a single checkout.
    const { taskFolder }: WorkspaceTaskFolderResult = await api.command('taskFolder', { worktreePath: path })
    if (taskFolder) throw Error('Manage this shared task folder in T3 Code.')
    if (!(await linkedRoots(api, main)).some(root => same(root, path)))
      throw Error('Select a linked worktree in this repository.')
    await api.command('removeWorktree', { cwd, path, force: false })
  } else if (op.pull) await api.command('pull', { cwd })
  else if (op.refreshStatus) {
    const value = await readStatus(api, cwd, op.refreshStatus)
    await refresh?.(cwd, value)
    return { done: {} }
  } else if (op.switchBranch) await api.command('switchRef', { cwd, refName: op.switchBranch._0 })
  else if (op.createBranch) await api.command('createRef', { cwd, refName: op.createBranch._0, switchRef: true })
  else if (op.branches) return { branches: { _0: await listRefs(api, cwd, false, main) } }
  else if (op.log || op.compare) {
    const { commits, truncated }: ReviewBranchCommitsResult = await api.command('branchCommits', {
      cwd, ...(op.compare?.base && { baseRef: op.compare.base }),
    })
    if (op.log) return { log: { _0: commits.map(({ sha, subject, committedAt }) => ({
      hash: sha, shortHash: sha.slice(0, 7), subject, date: epoch(committedAt),
    })) } }
    const source = await preview(api, cwd, { comparison: op.compare })
    const base = source.baseRef ?? op.compare.base ?? 'HEAD'
    return { comparison: { _0: {
      base, baseRef: base, mergeBase: source.mergeBase ?? 'HEAD', commitCount: commits.length, historyTruncated: truncated,
      files: (source.files ?? []).map(file => changedFile(repository, file)),
    } } }
  } else if (op.commitFiles || op.diff) {
    const reference = op.diff?._0
    if (reference?.repositoryRootURL && !same(checkout(reference.repositoryRootURL), cwd))
      throw Error('Choose a file from this checkout.')
    const source = await preview(api, cwd, reference?.stage ?? { commit: op.commitFiles }, reference)
    if (reference) return reviewDiff(source.diff, reference.repositoryRelativePath)
    return { files: { _0: (source.files ?? []).map(file => changedFile(repository, file)) } }
  } else throw Error('Unsupported source control operation.')
  // A stacked action may finish before T3 publishes its status update.
  await refresh?.(cwd)
  return { done: {} }
}

const epoch = (value) => Date.parse(String(value).replace(/^DateTime\.Utc\((.*)\)$/, '$1')) / 1000
async function details(api: Client, ref: object) {
  const [pr, activity]: [PullRequestDetail, PullRequestActivity] = await Promise.all([
    api.command('pullRequestDetail', ref),
    api.command('pullRequestActivity', ref),
  ])
  const actions = pr.capabilities.actions.filter(action => canPerformPullRequestAction(pr, action))
  const reviews = new Map<string, string>()
  const comments = new Map()
  function add(comment, path = comment.path, line = null) {
    const author = comment.author?.login ?? 'Unknown'
    const review = { APPROVED: 'approved', CHANGES_REQUESTED: 'changesRequested', COMMENTED: 'commented' }[
      comment.reviewState?.toUpperCase().replaceAll('-', '_')
    ]
    if (review) reviews.set(author, review)
    if (!comment.body && !review) return
    comments.set(comment.url ?? comment.id, {
      id: comment.id, author, body: comment.body, date: epoch(comment.createdAt), review, path, line, url: comment.url,
    })
  }
  for (const comment of activity.comments) add(comment)
  for (const thread of [...activity.reviewThreads, ...(activity.overviewThreads ?? [])])
    for (const comment of thread.comments) add(comment, thread.path, thread.line)
  return { pullRequest: { _0: {
    body: pr.body,
    additions: pr.additions, deletions: pr.deletions, changedFiles: pr.changedFiles,
    checks: pr.checks.filter((check) => !check.placeholder).map(({ name, status, url }) => ({
      name, url,
      state: { success: 'passed', failure: 'failed', cancelled: 'failed', neutral: 'skipped', skipped: 'skipped' }[status] ?? 'pending',
    })),
    reviews: [...reviews].map(([author, state]) => ({ author, state })),
    mergeability: pr.mergeability === 'mergeable' ? 'clean' : pr.mergeability,
    commits: activity.commits.map((commit) => ({
      hash: commit.oid, subject: commit.messageHeadline, author: commit.authors?.[0]?.login ?? '',
      date: epoch(commit.committedDate),
    })),
    comments: [...comments.values()].sort((a, b) => a.date - b.date),
    actions,
    mergeMethods: actions.includes('merge') ? allowedMergeMethods(pr) : [],
    // The checkbox applies after the merge succeeds, never to an open PR.
    canDeleteBranch: actions.includes('merge') && canPerformPullRequestAction({ ...pr, state: 'merged' }, 'delete-branch'),
  } } }
}

async function pullRequest(api: Client, { url, action }, shell) {
  // Only act on a link supplied by the server, using that project's provider and account.
  const thread = shell?.threads.find((t) => t.pullRequests?.some((link) => link.url === url))
  const link = thread?.pullRequests.find((link) => link.url === url)
  if (!link) throw Error('This pull request is no longer linked to a project.')
  const { host, repository, number } = link
  const ref = { projectId: thread.projectId, host, repository, number }
  if (action.files) {
    const files = await reviewPages(api, ref, url)
    return { git: { _0: { files: { _0: files.map(file => changedFile(url, file)) } } } }
  }
  if (action.diff) return { git: { _0: await pullRequestDiff(api, ref, url, action.diff._0) } }
  if (action.details) return details(api, ref)
  const verb = { markReady: 'ready', convertToDraft: 'draft', merge: 'merge', close: 'close', reopen: 'reopen' }[
    Object.keys(action)[0]
  ]
  if (!verb) throw Error('Unsupported pull request action.')
  // T3 rechecks permissions and stacks and pins the head SHA inside the write queue.
  await api.command('runPullRequestAction', {
    ...ref, action: verb,
    ...(verb === 'merge' && {
      resolveMergeMethod(detail: PullRequestDetail) {
        const method = action.merge._0
        if (!allowedMergeMethods(detail).includes(method)) throw Error('That merge method is no longer available.')
        return method
      },
    }),
  })
  if (action.merge?.deleteBranch) {
    try { await api.command('runPullRequestAction', { ...ref, action: 'delete-branch' }) }
    catch { throw Error('The pull request merged, but its branch could not be deleted.') }
  }
  // The action already succeeded even if a follow-up read fails.
  return details(api, ref).catch(() => ({ done: {} }))
}

// Swift encodes [URL: URL] as alternating keys and values in unspecified order.
type Scope = { workspaceID: string, worktrees: string[] }
function selection(scope: Scope) {
  const roots = new Map<string, string>()
  for (let i = 0; i < scope.worktrees.length; i += 2)
    roots.set(canonical(checkout(scope.worktrees[i])), checkout(scope.worktrees[i + 1]))
  return roots
}
const scopeKey = (scope: Scope) => JSON.stringify([scope.workspaceID.toLowerCase(), [...selection(scope)].sort()])

async function linkedRoots(api: Client, folder: string) {
  const { worktrees } = await listRefs(api, folder, true)
  return worktrees.filter(w => !w.isMain).map(w => checkout(w.path))
}

// Each scope preserves project order. T3's status atom multiplexes overlapping
// readers and folds the local and remote status streams into one snapshot.
export function createGitFeeds(getAPI: () => Client, projectFor, emit, threads = () => []) {
  function bind(scope: Scope, folders: string[]) {
    const api = getAPI()
    const chosen = selection(scope)
    const stops: Array<() => void> = []
    const readers = new Map<string, (value?: VcsStatusResult) => Promise<void>>()
    const rows = new Map<string, Awaited<ReturnType<typeof status>>>()
    let disposed = false
    function publish() {
      if (disposed || rows.size !== folders.length) return
      const repositories = folders.map(folder => rows.get(folder)).filter(Boolean)
      emit({ git: { scope, repositories } })
    }
    async function observe(folder: string) {
      const selected = chosen.get(canonical(folder))
      // T3 refs omit detached checkouts. Its thread shell still identifies the
      // selected worktree by project and absolute path in that case.
      const project = projectFor(scope.workspaceID)
      const cwd = selected && (
        (folder === project.workspaceRoot && threadRoots(threads(), project).some(path => same(path, selected))) ||
        (await linkedRoots(api, folder).catch(() => [])).some(path => same(path, selected))
      ) ? selected : folder
      if (disposed) return
      // An older review lookup must not replace a newer status or a closed scope.
      let generation = 0
      async function read(value?: VcsStatusResult | null) {
        const revision = ++generation
        try {
          if (value === undefined) value = await readStatus(api, cwd, { localOnly: true })
          const row = await status(api, cwd, folder, value)
          if (revision !== generation || disposed) return
          rows.set(folder, row)
        } catch {
          if (revision !== generation || disposed || rows.has(folder)) return
          rows.set(folder, null)
        }
        publish()
      }
      readers.set(canonical(cwd), read)
      stops.push(api.observeStatus(cwd, read))
    }
    if (!folders.length) publish()
    for (const folder of folders) observe(folder).catch(() => {
      rows.set(folder, null)
      publish()
    })
    return {
      scope, folders, publish, readers,
      stop() { disposed = true; for (const stop of stops) stop() },
    }
  }
  const active = new Map<string, ReturnType<typeof bind>>()
  function follow(scope: Scope, replay = true) {
    const key = scopeKey(scope)
    const project = projectFor(scope.workspaceID)
    const folders = !project || project.archivedAt ? [] : [...new Set(presentation(project).folders)]
    const current = active.get(key)
    if (current && current.folders.length === folders.length &&
        folders.every((f, i) => f === current.folders[i])) {
      if (replay) current.publish()
      return
    }
    current?.stop()
    active.set(key, bind(scope, folders))
  }
  return {
    follow,
    unfollow(scope: Scope) {
      const key = scopeKey(scope)
      active.get(key)?.stop()
      active.delete(key)
    },
    sync() {
      for (const { scope } of active.values()) follow(scope, false)
    },
    async refresh(cwd: string, value?: VcsStatusResult) {
      await Promise.all([...active.values()].map(feed => feed.readers.get(canonical(cwd))?.(value)))
    },
  }
}

// Restrict native requests to T3 project folders and checkouts listed by T3.
// The server independently enforces the scopes of the current device's token.
function threadRoots(threads, project): string[] {
  return threads.filter(t => t.projectId === project.id && !t.deletedAt && t.worktreePath).map(t => t.worktreePath)
}

export async function resolveRoot(api: Client, project, path: string, git: boolean, threads = []) {
  if (!path?.startsWith('/') || /\/\.{1,2}(\/|$)|\/\/|\0/.test(path)) throw Error('Invalid project path.')
  const roots = presentation(project).folders.sort((a, b) => b.length - a.length)
  const accepts = (folder: string) => git ? same(folder, path) : contains(folder, path)
  const root = roots.find(accepts)
  if (root) return root
  const thread = threadRoots(threads, project).find(accepts)
  if (thread) return git ? project.workspaceRoot : thread
  for (const main of roots) {
    const linked = (await linkedRoots(api, main).catch(() => [])).find(accepts)
    if (linked) return git ? main : linked
  }
  throw Error('That path is outside this project.')
}

export async function workspaceRequest(api: Client, request, shell, platform?, feeds?, origin?: string) {
  if (request.pullRequest) return pullRequest(api, request.pullRequest, shell)
  const { workspaceID } = request.git ?? request.files ?? request.previewImage
  const project = shell.projects.find(p => !p.archivedAt && projectKey(p.id) === workspaceID.toLowerCase())
  if (!project) throw Error('Project no longer available.')
  if (request.git) {
    const folder = await resolveRoot(api, project, checkout(request.git.repository), true, shell.threads)
    return { git: { _0: await git(api, request.git, folder, platform?.uuid, feeds?.refresh) } }
  }
  if (request.previewImage) {
    const { path } = request.previewImage
    const cwd = await resolveRoot(api, project, path, false, shell.threads)
    const { relativeUrl } = await api.call('assets.createUrl', {
      resource: { _tag: 'draft-workspace-file', cwd, path },
    })
    return { asset: { url: origin + relativeUrl } }
  }
  const input = request.files.request
  if (input.resolveLink) {
    const { _0: link, directory } = input.resolveLink
    const target = resolveMarkdownFileLink(link, project.workspaceRoot, directory ?? project.workspaceRoot)
    if (!target) return { files: { _0: { notFound: {} } } }
    const { path, line } = target.position
    await resolveRoot(api, project, path, false, shell.threads)
    return { files: { _0: { location: { path, line } } } }
  }
  if (input.write && !platform?.host) throw Error('Edit files on the host Mac.')
  const path = input.list?.path ?? input.read?.path ?? input.write?.path ?? input.search?.root ?? input.find?.root
  const root = await resolveRoot(api, project, path, false, shell.threads)
  // Preserve the caller's /var or /private/var spelling in returned filenames.
  const inputPath = path.replace(/\/$/, '')
  const cwd = inputPath.slice(0, inputPath.length - (canonical(path).length - canonical(root).length)) || '/'
  return { files: { _0: await files(api, input, cwd) } }
}
