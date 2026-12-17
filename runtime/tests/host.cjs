const { execFile, spawn } = require('node:child_process')
const { once } = require('node:events')
const fs = require('node:fs/promises')
const path = require('node:path')
const { promisify } = require('node:util')

// Compile the Mac's WebKit client with a test-only stdin/stdout driver.
async function buildHost(home) {
  const executable = path.join(home, 'TestHost')
  const shared = [
    'Client/Conversations/KeyedState', 'Client/Conversations/ConversationStore',
    'Runtime/Generated/T3Contracts', 'Protocol/Wire/WireTask', 'Protocol/Wire/WireWorkspace',
    'Protocol/Wire/WireCommand', 'Protocol/Models/TranscriptBlock', 'Protocol/Models/TranscriptMessage',
    'Protocol/Protocol/PendingPrompt', 'Runtime/T3WebClient', 'Runtime/Generated/T3Defaults',
    'Protocol/Protocol/HostProtocol', 'Protocol/Models/HostIcon', 'Protocol/Secure/PairingLink', 'Runtime/PromptStash',
  ]
  await promisify(execFile)('/usr/bin/swiftc', [
    '-swift-version', '6', '-default-isolation', 'MainActor', '-whole-module-optimization',
    ...shared.map(file => 'Shared/' + file + '.swift'),
    ...['T3LocalClient', 'T3Server'].map(file => 'macOS/Host/T3/' + file + '.swift'),
    'macOS/Host/Projects/HostStorage.swift', path.join(__dirname, 'PromptStashChecks.swift'),
    path.join(__dirname, 'ConversationStoreChecks.swift'), path.join(__dirname, 'main.swift'), '-o', executable,
  ], { cwd: path.resolve(__dirname, '../../App') })
  return executable
}

module.exports = async function startHost(t, home) {
  let child, exit
  t.after(async () => {
    child?.stdin.end()
    await exit
    await fs.rm(home, { recursive: true, force: true, maxRetries: 8 })
  })

  // Reproduce the flat Resources directory Xcode puts in Diffs.app. Keep it
  // outside the source tree so missing dependencies fail here too.
  const resources = path.join(home, 'Resources')
  await fs.mkdir(resources)
  const host = path.resolve(__dirname, '../../App/macOS/Host/T3')
  await fs.copyFile(path.join(host, 'T3Release.json'), path.join(resources, 'T3Release.json'))
  for (const file of ['T3DeviceStream.js', 'T3PreviewStream.js'])
    await fs.copyFile(path.join(host, 'Generated', file), path.join(resources, file))
  for (const file of ['T3Runtime.js', 'T3Stash.js'])
    await fs.copyFile(require.resolve('../../App/Shared/Runtime/Generated/' + file), path.join(resources, file))

  const bin = path.join(home, 'bin')
  await fs.mkdir(bin)
  // Only the scripted provider needs Node. Keep it off the host's PATH.
  const peer = await fs.readFile(path.join(__dirname, 'codex-peer.cjs'), 'utf8')
  // The extensionless executable can inherit "type": "module" from TMPDIR.
  await fs.writeFile(path.join(bin, 'package.json'), '{"type":"commonjs"}')
  await fs.writeFile(path.join(bin, 'codex'), peer.replace(/^#!.*/, '#!' + process.execPath), { mode: 0o755 })
  if (process.env.DIFFS_TEST_CLI) {
    const { version } = require(path.join(resources, 'T3Release.json'))
    const install = path.join(home, 'runtime', version)
    await fs.mkdir(install, { recursive: true })
    await fs.symlink(path.resolve(process.env.DIFFS_TEST_CLI), path.join(install, 't3'))
  }
  child = spawn(await buildHost(home), [], {
    cwd: home,
    stdio: ['pipe', 'pipe', 'inherit'],
    env: {
      HOME: home,
      PATH: bin + ':/usr/bin:/bin:/usr/sbin:/sbin',
    },
  })
  exit = once(child, 'exit')
  return { child, exit }
}
