// Node 24+. Simulate NetworkKit, IPC, Concord and Flutter around the production ArkTS classes.
const { test } = require('node:test')
const assert = require('node:assert/strict')
const { stripTypeScriptTypes } = require('node:module')
const { readFileSync } = require('node:fs')
const { resolve } = require('node:path')
const drain = () => new Promise(setImmediate)

function load(file, env = {}) {
  const name = file.split('/').at(-1)
  const code = readFileSync(resolve(__dirname, '../entry/src/main/ets', file + '.ets'), 'utf8')
    .replace(/^import [^']*'[^']+'\r?$/gm, '').replace(/export (default )?/g, '')
  const js = stripTypeScriptTypes(code, { mode: 'transform' })
  return Function(...Object.keys(env), js + '\nreturn ' + name)(...Object.values(env))
}

async function fixture() {
  const trace = []
  const registrations = []
  const timers = new Map()
  let nextTimer = 0
  const net = { netId: 1 }
  const conn = {
    NetBearType: { BEARER_WIFI: 1, BEARER_VPN: 3 },
    getDefaultNetSync: () => net,
    getAllNetsSync: () => [net],
    getNetCapabilitiesSync: () => ({ bearerTypes: [1] }),
    getConnectionPropertiesSync: () => ({ dnses: [{ address: '1.1.1.1' }] }),
    createNetConnection: () => ({
      on() {},
      register(cb) { registrations.push(cb) },
      unregister(cb) { cb() },
    }),
  }
  const NetworkManager = load('managers/NetworkManager', {
    connection: conn, Network: load('models/Network'),
    setTimeout(fn, ms) { timers.set(++nextTimer, { fn, ms }); return nextTimer },
    clearTimeout(id) { timers.delete(id) },
  })
  const Vpn = load('extensionAbility/VpnExtAbility', {
    NetworkManager, rpc: { RemoteObject: class {} }, VpnExtensionAbility: class {},
    ChunkedSender: class {}, ConcordClient: class {}, initDiagnostics() {},
    vpnExtension: { createVpnConnection: () => ({
      async create() { trace.push('create'); return 77 },
      async destroy() { trace.push('destroy') },
    }) },
  })
  const vpn = new Vpn()
  vpn.context = { getApplicationContext: () => ({ cacheDir: '' }) }
  vpn.concord = {
    ensureStarted: () => true,
    async updateNetwork(dns) { trace.push('dns=' + dns.join(',')) },
    async startTun() { trace.push('startTun') },
    async stopTun() { trace.push('stopTun') },
    close() { trace.push('close') },
  }
  vpn.sendResult = (remote, value) => remote.cb(value)
  vpn.onCreate({})
  const state = { runTime: 0, state: { vpnOptions: { enable: true, mtu: 1400 } } }
  let timeout
  const Plugin = load('plugins/ServicePlugin', {
    globalState: state, RunState: { start: 1, stop: 0, pending: 2 },
    ResultStub: class { constructor(name, cb) { this.cb = cb } },
    setTimeout(fn, ms) { assert.equal(ms, 15000); timeout = fn; return 1 },
    clearTimeout() { timeout = undefined },
  })
  const plugin = new Plugin({
    handleStartService: async (...args) => vpn.handleStartService(...args),
    handleStopService: async remote => vpn.handleStopService(remote),
  })
  plugin.channel = { invokeMethod: name => trace.push(name) }
  await drain()
  return {
    vpn, trace, state, timers,
    async tick(ms) {
      const due = [...timers].filter(([, timer]) => timer.ms === ms)
      assert.equal(due.length, 1)
      timers.delete(due[0][0])
      due[0][1].fn()
      await drain()
    },
    async finish(error) { registrations.shift()(error); await drain() },
    async request(method) {
      plugin.onMethodCall({ method }, { success: ok => trace.push(method + '=' + ok) })
      await drain()
    },
    expire() { timeout?.() },
  }
}

test('control: normal start synchronizes DNS and starts once', async () => {
  const f = await fixture()
  await f.finish()
  await f.request('start')
  assert.deepEqual(f.trace, ['dns=1.1.1.1:53', 'create', 'startTun', 'start=true'])
})
test('a stop after the client deadline must win over late registration', async () => {
  const f = await fixture()
  await f.request('start')
  f.expire()
  await f.request('stop')
  await f.finish()
  assert.ok(f.trace.includes('stop=true'))
  assert.equal(f.state.runTime, 0)
  assert.equal(f.vpn.tunRunning, false, JSON.stringify(f.trace))
})
test('a late registration must not create a TUN after close', async () => {
  const f = await fixture()
  await f.request('start')
  f.vpn.onDestroy()
  await drain()
  await f.finish()
  const i = f.trace.indexOf('close')
  assert.ok(i >= 0)
  assert.ok(!f.trace.slice(i + 1).includes('create'), JSON.stringify(f.trace))
})
for (const during of [false, true]) {
  test('registration failure ' + (during ? 'during' : 'before') +
       ' start must not silently disable DNS on next start', async () => {
    const f = await fixture()
    if (during) await f.request('start')
    await f.finish(Error('simulated registration failure'))
    await f.request('start')
    await f.finish()
    assert.ok(f.trace.indexOf('dns=1.1.1.1:53') >= 0)
    assert.ok(f.trace.indexOf('dns=1.1.1.1:53') < f.trace.indexOf('create'))
    assert.equal(f.trace.at(-1), 'start=true')
  })
}

test('registration timeout releases the queue and ignores the obsolete listener', async () => {
  const f = await fixture()
  await f.request('start')
  await f.tick(5000)
  assert.deepEqual(f.trace, ['start=false'])
  await f.request('start')
  await f.finish()
  assert.deepEqual(f.trace, ['start=false'])
  await f.finish()
  assert.deepEqual(f.trace.slice(1), ['dns=1.1.1.1:53', 'create', 'startTun', 'start=true'])
  assert.equal(f.timers.size, 0)
})

test('stop cancels a pending start without needing the registration callback', async () => {
  const f = await fixture()
  await f.request('start')
  await f.request('stop')
  assert.deepEqual(f.trace, ['start=false', 'stop=true'])
  assert.equal(f.timers.size, 0)
  await f.finish()
  assert.equal(f.trace.includes('create'), false)
})

test('a client timeout cancels the start even without an explicit stop', async () => {
  const f = await fixture()
  await f.request('start')
  f.expire()
  await drain()
  await f.finish()
  assert.deepEqual(f.trace, ['start=false', 'disconnected'])
  assert.equal(f.vpn.runTime, 0)
})

test('stop while creating destroys the connection before acknowledging stop', async () => {
  const f = await fixture()
  await f.finish()
  const gate = Promise.withResolvers()
  f.vpn.vpnConnection.create = () => gate.promise
  await f.request('start')
  await f.request('stop')
  assert.equal(f.trace.includes('stop=true'), false)
  gate.resolve(77)
  await drain()
  assert.deepEqual(f.trace, ['dns=1.1.1.1:53', 'start=false', 'destroy', 'stop=true'])
})

test('destroy waits for a late core start and releases both resources once', async () => {
  const f = await fixture()
  await f.finish()
  const gate = Promise.withResolvers()
  f.vpn.concord.startTun = () => gate.promise
  await f.request('start')
  f.vpn.onDestroy()
  f.vpn.onDestroy()
  gate.resolve()
  await drain()
  assert.deepEqual(f.trace.slice(2), ['stopTun', 'destroy', 'start=false', 'close'])
  assert.equal(f.vpn.runTime, 0)
})

test('failed initial DNS RPC blocks startup until the retry succeeds', async () => {
  const f = await fixture()
  const update = f.vpn.concord.updateNetwork
  f.vpn.concord.updateNetwork = async () => { throw Error('no acknowledgement') }
  await f.finish()
  await f.request('start')
  assert.deepEqual(f.trace, ['start=false'])
  f.vpn.concord.updateNetwork = update
  await f.tick(1000)
  await f.request('start')
  assert.equal(f.trace.at(-1), 'start=true')
})

test('retry after a stop failure releases only resources still held', async () => {
  for (const core of [false, true]) {
    const f = await fixture()
    await f.finish()
    await f.request('start')
    const owner = core ? f.vpn.concord : f.vpn.vpnConnection
    const method = core ? 'stopTun' : 'destroy'
    const original = owner[method]
    owner[method] = async () => { throw Error('release failed') }
    await f.request('stop')
    assert.equal(f.trace.at(-1), 'stop=false')
    assert.ok(f.state.runTime > 0)
    owner[method] = original
    await f.request('stop')
    assert.equal(f.trace.at(-1), 'stop=true')
    assert.equal(f.state.runTime, 0)
    for (const step of ['destroy', 'stopTun']) assert.equal(f.trace.filter(x => x === step).length, 1)
  }
})

test('proxy-only service has a runtime without creating a TUN', async () => {
  const f = await fixture()
  await f.finish()
  f.state.state.vpnOptions.enable = false
  await f.request('start')
  assert.ok(f.state.runTime > 0)
  await f.request('stop')
  assert.deepEqual(f.trace, ['dns=1.1.1.1:53', 'start=true', 'stop=true'])
})

test('an unacknowledged core start rolls back and a failed rollback can be retried', async () => {
  const f = await fixture()
  await f.finish()
  const original = f.vpn.vpnConnection.destroy
  f.vpn.concord.startTun = async () => { throw Error('start timed out') }
  f.vpn.vpnConnection.destroy = async () => { throw Error('destroy failed') }
  await f.request('start')
  assert.deepEqual(f.trace.slice(1), ['create', 'stopTun', 'start=false'])
  f.vpn.vpnConnection.destroy = original
  await f.request('stop')
  assert.deepEqual(f.trace.slice(-2), ['destroy', 'stop=true'])
})

test('a new start waits for the previous connection to finish releasing', async () => {
  const f = await fixture()
  await f.finish()
  const gate = Promise.withResolvers()
  f.vpn.concord.startTun = () => gate.promise
  await f.request('start')
  f.vpn.concord.startTun = async () => { f.trace.push('new start') }
  f.vpn.handleStartService(f.state.state.vpnOptions, 123, { cb: t => f.trace.push(t) })
  await drain()
  assert.equal(f.trace.includes('new start'), false)
  gate.resolve()
  await drain()
  assert.deepEqual(f.trace.slice(2), ['stopTun', 'destroy', 'start=false', 'create', 'new start', 123])
})
