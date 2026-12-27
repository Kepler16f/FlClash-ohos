// Node 24+: load the production ArkTS logic with simulated NetworkKit, clock and RPC.
const { stripTypeScriptTypes } = require('node:module')
const { readFileSync } = require('node:fs')
const path = require('node:path')
const assert = require('node:assert/strict')
const { test } = require('node:test')

const root = path.join(__dirname, '../entry/src/main/ets')
function load(file, name, env = {}) {
  const code = readFileSync(path.join(root, file + '.ets'), 'utf8')
    .replace(/^import [^']*'[^']+'\r?$/gm, '').replace(/export (default )?/g, '')
  return Function(...Object.keys(env), stripTypeScriptTypes(code, { mode: 'transform' }) + '\nreturn ' + name)(
    ...Object.values(env),
  )
}

const WIFI = 1
const CELLULAR = 2
const VPN = 3
function net(netId, dns = '1.1.1.1', bearer = WIFI) {
  return { netId, bearerTypes: [bearer], dnses: dns ? [{ address: dns }, { address: dns }] : [] }
}
function deferred() {
  let resolve, reject
  const promise = new Promise((r, j) => { resolve = r; reject = j })
  return { promise, resolve, reject }
}

function fixture({ initial = [], deferRegistration = false } = {}) {
  let nets = initial, now = 10000, nextTimer = 0, defaultNet = null
  const subscriptions = [], timers = new Map(), calls = []
  const connection = {
    NetBearType: { BEARER_WIFI: WIFI, BEARER_CELLULAR: CELLULAR, BEARER_VPN: VPN },
    getDefaultNetSync: () => defaultNet ?? nets[0] ?? { netId: 0 },
    getAllNetsSync: () => nets,
    getNetCapabilitiesSync: n => n,
    getConnectionPropertiesSync: n => n,
    createNetConnection() {
      const subscription = {
        handlers: {},
        unregisters: 0,
        on(k, f) { this.handlers[k] = f },
        register(f) {
          this.finishRegistration = f
          if (!deferRegistration) f()
        },
        unregister(f) { this.unregisters++; f() },
      }
      subscriptions.push(subscription)
      return subscription
    },
  }
  const Network = load('models/Network', 'Network')
  const Manager = load('managers/NetworkManager', 'NetworkManager', {
    connection, Network, console: { error() {}, warn() {}, log() {} }, Date: { now: () => now },
    setTimeout: (fn, ms) => { timers.set(++nextTimer, { fn, ms }); return nextTimer },
    clearTimeout: id => timers.delete(id),
  })
  const mgr = new Manager()
  const events = () => subscriptions.at(-1).handlers
  const record = async (dns, changed) => { calls.push([dns, changed]) }
  const settled = async () => { await mgr.pendingUpdate }
  return {
    mgr, timers, subscriptions, calls, record, settled,
    async init(callback = record) { await mgr.subscribe(callback); await settled() },
    setNets(value) { nets = value },
    setDefault(value) { defaultNet = value },
    available(n) {
      nets = [n, ...nets.filter(old => old.netId !== n.netId)]
      events().netAvailable(n)
    },
    lost(netId) {
      nets = nets.filter(n => n.netId !== netId)
      events().netLost({ netId })
    },
    changeDns(n) {
      nets = nets.map(old => old.netId === n.netId ? n : old)
      events().netConnectionPropertiesChange({ netHandle: n, connectionProperties: n })
    },
    capabilities(n) {
      nets = nets.map(old => old.netId === n.netId ? n : old)
      events().netCapabilitiesChange({ netHandle: n, netCap: n })
    },
    advance(ms) { now += ms },
    async tick(ms) {
      const due = [...timers].filter(([, t]) => t.ms <= ms)
      assert.equal(due.length, 1)
      const [id, timer] = due[0]
      assert.equal(timer.ms, ms)
      timers.delete(id)
      now += ms
      timer.fn()
      await settled()
    },
  }
}

test('Wi-Fi to cellular with identical DNS resets once; duplicate events do not reset', async () => {
  const f = fixture(); await f.init()
  f.available(net(1)); await f.tick(500)
  f.lost(1); f.available(net(2, '1.1.1.1', CELLULAR)); await f.tick(500)
  f.available(net(2, '1.1.1.1', CELLULAR)); await f.tick(500)
  assert.deepEqual(f.calls, [[['1.1.1.1:53'], false], [['1.1.1.1:53'], true]])
})

test('VPN ignored, empty DNS tracks interface, stable offline then recovery resets once', async () => {
  const f = fixture(); await f.init()
  f.available(net(1, '')); await f.tick(500)
  f.available(net(8, '2.2.2.2', VPN)); await f.tick(500)
  f.lost(1); await f.tick(500)
  f.available(net(2, '', CELLULAR)); await f.tick(500)
  assert.deepEqual(f.calls, [[[], false], [[], false], [[], true]])
})

test('DNS-only IPv6 and duplicate addresses do not trigger an interface reset', async () => {
  const f = fixture(); await f.init()
  f.available(net(1)); await f.tick(500)
  f.changeDns(net(1, '2001:db8::1')); await f.tick(500)
  f.changeDns(net(1, '2001:db8::1')); await f.tick(500)
  assert.deepEqual(f.calls, [[['1.1.1.1:53'], false], [['[2001:db8::1]:53'], false]])
})

test('failed updates back off and stop, new event can probe once; unsubscribe clears timer', async () => {
  const f = fixture(); let failing = true
  await f.init(async (dns, changed) => {
    await f.record(dns, changed)
    if (failing) throw Error('offline')
  })
  f.available(net(1))
  for (const ms of [500, 1000, 3000, 10000]) await f.tick(ms)
  assert.equal(f.calls.length, 4); assert.equal(f.timers.size, 0)
  failing = false; f.available(net(1)); await f.tick(500)
  assert.equal(f.calls.length, 5)
  failing = true; f.available(net(2)); await f.tick(500)
  const old = f.subscriptions[0].handlers
  await f.mgr.unsubscribe()
  old.netAvailable(net(4))
  assert.equal(f.timers.size, 0)
})

test('only one RPC is in flight and queued refresh sees latest snapshot', async () => {
  const f = fixture(), block = deferred(), entered = deferred()
  await f.init(async (dns, changed) => { await f.record(dns, changed); entered.resolve(); await block.promise })
  f.available(net(1))
  const first = f.mgr.refresh(); await entered.promise
  f.available(net(2)); const second = f.mgr.refresh()
  await new Promise(setImmediate)
  assert.equal(f.calls.length, 1)
  block.resolve(); await Promise.all([first, second])
  assert.deepEqual(f.calls, [[['1.1.1.1:53'], false], [['1.1.1.1:53'], true]])
})

test('short same-ID and same-DNS loss and recovery are not deduplicated away', async () => {
  const f = fixture(); await f.init()
  f.available(net(1)); await f.tick(500)
  f.lost(1); f.advance(100); f.available(net(1)); await f.tick(500)
  f.available(net(1)); await f.tick(500)
  assert.deepEqual(f.calls, [[['1.1.1.1:53'], false], [['1.1.1.1:53'], true]])
})

test('failed offline RPC preserves observed network loss for subsequent recovery', async () => {
  const f = fixture()
  await f.init(async (dns, changed) => {
    await f.record(dns, changed)
    if (!dns.length) throw Error('offline RPC failure')
  })
  f.available(net(1)); await f.tick(500)
  f.lost(1); await f.tick(500)
  f.available(net(1)); await f.tick(500)
  assert.deepEqual(f.calls, [[['1.1.1.1:53'], false], [[], false], [['1.1.1.1:53'], true]])
})

test('old in-flight RPC cannot suppress the fresh offline snapshot after resubscription', async () => {
  const f = fixture({ initial: [net(1)] }), block = deferred(), entered = deferred()
  let remoteDns = []
  await f.mgr.subscribe(async dns => { entered.resolve(); await block.promise; remoteDns = dns })
  await entered.promise; await f.mgr.unsubscribe()
  f.setNets([])
  await f.mgr.subscribe(async dns => { remoteDns = dns; f.calls.push(dns) })
  block.resolve(); await f.settled()
  assert.deepEqual(remoteDns, [])
  assert.deepEqual(f.calls, [[]])
})

test('old in-flight RPC cannot write acknowledged state for a new active subscription', async () => {
  const f = fixture({ initial: [net(1)] }), block = deferred(), entered = deferred()
  await f.mgr.subscribe(async dns => { entered.resolve(); await block.promise; f.calls.push(['old', dns]) })
  await entered.promise; await f.mgr.unsubscribe()
  f.setNets([net(2, '2.2.2.2')])
  await f.mgr.subscribe(async (dns, changed) => f.calls.push(['new', dns, changed]))
  assert.equal(f.calls.length, 0)
  block.resolve(); await f.settled()
  assert.deepEqual(f.calls, [['old', ['1.1.1.1:53']], ['new', ['2.2.2.2:53'], false]])
  assert.equal(f.mgr.lastActiveNetId, 2)
  assert.deepEqual(f.mgr.preDnsList, ['2.2.2.2:53'])
})

test('different desired network receives a fresh bounded retry budget', async () => {
  const f = fixture(); let failing = true
  await f.init(async (dns, changed) => { await f.record(dns, changed); if (failing) throw Error('RPC') })
  f.available(net(1))
  for (const ms of [500, 1000, 3000, 10000]) await f.tick(ms)
  f.available(net(2, '2.2.2.2')); await f.tick(500)
  failing = false; await f.tick(1000)
  assert.equal(f.calls.length, 6)
  assert.deepEqual(f.calls.at(-1), [['2.2.2.2:53'], true])
})

test('ordinary DNS change on the same physical ID does not become an interface change', async () => {
  const f = fixture(); await f.init()
  f.available(net(1)); await f.tick(500)
  f.available(net(1, '2.2.2.2')); await f.tick(500)
  f.available(net(1, '2.2.2.2')); await f.tick(500)
  assert.deepEqual(f.calls, [[['1.1.1.1:53'], false], [['2.2.2.2:53'], false]])
})

test('timeout after applying DNS forces resynchronization even if DNS returns to its last ACK', async () => {
  const f = fixture(); let remote = []
  await f.init(async (dns, changed) => {
    remote = dns; await f.record(dns, changed)
    if (dns[0] === '2.2.2.2:53') throw Error('timeout after applying')
  })
  f.available(net(1)); await f.tick(500)
  f.available(net(1, '2.2.2.2')); await f.tick(500)
  f.available(net(1)); await f.tick(500)
  assert.deepEqual(remote, ['1.1.1.1:53'])
  assert.deepEqual(f.calls.at(-1), [['1.1.1.1:53'], false])
})

test('duplicates in flight or during backoff do not shorten delay or create endless RPCs', async () => {
  const f = fixture(), block = deferred(), entered = deferred()
  await f.init(async (dns, changed) => {
    await f.record(dns, changed)
    if (f.calls.length === 1) { entered.resolve(); await block.promise }
    throw Error('RPC unavailable')
  })
  f.available(net(1))
  const first = f.tick(500); await entered.promise
  for (let i = 0; i < 10; i++) f.available(net(1))
  assert.equal(f.timers.size, 0)
  block.resolve(); await first
  for (const ms of [1000, 3000, 10000]) {
    const oldTimerId = [...f.timers.keys()][0]
    for (let i = 0; i < 10; i++) f.available(net(1))
    assert.deepEqual([...f.timers.keys()], [oldTimerId])
    await f.tick(ms)
  }
  assert.equal(f.calls.length, 4)
  for (let i = 0; i < 10; i++) { f.available(net(1)); await f.tick(500) }
  assert.equal(f.calls.length, 5)
  assert.equal(f.timers.size, 0)
  await f.mgr.refresh()
  assert.equal(f.calls.length, 6)
  await f.tick(1000)
  assert.equal(f.calls.length, 7)
})

test('a second physical loss during an awaited reset requires its own acknowledgement', async () => {
  const f = fixture(), entered = deferred(), block = deferred()
  await f.init(async (dns, changed) => {
    await f.record(dns, changed)
    if (f.calls.length === 2) { entered.resolve(); await block.promise }
  })
  f.available(net(1)); await f.tick(500)
  f.lost(1); f.available(net(1))
  const second = f.tick(500); await entered.promise
  f.lost(1); f.available(net(1))
  block.resolve(); await second
  await f.tick(500)
  assert.deepEqual(f.calls, [[['1.1.1.1:53'], false], [['1.1.1.1:53'], true], [['1.1.1.1:53'], true]])
})

test('losing an inactive network does not reset the selected physical network', async () => {
  const active = net(1), standby = net(2, '2.2.2.2', CELLULAR)
  const f = fixture({ initial: [active, standby] }); await f.init()
  f.setDefault(active)
  f.lost(2); await f.tick(500)
  assert.deepEqual(f.calls, [[['1.1.1.1:53'], false]])
})

test('continuous network events are coalesced for at most 1500 ms before queuing', async () => {
  const f = fixture(); await f.init()
  f.available(net(1))
  for (let i = 0; i < 3; i++) { f.advance(400); f.available(net(1)) }
  assert.equal(f.calls.length, 0)
  await f.tick(300)
  assert.deepEqual(f.calls, [[['1.1.1.1:53'], false]])
})

test('overlapping subscribe calls share successful or failed registration', async () => {
  const f = fixture({ initial: [net(1)], deferRegistration: true })
  let settled = 0
  const first = f.mgr.subscribe(f.record).finally(() => { settled++ })
  const second = f.mgr.subscribe(f.record).finally(() => { settled++ })
  const result = Promise.allSettled([first, second])
  f.available(net(1)); await f.tick(500)
  assert.equal(f.subscriptions.length, 1)
  assert.equal(settled, 0); assert.equal(f.calls.length, 0)
  f.subscriptions[0].finishRegistration(Error('register failed'))
  assert.deepEqual((await result).map(r => r.status), ['rejected', 'rejected'])
  assert.equal(f.calls.length, 0)
  const third = f.mgr.subscribe(f.record)
  f.subscriptions[1].finishRegistration(); await third; await f.settled()
  assert.deepEqual(f.calls, [[['1.1.1.1:53'], false]])
})

test('late successful registration after unsubscribe is unregistered and cannot overwrite another subscription', async () => {
  const f = fixture({ initial: [net(1)], deferRegistration: true })
  const old = f.mgr.subscribe(async () => { throw Error('old callback must not be delivered') })
  await f.mgr.unsubscribe()
  f.setNets([net(2, '2.2.2.2')])
  const current = f.mgr.subscribe(f.record)
  f.subscriptions[1].finishRegistration(); await current; await f.settled()
  f.subscriptions[0].finishRegistration(); await old
  f.subscriptions[0].handlers.netAvailable(net(1))
  assert.equal(f.subscriptions[0].unregisters, 2)
  assert.equal(f.timers.size, 0)
  assert.deepEqual(f.calls, [[['2.2.2.2:53'], false]])
})

test('an already queued old timer cannot disrupt a fresh subscription', async () => {
  const f = fixture(); await f.init()
  f.available(net(1)); const oldTimer = [...f.timers.values()][0]
  await f.mgr.unsubscribe()
  f.setNets([]); await f.init()
  f.available(net(2))
  const newTimerId = [...f.timers.keys()][0]
  oldTimer.fn(); await f.settled()
  assert.deepEqual([...f.timers.keys()], [newTimerId])
  await f.tick(500)
  assert.deepEqual(f.calls, [[[], false], [['1.1.1.1:53'], false]])
})

test('losing selected physical bearer then recovering it within debounce preserves the reset', async () => {
  const f = fixture({ initial: [net(1)] }); await f.init()
  f.capabilities({ ...net(1), bearerTypes: [] })
  f.capabilities(net(1)); await f.tick(500)
  assert.deepEqual(f.calls, [[['1.1.1.1:53'], false], [['1.1.1.1:53'], true]])
})

test('resubscribe after an acknowledged physical network preserves loss or genuine physical switch', async () => {
  const f = fixture({ initial: [net(1)] }), entered = deferred(), block = deferred()
  await f.init(async (dns, changed) => {
    await f.record(dns, changed)
    if (f.calls.length === 2) { entered.resolve(); await block.promise }
  })
  f.available(net(2))
  const old = f.tick(500); await entered.promise
  await f.mgr.unsubscribe()
  f.setNets([net(3)])
  await f.mgr.subscribe(f.record)
  block.resolve(); await old; await f.settled()
  assert.deepEqual(f.calls, [[['1.1.1.1:53'], false], [['1.1.1.1:53'], true], [['1.1.1.1:53'], true]])
})

test('resubscribe on unchanged acknowledged physical network resends DNS without reset', async () => {
  const f = fixture({ initial: [net(1)] }); await f.init()
  await f.mgr.unsubscribe(); await f.init()
  assert.deepEqual(f.calls, [[['1.1.1.1:53'], false], [['1.1.1.1:53'], false]])
})

test('refresh during registration waits for its registration and network update', async () => {
  const f = fixture({ initial: [net(1)], deferRegistration: true })
  const entered = deferred(), block = deferred()
  const subscribe = f.mgr.subscribe(async (dns, changed) => {
    await f.record(dns, changed); entered.resolve(); await block.promise
  })
  let refreshed = false
  const refresh = f.mgr.refresh().then(() => { refreshed = true })
  await new Promise(setImmediate)
  assert.equal(refreshed, false); assert.equal(f.calls.length, 0)
  f.subscriptions[0].finishRegistration(); await subscribe; await entered.promise
  assert.equal(refreshed, false)
  block.resolve(); await refresh
  assert.equal(refreshed, true)
  assert.deepEqual(f.calls, [[['1.1.1.1:53'], false]])
})
