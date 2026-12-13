
import { FlutterAbility, FlutterEngine, MethodResult } from '@ohos/flutter_ohos'
import { GeneratedPluginRegistrant } from '../plugins/GeneratedPluginRegistrant'
import { common, Want, bundleManager } from '@kit.AbilityKit'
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
import { util } from '@kit.ArkTS'
import ServicePlugin from '../plugins/ServicePlugin'
import AbilityConstant from '@ohos.app.ability.AbilityConstant'
import AppPlugin from '../plugins/AppPlugin'
import WifiSsidPlugin from '../plugins/WifiSsidPlugin'
import LinkPlugin from '../plugins/LinkPlugin'
import NavigationPlugin from '../plugins/NavigationPlugin'
import NotificationManager from '../managers/NotificationManager'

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
      if (this.getDescriptor() === 'invokeMethod' || this.getDescriptor() === 'setEventListener') {
        this.onResult(util.TextEncoder.create().encodeInto(data))
      } else {
        this.onResult(data)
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

  configureFlutterEngine(flutterEngine: FlutterEngine): void {
    super.configureFlutterEngine(flutterEngine)
    flutterEngine.getPlugins()?.add(new AppPlugin(this))
    flutterEngine.getPlugins()?.add(new ServicePlugin(this))
    flutterEngine.getPlugins()?.add(new WifiSsidPlugin())
    flutterEngine.getPlugins()?.add(this.linkPlugin)
    flutterEngine.getPlugins()?.add(new NavigationPlugin())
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

  onNewWant(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    super.onNewWant(want, launchParam)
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
          if (!connected) {
            reject(new Error('VpnExtAbility disconnected during connection'))
            return
          }
          this.connecting = undefined
          this.unlock?.()
          this.unlock = undefined
          this.onDisconnected?.(`${elementName.abilityName} disconnected unexpectedly`)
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

  handleMoveTaskToBack(result: MethodResult): Promise<void> {
    return this.context.moveAbilityToBackground().finally(() => {
      result.success(true)
    })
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

  handleInit(callbackStub: CallbackStub): Promise<rpc.RequestResult> {
    return this.ensureConnected().then((remote: rpc.RemoteObject) => {
      const options = new rpc.MessageOption()
      const send = rpc.MessageSequence.create()
      const reply = rpc.MessageSequence.create()
      options.setAsync(true)
      send.writeRemoteObject(callbackStub)
      return remote.sendMessageRequest(RPCType.setEventListener, send, reply, options).finally(() => {
        send.reclaim()
        reply.reclaim()
      })
    })
  }

  handleShutdown(): Promise<void> {
    return this.disconnect()
  }

  handleInvokeMethod(data: string, callbackStub: CallbackStub): Promise<rpc.RequestResult> {
    return this.connectedRemote().then((remote: rpc.RemoteObject) => {
      return this.sender.send(remote, RPCType.invokeMethod, data, (send: rpc.MessageSequence) => {
        send.writeRemoteObject(callbackStub)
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

  setOnDisconnected(callback: (message: string) => void): void {
    this.onDisconnected = callback
  }

  didCrashOnPreviousExecution(): boolean {
    return this.crashed
  }
}
