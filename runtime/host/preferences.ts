// Runs only in WebKit's isolated client world. T3 owns settings decoding and
// the two-phase microphone grant. No key, cookies or pairing URL leave the page.
import { DEFAULT_CLIENT_SETTINGS, MIN_INTERFACE_FONT_SIZE, MAX_INTERFACE_FONT_SIZE } from '@t3tools/contracts'
import {
  CLIENT_SETTINGS_STORAGE_KEY as settingsKey, readBrowserClientSettings, writeBrowserClientSettings,
} from '../t3/apps/web/src/clientPersistenceStorage.ts'
import {
  AUDIO_KEY as audioKey, activeChoice, decodeChoice, pendingGrant, readSaveMarker, savedKey,
} from '../t3/apps/web/src/speech/voiceConsent.ts'

function readAudio() {
  try {
    const choice = decodeChoice(localStorage.getItem(audioKey) ?? 'null')
    const id = pendingGrant(choice)?.id
    const marker = readSaveMarker(id)
    return { grant: activeChoice(choice, marker), pending: !!id && marker == null }
  } catch {
    return { grant: 'off', pending: false }
  }
}

function update(key: string, write: () => void) {
  const oldValue = localStorage.getItem(key)
  write()
  const newValue = localStorage.getItem(key)
  if (oldValue !== newValue)
    dispatchEvent(new StorageEvent('storage', { key, oldValue, newValue, storageArea: localStorage }))
}

// Mac zoom supports half points and a wider range than T3. Only round the
// web setting, and only change native zoom when the user changes that setting.
function settings({ mode, wrap, layout, size }) {
  return {
    followUpBehavior: mode, wordWrap: wrap === 'true', diffLayout: layout,
    fontSizeInterface: Math.max(MIN_INTERFACE_FONT_SIZE, Math.min(MAX_INTERFACE_FONT_SIZE, Math.round(Number(size)))),
  }
}

export function install(port: number, preferences) {
  const { voice } = preferences
  if (location.origin !== 'http://127.0.0.1:' + port) return
  const post = message => window.webkit.messageHandlers.preferences.postMessage(message)
  if (!localStorage.getItem(settingsKey))
    writeBrowserClientSettings({ ...DEFAULT_CLIENT_SETTINGS, ...settings(preferences) })
  if (!localStorage.getItem(audioKey) && voice !== 'null')
    localStorage.setItem(audioKey, voice)

  let previous = readBrowserClientSettings() ?? DEFAULT_CLIENT_SETTINGS

  // Storage events reach other documents only. A blank same-origin frame can
  // observe T3's own writes without replacing any of its storage methods.
  document.addEventListener('DOMContentLoaded', () => {
    const observer = document.createElement('iframe')
    observer.hidden = true
    document.body.appendChild(observer)
    observer.contentWindow.addEventListener('storage', ({ key }) => {
      if (!key || key === settingsKey) {
        const next = readBrowserClientSettings() ?? DEFAULT_CLIENT_SETTINGS
        post({
          mode: next.followUpBehavior, wrap: String(next.wordWrap), layout: next.diffLayout,
          ...(previous.fontSizeInterface !== next.fontSizeInterface ? { size: String(next.fontSizeInterface) } : {}),
        })
        previous = next
      }
      if (!key || key === audioKey || key.startsWith(savedKey('')))
        post({ voice: JSON.stringify(readAudio().grant) })
    })
  }, { once: true })

  window.applyT3Preference = preferences => {
    const { voice } = preferences
    const patch = settings(preferences)
    const current = readBrowserClientSettings() ?? DEFAULT_CLIENT_SETTINGS
    if (Object.entries(patch).some(([key, value]) => current[key] !== value))
      update(settingsKey, () => writeBrowserClientSettings({ ...current, ...patch }))
    if (!readAudio().pending && localStorage.getItem(audioKey) !== voice)
      update(audioKey, () => localStorage.setItem(audioKey, voice))
  }
}
