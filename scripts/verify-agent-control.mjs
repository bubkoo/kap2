import assert from 'node:assert/strict'
import { spawn, spawnSync } from 'node:child_process'
import { once } from 'node:events'
import { createInterface } from 'node:readline'

const executable = process.argv[2]
assert.ok(executable, 'Pass the path to the bundled kap2ctl executable')

const cli = spawnSync(executable, ['targets', '--json'], { encoding: 'utf8', timeout: 20_000 })
assert.ifError(cli.error)
assert.equal(cli.status, 1, cli.stdout + cli.stderr)
assert.equal(JSON.parse(cli.stdout).error.code, 'AGENT_ACCESS_DISABLED')

const processMCP = spawn(executable, ['mcp'], { stdio: ['pipe', 'pipe', 'inherit'] })
const deadline = setTimeout(() => processMCP.kill('SIGKILL'), 20_000)
const lines = createInterface({ input: processMCP.stdout })
const messages = lines[Symbol.asyncIterator]()
let nextID = 0

function send(message) {
  processMCP.stdin.write(JSON.stringify({ jsonrpc: '2.0', ...message }) + '\n')
}

async function request(method, params) {
  const id = ++nextID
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
  const protocolVersion = '2025-11-25'
  const server = await request('initialize', {
    protocolVersion,
    capabilities: {},
    clientInfo: { name: 'Kap2 installer verification', version: '1' },
  })
  assert.equal(server.protocolVersion, protocolVersion)
  assert.equal(server.serverInfo.name, 'Kap2')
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

  const recording = await request('tools/call', {
    name: 'kap2_start_recording',
    arguments: { target_id: 'b7a23adb-e043-4638-b450-684c4cc2ee2d', duration_seconds: 15 },
  })
  assert.equal(recording.isError, true)
  assert.equal(recording.structuredContent.error.code, 'AGENT_ACCESS_DISABLED')
  console.log('PASS bundled CLI and stdio MCP enforce the default agent access setting')
} finally {
  clearTimeout(deadline)
  lines.close()
  processMCP.stdin.end()
  processMCP.kill()
}
