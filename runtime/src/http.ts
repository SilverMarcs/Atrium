// Use typed-array base64 in WebKit and support Node 22 in the test harness.
export const decode = (text: string) =>
  typeof Buffer === 'undefined' ? Uint8Array.fromBase64(text) : Buffer.from(text, 'base64')
export const encode = (bytes: Uint8Array) =>
  typeof Buffer === 'undefined' ? bytes.toBase64() : Buffer.from(bytes).toString('base64')

// Swift supplies authorization after checking the method, path and body.
export function t3Http(origin: string, fetch: typeof globalThis.fetch) {
  return {
    async upload(path: string, mimeType: string, data: string, signal: AbortSignal) {
      const response = await fetch(origin + path, {
        method: 'POST', headers: { 'Content-Type': mimeType }, body: decode(data),
        redirect: 'error', signal: AbortSignal.any([signal, AbortSignal.timeout(30000)]),
      })
      if (!response.ok) throw Error('Could not upload the T3 attachment.')
    },
    async attachment(relativeUrl: string) {
      const response = await fetch(origin + relativeUrl, {
        redirect: 'error', signal: AbortSignal.timeout(30000),
      })
      if (!response.ok) throw Error('Could not load the T3 attachment.')
      return encode(new Uint8Array(await response.arrayBuffer()))
    },
  }
}
