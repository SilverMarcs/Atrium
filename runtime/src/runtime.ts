export * from './chat.ts'
export { dictate, voiceOptions } from './voice.ts'
export { connect } from './environment.ts'
export { createTerminalPasteSession } from '../t3/apps/mobile/src/features/terminal/terminalPaste.ts'
export { projectScripts } from './projectScripts.ts'
export { terminalStream } from './terminal.ts'
export { previewStreamDocument } from '../t3/apps/mobile/src/features/browser/preview-stream-document.ts'
export { deviceStreamDocument } from '../t3/apps/mobile/src/features/devices/device-stream-document.ts'
export { ORCHESTRATION_PROTOCOL_VERSION, THREAD_SEARCH_QUERY_MAX_LENGTH } from '@t3tools/contracts'

// Recorded projections use the same UTC values as the RPC decoder.
export { makeUnsafe as utc } from 'effect/DateTime'

export { deriveProviderInstanceEntries, isProviderInstancePickerReady, getDefaultProviderInstanceModel } from '../t3/apps/web/src/providerInstances.ts'
export { resolveProviderInstanceDisplayName } from '../t3/packages/client-runtime/src/state/providerInstanceDisplay.ts'

import { sha256 } from '@noble/hashes/sha256'
import { bytesToHex } from '@noble/hashes/utils'

export function projectKey(id: string) {
  if (/^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i.test(id)) return id.toLowerCase()
  return bytesToHex(sha256(id)).slice(0, 32).replace(/(.{8})(.{4})(.{4})(.{4})(.{12})/, '$1-$2-$3-$4-$5')
}

export function fileURL(path: string) {
  return 'file://' + path.split('/').map(encodeURIComponent).join('/')
}
