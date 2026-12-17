import { DEFAULT_SPEECH_TRANSCRIPTION_OPTIONS, type ExecutionEnvironmentDescriptor } from '@t3tools/contracts'
import * as Effect from 'effect/Effect'
import { layerRemoteHttpClient } from '../t3/packages/client-runtime/src/rpc/http.ts'
import { getCloudSpeechKeys, transcribeCloudPcm } from '../t3/packages/client-runtime/src/voice-input/environment.ts'
import { prepareConnection } from './environment.ts'

// Check availability before starting the microphone. The provider key stays in T3.
export function dictate(
  connection: { environmentId: string; origin: string; descriptor?: ExecutionEnvironmentDescriptor },
  pcm: Uint8Array | undefined,
  signal: AbortSignal,
  fetch = globalThis.fetch,
) {
  const prepared = { ...prepareConnection(connection), descriptor: connection.descriptor }
  return Effect.runPromise(Effect.gen(function* () {
    if (!pcm) {
      const keys = yield* getCloudSpeechKeys(prepared)
      if (!keys.openai) throw Error('Add an OpenAI API key in T3 Code → Settings → Voice on the host Mac.')
      return { done: {} }
    }
    if (!pcm.length || pcm.length % 2 || pcm.length > 5 * 60 * 16000 * 2)
      throw Error('This recording cannot be transcribed. Try recording again.')
    const { text } = yield* transcribeCloudPcm(
      prepared, 'openai', { s16le: pcm }, DEFAULT_SPEECH_TRANSCRIPTION_OPTIONS, () => !signal.aborted,
    )
    return { dictation: { text: text.trim() } }
  }).pipe(Effect.provide(layerRemoteHttpClient(fetch))), { signal })
}
