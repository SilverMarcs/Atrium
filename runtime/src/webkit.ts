// The native transport owns the bearer and the network connection on every device.
import { viewer } from './viewer.ts'
import { start, ORCHESTRATION_PROTOCOL_VERSION } from './client.ts'
import { decode, encode, t3Http } from './http.ts'
export * from './client.ts'

type Host = {
  origin: string
  version: string
  service: (method: string, value?: string) => Promise<string>
}

export function client(post: (message: string) => void, transport: (packet: Record<string, string>) => void, host?: Host) {
  const emit = (value) => post(JSON.stringify(value))
  const fatal = (error) => emit({ failure: String(error?.message ?? error).slice(0, 500) })
  let socket: Transport
  let dispatch
  const pending = new Map()
  const uuid = () => {
    const bytes = crypto.getRandomValues(new Uint8Array(16))
    bytes[6] = (bytes[6] & 15) | 64
    bytes[8] = (bytes[8] & 63) | 128
    return Array.from(bytes, (n, i) => ([4,6,8,10].includes(i) ? '-' : '') + n.toString(16).padStart(2,'0')).join('')
  }

  const origin = host?.origin ?? 'http://127.0.0.1'
  const lifetime = new AbortController()
  const transfer: typeof fetch = async (input, init) => {
    const request = new Request(input, init)
    const url = new URL(request.url)
    if (url.origin !== origin || url.username || url.password) throw Error('Invalid T3 endpoint.')
    const body = request.body ? encode(new Uint8Array(await request.arrayBuffer())) : undefined
    const { method, signal } = request
    signal.throwIfAborted()
    const id = uuid()
    const path = url.pathname + url.search
    const http = JSON.stringify({
      id, method, path, contentType: request.headers.get('content-type'), body,
    })
    // Five minutes of PCM16 and T3's largest supported image both fit.
    if (http.length >= 16 * 1024 * 1024) throw Error('T3 upload exceeds the connection limit.')
    return new Promise<Response>((resolve, reject) => {
      function abort() {
        pending.delete(id)
        reject(signal.reason)
      }
      pending.set(id, ({ status, body, contentType }) => {
        signal.removeEventListener('abort', abort)
        if (!status) return reject(Error('Could not reach the T3 endpoint.'))
        resolve(new Response(body ? decode(body) : null, {
          status, headers: contentType ? { 'content-type': contentType } : {},
        }))
      })
      signal.addEventListener('abort', abort, { once: true })
      transport({ http })
    })
  }

  class Transport extends EventTarget {
    readyState = 0
    send(text: string) {
      if (this.readyState !== 1 || typeof text !== 'string') throw Error('Invalid T3 socket write.')
      transport({ frame: text })
    }
    close() {
      if (this.readyState === 3) return
      this.readyState = 3
      lifetime.abort()
      this.dispatchEvent(new CloseEvent('close'))
    }
  }
  const connect = (environmentId: string) => start({ origin, environmentId, version: host?.version }, {
    host: !!host,
    ...(host && {
      installRunner: () => host.service('installRunner'),
      shellCache: {
        read: () => host.service('readCache'),
        write: (data: string) => host.service('writeCache', data),
      },
      viewer: input => viewer(origin, input, host.service),
    }),
    emit, fatal, uuid,
    openSocket() {
      if (socket) throw Error('Reconnect the T3 session.')
      socket = new Transport()
      setTimeout(() => {
        socket.readyState = 1
        socket.dispatchEvent(new Event('open'))
      }, 0)
      return socket
    },
    signal: lifetime.signal, fetch: transfer,
    ...t3Http(origin, transfer),
    ready(handle) { dispatch = handle },
  })

  transport({ open: String(ORCHESTRATION_PROTOCOL_VERSION) })
  return (input) => {
    if (input.open) {
      connect(input.open)
    } else if (input.frame != null) {
      socket.dispatchEvent(new MessageEvent('message', { data: input.frame }))
    } else if (input.http) {
      const reply = JSON.parse(input.http)
      const complete = pending.get(reply.id)
      pending.delete(reply.id)
      complete?.(reply)
    } else if (input.request) {
      dispatch(input)
    }
  }
}
