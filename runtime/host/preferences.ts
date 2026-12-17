// Runs only in WebKit's isolated client world. T3 owns settings decoding and
// the two-phase microphone grant. No key, cookies or pairing URL leave the page.
import { DEFAULT_CLIENT_SETTINGS } from '@t3tools/contracts'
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

export function install(port: number, mode: string, voice: string) {
  if (location.origin !== 'http://127.0.0.1:' + port) return
  const post = message => window.webkit.messageHandlers.preferences.postMessage(message)
  if (!localStorage.getItem(settingsKey))
    writeBrowserClientSettings({ ...DEFAULT_CLIENT_SETTINGS, followUpBehavior: mode })
  if (!localStorage.getItem(audioKey) && voice !== 'null')
    localStorage.setItem(audioKey, voice)

  // Storage events reach other documents only. A blank same-origin frame can
  // observe T3's own writes without replacing any of its storage methods.
  document.addEventListener('DOMContentLoaded', () => {
    const observer = document.createElement('iframe')
    observer.hidden = true
    document.body.appendChild(observer)
    observer.contentWindow.addEventListener('storage', ({ key }) => {
      if (!key || key === settingsKey)
        post({ mode: (readBrowserClientSettings() ?? DEFAULT_CLIENT_SETTINGS).followUpBehavior })
      if (!key || key === audioKey || key.startsWith(savedKey('')))
        post({ voice: JSON.stringify(readAudio().grant) })
    })
  }, { once: true })

  window.applyT3Preference = (mode, voice) => {
    const current = readBrowserClientSettings() ?? DEFAULT_CLIENT_SETTINGS
    if (current.followUpBehavior !== mode)
      update(settingsKey, () => writeBrowserClientSettings({ ...current, followUpBehavior: mode }))
    if (!readAudio().pending && localStorage.getItem(audioKey) !== voice)
      update(audioKey, () => localStorage.setItem(audioKey, voice))
  }
}
