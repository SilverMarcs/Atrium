// The Mac and iOS views consume identical T3 review rows. Strip source buffers,
// highlighting tokens and UI identifiers before crossing the native bridge.
import { createTwoFilesPatch } from 'diff'
import type { PullRequestDiffResult, PullRequestRef } from '@t3tools/contracts'
import { changeRequestTerminologyFor } from '../t3/packages/client-runtime/src/state/gitActions.ts'
import { parseDiffFilePaths } from '../t3/packages/source-control-core/src/server/diffFileRevisions.ts'
import { buildReviewParsedDiff, type ReviewRenderableFile } from '../t3/apps/mobile/src/features/review/reviewModel.ts'
import { combinePullRequestDiffPages, type PullRequestDiffPage } from '../t3/apps/mobile/src/features/pull-requests/pullRequestDiffPages.ts'

function presentedDiff(file?: ReviewRenderableFile) {
  const hunks = []
  let byteCount = 0
  const encoder = new TextEncoder()
  for (const row of file?.rows ?? []) {
    if (row.kind === 'hunk') {
      hunks.push({ header: row.header, lines: [] })
    } else {
      const { oldLineNumber, newLineNumber } = row
      const content = row.content.replace(/\r$/, '')
      byteCount += encoder.encode(content).byteLength + 1
      hunks.at(-1).lines.push({ content, oldLineNumber, newLineNumber })
    }
  }
  return { diff: { _0: {
    hunks, byteCount, counts: { added: file?.additions ?? 0, removed: file?.deletions ?? 0 },
  } } }
}

export function reviewDiff(patch: string, path: string) {
  const parsed = buildReviewParsedDiff(patch, path)
  if (parsed.kind === 'raw') throw Error(parsed.reason)
  if (parsed.kind === 'empty') return presentedDiff()
  const file = parsed.files.length === 1 ? parsed.files[0] : parsed.files.find(file => file.path === path)
  if (!file) throw Error('The requested file was missing from the diff.')
  return presentedDiff(file)
}

// Keep the latest rendered PR per connection so opening a listed file reuses its rows.
const lastPreview = new WeakMap<object, {
  projectId: string, url: string, files: readonly ReviewRenderableFile[], withheldFilesReadable: boolean,
}>()

export async function reviewPages(api, ref: PullRequestRef, url: string) {
  const pages: PullRequestDiffPage[] = []
  const renames = new Map<string, string>()
  let cursor: string | null = null
  do {
    const result: PullRequestDiffResult = await api.command('pullRequestDiff', { ...ref, ...(cursor && { cursor }) })
    if (result.truncated && !result.omittedFileStats?.length) throw Error('The pull request preview is incomplete.')
    // Some providers omit similarity percentages. T3's provider parser
    // still identifies these renames, even when the renderer sees a change.
    if (result.patch.includes('\nrename from ')) {
      for (const { oldPath, newPath } of parseDiffFilePaths(result.patch)) {
        if (oldPath && newPath && oldPath !== newPath) renames.set(newPath, oldPath)
      }
    }
    pages.push({ cursor, result })
    cursor = result.nextCursor
  } while (cursor)
  const parsed = combinePullRequestDiffPages(pages, new WeakMap(), url, changeRequestTerminologyFor(null))
  if (parsed.kind === 'raw') throw Error(parsed.reason)
  const files = (parsed.kind === 'files' ? parsed.files : []).map(file => {
    const previousPath = renames.get(file.path)
    return !previousPath || file.previousPath ? file : { ...file, previousPath, changeType: 'rename-changed' as const }
  })
  lastPreview.set(api, {
    projectId: ref.projectId, url, files, withheldFilesReadable: pages[0].result.withheldFilesReadable === true,
  })
  return files
}

export async function pullRequestDiff(api, ref: PullRequestRef, url: string, reference) {
  const { repositoryRelativePath: newPath, previousPath, kind } = reference
  const cached = lastPreview.get(api)
  if (cached?.url === url && cached.projectId === ref.projectId) {
    const file = cached.files.find(f => f.path === newPath)
    if (file && !file.withheld) return presentedDiff(file)
    if (file && cached.withheldFilesReadable) {
      const page: PullRequestDiffResult = await api.command('pullRequestDiff', { ...ref, path: newPath })
      if (page.truncated || !page.patch) throw Error('The pull request preview is incomplete.')
      return reviewDiff(page.patch, newPath)
    }
  }
  // Some providers cannot serve a single patch but still allow reads of both revisions.
  const oldPath = previousPath ?? newPath
  const changeType = { added: 'new', deleted: 'deleted', renamed: 'rename-changed' }[kind] ?? 'change'
  const { oldContents, newContents } = await api.command('pullRequestFileContents', {
    ...ref, changeType, oldPath, newPath,
  })
  return reviewDiff(createTwoFilesPatch(oldPath, newPath, oldContents, newContents), newPath)
}
