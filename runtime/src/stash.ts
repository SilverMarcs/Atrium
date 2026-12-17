// T3's per-device stash. The native client only supplies the storage boundary
// and already-encoded JPEGs, so no drafts depend on a connected host.
import 'fast-text-encoding'
import './stashStorage.ts'
import { partitionStashAttachments, usePromptStashStore } from '../t3/apps/web/src/promptStashStore.ts'

export function add(id: string, prompt: string, images: string[]) {
  const { kept, droppedNames } = partitionStashAttachments(images.map((data, i) => ({
    id: id + '-' + i, name: 'Image ' + (i + 1) + '.jpg', mimeType: 'image/jpeg',
    sizeBytes: data.length * 3 / 4 - (data.endsWith('==') ? 2 : data.endsWith('=') ? 1 : 0),
    dataUrl: 'data:image/jpeg;base64,' + data,
  })))
  if (droppedNames.length) throw Error('These images are too large to stash. Remove an image and try again.')
  const result = usePromptStashStore.getState().stashEntry({
    id, createdAt: new Date().toISOString(), prompt, attachments: kept, droppedImageNames: [],
  })
  if (result.full) throw Error('The prompt stash is full. Remove a prompt and try again.')
  if (!result.durable) throw Error('Could not save the prompt on this device.')
}

export function take(id: string) {
  const result = usePromptStashStore.getState().takeEntry(id)
  if (!result.entry) throw Error('That prompt is no longer in the stash.')
  if (!result.durable) throw Error('Could not remove the prompt from this device.')
}
