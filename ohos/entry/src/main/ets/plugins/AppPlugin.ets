import {
  FlutterPlugin,
  FlutterPluginBinding,
  MethodCall,
  MethodCallHandler,
  MethodChannel,
  MethodResult,
} from '@ohos/flutter_ohos'
import { deviceInfo } from '@kit.BasicServicesKit'
import { connection } from '@kit.NetworkKit'
import { publishEvent } from '../utils/Event'
import { openFormManager } from '../utils/Form'
import { globalState } from '../GlobalState'
import EntryAbility from '../entryability/EntryAbility'

export default class AppPlugin implements FlutterPlugin, MethodCallHandler {
  private parent: EntryAbility
  private channel: MethodChannel | undefined
  private netCon: connection.NetConnection | undefined

  constructor(entryAbility: EntryAbility) {
    this.parent = entryAbility
  }

  getUniqueClassName(): string {
    return 'AppPlugin'
  }

  onAttachedToEngine(binding: FlutterPluginBinding): void {
    this.channel = new MethodChannel(binding.getBinaryMessenger(), 'com.follow.clash/app')
    this.channel.setMethodCallHandler(this)
  }

  onDetachedFromEngine(binding: FlutterPluginBinding): void {
    this.stopWatchNetwork()
    if (this.channel != null) {
      this.channel.setMethodCallHandler(null)
    }
  }

  private emitNetworkState(): void {
    try {
      const handle = connection.getDefaultNetSync()
      const caps = connection.getNetCapabilitiesSync(handle)
      const bearers = caps.bearerTypes ?? []
      const wifi = bearers.includes(connection.NetBearType.BEARER_WIFI)
      const vpn = bearers.includes(connection.NetBearType.BEARER_VPN)
      const state = new Map<string, boolean>()
      state.set('wifi', wifi)
      state.set('vpn', vpn)
      this.channel?.invokeMethod('networkChanged', state)
    } catch (_err) {
      const state = new Map<string, boolean>()
      state.set('wifi', false)
      state.set('vpn', false)
      this.channel?.invokeMethod('networkChanged', state)
    }
  }

  private startWatchNetwork(): void {
    this.stopWatchNetwork()
    this.emitNetworkState()
    try {
      this.netCon = connection.createNetConnection()
      this.netCon.on('netAvailable', () => this.emitNetworkState())
      this.netCon.on('netCapabilitiesChange', () => this.emitNetworkState())
      this.netCon.on('netLost', () => this.emitNetworkState())
      this.netCon.on('netUnavailable', () => this.emitNetworkState())
      this.netCon.register(() => {})
    } catch (_err) {
      this.netCon = undefined
    }
  }

  private stopWatchNetwork(): void {
    if (this.netCon) {
      try {
        this.netCon.unregister(() => {})
      } catch (_err) {
      }
      this.netCon = undefined
    }
  }

  onMethodCall(call: MethodCall, result: MethodResult): void {
    switch (call.method) {
      case 'getDeviceInfo': {
        const info = new Map<string, Object>()
        info.set('sdkInt', deviceInfo.sdkApiVersion)
        info.set('isTelevision', deviceInfo.deviceType === 'tv')
        result.success(info)
        break
      }
      case 'watchNetwork': {
        const watch = call.args === true
        if (watch) {
          this.startWatchNetwork()
        } else {
          this.stopWatchNetwork()
        }
        result.success(true)
        break
      }
      case 'moveTaskToBack':
        this.parent.handleMoveTaskToBack(result)
        break
      case 'updateExcludeFromRecents':
        globalState.excludeFromRecent = (call.args as Map<string, boolean>).get('value') as boolean
        result.success(true)
        break
      case 'initShortcuts':
        result.success(true)
        break
      case 'getPackages':
        this.parent.handleGetPackages(result)
        break
      case 'isInstalledAppsPermissionGranted':
      case 'requestInstalledAppsPermission':
      case 'requestLocalNetworkPermission':
        result.success(true)
        break
      case 'getChinaPackageNames':
        result.success('[]')
        break
      case 'getPackageIcon':
        result.success('')
        break
      case 'tip':
      case 'clearDownloads':
        result.success(true)
        break
      case 'openAppSettings':
      case 'hasRootAccess':
        result.success(false)
        break
      case 'locateCaCertificate': {
        const found = new Map<string, boolean>()
        found.set('user', false)
        found.set('system', false)
        found.set('root', false)
        result.success(found)
        break
      }
      case 'getLastExitInfo':
        result.success(null)
        break
      case 'didCrashOnPreviousExecution':
        result.success(this.parent.didCrashOnPreviousExecution())
        break
      case 'setBackgroundRunning': {
        const running = (call.args as Map<string, boolean>).get('value') as boolean
        if (running) {
          if (globalState.excludeFromRecent && !globalState.excludeState) {
            openFormManager(this.parent.context.applicationInfo.name)
          }
          publishEvent('SERVICE_START', '')
        } else {
          publishEvent('SERVICE_STOP', '')
        }
        result.success(true)
        break
      }
      default:
        result.notImplemented()
    }
  }
}
