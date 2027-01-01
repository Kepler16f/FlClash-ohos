
import { FlutterAbility, FlutterEngine, MethodResult } from '@ohos/flutter_ohos'
import { GeneratedPluginRegistrant } from '../plugins/GeneratedPluginRegistrant'
import { common, Want, bundleManager } from '@kit.AbilityKit'
import { window } from '@kit.ArkUI'
import { deviceInfo } from '@kit.BasicServicesKit'
import { antifraudPicker } from '@kit.DeviceSecurityKit'
import { RPCType } from '../extensionAbility/VpnExtAbility'
import { VpnOptions } from '../models/State'
import { Bundle } from '../models/Bundle'
import { rpc } from '@kit.IPCKit'
import { vpnExtension } from '@kit.NetworkKit'
import { Lock } from '../utils/Lock'
import { publishEvent } from '../utils/Event'
import { ChunkedSender, ChunkedReader } from '../utils/Rpc'
import { hiAppEvent } from '@kit.PerformanceAnalysisKit'
import { fileIo as fs } from '@kit.CoreFileKit'
import ServicePlugin from '../plugins/ServicePlugin'
import AbilityConstant from '@ohos.app.ability.AbilityConstant'
import AppPlugin from '../plugins/AppPlugin'
import WifiSsidPlugin from '../plugins/WifiSsidPlugin'
import LinkPlugin from '../plugins/LinkPlugin'
import NavigationPlugin from '../plugins/NavigationPlugin'
import NotificationManager from '../managers/NotificationManager'
import StatusBarTray from '../managers/StatusBarTray'

interface Connection {
  id: number
  remote: rpc.RemoteObject
}

export class CallbackStub extends rpc.RemoteObject {
  private onResult: (data: string | Uint8Array) => void | undefined
  private reader: ChunkedReader = new ChunkedReader()
  constructor(descriptor: string, onResult: (data: string | Uint8Array) => void) {
    super(descriptor)
    this.onResult = onResult
  }

  onRemoteMessageRequest(code: number, send: rpc.MessageSequence, reply: rpc.MessageSequence, option: rpc.MessageOption): boolean | Promise<boolean> {
    const data = this.reader.read(send)
    if (data !== null) {
      this.onResult(data)
    }
    return true
  }
}

export class FrameStub extends rpc.RemoteObject {
  private onFrame: (session: number, data: Uint8Array) => void
  private reader: ChunkedReader = new ChunkedReader()
  private session: number = 0
  private pending: Uint8Array[] = []

  constructor(descriptor: string, onFrame: (session: number, data: Uint8Array) => void) {
    super(descriptor)
    this.onFrame = onFrame
  }

  bindSession(session: number): void {
    this.session = session
    if (session > 0 && this.pending.length > 0) {
      const queued = this.pending
      this.pending = []
      for (let i = 0; i < queued.length; i++) {
        this.onFrame(session, queued[i])
      }
    }
  }

  onRemoteMessageRequest(code: number, send: rpc.MessageSequence, reply: rpc.MessageSequence, option: rpc.MessageOption): boolean | Promise<boolean> {
    const bytes = this.reader.readBytes(send)
    if (bytes !== null) {
      if (this.session > 0) {
        this.onFrame(this.session, bytes)
      } else {
        this.pending.push(bytes)
      }
    }
    return true
  }
}

export class ResultStub extends rpc.RemoteObject {
  private onResult: (data: number) => void | undefined
  constructor(descriptor: string, onResult: (data: number) => void) {
    super(descriptor)
    this.onResult = onResult
  }

  onRemoteMessageRequest(code: number, send: rpc.MessageSequence, reply: rpc.MessageSequence, option: rpc.MessageOption): boolean | Promise<boolean> {
    const data = send.readLong()
    this.onResult(data)
    return true
  }
}

export default class EntryAbility extends FlutterAbility {
  minimizeOnExit: boolean = false
  private tray: StatusBarTray | undefined
  private trayStage: window.WindowStage | undefined
  private sender: ChunkedSender = new ChunkedSender()
  private notificationManager: NotificationManager | undefined
  private connecting: Promise<Connection> | undefined
  private connectionGeneration: number = 0
  private disconnecting: Promise<void> | undefined
  private onDisconnected: ((message: string) => void) | undefined
  private unlock: (() => void) | undefined
  private get lock(): Lock {
    if (!AppStorage.has('ipc_lock')) AppStorage.setOrCreate('ipc_lock', new Lock())
    return AppStorage.get('ipc_lock') as Lock
  }
  private crashed: boolean = false
  private linkPlugin: LinkPlugin = new LinkPlugin()
  private activeSessions: Map<number, FrameStub> = new Map<number, FrameStub>()
  private frameSendQueue: Promise<void> = Promise.resolve()

  configureFlutterEngine(flutterEngine: FlutterEngine): void {
    super.configureFlutterEngine(flutterEngine)
    flutterEngine.getPlugins()?.add(new AppPlugin(this))
    flutterEngine.getPlugins()?.add(new ServicePlugin(this))
    flutterEngine.getPlugins()?.add(new WifiSsidPlugin())
    flutterEngine.getPlugins()?.add(this.linkPlugin)
    flutterEngine.getPlugins()?.add(new NavigationPlugin(this.context))
    GeneratedPluginRegistrant.registerWith(flutterEngine)
  }

  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    super.onCreate(want, launchParam)
    this.linkPlugin.pushLink(want.uri)
    this.notificationManager = new NotificationManager(this.context)
    this.notificationManager?.subscribe()

    hiAppEvent.addWatcher({
      name: 'AppCrashWatcher',
      appEventFilters: [
        {
          domain: hiAppEvent.domain.OS,
          names: [hiAppEvent.event.APP_KILLED]
        }
      ],
      onReceive: (domain: string, appEventGroups: Array<hiAppEvent.AppEventGroup>) => {
        for (const eventGroup of appEventGroups) {
          for (const eventInfo of eventGroup.appEventInfos) {
            const reason = eventInfo.params['reason'] as string
            if (reason === 'JsError' || reason === 'CppCrash') {
              this.crashed = true
            } else {
              console.log(`App killed on last run <= ${reason}`)
            }
          }
        }
      }
    })
  }

  onWindowStageCreate(stage: window.WindowStage): void {
    super.onWindowStageCreate(stage)
    if (deviceInfo.deviceType === '2in1') {
      this.tray?.dispose()
      this.tray = undefined
      this.trayStage = stage
      try {
        this.tray = new StatusBarTray(this.context, stage.getMainWindowSync(), () => this.minimizeOnExit)
        this.tray.attach()
      } catch (err) {
        console.warn(`Cannot get tray window: ${err}`)
      }
    }
  }

  onWindowStageDestroy(): void {
    this.tray?.dispose()
    this.tray = undefined
    this.trayStage = undefined
    super.onWindowStageDestroy()
  }

  onNewWant(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    super.onNewWant(want, launchParam)
    this.tray?.show()
    this.linkPlugin.pushLink(want.uri)
  }

  onDestroy(): void {
    super.onDestroy()
    this.disconnect()
    this.notificationManager?.unsubscribe()
  }

  private connect(): Promise<Connection> {
    return (this.disconnecting ?? Promise.resolve()).then(() => {
      return this.lock.acquire(this.context.abilityInfo.name).then((unlock: () => void) => {
        this.unlock = unlock
        const want: Want = {
          bundleName: this.context.applicationInfo.name,
          abilityName: 'VpnExtAbility',
        }
        return vpnExtension.startVpnExtensionAbility(want).then(() => {
          return this.connectService(want, this.context)
        }).catch((err: Error) => {
          if (this.unlock) {
            this.unlock()
            this.unlock = undefined
          }
          if (!this.disconnecting) this.connecting = undefined
          throw err
        })
      })
    })
  }

  private connectService(want: Want, context: common.UIAbilityContext): Promise<Connection> {
    const generation = ++this.connectionGeneration
    return new Promise((resolve, reject) => {
      let id = -1
      let timer = -1
      let connected = false
      id = context.connectServiceExtensionAbility(want, {
        onConnect: (elementName: bundleManager.ElementName, remote: rpc.RemoteObject) => {
          if (generation !== this.connectionGeneration) return
          clearTimeout(timer)
          connected = true
          resolve({id, remote})
        },
        onDisconnect: (elementName: bundleManager.ElementName) => {
          if (generation !== this.connectionGeneration) return
          clearTimeout(timer)
          this.connectionGeneration++
          const diag = this.readVpnDiagTail()
          const suffix = diag.length > 0 ? ` | ${diag}` : ''
          if (!connected) {
            reject(new Error(`VpnExtAbility disconnected during connection${suffix}`))
            return
          }
          this.connecting = undefined
          this.activeSessions.clear()
          this.unlock?.()
          this.unlock = undefined
          this.onDisconnected?.(`${elementName.abilityName} disconnected unexpectedly${suffix}`)
        },
        onFailed: (code: number) => {
          clearTimeout(timer)
          reject(new Error(`connectServiceExtensionAbility failed: ${code}`))
        },
      } as common.ConnectOptions)
      timer = setTimeout(() => {
        if (generation !== this.connectionGeneration || connected) return
        this.connectionGeneration++
        reject(new Error('VpnExtAbility connection timed out'))
        context.disconnectServiceExtensionAbility(id).catch(() => {})
      }, 15000)
    })
  }

  private ensureConnected(): Promise<rpc.RemoteObject> {
    if (!this.connecting) {
      this.connecting = this.connect()
      publishEvent('SERVICE_YIELD', '')
    }
    return this.connecting.then((connection: Connection) => connection.remote)
  }

  private disconnect(): Promise<void> {
    if (this.disconnecting) return this.disconnecting
    const active = this.connecting
    if (!active) return Promise.resolve()
    this.connecting = undefined
    this.activeSessions.clear()
    this.disconnecting = active.then((connection: Connection) => {
      this.connectionGeneration++
      return this.context.disconnectServiceExtensionAbility(connection.id)
    }).catch((err: Error) => {
      console.log(`Disconnect VpnExtAbility failed: ${err.message}`)
    }).finally(() => {
      this.unlock?.()
      this.unlock = undefined
      this.disconnecting = undefined
    })
    return this.disconnecting
  }

  private connectedRemote(): Promise<rpc.RemoteObject> {
    if (!this.connecting) return Promise.reject(new Error('VpnExtAbility disconnected'))
    return this.connecting.then((connection: Connection) => connection.remote)
  }

  async handleMoveTaskToBack(result: MethodResult): Promise<void> {
    let ok = false
    try {
      if (deviceInfo.deviceType !== '2in1') {
        await this.context.moveAbilityToBackground()
        ok = true
      } else if (this.tray) {
        ok = await this.tray.moveToBack()
      } else if (this.trayStage) {
        await this.trayStage.getMainWindowSync().minimize()
        ok = true
      }
    } catch (err) {
      console.warn(`Cannot background FlClash: ${err}`)
    }
    result.success(ok)
  }

  handleGetPackages(result: MethodResult): Promise<void> {
    return antifraudPicker.selectFraudApp(this.context).then((antifraudAppResult: antifraudPicker.AntifraudAppResult) => {
      const bundleList: Bundle[] = []
      for (const singleAntifraudAppInfo of antifraudAppResult.appInfo) {
        bundleList.push({ packageName: singleAntifraudAppInfo.bundleName, label: singleAntifraudAppInfo.label, system: false, internet: true, lastUpdateTime: 0 } as Bundle)
      }
      result.success(JSON.stringify(bundleList))
    }).catch((err: Error) => {
      console.log(`Call getPackages failed <= ${err.message ?? err}`)
      result.success('[]')
    })
  }

  handleInit(): Promise<string> {
    return this.ensureConnected().then((remote: rpc.RemoteObject) => {
      const options = new rpc.MessageOption()
      const send = rpc.MessageSequence.create()
      const reply = rpc.MessageSequence.create()
      options.setAsync(false)
      return remote.sendMessageRequest(RPCType.initCore, send, reply, options).then((requestResult: rpc.RequestResult) => {
        if (requestResult.errCode !== 0) {
          return `initCore IPC failed: ${requestResult.errCode}`
        }
        return requestResult.reply.readString()
      }).finally(() => {
        send.reclaim()
        reply.reclaim()
      })
    })
  }

  handleShutdown(): Promise<void> {
    const sessions = Array.from(this.activeSessions.keys())
    this.activeSessions.clear()
    const closes = sessions.map((session: number) => this.handleCloseFrameSession(session).catch(() => {
    }))
    return Promise.all(closes).then(() => this.disconnect())
  }

  handleOpenFrameSession(onFrame: (session: number, data: Uint8Array) => void): Promise<number> {
    return this.connectedRemote().then((remote: rpc.RemoteObject) => {
      const stub = new FrameStub('frameSession', onFrame)
      const options = new rpc.MessageOption()
      const send = rpc.MessageSequence.create()
      const reply = rpc.MessageSequence.create()
      options.setAsync(false)
      send.writeRemoteObject(stub)
      return remote.sendMessageRequest(RPCType.openFrameSession, send, reply, options).then((requestResult: rpc.RequestResult) => {
        if (requestResult.errCode !== 0) {
          throw new Error(`openFrameSession IPC failed: ${requestResult.errCode}`)
        }
        const session = requestResult.reply.readLong()
        if (session > 0) {
          this.activeSessions.set(session, stub)
          stub.bindSession(session)
        }
        return session
      }).finally(() => {
        send.reclaim()
        reply.reclaim()
      })
    })
  }

  handleSendFrame(session: number, frame: Uint8Array): Promise<boolean> {
    const run = (): Promise<boolean> => {
      return this.connectedRemote().then((remote: rpc.RemoteObject) => {
        return this.sender.sendBytesWithReply<string>(
          remote,
          RPCType.sendFrame,
          frame,
          (send: rpc.MessageSequence) => {
            send.writeLong(session)
          },
          (reply: rpc.MessageSequence) => reply.readString(),
        ).then((status: string) => {
          if (status === 'OK') {
            return true
          }
          if (status.length === 0) {
            throw new Error(`VpnExtAbility empty reply (session=${session},len=${frame.length})`)
          }
          throw new Error(status)
        })
      })
    }
    const next = this.frameSendQueue.then(run, run)
    this.frameSendQueue = next.then(() => {
    }, () => {
    })
    return next
  }

  handleCloseFrameSession(session: number): Promise<void> {
    this.activeSessions.delete(session)
    return this.connectedRemote().then((remote: rpc.RemoteObject) => {
      const options = new rpc.MessageOption()
      const send = rpc.MessageSequence.create()
      const reply = rpc.MessageSequence.create()
      options.setAsync(true)
      send.writeLong(session)
      return remote.sendMessageRequest(RPCType.closeFrameSession, send, reply, options).then(() => {
      }).finally(() => {
        send.reclaim()
        reply.reclaim()
      })
    })
  }

  handleStartService(vpnOptions: VpnOptions, runTime: number, resultStub: ResultStub): Promise<rpc.RequestResult> {
    return this.connectedRemote().then((remote: rpc.RemoteObject) => {
      return this.sender.send(remote, RPCType.startService, JSON.stringify(vpnOptions), (send: rpc.MessageSequence) => {
        send.writeLong(runTime)
        send.writeRemoteObject(resultStub)
      })
    })
  }

  handleStopService(resultStub: ResultStub): Promise<rpc.RequestResult> {
    return this.connectedRemote().then((remote: rpc.RemoteObject) => {
      const options = new rpc.MessageOption()
      const send = rpc.MessageSequence.create()
      const reply = rpc.MessageSequence.create()
      options.setAsync(false)
      send.writeRemoteObject(resultStub)
      return remote.sendMessageRequest(RPCType.stopService, send, reply, options).finally(() => {
        send.reclaim()
        reply.reclaim()
      })
    })
  }

  handleGetRunTime(): Promise<number> {
    return this.connectedRemote().then((remote: rpc.RemoteObject) => {
      const options = new rpc.MessageOption()
      const send = rpc.MessageSequence.create()
      const reply = rpc.MessageSequence.create()
      options.setAsync(false)
      return remote.sendMessageRequest(RPCType.getRunTime, send, reply, options).then((requestResult: rpc.RequestResult) => {
        return requestResult.reply.readLong()
      }).finally(() => {
        send.reclaim()
        reply.reclaim()
      })
    })
  }

  private readVpnDiagTail(): string {
    try {
      const diagPath = `${this.context.getApplicationContext().cacheDir}/vpn_diag.log`
      if (!fs.accessSync(diagPath)) {
        return ''
      }
      const raw = fs.readTextSync(diagPath).trim()
      if (raw.length === 0) {
        return ''
      }
      const lines = raw.split(/\r?\n/)
      let crashLine = ''
      for (let i = lines.length - 1; i >= 0; i--) {
        if (lines[i].includes('[CRASH')) {
          crashLine = lines[i].trim()
          break
        }
      }
      const tail = raw.length > 360 ? raw.slice(raw.length - 360) : raw
      const normalizedTail = tail.replace(/\s+/g, ' ')
      if (crashLine.length > 0) {
        return `${crashLine} | ${normalizedTail}`
      }
      return normalizedTail
    } catch (_err) {
      return ''
    }
  }

  setOnDisconnected(callback: (message: string) => void): void {
    this.onDisconnected = callback
  }

  didCrashOnPreviousExecution(): boolean {
    return this.crashed
  }
}
