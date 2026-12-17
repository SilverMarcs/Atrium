# Diffs T3 notifications

This Worker only delivers iOS notifications. The Mac and companion connect directly through T3. Deploying this Worker creates a separate service and domain for Diffs T3, leaving the original Diffs deployment alone.

## Deploy

Use Node 22.18 or later and a Cloudflare account with access to the domain configured in `wrangler.toml`. Set the APNs team and iOS app bundle ID there. Supply an APNs provider key authorized for that app. Do not commit the key.

```sh
npm ci
npm run check
npm test
npx wrangler deploy
npx wrangler secret put APNS_KEY_ID
npx wrangler secret put APNS_PRIVATE_KEY < /path/to/AuthKey.p8
```

The app targets `https://diffs-t3-push.lynksphere.com`. If this changes, update `PushService.swift` too. Both Debug and Release use the same APNs topic. The APNs environment follows the app's registration and a rejected device token can be retried on the other environment.

## Delivery

- The Mac advertises a hash of its push key in its pairing QR. The iPhone advertises a fresh push address for each pairing in the T3 client label. T3 must preserve that label, so the Mac issues pairing credentials without a label override.
- Once T3 pairing succeeds and APNs supplies a token, the phone subscribes directly to the Worker. The phone authenticates registration and removal with a capability derived from its Keychain key and pairing nonce.
- For each alert or clear, the Mac looks up eligible device labels from T3. A Mac proves possession of the advertised key over HTTPS before it can send to a subscription. There is no broadcast endpoint.
- The Worker rate-limits requests by source IP before allocating storage. Each subscription stores the token, APNs environment, host ID, expiration and hourly send counter in one SQLite Durable Object. A token rejected by APNs is retired. Subscriptions expire 31 days after their last refresh.
- The Worker is trusted with notification capabilities. Its access checks do not attest the client app or prove ownership of an APNs token, so treat APNs tokens as sensitive. It sees alert content and destination IDs to deliver to Apple. It has no T3 keys, terminal access, project permissions or connection relay. Notification delivery is best effort. It does not block T3 connectivity.

## Verify

`npm test` signs test payloads using a disposable key and mocks APNs. To check delivery, pair a physical phone, allow notifications and background the app. Trigger a completion or approval on the Mac. Confirm that tapping the alert opens the correct task, then revoke the phone in T3 and verify that further alerts stop.
