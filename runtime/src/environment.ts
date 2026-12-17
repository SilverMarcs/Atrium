import { threadSource } from './threadSource.ts'
import { sidebarSource, threadShells, trackVisits } from './sidebarSource.ts'
import { workspaceCommands } from './workspaceCommands.ts'
import { imageUploader } from './attachments.ts'
import { layerRemoteHttpClient } from '../t3/packages/client-runtime/src/rpc/http.ts'
// One supervisor per authenticated Diffs channel. Swift owns routing, credentials
// and replacing a lost channel. T3 owns protocol negotiation, pings and state.
import { EnvironmentId, ORCHESTRATION_PROTOCOL_VERSION } from '@t3tools/contracts'
import * as Effect from 'effect/Effect'
import * as Option from 'effect/Option'
import * as Stream from 'effect/Stream'
import * as SubscriptionRef from 'effect/SubscriptionRef'
import * as Socket from 'effect/socket/Socket'
import * as Schema from 'effect/Schema'
import { Connectivity } from '../t3/packages/client-runtime/src/connection/connectivity.ts'
import { ConnectionWakeups } from '../t3/packages/client-runtime/src/connection/wakeups.ts'
import { ConnectionDriver } from '../t3/packages/client-runtime/src/connection/driver.ts'
import { PrimaryConnectionTarget } from '../t3/packages/client-runtime/src/connection/model.ts'
import { EnvironmentSupervisor, make as makeSupervisor } from '../t3/packages/client-runtime/src/connection/supervisor.ts'
import { make as makeSessions } from '../t3/packages/client-runtime/src/rpc/session.ts'
import { createProviderWorkspaceSnapshotRefreshAtomFamily, isProviderWorkspaceSnapshotScanning } from '../t3/packages/client-runtime/src/providerSkills.ts'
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

function environmentCache(storage) {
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

export function prepareConnection(connection: { environmentId: string; origin: string }) {
  const environmentId = EnvironmentId.make(connection.environmentId)
  const httpBaseUrl = connection.origin
  const wsBaseUrl = httpBaseUrl.replace(/^http:/, 'ws:')
  const target = new PrimaryConnectionTarget({ environmentId, label: 'T3 Code', httpBaseUrl, wsBaseUrl })
  return {
    target, environmentId, httpBaseUrl, label: target.label,
    httpAuthorization: null,
    socketUrl: wsBaseUrl + '/ws?orchestrationProtocol=' + ORCHESTRATION_PROTOCOL_VERSION,
  }
}

export function connect(connection, platform, ready, closed) {
  const prepared = prepareConnection(connection)
  const { target, environmentId } = prepared
  const run = Effect.gen(function* () {
    const subscription = {
      omitKeybindings: true, sparseSettings: true, providerStatusDeltas: true, modelCapabilityProfiles: true,
    }
    const sessions = yield* makeSessions(subscription).pipe(
      Effect.provideService(Socket.WebSocketConstructor, (address) => {
        const socket = platform.openSocket(address)
        socket.addEventListener('close', closed, { once: true })
        return socket
      }),
    )
    const driver = ConnectionDriver.of({
      preflight: () => Effect.succeed('unchecked'),
      checkHost: () => Effect.succeed('unchecked'),
      connect: (_, report) => Effect.gen(function* () {
        yield* report({ stage: 'opening', prepared })
        const session = yield* sessions.connect(prepared)
        yield* report({ stage: 'synchronizing', prepared, session })
        yield* session.ready
        return { prepared, session, refusedRouteIds: [] }
      }),
    })
    const entry = { target, profile: Option.none(), enabled: true }
    const supervisor = yield* makeSupervisor(entry, { initiallyDesired: true }).pipe(
      Effect.provideService(ConnectionDriver, driver),
      Effect.provideService(Connectivity, { status: Effect.succeed('online'), changes: Stream.never }),
      Effect.provideService(ConnectionWakeups, { changes: Stream.never }),
    )
    const services = Layer.merge(
      Layer.succeed(EnvironmentSupervisor, supervisor),
      Layer.succeed(EnvironmentCacheStore, environmentCache(platform.shellCache)),
    )
    const shell = yield* makeEnvironmentShellState().pipe(
      Effect.provide(services),
      // The companion has no direct HTTP origin. T3 falls back to the same RPC stream.
      Effect.provideService(ShellSnapshotLoader, { load: () => Effect.succeedNone }),
    )
    const session = yield* SubscriptionRef.changes(supervisor.session).pipe(
      Stream.filter(Option.isSome), Stream.runHead, Effect.map((s) => Option.getOrThrow(Option.getOrThrow(s))),
      Effect.timeout('30 seconds'),
    )
    const api = session.client
    // Each native connection holds one environment. The command scheduler,
    // optimistic lifecycle, triage queue and authoritative shell share it.
    const registry = AtomRegistry.make()
    yield* Effect.addFinalizer(() => Effect.sync(() => registry.dispose()))
    // This registry lasts for one supervisor. Git action streams run once,
    // while subscriptions follow that same supervisor until the channel closes.
    const runStream = (_, stream) => Stream.provideService(stream, EnvironmentSupervisor, supervisor)
    const environment = Layer.merge(services, Layer.succeed(EnvironmentRegistry, {
      entries: yield* SubscriptionRef.make(new Map([[environmentId, entry]])),
      run: (_, effect) => Effect.provideService(effect, EnvironmentSupervisor, supervisor),
      runStream,
      followStream: runStream,
    }))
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
        Effect.runPromise(listen, { signal: controller.signal }).catch((e) => {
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
    registry.subscribe(config, update)
    registry.subscribe(visible, update)
    registry.subscribe(source.status, update)
    yield* Effect.all([
      session.closed,
      Stream.runForEach(SubscriptionRef.changes(shell), (next) => Effect.sync(() => {
        registry.set(current, next)
        update()
      })),
    ], { concurrency: 'unbounded' })
  })
  return Effect.runPromise(run.pipe(Effect.scoped), { signal: platform.signal })
}
