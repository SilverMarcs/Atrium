// T3 owns remote pairing, endpoint verification, proof generation, renewal and
// one-use RPC tickets. Only the Keychain persistence boundary is native.
import * as Effect from 'effect/Effect'
import * as Layer from 'effect/Layer'
import * as Option from 'effect/Option'
import * as Digest from 'effect/crypto/Digest'
import * as SecureRandom from 'effect/crypto/SecureRandom'
import { layerRemoteHttpClient } from '../t3/packages/client-runtime/src/rpc/http.ts'
import { preparePairingRegistration } from '../t3/packages/client-runtime/src/connection/onboarding.ts'
import * as Schema from 'effect/Schema'
import { ClientPresentation, CloudSession, PrimaryEnvironmentAuth, RelayDeviceIdentity, SshEnvironmentGateway } from '../t3/packages/client-runtime/src/platform/capabilities.ts'
import { layerSigner } from '../t3/packages/client-runtime/src/relay/dpopProof.ts'
import { ManagedRelayDpopSigner, ManagedRelayClient } from '../t3/packages/client-runtime/src/relay/managedRelay.ts'
import { RemoteEnvironmentAuthorization, layer as authorization } from '../t3/packages/client-runtime/src/authorization/service.ts'
import { RemoteDpopAccessTokenStore } from '../t3/packages/client-runtime/src/authorization/tokenStore.ts'
import { ConnectionCredentialStore } from '../t3/packages/client-runtime/src/connection/credentialStore.ts'
import { PrimaryConnectionRegistration, BearerConnectionRegistration } from '../t3/packages/client-runtime/src/connection/catalog.ts'
import { PrimaryConnectionTarget } from '../t3/packages/client-runtime/src/connection/model.ts'
import { ConnectionProfileStore } from '../t3/packages/client-runtime/src/connection/profileStore.ts'
import { PullRequestRoutingPermissions } from '../t3/packages/client-runtime/src/connection/pullRequestRoutingPermissions.ts'
import * as Persistence from '../t3/packages/client-runtime/src/platform/persistence.ts'
import * as Resolver from '../t3/packages/client-runtime/src/connection/resolver.ts'
import * as Driver from '../t3/packages/client-runtime/src/connection/driver.ts'
import * as Sessions from '../t3/packages/client-runtime/src/rpc/session.ts'
import * as Registry from '../t3/packages/client-runtime/src/connection/registry.ts'
import * as Socket from 'effect/socket/Socket'
import * as Stream from 'effect/Stream'
import * as SubscriptionRef from 'effect/SubscriptionRef'
import { Connectivity } from '../t3/packages/client-runtime/src/connection/connectivity.ts'
import { ConnectionWakeups } from '../t3/packages/client-runtime/src/connection/wakeups.ts'
import { ORCHESTRATION_PROTOCOL_VERSION } from '@t3tools/contracts'

import { EnvironmentSupervisor } from '../t3/packages/client-runtime/src/connection/supervisor.ts'

async function proofKey(saved?: JsonWebKey) {
  const algorithm = { name: 'ECDSA', namedCurve: 'P-256' }
  const key = saved
    ? await crypto.subtle.importKey('jwk', saved, algorithm, false, ['sign'])
    : (await crypto.subtle.generateKey(algorithm, true, ['sign', 'verify'])).privateKey
  const jwk = saved ?? await crypto.subtle.exportKey('jwk', key)
  const { kty, crv, x, y } = jwk
  return {
    jwk, publicJwk: { kty, crv, x, y },
    sign: (data: Uint8Array) => Effect.promise(async () =>
      new Uint8Array(await crypto.subtle.sign({ name: 'ECDSA', hash: 'SHA-256' }, key, data))),
  }
}

export const subscription = {
  omitKeybindings: true, sparseSettings: true, providerStatusDeltas: true, modelCapabilityProfiles: true,
}

// Each platform registration has its own credential and APNs device label.
// Re-pairing must not touch an existing session until its replacement is live.
export function access(input, service, signal: AbortSignal, cache, ready) {
  const { origin, environmentId, label, deviceType } = input
  // Device metadata describes authorship. Permissions come from the session.
  const creationSource = deviceType === 'mobile' ? 'mobile' : 'web'
  const metadata = { label, deviceType, os: deviceType === 'mobile' ? 'iOS' : 'macOS' }
  const wsBaseUrl = origin.replace(/^http/, 'ws')
  function request(url, init) {
    const req = new Request(url, init)
    if (new URL(req.url).origin !== origin) throw Error('Unexpected T3 endpoint.')
    return req
  }
  const raw = (url, init?) => fetch(request(url, init), { redirect: 'error', credentials: 'omit' })

  return Effect.gen(function* () {
    const saved = input.saved && JSON.parse(input.saved)
    const key = input.bearer ? undefined : yield* Effect.promise(() => proofKey(saved?.key))
    const network = yield* SubscriptionRef.make(input.bearer ? 'online' : input.network ?? 'unknown')
    const wake = yield* SubscriptionRef.make(null)
    const none = Effect.succeedNone
    const empty = Effect.succeed([])
    let registration, credential
    const platform = Layer.mergeAll(
      layerRemoteHttpClient(raw),
      Layer.succeed(Socket.WebSocketConstructor, address => {
        if (new URL(address).origin !== wsBaseUrl) throw Error('Unexpected T3 socket.')
        return new WebSocket(address)
      }),
      Layer.succeed(Connectivity, { status: SubscriptionRef.get(network), changes: SubscriptionRef.changes(network) }),
      Layer.succeed(ConnectionWakeups, { changes: SubscriptionRef.changes(wake).pipe(Stream.drop(1)) }),
      Layer.succeed(ClientPresentation, { metadata }),
      Layer.succeed(PrimaryEnvironmentAuth, { bearerToken: Effect.succeed(Option.fromNullishOr(input.bearer)) }),
      layerSigner({ keyStore: 'indexed-db', loadOrCreateKey: key ? Effect.succeed(key) : Effect.die('Local bearer session') }),
      Layer.succeed(CloudSession, { identity: none, clerkToken: Effect.die('No cloud sign-in') }),
      Layer.succeed(RelayDeviceIdentity, { deviceId: none }),
      Layer.succeed(ManagedRelayClient, Object.freeze({ relayUrl: '' })),
      Layer.succeed(RemoteDpopAccessTokenStore, { get: () => none, put: () => Effect.void, remove: () => Effect.void }),
      Layer.succeed(SshEnvironmentGateway, {}),
      Layer.succeed(PullRequestRoutingPermissions, { forget: () => Effect.void }),
      Layer.succeed(Persistence.EnvironmentCacheStore, cache),
      Layer.succeed(Persistence.EnvironmentOwnedDataCleanup, { clear: () => Effect.void }),
      // Keychain restores platform registrations. There are no server-discovered routes.
      Layer.succeed(Persistence.ConnectionTargetStore, { list: empty, listDisabled: empty, listPinned: empty, listRemoved: empty }),
      Layer.succeed(Persistence.ConnectionRegistrationStore, {}),
      Layer.succeed(ConnectionProfileStore, { get: () => none }),
      Layer.succeed(ConnectionCredentialStore, {
        get: () => Effect.sync(() => Option.fromNullishOr(credential)),
        put: (_, value) => Effect.tryPromise(async () => {
          if (value === credential) return
          await service('saveCredential', JSON.stringify({ key: key.jwk, registration: { ...registration, credential: value } }))
          credential = value
        }),
        remove: () => Effect.sync(() => { credential = undefined }),
      }),
    ).pipe(Layer.provideMerge(Layer.merge(SecureRandom.layerWebCrypto, Digest.layerWebCrypto)))
    const layers = Registry.layer.pipe(
      Layer.provideMerge(Driver.layer),
      Layer.provideMerge(Layer.merge(Resolver.layer, Sessions.layer(subscription))),
      Layer.provideMerge(authorization),
      Layer.provideMerge(platform),
    )
    yield* Effect.gen(function* () {
      const registry = yield* Registry.EnvironmentRegistry
      const signer = yield* ManagedRelayDpopSigner
      const auth = yield* RemoteEnvironmentAuthorization
      if (input.bearer) {
        registration = new PrimaryConnectionRegistration({
          target: new PrimaryConnectionTarget({ environmentId, label, httpBaseUrl: origin, wsBaseUrl }),
        })
      } else {
        registration = input.pairingCode
          ? yield* preparePairingRegistration({ host: origin, pairingCode: input.pairingCode, expectedEnvironmentId: environmentId })
          : Schema.decodeUnknownSync(BearerConnectionRegistration)(saved.registration)
        if (registration.credential._tag !== 'DpopConnectionCredential' ||
            registration.target.environmentId !== environmentId || new URL(registration.profile.httpBaseUrl).origin !== origin ||
            new URL(registration.profile.wsBaseUrl).origin !== wsBaseUrl) throw Error('Unexpected T3 registration.')
        if (saved) credential = registration.credential
      }
      yield* registry.reconcilePlatform([registration])
      yield* registry.start
      const supervisor = yield* registry.run(environmentId, EnvironmentSupervisor)
      const run = program => Effect.runPromise(program, { signal })
      const transfer = async (url, init?) => {
        const req = request(url, init)
        if (!new URL(req.url).pathname.startsWith('/api/assets/')) {
          if (!input.bearer) {
            const directConnection = Option.getOrThrow(await run(SubscriptionRef.get(supervisor.prepared))).httpAuthorization.directConnection
            const { accessToken } = await run(auth.authorizeDirectDpopHttp(directConnection))
            const proof = await run(signer.createProof({ method: req.method, url: req.url, accessToken }))
            req.headers.set('Authorization', 'DPoP ' + accessToken)
            req.headers.set('DPoP', proof)
          } else req.headers.set('Authorization', 'Bearer ' + input.bearer)
          req.headers.set('x-t3-orchestration-protocol', String(ORCHESTRATION_PROTOCOL_VERSION))
        }
        return raw(req)
      }
      const notify = reason => {
        if (reason === 'offline' || reason === 'online') {
          if (!input.bearer) return run(SubscriptionRef.set(network, reason))
        } else return run(SubscriptionRef.set(wake, reason))
      }
      yield* Effect.all([
        Stream.runForEach(SubscriptionRef.changes(supervisor.state), state =>
          state.phase === 'blocked' ? Effect.fail(state.lastFailure) : Effect.void),
        Stream.runForEach(SubscriptionRef.changes(supervisor.session), session =>
          Effect.sync(() => ready(Option.getOrUndefined(session), { supervisor, registry, transfer, notify, signer, auth, creationSource }))),
      ], { concurrency: 'unbounded' })
    }).pipe(Effect.provide(layers))
  })
}
