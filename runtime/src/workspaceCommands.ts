// Share T3's per-project, checkout and terminal schedulers with the same
// environment registry as chat.
import { WS_METHODS } from '@t3tools/contracts'
import { Atom } from 'effect/reactivity'
import { createFilesystemEnvironmentAtoms } from '../t3/packages/client-runtime/src/state/filesystem.ts'
import { createProjectEnvironmentAtoms } from '../t3/packages/client-runtime/src/state/projectCommands.ts'
import { createPullRequestEnvironmentAtoms } from '../t3/packages/client-runtime/src/state/pullRequests.ts'
import { createReviewEnvironmentAtoms } from '../t3/packages/client-runtime/src/state/review.ts'
import { awaitAtomResult, createEnvironmentRpcQueryAtomFamily } from '../t3/packages/client-runtime/src/state/runtime.ts'
import { createTerminalEnvironmentAtoms } from '../t3/packages/client-runtime/src/state/terminal.ts'
import { createVcsActionManager, createVcsEnvironmentAtoms } from '../t3/packages/client-runtime/src/state/vcs.ts'

// Native views request a new read on filesystem changes. Let T3 join a pending
// query and wait for its complete answer, including any untracked file delta.
const query = family => ({
  run: (registry, target) => awaitAtomResult(registry, family(target), { refresh: true }),
})

export function workspaceCommands(runtime, snapshot) {
  const projects = createProjectEnvironmentAtoms(runtime, {
    projectAtom: ({ projectId }) => Atom.make(get => get(snapshot)?.projects.find(p => p.id === projectId) ?? null),
  })
  const terminal = createTerminalEnvironmentAtoms(runtime)
  const filesystem = createFilesystemEnvironmentAtoms(runtime)
  const vcs = createVcsEnvironmentAtoms(runtime)
  const actions = createVcsActionManager(runtime)
  const review = createReviewEnvironmentAtoms(runtime)
  const pulls = createPullRequestEnvironmentAtoms(runtime)
  return {
    createProject: projects.create,
    updateProject: projects.update,
    listFolders: query(filesystem.listFolders),
    taskFolder: query(filesystem.taskFolder),
    readFile: query(projects.readFile),
    listEntries: query(projects.listEntries),
    searchEntries: query(projects.searchEntries),
    // Content search is registered by T3's web client in apps/web/src/state/projects.ts.
    searchContents: query(createEnvironmentRpcQueryAtomFamily(runtime, {
      label: 'environment-data:projects:search-contents',
      tag: WS_METHODS.projectsSearchContents,
      staleTimeMs: 5_000,
      idleTtlMs: 60_000,
    })),
    writeFile: projects.writeFile,
    status: vcs.status,
    readRefs: vcs.readRefs,
    refreshStatus: vcs.refreshStatus,
    switchRef: vcs.switchRef,
    createRef: vcs.createRef,
    removeWorktree: vcs.removeWorktree,
    initializeGit: vcs.init,
    pull: vcs.pull,
    runStackedAction: {
      run: (registry, { environmentId, input: { cwd, ...action } }) =>
        actions.runStackedAction({ environmentId, cwd }).run(registry, action),
    },
    branchCommits: query(review.branchCommits),
    diffPreview: query(review.diffPreview),
    diffFilePatch: query(review.diffFilePatch),
    pullRequestDetail: query(pulls.detail),
    pullRequestActivity: query(pulls.activity),
    pullRequestDiff: query(pulls.diff),
    pullRequestFileContents: pulls.diffFileContents,
    runPullRequestAction: pulls.runAction,
    openTerminal: terminal.open,
    writeTerminal: terminal.write,
    clearTerminal: terminal.clear,
    closeTerminal: terminal.close,
  }
}
