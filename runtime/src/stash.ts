// T3's per-device stash. The native client only supplies the storage boundary
// and already-encoded JPEGs, so no drafts depend on a connected host.
import 'fast-text-encoding'
import { PROMPT_STASH_STORAGE_KEY, partitionStashAttachments, usePromptStashStore } from '../t3/apps/web/src/promptStashStore.ts'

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

export function entries() {
  return JSON.stringify(usePromptStashStore.getState().entries)
}

export const key = PROMPT_STASH_STORAGE_KEY

// Preserve the entire v2 document, including attachment metadata, through T3's decoder.
export function migrate(raw: string) {
  if (localStorage.getItem(key) !== null) return
  const document = JSON.parse(raw)
  if (document.version !== 2 || !Array.isArray(document.state?.entries))
    throw Error('Unsupported prompt stash version.')
  localStorage.setItem(key, raw)
  window.dispatchEvent(new StorageEvent('storage', { key }))
  if (usePromptStashStore.getState().entries.length !== document.state.entries.length) {
    localStorage.removeItem(key)
    throw Error('Could not import all saved prompts.')
  }
}

export function importDrafts(rows: { id: string, text: string, images: string[] }[]) {
  if (localStorage.getItem(key) !== null) return
  try {
    for (const row of rows) add(row.id, row.text, row.images)
  } catch (error) {
    localStorage.removeItem(key)
    window.dispatchEvent(new StorageEvent('storage', { key }))
    throw error
  }
}
