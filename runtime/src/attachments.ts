import { getProviderAttachmentLimitError, PROVIDER_SEND_TURN_MAX_IMAGE_BYTES, type ChatAttachment, type ChatImageAttachment } from '@t3tools/contracts'
import { imageMimeTypeFromBytes } from '@t3tools/shared/image'
import * as Effect from 'effect/Effect'
import {
  createAttachmentEnvironmentAtoms, deletePendingAttachmentUpload, runAttachmentUploadCycle,
} from '../t3/packages/client-runtime/src/state/attachments.ts'

// Images arrive from the native picker as base64. Only the signed HTTP
// transfer carries bytes. T3 commands, including retries, use attachment IDs.
export function imageUploader(runtime, registry, environmentId, post) {
  const { createUploadUrl, remove } = createAttachmentEnvironmentAtoms(runtime)
  const scope = { registry, environmentId, createUploadUrl, remove }
  return (images: string[], existing: readonly ChatAttachment[] = []) => Effect.gen(function* () {
    const uploads = []
    for (const image of images) {
      const bytes = atob(image)
      const mimeType = imageMimeTypeFromBytes(Uint8Array.from(bytes.slice(0, 12), c => c.charCodeAt(0)))
      if (!mimeType) return yield* Effect.fail(Error('Choose a PNG, JPEG, GIF or WebP image.'))
      if (bytes.length > PROVIDER_SEND_TURN_MAX_IMAGE_BYTES)
        return yield* Effect.fail(Error('This image exceeds the T3 attachment limit.'))
      const name = 'Image-' + (existing.length + uploads.length) + '.' + mimeType.slice(6)
      uploads.push({ type: 'image' as const, name, mimeType, sizeBytes: bytes.length })
    }
    const limit = getProviderAttachmentLimitError([...existing, ...uploads])
    if (limit) return yield* Effect.fail(Error(limit))

    // One image per encrypted companion frame. Release partial batches if
    // a transfer fails or the connection closes before dispatch.
    const pending: string[] = []
    return yield* Effect.forEach(uploads, (upload, index) =>
      runAttachmentUploadCycle({
        ...scope, upload,
        resolveUploadUrl: path => path,
        transport: path => Effect.tryPromise(signal => post(path, upload.mimeType, images[index], signal)),
      }).pipe(Effect.flatMap(result => {
        if (result.attachmentId) pending.push(result.attachmentId)
        if (result.status === 'failed') return Effect.fail(Error('Could not upload the image to T3 Code.'))
        return Effect.succeed({ ...upload, id: result.attachmentId } satisfies ChatImageAttachment)
      })),
    ).pipe(Effect.onError(() => Effect.sync(() => {
      for (const attachmentId of pending) deletePendingAttachmentUpload({ ...scope, attachmentId })
    })))
  })
}

// A companion can open media from a page the host hasn't visited. Walk T3's
// opaque cursors separately so lookup never expands the host's own timeline.
export async function* earlierMedia(api, threadId, state) {
  async function* pages(cursor, anchor?: string) {
    while (cursor) {
      const page = await api.historyPage(threadId, cursor, anchor)
      yield page.items
      if (page.nextCursor === cursor) break
      cursor = page.nextCursor
    }
  }
  async function* deferred(items) {
    for (const { item, sourceItemId } of items) {
      if (item.deferredWork) yield* pages(item.deferredWork.cursor, sourceItemId)
    }
  }
  yield* deferred(state.projection.visibleTurnItems)
  for await (const items of pages(state.historyCursor)) {
    yield items
    yield* deferred(items)
  }
}
