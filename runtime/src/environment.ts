import { ManagedRelayDpopSigner } from '../t3/packages/client-runtime/src/relay/managedRelay.ts'
import { RemoteEnvironmentAuthorization } from '../t3/packages/client-runtime/src/authorization/service.ts'
import { subscription } from './access.ts'
import { threadSource } from './threadSource.ts'
import { sidebarSource, threadShells, trackVisits } from './sidebarSource.ts'
import { workspaceCommands } from './workspaceCommands.ts'
import { imageUploader } from './attachments.ts'
import { layerRemoteHttpClient } from '../t3/packages/client-runtime/src/rpc/http.ts'
// A native view follows a single authenticated T3 environment.
import { EnvironmentId, ORCHESTRATION_PROTOCOL_VERSION } from '@t3tools/contracts'
import * as Effect from 'effect/Effect'
import * as Option from 'effect/Option'
import * as Stream from 'effect/Stream'
import * as SubscriptionRef from 'effect/SubscriptionRef'
import * as Schema from 'effect/Schema'
import { PrimaryConnectionTarget } from '../t3/packages/client-runtime/src/connection/model.ts'
import { EnvironmentSupervisor } from '../t3/packages/client-runtime/src/connection/supervisor.ts'
import { createProviderWorkspaceSnapshotRefreshAtomFamily, isProviderWorkspaceSnapshotScanning } from '../t3/packages/client-runtime/src/providerSkills.ts'
import { createAuthEnvironmentAtoms } from '../t3/packages/client-runtime/src/state/auth.ts'
import { createServerEnvironmentAtoms } from '../t3/packages/client-runtime/src/state/server.ts'
import { makeEnvironmentShellState } from '../t3/packages/client-runtime/src/state/shell.ts'
import { fetchEnvironmentThreadHistoryPage } from '../t3/packages/client-runtime/src/state/threadHistoryHttp.ts'
import { fetchEnvironmentBoundedThreadSnapshot } from '../t3/packages/client-runtime/src/state/boundedThreadSnapshotHttp.ts'
import { ShellSnapshotLoader } from '../t3/packages/client-runtime/src/state/shellSnapshotHttp.ts'
import { EnvironmentCacheStore } from '../t3/packages/client-runtime/src/platform/persistence.ts'
import { makeStoredShellSnapshotEncoder } from '../t3/packages/client-runtime/src/platform/shellCacheEncoding.ts'
import { StoredOrchestrationShellSnapshot, ORCHESTRATION_CACHE_SCHEMA_VERSION } from '../t3/packages/client-runtime/src/platform/orchestrationCache.ts'
import { AsyncResult, Atom, AtomRegistry } from 'effect/reactivity'
import * as Layer from 'effect/Layer'
import * as SecureRandom from 'effect/crypto/SecureRandom'
import { EnvironmentRegistry } from '../t3/packages/client-runtime/src/connection/registry.ts'
import { createOutbox } from './outbox.ts'
import { layer as pullRequestDiffLayer } from '../t3/packages/client-runtime/src/state/pullRequestDiffHttp.ts'
import { createThreadEnvironmentAtoms } from '../t3/packages/client-runtime/src/state/threadCommands.ts'

export function environmentCache(storage) {
  const encode = makeStoredShellSnapshotEncoder()
  const decode = Schema.decodeUnknownEffect(Schema.fromJsonString(StoredOrchestrationShellSnapshot))
  return {
    // Always use the live server's settings and provider capabilities.
    loadServerConfig: () => Effect.succeedNone,
    // T3's per-thread resume atoms keep recent snapshots in memory only.
    loadThread: () => Effect.succeedNone,
    saveThread: () => Effect.void,
    removeThread: () => Effect.void,
    // The native branch picker uses live readRefs, with no persisted ref list.
    clearVcsRefs: () => Effect.void,
    saveServerConfig: () => Effect.void,
    loadShell: (environmentId) => !storage ? Effect.succeedNone : Effect.gen(function* () {
      const cached = yield* Effect.tryPromise(() => storage.read())
      const entry = yield* decode(cached)
      return entry.environmentId === environmentId
        ? Option.some({ ...entry.snapshot, origin: entry.origin })
        : Option.none()
    }).pipe(Effect.catch(() => Effect.succeedNone)),
    saveShell: (environmentId, snapshot, origin) => !storage ? Effect.void : Effect.gen(function* () {
      const data = yield* encode({ environmentId, snapshot, schemaVersion: ORCHESTRATION_CACHE_SCHEMA_VERSION,
        ...(origin ? { origin } : {}) })
      yield* Effect.tryPromise(() => storage.write(data))
    }).pipe(Effect.catch(() => Effect.void)),
  }
}

export function prepareConnection(connection: { environmentId: string; origin: string; socketUrl?: string }) {
  const environmentId = EnvironmentId.make(connection.environmentId)
  const httpBaseUrl = connection.origin
  const wsBaseUrl = httpBaseUrl.replace(/^http/, 'ws')
  const target = new PrimaryConnectionTarget({ environmentId, label: 'T3 Code', httpBaseUrl, wsBaseUrl })
  return {
    target, environmentId, httpBaseUrl, label: target.label,
    httpAuthorization: null,
    socketUrl: connection.socketUrl ?? wsBaseUrl + '/ws?orchestrationProtocol=' + ORCHESTRATION_PROTOCOL_VERSION,
  }
}

export function connect(connection, platform, ready) {
  const prepared = prepareConnection(connection)
  const { environmentId } = prepared
  const run = Effect.gen(function* () {
    const { supervisor, registry: environments, session } = platform
    const services = Layer.mergeAll(
      Layer.succeed(EnvironmentSupervisor, supervisor),
      Layer.succeed(ManagedRelayDpopSigner, platform.signer),
      Layer.succeed(RemoteEnvironmentAuthorization, platform.auth),
      Layer.succeed(EnvironmentCacheStore, environmentCache(platform.shellCache)),
    )
    const shell = yield* makeEnvironmentShellState().pipe(
      Effect.provide(services),
      Effect.provideService(ShellSnapshotLoader, { load: () => Effect.succeedNone }),
    )
    const api = session.client
    // Each native connection holds one environment. The command scheduler,
    // optimistic lifecycle, triage queue and authoritative shell share it.
    const registry = AtomRegistry.make()
    yield* Effect.addFinalizer(() => Effect.sync(() => registry.dispose()))
    const environment = Layer.merge(services, Layer.succeed(EnvironmentRegistry, environments))
    const http = layerRemoteHttpClient(platform.fetch)
    const runtime = Atom.runtime(Layer.mergeAll(
      environment,
      pullRequestDiffLayer.pipe(Layer.provide(http)),
      // Guarded T3 commands read this channel's session scopes, including on companions.
      http,
      SecureRandom.layerWebCrypto,
    ))
    const server = createServerEnvironmentAtoms(runtime, { ...subscription, initialConfigValueAtom: () => Atom.make(null) })
    const config = server.configValueAtom(environmentId)
    const workspaceSnapshot = createProviderWorkspaceSnapshotRefreshAtomFamily({
      providers: server.providersValueAtom, refreshProviders: server.refreshProviders,
    })
    const current = Atom.make(yield* SubscriptionRef.get(shell))
    const source = sidebarSource(runtime, registry, current, environmentId)
    const snapshot = source.snapshot
    const status = Atom.make(get => get(current).status)
    const history = Atom.make(get => get(current).commandHistory)
    const commands = createThreadEnvironmentAtoms(runtime, () => snapshot, () => status, () => history)

    const visible = commands.snapshotAtom(environmentId)
    const shells = threadShells(environmentId, visible, current, source.familyAtom)
    const followThread = yield* threadSource(Layer.merge(environment, http), registry, environmentId, shells)
    const workspace = workspaceCommands(runtime, snapshot)
    const upload = imageUploader(runtime, registry, environmentId, platform.upload)
    const request = effect => Effect.runPromise(effect.pipe(Effect.timeout('90 seconds')), { signal: platform.signal })
    let publish
    ready({
      source, followThread,
      // An action can target a thread with no open timeline on this device.
      boundedThread: threadId => request(fetchEnvironmentBoundedThreadSnapshot({
        prepared, threadId, signer: Option.none(),
      }).pipe(Effect.provide(http))),
      historyPage: (threadId, cursor, workAnchor) => request(fetchEnvironmentThreadHistoryPage({
        prepared, threadId, cursor, throughEntryId: workAnchor, view: workAnchor ? 'work' : undefined,
        deferTurns: false, signer: Option.none(),
      }).pipe(Effect.provide(http))),
      presentedThreads: () => registry.get(shells.threadShellsAtom),
      // T3 shares scans across callers and owns TTLs, partial snapshots and retries.
      // Keep the atom mounted until a catalog arrives or fall back to cached skills.
      workspaceProvider: (instanceId, cwd) => request(AtomRegistry.toStream(registry,
        workspaceSnapshot({ environmentId, instanceId, cwd })).pipe(
        Stream.filter(state => !isProviderWorkspaceSnapshotScanning(state)),
        Stream.runHead, Effect.timeoutOption('12 seconds'),
        Effect.map(() => registry.get(config)?.providers.find(p => p.instanceId === instanceId)),
      )),
      uploadImages: (images, existing?) => images.length ? request(upload(images, existing)) : [],
      // T3 owns stream sharing, status deltas and reconnection for each checkout.
      observeStatus: (cwd, receive) => registry.subscribe(
        workspace.status({ environmentId, input: { cwd, omitWorkingTreeFiles: false } }),
        state => {
          if (AsyncResult.isSuccess(state)) receive(state.value)
          else if (AsyncResult.isFailure(state)) receive(null)
        },
        { immediate: true },
      ),
      activity: trackVisits(registry, current, shells, environmentId, commands.visit),
      search: (query, hostName) => request(source.search(query, hostName)),
      deliver: createOutbox({ registry, environmentId, source, status, config, supervisor, commands, request }),
      command: (name, input) => request((commands[name] ?? workspace[name]).run(registry, { environmentId, input })),
      subscribe: (callback) => { publish = callback },
      call: (name, payload = {}) => request(api[name](payload)),
      watch: (name, payload, next, fail) => {
        const controller = new AbortController()
        const listen = Stream.runForEach(api[name](payload), (value) => Effect.sync(() => next(value)))
        Effect.runPromise(listen, { signal: AbortSignal.any([controller.signal, platform.signal]) }).catch((e) => {
          if (!controller.signal.aborted && !platform.signal?.aborted) fail(e)
        })
        return () => controller.abort()
      },
    })
    let last
    function update() {
      const settings = registry.get(config)
      if (!settings || registry.get(current).status !== 'live') return
      const snapshot = registry.get(visible)
      if (!snapshot) return
      const older = registry.get(source.status)
      if (last?.snapshot === snapshot && last.settings === settings && last.older === older) return
      last = { snapshot, settings, older }
      publish(snapshot, settings, older)
    }
    if (platform.host) {
      // Live connections belong to the running server. Keep pairing credentials inside T3.
      const auth = createAuthEnvironmentAtoms(runtime)
      registry.subscribe(auth.accessChanges({ environmentId, input: null }), state => {
        const sessions = AsyncResult.isSuccess(state) ? state.value.payload.clientSessions : undefined
        platform.emit({ presence: { connected: sessions?.filter(s => s.connected).map(s => s.sessionId) } })
      }, { immediate: true })
    }
    registry.subscribe(config, update)
    registry.subscribe(visible, update)
    registry.subscribe(source.status, update)
    yield* Stream.runForEach(SubscriptionRef.changes(shell), next => Effect.sync(() => {
      registry.set(current, next)
      update()
    }))
  })
  return Effect.runPromise(run.pipe(Effect.scoped), { signal: platform.signal })
}
