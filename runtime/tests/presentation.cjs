const assert = require('node:assert/strict')
const contracts = process.env.DIFFS_TEST_CONTRACTS ? require(process.env.DIFFS_TEST_CONTRACTS) : undefined

// Observe the same messages as a WebKit client, checking each materialized
// page against the schema that generates its Swift counterpart.
module.exports = function presentation() {
  let catalog
  const pages = new Map()
  return event => {
    if (event.snapshot) catalog = event.snapshot
    if (event.sidebar) {
      assert.ok(catalog, 'a catalog must precede sidebar updates')
      assert.equal(event.sidebar.providers, undefined)
      event.snapshot = { ...catalog, ...event.sidebar }
    }
    if (event.snapshot) contracts?.checkSnapshot(event.snapshot)
    if (event.streamedMessages) {
      const page = pages.get(event.transcript)
      assert.ok(page, 'streaming requires a baseline')
      assert.equal(event.page, undefined)
      const messages = page.messages.slice()
      for (const row of event.streamedMessages) {
        const i = messages.findIndex(previous => previous.id === row.id)
        assert.ok(i >= 0 && messages[i].t3.streaming && row.t3.streaming)
        messages[i] = row
      }
      event.page = { ...page, messages }
    }
    if (event.page) {
      contracts?.checkPage(event.page)
      pages.set(event.transcript, event.page)
    }
    return event
  }
}
