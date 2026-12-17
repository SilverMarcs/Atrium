const test = require('node:test')
const assert = require('node:assert/strict')
const { workspaceRequest, createGitFeeds } = require('../../App/Shared/Runtime/Generated/T3Runtime.js')

const workspaceID = 'a73fc89b-c9c1-4907-b958-d3419421041d'
const shellAt = workspaceRoot => ({ projects: [{ id: workspaceID, workspaceRoot }] })

test('native pull request actions use the linked T3 project and account permissions', async () => {
  const ref = { host: 'github.com', repository: 'example/project', number: 5 }
  const url = 'https://github.com/example/project/pull/5'
  const shell = { threads: [{ projectId: 'demo', pullRequests: [{ ...ref, url }] }] }
  const actions = ['merge', 'delete-branch']
  const detail = {
    state: 'open', isDraft: false, body: 'Review', additions: 4, deletions: 2, changedFiles: 1, mergeability: 'mergeable',
    capabilities: { actions, mergeMethods: ['merge', 'squash'], deleteBranch: true },
    viewerPermissions: { actions }, mergeCapabilities: { squash: true },
    checks: [{ name: 'Tests', status: 'success' }],
  }
  const createdAt = '2026-05-01T00:00:00Z'
  const activity = {
    comments: [{ id: 'r', author: { login: 'dev' }, reviewState: 'APPROVED', body: '', createdAt }],
    reviewThreads: [{ path: 'A.swift', line: 2, comments: [{ id: 'c', body: 'Hi', createdAt }] }],
    commits: [{ oid: 'abc', messageHeadline: 'Change', committedDate: createdAt }],
  }
  const verbs = []
  const api = {
    async command(method, { action, resolveMergeMethod, ...link }) {
      assert.deepEqual(link, { projectId: 'demo', ...ref })
      if (method === 'pullRequestDetail') return detail
      if (method === 'pullRequestActivity') return activity
      assert.equal(method, 'runPullRequestAction')
      verbs.push([action, resolveMergeMethod?.(detail)])
    },
  }
  const send = (action, link = url) => workspaceRequest(api, { pullRequest: { url: link, action } }, shell)
  await assert.rejects(send({ close: {} }, url + '1'), /no longer linked/)
  const { _0: pr } = (await send({ details: {} })).pullRequest
  assert.deepEqual(pr.mergeMethods, ['squash'])
  assert.equal(pr.canDeleteBranch, true)
  assert.equal(pr.checks[0].state, 'passed')
  assert.equal(pr.reviews[0].state, 'approved')
  assert.equal(pr.comments[1].line, 2)
  assert.equal(pr.commits[0].date, Date.parse(createdAt) / 1000)
  await send({ merge: { _0: 'squash', deleteBranch: true } })
  assert.deepEqual(verbs, [['merge', 'squash'], ['delete-branch', undefined]])
  detail.capabilities.mergeMethods = ['fast-forward']
  detail.mergeCapabilities = { 'fast-forward': true }
  assert.deepEqual((await send({ details: {} })).pullRequest._0.mergeMethods, ['fast-forward'])
  await assert.rejects(send({ merge: { _0: 'squash', deleteBranch: true } }), /no longer available/)
  assert.equal(verbs.length, 2)
  detail.isDraft = true
  assert.deepEqual((await send({ details: {} })).pullRequest._0.mergeMethods, [])
  detail.isDraft = false
  detail.viewerPermissions.actions = []
  const { _0: readOnly } = (await send({ details: {} })).pullRequest
  assert.equal(readOnly.canDeleteBranch, false)
  assert.deepEqual(readOnly.mergeMethods, [])
})

test('T3 only removes a single checkout, never a multi-repo task folder', async () => {
  const git = {
    repository: 'file:///tmp/project/',
    operation: { deleteWorktree: { _0: 'file:///tmp/a%20b/', force: true } },
  }
  const calls = []
  const api = {
    async command(method, input) {
      calls.push([method, input])
      return { taskFolder: { repositories: [{}, {}] } }
    },
  }
  await assert.rejects(workspaceRequest(api, { git: { ...git, workspaceID } }, shellAt('/tmp/project'), { host: true }), /shared task folder/)
  assert.deepEqual(calls, [['taskFolder', { worktreePath: '/tmp/a b' }]])
})

test('git scopes share T3 status, preserve folder order and release stale checkouts', async () => {
  const updates = [], opened = [], stopped = []
  const observers = new Map()
  const project = { id: workspaceID, workspaceRoot: '/a', trackedFolders: [{ path: '/b' }] }
  const api = {
    observeStatus(cwd, receive) {
      opened.push(cwd)
      observers.set(cwd, receive)
      return () => stopped.push(cwd)
    },
    async command(name, { cursor }) {
      assert.equal(name, 'readRefs')
      if (cursor === 0) return { refs: [{
        name: 'main', current: true, worktreePath: '/a', upstreamRef: 'refs/remotes/fork/main',
      }], nextCursor: 1 }
      return { refs: [
        { name: 'main', isRemote: true }, // Older servers include a shadowing remote on a later page.
        { name: 'feature', current: false, worktreePath: '/linked' },
      ], nextCursor: null }
    },
  }
  const git = { workspaceID, repository: 'file:///a', operation: { branches: {} } }
  const { branches } = (await workspaceRequest(api, { git }, { projects: [project] })).git._0.branches._0
  assert.deepEqual(branches.map(b => [b.name, b.isRemote]), [['main', false], ['feature', false]])
  const feeds = createGitFeeds(() => api, () => project, ({ git }) => updates.push(git))
  const scope = { workspaceID, worktrees: [] }
  feeds.follow(scope)
  feeds.follow(scope)
  assert.deepEqual(opened, ['/a', '/b'])
  const value = { isRepo: true, refName: 'main', workingTree: { files: [], insertions: 0, deletions: 0 },
    hasUpstream: true, aheadCount: 4, behindCount: 2 }
  await observers.get('/a')(value)
  assert.equal(updates.length, 0)
  await observers.get('/b')({ isRepo: false })
  const [state] = updates.at(-1).repositories
  assert.equal(state.branchName, 'main')
  assert.deepEqual(state.localBranches, ['main', 'feature'])
  assert.equal(state.worktrees[1].path, 'file:///linked')
  assert.equal(state.upstreamBranch, 'fork/main')
  assert.equal(state.aheadCount, 4)
  assert.equal(state.remoteAheadCount, 2)
  assert.equal(state.canPush, false)
  await feeds.refresh('/a', { ...value, behindCount: 0 })
  assert.equal(updates.at(-1).repositories[0].canPush, true)
  project.trackedFolders = []
  feeds.sync()
  assert.deepEqual(stopped, ['/a', '/b'])
  const late = observers.get('/a')(value)
  feeds.unfollow(scope)
  await late
  assert.equal(updates.length, 2)
  assert.deepEqual(stopped, opened)
})

test('native file requests stay relative to their T3 project, including external link checks', async () => {
  const shell = shellAt('/var/project')
  const api = {
    async command(name, request) {
      if (name === 'readRefs') return { refs: [] }
      assert.equal(name, 'readFile')
      assert.deepEqual(request, { cwd: '/private/var/project', relativePath: 'folder/file' })
      return { readOnly: true, contents: 'outside' }
    },
  }
  const send = request => workspaceRequest(api, { files: { workspaceID, request } }, shell)
  await assert.rejects(send({ read: { path: '/var/project/../other' } }), /Invalid project path/)
  await assert.rejects(send({ read: { path: '/var/project-two/file' } }), /outside this project/)
  await assert.rejects(send({ read: { path: '/private/var/project/folder/file' } }), /outside this project/)
  await assert.rejects(send({ write: { path: '/var/project/file', text: 'text' } }), /host Mac/)
})

test('pull request files use linked T3 pages and fetch omitted contents without a local checkout', async () => {
  const ref = { host: 'github.com', repository: 'example/project', number: 8 }
  const url = 'https://github.com/example/project/pull/8'
  const shell = { threads: [{ projectId: 'demo', pullRequests: [{ ...ref, url }] }] }
  const input = { ...ref, projectId: 'demo' }
  let withheldFilesReadable = false
  const api = {
    async command(method, payload) {
      if (method === 'pullRequestFileContents') {
        assert.equal(withheldFilesReadable, false)
        assert.deepEqual(payload, { ...input, changeType: 'change', oldPath: 'large', newPath: 'large' })
        return { oldContents: 'before\n', newContents: 'after\n' }
      }
      assert.equal(method, 'pullRequestDiff')
      if (payload.path) {
        assert.deepEqual(payload, { ...input, path: 'large' })
        return { patch: 'diff --git a/large b/large\n--- a/large\n+++ b/large\n@@ -9 +9 @@\n-old\n+new\n' }
      }
      if (!payload.cursor) {
        assert.deepEqual(payload, input)
        return {
          nextCursor: '2', withheldFilesReadable,
          patch: 'diff --git a/foo b/bar file\nrename from foo\nrename to bar file\n' +
            '--- a/foo\n+++ b/bar file\n@@ -1 +1 @@\n-a\n+b\n' +
            'diff --git a/gone b/gone\ndeleted file mode 100644\n--- a/gone\n+++ /dev/null\n@@ -1 +0,0 @@\n-old\n',
        }
      }
      assert.deepEqual(payload, { ...input, cursor: '2' })
      return {
        nextCursor: null, truncated: true, patch: 'diff --git a/large b/large\n',
        omittedFileStats: [{ path: 'large', additions: 4, deletions: 1 }],
      }
    },
  }
  const send = async action => (await workspaceRequest(api, { pullRequest: { url, action } }, shell)).git._0
  const { files: { _0: [renamed, deleted, omitted] } } = await send({ files: {} })
  assert.equal(renamed.kind, 'renamed')
  assert.equal(renamed.repositoryRelativePath, 'bar file')
  assert.equal(renamed.previousPath, 'foo')
  assert.deepEqual(renamed.lines, { added: 1, removed: 1 })
  assert.equal(deleted.kind, 'deleted')
  assert.equal(omitted.lines.added, 4)
  const diff = async file => (await send({ diff: { _0: file } })).diff._0
  assert.deepEqual((await diff(renamed)).hunks[0].lines, [
    { content: 'a', oldLineNumber: 1, newLineNumber: null },
    { content: 'b', oldLineNumber: null, newLineNumber: 1 },
  ])
  assert.deepEqual((await diff(omitted)).hunks[0].lines.map(line => line.content), ['before', 'after'])
  withheldFilesReadable = true
  await send({ files: {} })
  assert.deepEqual((await diff(omitted)).hunks[0].lines[1], { content: 'new', oldLineNumber: null, newLineNumber: 9 })
})

test('Mac and iOS receive the same T3 review rows for CRLF content resembling file headers', async () => {
  const diff = 'diff --git a/A b/A\n--- a/A\n+++ b/A\n@@ -8,2 +8,2 @@\n context\r\n---old\r\n+++new\r\n'
  const api = {
    async command(method, { request }) {
      assert.equal(method, 'diffFilePatch')
      assert.deepEqual(request.file, { path: 'A', previousPath: null, sourceKind: 'working-tree' })
      return { kind: 'working-tree', diff }
    },
  }
  const file = { repositoryRelativePath: 'A', stage: { workingTree: {} } }
  const git = { repository: 'file:///tmp/p', operation: { diff: { _0: file } } }
  const result = (await workspaceRequest(api, { git: { ...git, workspaceID } }, shellAt('/tmp/p'))).git._0.diff._0
  assert.deepEqual(result.counts, { added: 1, removed: 1 })
  assert.deepEqual(result.hunks[0].lines, [
    { content: 'context', oldLineNumber: 8, newLineNumber: 8 },
    { content: '--old', oldLineNumber: 9, newLineNumber: null },
    { content: '++new', oldLineNumber: null, newLineNumber: 9 },
  ])
})

test('T3 action manager receives only selected files and reports skipped commits', async () => {
  const calls = []
  const api = {
    async command(name, input) {
      calls.push([name, input])
      return { commit: { status: 'skipped' } }
    },
  }
  const platform = { host: true, uuid: () => 'action' }
  const send = paths => workspaceRequest(api, { git: {
    workspaceID, repository: 'file:///p', operation: { commit: { branch: 'topic', message: 'Update', paths } },
  } }, shellAt('/p'), platform)
  await assert.rejects(send([]), /Select files/)
  await assert.rejects(send(['A']), /No changes/)
  assert.deepEqual(calls, [['runStackedAction', {
    actionId: 'action', cwd: '/p', action: 'commit', expectedBranch: 'topic',
    filePaths: ['A'], commitMessage: 'Update',
  }]])
})

test('pull request page failures propagate without exposing an incomplete file list', async () => {
  const url = 'https://github.com/example/project/pull/5'
  const ref = { host: 'github.com', repository: 'example/project', number: 5 }
  const shell = { threads: [{ projectId: 'demo', pullRequests: [{ ...ref, url }] }] }
  const api = {
    async command(name, { cursor }) {
      assert.equal(name, 'pullRequestDiff')
      if (!cursor) return { patch: '', nextCursor: 'next' }
      throw Error('Request rejected')
    },
  }
  const request = { pullRequest: { url, action: { files: {} } } }
  await assert.rejects(workspaceRequest(api, request, shell), /Request rejected/)
})

test('linked projects rebind when main metadata arrives and keep a detached T3 checkout selected', async () => {
  const project = { id: workspaceID, workspaceRoot: '/linked' }
  const threads = [{ projectId: workspaceID, worktreePath: '/detached' }]
  const scope = { workspaceID, worktrees: ['file:///main/', 'file:///detached/'] }
  const mounts = [], events = []
  const api = {
    observeStatus(cwd, receive) {
      mounts.push({ cwd, receive })
      return () => {}
    },
    async command(name) {
      assert.equal(name, 'readRefs')
      return { refs: [{ name: 'main', worktreePath: '/main' }] }
    },
  }
  const feeds = createGitFeeds(() => api, () => project, ({ git }) => events.push(git), () => threads)
  feeds.follow(scope)
  feeds.follow({ ...scope, mainCheckouts: { '/linked': '/main' } })
  feeds.sync()
  assert.deepEqual(mounts.map(m => m.cwd), ['/linked', '/detached'])
  await mounts[1].receive({ isRepo: true, refName: null, workingTree: { files: [], insertions: 0, deletions: 0 } })
  const [status] = events[0].repositories
  assert.equal(status.repositoryRootURL, 'file:///detached')
  assert.equal(status.projectFolder, '/linked')
  const git = { workspaceID, repository: status.repositoryRootURL, operation: { branches: {} } }
  const reply = await workspaceRequest(api, { git }, { threads, projects: [project] }, {}, feeds)
  const worktrees = reply.git._0.branches._0.worktrees
  assert.equal(worktrees.find(w => w.isMain).path, 'file:///main')
  assert.equal(worktrees.find(w => w.isCurrent).path, 'file:///detached')
  feeds.unfollow(scope)
})
