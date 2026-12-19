// Run with Node's built-in TypeScript support. Source, dependencies and
// intermediate artifacts live together in one disposable directory.
import { execFileSync, spawnSync } from 'node:child_process'
import { createHash } from 'node:crypto'
import {
  copyFileSync, cpSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, rmSync, symlinkSync, writeFileSync,
} from 'node:fs'
import { createRequire } from 'node:module'
import { tmpdir } from 'node:os'
import { join, resolve } from 'node:path'
import { parseArgs } from 'node:util'
import type { BuildOptions } from 'esbuild'

const root = resolve(import.meta.dirname, '..')
const host = join(root, 'App/macOS/Host/T3')
const shared = join(root, 'App/Shared/Runtime/Generated')
const generated = join(host, 'Generated')
const { values, positionals: [action] } = parseArgs({
  allowPositionals: true,
  options: { archive: { type: 'string' } },
})
if (!['build', 'check', 'test'].includes(action)) throw Error('Expected build, check or test.')
const scratch = mkdtempSync(join(tmpdir(), 'diffs-runtime-'))
const deps = join(scratch, 'node_modules')
const require = createRequire(join(scratch, 'package.json'))

function install() {
  for (const file of ['package.json', 'package-lock.json'])
    copyFileSync(join(import.meta.dirname, file), join(scratch, file))
  execFileSync('npm', ['ci', '--ignore-scripts', '--no-audit', '--no-fund', '--prefer-offline'], {
    cwd: scratch, stdio: 'inherit',
  })
}

function upstream() {
  const { version, sourceSHA256 } = JSON.parse(readFileSync(join(host, 'T3Release.json'), 'utf8'))
  const archive = join(scratch, 'source.tar.gz')
  if (values.archive) copyFileSync(values.archive, archive)
  else execFileSync('curl', [
    '-fLsS', '--retry', '2', '--max-time', '300',
    'https://codeload.github.com/pingdotgg/t3code/tar.gz/refs/tags/v' + version, '-o', archive,
  ])
  if (createHash('sha256').update(readFileSync(archive)).digest('hex') !== sourceSHA256)
    throw Error('T3 Code source checksum mismatch for ' + version)
  const t3 = join(scratch, 't3')
  mkdirSync(t3)
  execFileSync('tar', ['-xzf', archive, '--strip-components=1', '-C', t3])
  // Use the same patch parser (including quoted paths) as T3's mobile review.
  const diffs = join(deps, '@pierre/diffs')
  const patch = '@pierre__diffs@' + require('./node_modules/@pierre/diffs/package.json').version + '.patch'
  execFileSync('patch', ['-p1', '-i', join(t3, 'patches', patch)], { cwd: diffs })
  mkdirSync(join(deps, '@t3tools'))
  for (const name of readdirSync(join(t3, 'packages')))
    symlinkSync(join(t3, 'packages', name), join(deps, '@t3tools', name))
  for (const dir of ['src', 'host'])
    cpSync(join(import.meta.dirname, dir), join(scratch, dir), { recursive: true })
}

function verifyCalls(modes: ReadonlyMap<string, string>, commands: ReadonlySet<string>) {
  const methods = new Set<string>()
  const used = new Set<string>()
  for (const dir of ['src', 'host']) {
    for (const file of readdirSync(join(scratch, dir), { recursive: true })) {
      if (!file.endsWith('.ts')) continue
      const source = readFileSync(join(scratch, dir, file), 'utf8')
      for (const [, mode, , name] of source.matchAll(/(?:\.(call|watch)\(\s*|case\s+)(['"])([\w.]+)\2/g)) {
        // The viewer forwards dotted request names through a switch.
        if (!mode && !name.includes('.')) continue
        if (!modes.has(name)) throw Error('T3 no longer exposes ' + name)
        if (modes.get(name) !== (mode ?? 'call')) throw Error('T3 requires ' + modes.get(name) + ' for ' + name)
        methods.add(name)
      }
      // Client actions use send() as shorthand for api.command().
      for (const [, name] of source.matchAll(/(?:\bapi\.command|\bsend)\(\s*['"](\w+)['"]/g)) {
        if (!commands.has(name)) throw Error('Missing T3 client command ' + name)
        used.add(name)
      }
    }
  }
  console.log('Verified ' + methods.size + ' RPC names and streaming modes and ' + used.size + ' T3 client commands.')
}

async function build() {
  const { buildSync, build: compile }: typeof import('esbuild') = require('esbuild')
  copyFileSync(join(import.meta.dirname, 'swift.ts'), join(scratch, 'swift.ts'))
  buildSync({
    absWorkingDir: scratch, bundle: true, tsconfigRaw: {}, platform: 'node', target: 'node22',
    entryPoints: ['swift.ts'], outfile: 'swift.cjs',
  })
  const packages = new Set<string>()
  const outputs = new Map<string, Uint8Array | string>()
  const contracts = require('./swift.cjs')
  verifyCalls(contracts.rpcModes, contracts.commandNames())
  outputs.set(join(shared, 'T3Contracts.swift'), contracts.swift)
  outputs.set(join(shared, 'T3Defaults.swift'), contracts.defaults)
  outputs.set(join(shared, 'AppleSpeechEngine.swift'), readFileSync(join(scratch, 't3/native/apple-speech/AppleSpeechEngine.swift')))
  async function bundle(entry: string, output: string, options: BuildOptions) {
    const result = await compile({
      ...options, absWorkingDir: scratch, entryPoints: [entry], tsconfigRaw: {},
      bundle: true, minify: true, write: false, metafile: true,
    })
    if (options.platform === 'browser' && Object.values(result.metafile.outputs).some(o => o.imports.length))
      throw Error('Unexpected runtime dependency in ' + entry)
    outputs.set(output, result.outputFiles[0].contents)
    for (const source of Object.keys(result.metafile.inputs)) {
      const dir = source.match(/^(.*node_modules\/(?:@[^/]+\/)?[^/]+)/)?.[1]
      if (dir) packages.add(dir)
    }
  }

  // Reuse the web coordinator without importing its React and desktop presentation.
  const coordinator = readFileSync(join(scratch, 't3/apps/web/src/components/ThreadNotificationCoordinator.tsx'), 'utf8')
  const watcher = coordinator.match(/  const observeThreads = [\s\S]+?  const watchEnvironment = [\s\S]+?(?=  const syncEnvironments = )/)?.[0]
  const title = coordinator.match(/    const title =\s+kind === "completion"[\s\S]+?;/)?.[0]
  if (!watcher || !title) throw Error('Review T3 thread notification coordinator.')
  const adapter = join(scratch, 'src/notifications.ts')
  writeFileSync(adapter, readFileSync(adapter, 'utf8')
    .replace('/* T3 title */', () => title).replace('/* T3 watcher */', () => watcher))

  await bundle('src/webkit.ts', join(shared, 'T3Runtime.js'), {
    alias: { 'gt-react': './src/mobileMessages.ts', 'gt-react-native': './src/mobileMessages.ts' },
    platform: 'neutral', mainFields: ['module', 'main'], target: 'safari18',
    format: 'iife', globalName: 'DiffsRuntime',
    footer: { js: 'if(typeof module!=="undefined")module.exports=DiffsRuntime;' },
  })
  // The web stash needs its attachment schemas but none of the composer or React UI.
  await bundle('src/stash.ts', join(shared, 'T3Stash.js'), {
    platform: 'browser', target: 'safari26', globalName: 'T3Stash', define: { global: 'globalThis' },
    plugins: [{ name: 't3-stash', setup(builder) {
      builder.onLoad({ filter: /\/promptStashStore\.ts$/ }, ({ path }) => ({
        loader: 'ts', contents: readFileSync(path, 'utf8')
          .replace('import { create } from "zustand"', 'import { createStore as create } from "zustand/vanilla"'),
      }))
      builder.onLoad({ filter: /\/composerDraftStore\.ts$/ }, ({ path }) => {
        const source = readFileSync(path, 'utf8')
        const schemas = source.match(/export const PersistedComposer(?:Image|File)Attachment = Schema\.Struct\(\{[^}]+\}\);/g)
        if (schemas?.length !== 2) throw Error('Review T3 stash attachment schemas.')
        return { loader: 'ts', contents: [
          'import * as Schema from "effect/Schema"',
          'import { EnvironmentId, PastedTextAttachmentSource, SnapShotSource } from "@t3tools/contracts"',
          ...schemas,
        ].join('\n') }
      })
      builder.onResolve({ filter: /^@tanstack\/react-pacer$/ }, ({ path }) =>
        ({ path, external: true, sideEffects: false }))
    } }],
  })
  // Expose the web client's private storage helpers at build time only.
  // Tree-shake React hooks and the web UI. A surviving import fails the build.
  await bundle('host/preferences.ts', join(generated, 'T3Preferences.js'), {
    platform: 'browser', target: 'safari26', globalName: 'T3Preferences',
    plugins: [{ name: 't3-preferences', setup(builder) {
      builder.onLoad({ filter: /\/(voiceConsent|clientPersistenceStorage)\.ts$/ }, ({ path }) => {
        const names = path.endsWith('voiceConsent.ts')
          ? 'AUDIO_KEY, activeChoice, decodeChoice, pendingGrant, readSaveMarker, savedKey'
          : 'CLIENT_SETTINGS_STORAGE_KEY'
        return { loader: 'ts', contents: readFileSync(path, 'utf8') + '\nexport { ' + names + ' }' }
      })
      builder.onResolve({ filter: /^(react|\.\.\/lib\/utils)$/ }, ({ path }) =>
        ({ path, external: true, sideEffects: false }))
    } }],
  })
  for (const [name, path] of [
    ['T3PreviewStream', 't3/apps/mobile/src/features/browser/preview-stream.browser.ts'],
    ['T3DeviceStream', 'host/deviceStream.ts'],
  ]) {
    await bundle(path, join(shared, name + '.js'), {
      platform: 'browser', target: 'safari26', globalName: name,
      // Let the device host press buttons by HID usage, which T3 has no call for.
      plugins: [{ name: 't3-device-buttons', setup(builder) {
        builder.onLoad({ filter: /\/device\/stream\.ts$/ }, ({ path }) => {
          const source = readFileSync(path, 'utf8')
          const press = 'pressButton: (pressed) => {'
          if (source.split(press).length !== 2) throw Error('Review T3 device buttons.')
          return { loader: 'ts', contents: source.replace(press, press +
            '\nif (typeof pressed === "object") return send(taggedJson(IOS_MSG_BUTTON, pressed));') }
        })
      } }],
    })
  }

  const notices = [readFileSync(join(scratch, 't3/LICENSE'), 'utf8')]
  for (const dir of [...packages].sort()) {
    const { name, version } = require('./' + dir + '/package.json')
    const licenses = readdirSync(join(scratch, dir)).filter(file => /^licen[cs]e/i.test(file))
    if (!licenses.length) throw Error('Missing license for ' + name)
    notices.push(name + ' ' + version)
    for (const file of licenses) notices.push(readFileSync(join(scratch, dir, file), 'utf8'))
  }
  outputs.set(join(shared, 'T3Runtime-LICENSE.txt'), notices.join('\n').trimEnd() + '\n')
  for (const dir of [shared, generated]) mkdirSync(dir, { recursive: true })
  for (const [path, contents] of outputs) writeFileSync(path, contents)
}

function test() {
  const files = readdirSync(join(import.meta.dirname, 'tests')).filter(file => file.endsWith('.test.cjs'))
  const result = spawnSync(process.execPath, ['--test', ...files.map(file => join('tests', file))], {
    cwd: import.meta.dirname, stdio: 'inherit',
    env: { ...process.env, DIFFS_TEST_REPOSITORY: root,
      DIFFS_TEST_CONTRACTS: action === 'check' ? join(scratch, 'swift.cjs') : '', NODE_PATH: deps },
  })
  if (result.error) throw result.error
  process.exitCode = result.status ?? 1
}

try {
  install()
  if (action !== 'test') {
    upstream()
    await build()
  }
  if (action !== 'build') test()
} finally {
  rmSync(scratch, { recursive: true, force: true })
}
