import {
  CLOUD_SPEECH_LABELS, DEFAULT_SPEECH_TRANSCRIPTION_OPTIONS, VoiceTranscriptionDestination,
  type ExecutionEnvironmentDescriptor,
} from '@t3tools/contracts'
import * as Effect from 'effect/Effect'
import * as Schema from 'effect/Schema'
import { layerRemoteHttpClient } from '../t3/packages/client-runtime/src/rpc/http.ts'
import {
  getCloudSpeechKeys, getCloudSpeechModels, getEnvironmentSpeechStatus,
  requireCloudSpeechKey, transcribeCloudPcm, transcribeEnvironmentPcm,
} from '../t3/packages/client-runtime/src/voice-input/environment.ts'
import { prepareConnection } from './environment.ts'

type Connection = { environmentId: string; origin: string; descriptor?: ExecutionEnvironmentDescriptor }

export function voiceOptions(connection: Connection, signal: AbortSignal, fetch = globalThis.fetch) {
  const prepared = { ...prepareConnection(connection), descriptor: connection.descriptor }
  const { environmentId } = connection
  return Effect.runPromise(Effect.gen(function* () {
    const [local, keys] = yield* Effect.all([
      Effect.orElseSucceed(getEnvironmentSpeechStatus(prepared), () => null),
      Effect.orElseSucceed(getCloudSpeechKeys(prepared), () => null),
    ], { concurrency: 2 })
    if (!local && !keys) throw Error('Could not load transcription settings from this host.')
    const options: { label: string; destination: VoiceTranscriptionDestination }[] = []
    if (local?.supported && local.state !== 'missing-model')
      options.push({ label: 'Host model', destination: { kind: 'environment', environmentId } })
    for (const provider of Object.keys(CLOUD_SPEECH_LABELS) as (keyof typeof CLOUD_SPEECH_LABELS)[]) {
      if (!keys?.[provider]) continue
      const label = CLOUD_SPEECH_LABELS[provider]
      if (provider === 'openrouter') {
        const catalog = yield* Effect.orElseSucceed(getCloudSpeechModels(prepared), () => null)
        for (const { name, id } of catalog?.models ?? [])
          options.push({ label: label + ' · ' + name, destination: { kind: 'cloud', environmentId, provider, model: id } })
      } else options.push({ label, destination: { kind: 'cloud', environmentId, provider } })
    }
    return { voiceOptions: { options } }
  }).pipe(Effect.provide(layerRemoteHttpClient(fetch))), { signal })
}

export function dictate(
  connection: Connection, destination: VoiceTranscriptionDestination, pcm: Uint8Array | undefined,
  signal: AbortSignal, fetch = globalThis.fetch,
) {
  const prepared = { ...prepareConnection(connection), descriptor: connection.descriptor }
  return Effect.runPromise(Effect.gen(function* () {
    const target = Schema.decodeUnknownSync(VoiceTranscriptionDestination)(destination)
    if (target.environmentId !== connection.environmentId)
      throw Error('Select a transcription destination for this host.')
    if (!pcm) {
      if (target.kind === 'cloud') yield* requireCloudSpeechKey(prepared, target.provider)
      else {
        const status = yield* getEnvironmentSpeechStatus(prepared)
        if (!status.supported) throw Error(status.reason)
        if (status.state === 'missing-model') throw Error('Install a model in T3 Code → Settings → Voice.')
      }
      return { done: {} }
    }
    if (!pcm.length || pcm.length % 2 || pcm.length > 5 * 60 * 16000 * 2)
      throw Error('This recording cannot be transcribed. Try recording again.')
    const args = [{ s16le: pcm }, DEFAULT_SPEECH_TRANSCRIPTION_OPTIONS, () => !signal.aborted] as const
    const { text } = yield* (target.kind === 'cloud'
      ? transcribeCloudPcm(prepared, target.provider, ...args, target.provider === 'openrouter' ? target.model : undefined)
      : transcribeEnvironmentPcm(prepared, ...args))
    return { dictation: { text: text.trim() } }
  }).pipe(Effect.provide(layerRemoteHttpClient(fetch))), { signal })
}
