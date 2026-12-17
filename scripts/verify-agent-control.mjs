import assert from 'node:assert/strict'
import { spawn, spawnSync } from 'node:child_process'
import { randomUUID } from 'node:crypto'
import { copyFileSync, mkdirSync, readFileSync, realpathSync, rmSync, statSync, writeFileSync } from 'node:fs'
import { homedir } from 'node:os'
import { dirname, join } from 'node:path'
import { pathToFileURL } from 'node:url'
import { once } from 'node:events'
import { createInterface } from 'node:readline'

const [executable, launcher, app, media] = process.argv.slice(2)
const offline = launcher === '--offline'
assert.ok(executable && (offline ? !app && !media : launcher && app && media),
  'Pass the bundled executable and --offline, or pass the executable, app launcher, installed app and recording fixture')

const domain = 'com.bubkoo.kap2'
const key = 'allowLocalAgentAccess'
const appVersion = JSON.parse(readFileSync(new URL('../src-tauri/tauri.conf.json', import.meta.url), 'utf8')).version
const recordingID = randomUUID().toUpperCase()
const recoveryFolder = join(homedir(), 'Movies', 'Kap2', '.recovery', recordingID)
const output = offline ? null : join(realpathSync(dirname(dirname(app))), 'agent-recording.mp4')

function run(program, args) {
  const result = spawnSync(program, args, { encoding: 'utf8', timeout: 40_000 })
  assert.ifError(result.error)
  return result
}

function requireSuccess(program, args) {
  const result = run(program, args)
  assert.equal(result.status, 0, result.stdout + result.stderr)
}

function createRecording() {
  copyFileSync(media, output)
  const stamp = statSync(output, { bigint: true })
  const seconds = stamp.mtimeNs / 1_000_000_000n
  const nanoseconds = stamp.mtimeNs % 1_000_000_000n
  const url = pathToFileURL(output).href
  // Keep the inode as a JSON integer without rounding through a JavaScript number.
  const journal = JSON.stringify({
    version: 1,
    id: recordingID,
    createdAt: 0,
    destination: url,
    phase: 'saved',
    parts: [],
    addedToHistory: true,
    assetID: randomUUID().toUpperCase(),
    automation: { targetID: randomUUID().toUpperCase(), durationSeconds: 3 },
    output: {
      url,
      stamp: {
        device: JSON.rawJSON(String(stamp.dev)),
        inode: JSON.rawJSON(String(stamp.ino)),
        size: JSON.rawJSON(String(stamp.size)),
        seconds: JSON.rawJSON(String(seconds)),
        nanoseconds: JSON.rawJSON(String(nanoseconds)),
      },
    },
  })
  mkdirSync(recoveryFolder, { recursive: true, mode: 0o700 })
  writeFileSync(join(recoveryFolder, 'session.json'), journal)
}

function expectRecording(recording) {
  assert.equal(recording.recording_id, recordingID)
  assert.equal(recording.state, 'saved')
  assert.equal(recording.path, output)
}

function verifyCLI(allowed) {
  const cli = run(executable, ['recording', recordingID, '--json'])
  assert.equal(cli.status, allowed ? 0 : 1, cli.stdout + cli.stderr)
  const payload = JSON.parse(cli.stdout)
  if (allowed) expectRecording(payload)
  else assert.equal(payload.error.code, 'AGENT_ACCESS_DISABLED')
}

function restartWithAccess(allowed) {
  requireSuccess(launcher, ['stop', app])
  requireSuccess('/usr/bin/defaults', ['write', domain, key, '-bool', String(allowed)])
  requireSuccess(launcher, ['start', app])
}

const help = spawnSync(executable, ['--help'], { encoding: 'utf8', timeout: 5_000 })
assert.ifError(help.error)
assert.equal(help.status, 0, help.stdout + help.stderr)
assert.match(help.stdout, /^kap2 --mcp$/m)
assert.match(help.stdout, /^kap2 schema \[--json\]$/m)

const discovery = run(executable, ['schema', '--json'])
assert.equal(discovery.status, 0, discovery.stdout + discovery.stderr)
assert.equal(discovery.stderr, '')
const schema = JSON.parse(discovery.stdout)
assert.equal(schema.schema_version, 1)
assert.deepEqual(schema.commands.map(entry => entry.command), [
  'targets', 'record', 'recording', 'stop', 'export', 'export-status', 'cancel-export',
])
for (const { command, usage } of schema.commands) {
  assert.ok(usage.startsWith('kap2 ' + command + ' '))
  assert.ok(help.stdout.split('\n').includes(usage))
}

const invalid = spawnSync(executable, ['--mcp', '--invalid'], { encoding: 'utf8', timeout: 5_000 })
assert.ifError(invalid.error)
assert.equal(invalid.status, 1)
assert.equal(invalid.stdout, '')
assert.equal(JSON.parse(invalid.stderr).error.code, 'INVALID_ARGUMENTS')

async function verifyMCP(initializeParams, initializeID, verifyTransitions = false) {
  const processMCP = spawn(executable, ['--mcp'], { stdio: ['pipe', 'pipe', 'inherit'] })
  const mcpExit = once(processMCP, 'exit')
  const deadline = setTimeout(() => processMCP.kill('SIGKILL'), offline ? 20_000 : 120_000)
  const lines = createInterface({ input: processMCP.stdout })
  const messages = lines[Symbol.asyncIterator]()
  let nextID = initializeID

  function send(message) {
    processMCP.stdin.write(JSON.stringify({ jsonrpc: '2.0', ...message }) + '\n')
  }

  async function request(method, params) {
    const id = nextID++
    send({ id, method, params })
    while (true) {
      const line = await messages.next()
      assert.ok(!line.done, `MCP exited before answering ${method}`)
      const response = JSON.parse(line.value)
      if (!Object.hasOwn(response, 'id')) continue
      assert.equal(response.id, id)
      assert.equal(response.error, undefined, JSON.stringify(response))
      return response.result
    }
  }

  try {
    await once(processMCP, 'spawn')
    const server = await request('initialize', initializeParams)
    assert.equal(server.protocolVersion, initializeParams.protocolVersion)
    assert.equal(server.serverInfo.name, 'Kap2')
    assert.equal(server.serverInfo.version, appVersion)
    send({ method: 'notifications/initialized' })

    const { tools } = await request('tools/list')
    assert.deepEqual(tools.map(tool => tool.name).sort(), [
      'kap2_cancel_export',
      'kap2_export_asset',
      'kap2_get_export',
      'kap2_get_recording',
      'kap2_list_windows',
      'kap2_start_recording',
      'kap2_stop_recording',
    ])
    assert.deepEqual(tools, schema.commands.map(entry => entry.mcp))

    const invalidRecording = await request('tools/call', {
      name: 'kap2_start_recording',
      arguments: { target_id: 'invalid', duration_seconds: 15 },
    })
    assert.equal(invalidRecording.isError, true)
    assert.equal(invalidRecording.structuredContent.error.code, 'INVALID_ARGUMENTS')

    async function verifyAccess(allowed) {
      verifyCLI(allowed)
      const result = await request('tools/call', {
        name: 'kap2_get_recording',
        arguments: { recording_id: recordingID },
      })
      assert.equal(Boolean(result.isError), !allowed, JSON.stringify(result))
      if (allowed) expectRecording(result.structuredContent.recording)
      else assert.equal(result.structuredContent.error.code, 'AGENT_ACCESS_DISABLED')
    }

    if (!offline) {
      await verifyAccess(false)
      if (verifyTransitions) {
        createRecording()
        restartWithAccess(true)
        await verifyAccess(true)
        restartWithAccess(false)
        await verifyAccess(false)
        console.log('PASS CLI and MCP enforce default denial, authorization and revocation')
      }
    }
    processMCP.stdin.end()
    assert.deepEqual(await mcpExit, [0, null])
    console.log(`PASS MCP handshake and discovery for ${initializeParams.clientInfo.name} ${initializeParams.clientInfo.version}`)
  } finally {
    clearTimeout(deadline)
    lines.close()
    if (!processMCP.stdin.writableEnded) processMCP.stdin.end()
    if (processMCP.exitCode === null) processMCP.kill()
  }
}

if (!offline) {
  // The authorization regression uses the real app's preference domain.
  const setting = run('/usr/bin/defaults', ['read', domain, key])
  assert.equal(setting.status, 1, 'Use a test account without an existing Agent Access setting')
}

try {
  await verifyMCP({
    protocolVersion: '2025-11-25',
    capabilities: {},
    clientInfo: { name: 'Kap2 installer verification', version: '1' },
  }, 1, true)

  await verifyMCP({
    protocolVersion: '2025-06-18',
    capabilities: {
      experimental: { 'codex/auth-change': {} },
      elicitation: { form: {}, url: {} },
    },
    clientInfo: { name: 'codex-mcp-client', title: 'Codex', version: '0.172.0' },
  }, 0)
} finally {
  if (!offline) {
    try {
      requireSuccess(launcher, ['stop', app])
    } finally {
      const current = run('/usr/bin/defaults', ['read', domain, key])
      if (current.status === 0) requireSuccess('/usr/bin/defaults', ['delete', domain, key])
      rmSync(recoveryFolder, { recursive: true, force: true })
    }
  }
}
