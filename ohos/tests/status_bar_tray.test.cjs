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

function fixture(deviceType = '2in1', sdkApiVersion = 23) {
  const deviceInfo = { deviceType, sdkApiVersion }
  const calls = []
  const events = new Map()
  const listeners = {
    on(name, cb) { events.set(name, cb) },
    off(name, cb) { if (events.get(name) === cb) events.delete(name) },
  }
  const mainWindow = {
    ...listeners,
    getUIContext: () => ({ vp2px: vp => vp * 2 }),
    async minimize() { calls.push('minimize') },
  }
  const bar = {
    ...listeners,
    async isStatusBarCapabilitySupported() { return false },
    addToStatusBar(context, item, cb) { calls.push('add'); this.complete = cb; this.item = item },
    removeFromStatusBar() { calls.push('remove') },
  }
  const image = {
    PixelMapFormat: {}, AlphaType: {},
    createPixelMapSync: ({ size }) => ({ size, release() { this.released = true } }),
  }
  const drawing = {
    CapStyle: {},
    Pen: class { setAntiAlias() {} setColor() {} setStrokeWidth() {} setCapStyle() {} },
    Canvas: class { clear() {} scale() {} attachPen() {} drawLine() {} drawPoint() {} detachPen() {} },
  }
  const StatusBarTray = load('managers/StatusBarTray', {
    deviceInfo, image, drawing, statusBarManager: bar, canIUse: () => true, console: { warn() {} },
  })
  const EntryAbility = load('entryability/EntryAbility', {
    StatusBarTray, deviceInfo, rpc: { RemoteObject: class {} }, ChunkedSender: class {},
    LinkPlugin: class { pushLink(uri) { calls.push(uri) } },
    FlutterAbility: class { onWindowStageCreate() {} onWindowStageDestroy() {} onNewWant() {} },
  })
  const entry = new EntryAbility()
  entry.context = {
    async hideAbility() { calls.push('hide') },
    async showAbility() { calls.push('show') },
    async moveAbilityToBackground() { calls.push('background') },
  }
  const Plugin = load('plugins/AppPlugin')
  const plugin = new Plugin(entry)
  function request(method, args) {
    return new Promise(success => plugin.onMethodCall({ method, args }, { success }))
  }
  entry.onWindowStageCreate({ getMainWindowSync: () => mainWindow })
  return { calls, entry, bar, events, request, mainWindow }
}

test('close follows the live preference only once the status icon can restore the window', async () => {
  const { entry, events, calls, bar, request } = fixture()
  await request('setMinimizeOnExit', true)
  assert.equal(events.size, 0)
  assert.equal(bar.item.quickOperation.abilityName, '')
  assert.equal(bar.item.icons.black.size.width, 48)
  bar.complete()
  await drain()
  assert.ok(bar.item.icons.white.released && bar.item.icons.black.released)
  const close = events.get('windowWillClose')
  assert.equal(await close(), true)
  events.get('statusBarIconClick')()
  await request('setMinimizeOnExit', false)
  assert.equal(await close(), false)
  entry.onWindowStageDestroy()
  assert.equal(events.size, 0)
  assert.deepEqual(calls, ['add', 'hide', 'show', 'remove'])
})

test('Back hides to the tray and a new launch restores the window and forwards the link', async () => {
  const { entry, bar, request, calls } = fixture()
  await drain()
  bar.complete()
  await drain()
  assert.equal(await request('moveTaskToBack'), true)
  entry.onNewWant({ uri: 'flclash://test' })
  assert.deepEqual(calls, ['add', 'hide', 'show', 'flclash://test'])
})

test('failed registration leaves close alone and Back minimizes the PC window', async () => {
  const { events, bar, calls, request } = fixture()
  await drain()
  bar.complete(Error('unavailable'))
  await drain()
  assert.equal(events.size, 0)
  assert.equal(await request('moveTaskToBack'), true)
  assert.deepEqual(calls, ['add', 'minimize'])
})

test('a failed hide does not cancel close', async () => {
  const { entry, events, bar, request } = fixture()
  await drain()
  bar.complete()
  await drain()
  entry.context.hideAbility = async () => { throw Error('refused') }
  await request('setMinimizeOnExit', true)
  assert.equal(await events.get('windowWillClose')(), false)
})

test('late registration after window destruction removes the icon without installing listeners', async () => {
  const { events, entry, bar, calls } = fixture()
  await drain()
  entry.onWindowStageDestroy()
  bar.complete()
  await drain()
  assert.equal(events.size, 0)
  assert.deepEqual(calls, ['add', 'remove'])
})

test('a PC reporting no status bar capability skips registration', async () => {
  const { calls, events } = fixture('2in1', 26)
  await drain()
  assert.equal(events.size, 0)
  assert.deepEqual(calls, [])
})

for (const type of ['phone', 'tablet']) {
  test(type + ' uses its existing background operation without registering a tray', async () => {
    const { events, calls, request } = fixture(type)
    assert.equal(await request('moveTaskToBack'), true)
    assert.equal(events.size, 0)
    assert.deepEqual(calls, ['background'])
  })
}

test('a recreated window waits for the old icon to be removed before registering', async () => {
  const { entry, bar, mainWindow, events, calls, request } = fixture()
  await drain()
  const old = bar.complete
  entry.onWindowStageDestroy()
  entry.onWindowStageCreate({ getMainWindowSync: () => mainWindow })
  await drain()
  assert.deepEqual(calls, ['add'])
  old()
  await drain()
  assert.deepEqual(calls, ['add', 'remove', 'add'])
  bar.complete()
  await drain()
  await request('setMinimizeOnExit', true)
  assert.equal(await events.get('windowWillClose')(), true)
  events.get('statusBarIconClick')()
  assert.deepEqual(calls, ['add', 'remove', 'add', 'hide', 'show'])
})

test('a failed click unsubscribe still attempts icon removal', async () => {
  const { entry, bar, calls } = fixture()
  await drain()
  bar.complete()
  await drain()
  bar.off = () => { throw Error('already gone') }
  entry.onWindowStageDestroy()
  assert.deepEqual(calls, ['add', 'remove'])
})

test('PC without a window retries lookup on Back and never calls the mobile API', async () => {
  const { entry, mainWindow, calls, request } = fixture()
  entry.onWindowStageDestroy()
  let available = false
  entry.onWindowStageCreate({ getMainWindowSync() {
    if (!available) throw Error('not ready')
    return mainWindow
  } })
  assert.equal(await request('moveTaskToBack'), false)
  available = true
  assert.equal(await request('moveTaskToBack'), true)
  entry.onWindowStageDestroy()
  assert.equal(await request('moveTaskToBack'), false)
  assert.deepEqual(calls, ['minimize'])
})

test('failed restore disables hiding until a subsequent launch restores the window', async () => {
  const { entry, bar, events, calls, request } = fixture()
  await drain()
  bar.complete()
  await drain()
  await request('setMinimizeOnExit', true)
  const close = events.get('windowWillClose')
  const show = entry.context.showAbility
  entry.context.showAbility = async () => { throw Error('refused') }
  events.get('statusBarIconClick')()
  await drain()
  assert.equal(await close(), false)
  assert.equal(await request('moveTaskToBack'), true)
  entry.context.showAbility = show
  entry.onNewWant({ uri: 'flclash://retry' })
  await drain()
  assert.equal(await close(), true)
  assert.deepEqual(calls, ['add', 'minimize', 'show', 'flclash://retry', 'hide'])
})

test('phone reports a failed background request without touching the status bar', async () => {
  const { entry, calls, request } = fixture('phone')
  entry.context.moveAbilityToBackground = async () => { throw Error('rejected') }
  assert.equal(await request('moveTaskToBack'), false)
  assert.deepEqual(calls, [])
})
