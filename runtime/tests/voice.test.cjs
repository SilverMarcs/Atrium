const test = require('node:test')
const assert = require('node:assert/strict')
const { dictate } = require('../../App/Shared/Runtime/Generated/T3Runtime.js')

const connection = { environmentId: 'voice', origin: 'http://127.0.0.1:12345' }

test('dictation checks the host OpenAI key before capture and sends PCM only to the T3 voice endpoint', async t => {
  const requests = []
  let configured = false
  t.mock.method(globalThis, 'fetch', async (url, init) => {
    requests.push({ url: String(url), ...init })
    return Response.json(init.method === 'GET' ? { openai: configured, xai: false } : { text: '  hello  ' })
  })
  await assert.rejects(dictate(connection, undefined, t.signal), /OpenAI API key/)
  configured = true
  assert.deepEqual(await dictate(connection, undefined, t.signal), { done: {} })
  await assert.rejects(dictate(connection, Buffer.of(1), t.signal), /recording/)
  const pcm = Buffer.alloc(16000 * 2)
  assert.deepEqual(await dictate(connection, pcm, t.signal), { dictation: { text: 'hello' } })
  assert.deepEqual(requests.map(r => [r.method, r.url]), [
    ['GET', connection.origin + '/api/voice/cloud/keys'],
    ['GET', connection.origin + '/api/voice/cloud/keys'],
    ['POST', connection.origin + '/api/voice/cloud/openai/transcribe'],
  ])
  for (const r of requests) {
    assert.equal(new Headers(r.headers).get('authorization'), null)
    assert.equal(r.redirect, 'error')
  }
  const upload = requests.at(-1)
  assert.equal(new Headers(upload.headers).get('content-type'), 'application/octet-stream')
  assert.ok(upload.body.byteLength >= pcm.length)
})
