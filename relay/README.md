# Diffs relay

This Cloudflare Worker connects the Diffs iPhone app or another Mac to a
host Mac and sends the host's task alerts to phones through APNs. The apps
connect to `wss://atrium-relay.lynksphere.com` (`HostProtocol.relayURL`).
See `src/index.ts` for the protocol.

## Deploy

```sh
npm ci
npx wrangler deploy
```

APNs needs a token-based key (`.p8`) from the J52QUTREBS team that can send
to `com.SilverMarcs.Atrium`. Set it once as Worker secrets:

```sh
npx wrangler secret put APNS_KEY_ID
npx wrangler secret put APNS_PRIVATE_KEY < /path/to/AuthKey_XXXXXXXXXX.p8
```

`APNS_TEAM_ID` and `APNS_TOPIC` are plain variables in `wrangler.toml`. Each
push names the environment its token came from (debug builds use sandbox), and
the relay retries the other environment if APNs rejects the token.

`npm run check` type-checks the Worker.
