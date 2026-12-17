import * as Effect from 'effect/Effect'
import { viewer } from './viewer.ts'
import { start } from './client.ts'
import { t3Http } from './http.ts'
import { access } from './access.ts'
import { environmentCache } from './environment.ts'
export * from './client.ts'

export function client(post, input, service) {
  const lifetime = new AbortController()
  const emit = value => post(JSON.stringify(value))
  let active, dispatch, notify
  const pending = []
  const stop = () => {
    active?.abort()
    lifetime.abort()
  }
  const fatal = error => {
    if (lifetime.signal.aborted) return
    stop()
    emit({ failure: error?._tag === 'ConnectionBlockedError'
      ? 'T3 rejected this connection. Check the server version and pair again if needed.'
      : 'Unable to connect to T3 Code. Check the host and pairing link.' })
  }
  const { origin, environmentId, version } = input
  const host = !!input.bearer
  const shellCache = host ? { read: () => service('readCache'), write: data => service('writeCache', data) } : undefined
  function changed(session, context) {
    notify = context.notify
    if (active) {
      active.abort()
      active = dispatch = undefined
      emit({ reconnecting: true })
    }
    if (!session) return
    active = new AbortController()
    const { signal } = active
    const { transfer } = context
    start({ origin, environmentId, version }, {
      ...context, session, host, desktop: input.deviceType === 'desktop', signal, shellCache, uuid: () => crypto.randomUUID(),
      emit: value => { if (!signal.aborted) emit(value) },
      fatal: error => { if (!signal.aborted) fatal(error) },
      viewer: input => viewer(origin, input, async method => {
        if (method !== 'mediaTicket') return service(method)
        const response = await transfer(origin + '/api/auth/websocket-ticket/media', { method: 'POST' })
        if (!response.ok) throw Error('Unable to open the viewer.')
        return (await response.json()).ticket
      }),
      fetch: transfer, ...t3Http(origin, transfer),
      ready(handle) {
        if (signal.aborted) return
        dispatch = handle
        for (const action of pending.splice(0)) dispatch(action)
      },
    })
  }
  Effect.runPromise(access(input, service, lifetime.signal, environmentCache(shellCache), changed).pipe(Effect.scoped),
    { signal: lifetime.signal }).catch(fatal)
  return Object.assign(action => dispatch ? dispatch(action) : pending.push(action), {
    stop, notify: reason => notify?.(reason)?.catch(fatal),
  })
}
