import assert from 'node:assert/strict'
import { spawn, spawnSync } from 'node:child_process'
import { once } from 'node:events'
import { createInterface } from 'node:readline'

const executable = process.argv[2]
assert.ok(executable, 'Pass the path to the bundled kap2 executable')

const help = spawnSync(executable, ['--help'], { encoding: 'utf8', timeout: 5_000 })
assert.ifError(help.error)
assert.equal(help.status, 0, help.stdout + help.stderr)
assert.match(help.stdout, /^kap2 --mcp$/m)

const invalid = spawnSync(executable, ['--mcp', '--invalid'], { encoding: 'utf8', timeout: 5_000 })
assert.ifError(invalid.error)
assert.equal(invalid.status, 1)
assert.equal(invalid.stdout, '')
assert.equal(JSON.parse(invalid.stderr).error.code, 'INVALID_ARGUMENTS')

async function verifyMCP(initializeParams, initializeID) {
  const processMCP = spawn(executable, ['--mcp'], { stdio: ['pipe', 'pipe', 'inherit'] })
  const mcpExit = once(processMCP, 'exit')
  const deadline = setTimeout(() => processMCP.kill('SIGKILL'), 20_000)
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
    processMCP.stdin.end()
    assert.deepEqual(await mcpExit, [0, null])
    console.log(`PASS MCP handshake and agent access for ${initializeParams.clientInfo.name} ${initializeParams.clientInfo.version}`)
  } finally {
    clearTimeout(deadline)
    lines.close()
    if (!processMCP.stdin.writableEnded) processMCP.stdin.end()
    if (processMCP.exitCode === null) processMCP.kill()
  }
}

await verifyMCP({
  protocolVersion: '2025-11-25',
  capabilities: {},
  clientInfo: { name: 'Kap2 installer verification', version: '1' },
}, 1)

await verifyMCP({
  protocolVersion: '2025-06-18',
  capabilities: {
    experimental: { 'codex/auth-change': {} },
    elicitation: { form: {}, url: {} },
  },
  clientInfo: { name: 'codex-mcp-client', title: 'Codex', version: '0.172.0' },
}, 0)

const cli = spawnSync(executable, ['targets', '--json'], { encoding: 'utf8', timeout: 20_000 })
assert.ifError(cli.error)
assert.equal(cli.status, 1, cli.stdout + cli.stderr)
assert.equal(JSON.parse(cli.stdout).error.code, 'AGENT_ACCESS_DISABLED')
console.log('PASS bundled kap2 command line and stdio MCP enforce the default agent access setting')
