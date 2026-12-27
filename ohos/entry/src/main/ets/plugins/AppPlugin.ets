import {
  FlutterPlugin,
  FlutterPluginBinding,
  MethodCall,
  MethodCallHandler,
  MethodChannel,
  MethodResult,
} from '@ohos/flutter_ohos'
import { BusinessError, deviceInfo } from '@kit.BasicServicesKit'
import { bundleManager } from '@kit.AbilityKit'
import { DrawableDescriptor } from '@kit.ArkUI'
import { fileIo as fs } from '@kit.CoreFileKit'
import { image } from '@kit.ImageKit'
import { connection } from '@kit.NetworkKit'
import certificateManager from '@ohos.security.certManager'
import { publishEvent } from '../utils/Event'
import { openFormManager } from '../utils/Form'
import { globalState } from '../GlobalState'
import EntryAbility from '../entryability/EntryAbility'

export default class AppPlugin implements FlutterPlugin, MethodCallHandler {
  private parent: EntryAbility
  private channel: MethodChannel | undefined
  private netCon: connection.NetConnection | undefined
  private ownIconTask: Promise<string> | undefined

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

  private async resolveOwnPackageIcon(): Promise<string> {
    const context = this.parent.context
    const bundleInfo = bundleManager.getBundleInfoForSelfSync(
      bundleManager.BundleFlag.GET_BUNDLE_INFO_WITH_APPLICATION,
    )
    const appInfo = bundleInfo.appInfo ?? context.applicationInfo
    const bundleName = appInfo.name
    const iconId = appInfo.iconId
    if (!bundleName || iconId === 0) {
      return ''
    }
    const cacheDir = `${context.cacheDir}/package_icons`
    const filePath = `${cacheDir}/${bundleName}.png`
    try {
      if (fs.accessSync(filePath)) {
        return filePath
      }
    } catch (_err) {
    }

    let pixelMap: image.PixelMap | undefined = undefined
    let imagePacker: image.ImagePacker | undefined = undefined
    let file: fs.File | undefined = undefined
    try {
      try {
        if (!fs.accessSync(cacheDir)) {
          fs.mkdirSync(cacheDir, true)
        }
      } catch (_err) {
        fs.mkdirSync(cacheDir, true)
      }
      const drawable = context.resourceManager.getDrawableDescriptor(iconId) as DrawableDescriptor
      if (!drawable) {
        return ''
      }
      pixelMap = drawable.getPixelMap()
      if (!pixelMap) {
        return ''
      }
      file = fs.openSync(filePath, fs.OpenMode.CREATE | fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC)
      imagePacker = image.createImagePacker()
      const packOpts: image.PackingOption = {
        format: 'image/png',
        quality: 100,
      }
      await imagePacker.packToFile(pixelMap, file.fd, packOpts)
      return filePath
    } catch (_err) {
      try {
        if (fs.accessSync(filePath)) {
          fs.unlinkSync(filePath)
        }
      } catch (_cleanupErr) {
      }
      return ''
    } finally {
      if (file) {
        try {
          fs.closeSync(file.fd)
        } catch (_err) {
        }
      }
      if (imagePacker) {
        try {
          imagePacker.release()
        } catch (_err) {
        }
      }
      if (pixelMap) {
        try {
          pixelMap.release()
        } catch (_err) {
        }
      }
    }
  }

  private handleGetPackageIcon(packageName: string, result: MethodResult): void {
    if (!packageName || packageName !== this.parent.context.applicationInfo.name) {
      result.success('')
      return
    }
    this.ownIconTask ??= this.resolveOwnPackageIcon().finally(() => {
      this.ownIconTask = undefined
    })
    this.ownIconTask.then((path: string) => {
      result.success(path)
    }).catch(() => {
      result.success('')
    })
  }

  private handleGetFileModifiedTimes(paths: Array<string>, result: MethodResult): void {
    const modified = new Map<string, number>()
    for (let i = 0; i < paths.length; i++) {
      const path = paths[i]
      if (!path) {
        continue
      }
      try {
        const stat = fs.statSync(path)
        const mtime = stat.mtime
        if (mtime > 0) {
          modified.set(path, mtime < 1000000000000 ? Math.trunc(mtime * 1000) : Math.trunc(mtime))
        }
      } catch (_err) {
      }
    }
    result.success(modified)
  }

  private async userCaEnabled(sha256: string): Promise<boolean | null> {
    if (!/^[0-9A-F]{64}$/.test(sha256)) {
      throw new Error('Invalid CA fingerprint')
    }
    let list: certificateManager.CMResult | undefined
    try {
      list = await certificateManager.getAllUserTrustedCertificates()
    } catch (err) {
      const error = err as BusinessError
      if (error.code === 17500002) {
        return null
      }
      const message = error.message ?? `${err}`
      throw new Error(`${error.code}: ${message}`)
    }
    if (!list || !list.certList || list.certList.length === 0) {
      return null
    }
    for (const entry of list.certList) {
      if (!entry.uri) {
        continue
      }
      let details: certificateManager.CMResult | undefined
      try {
        details = await certificateManager.getUserTrustedCertificate(entry.uri)
      } catch (err) {
        const error = err as BusinessError
        if (error.code === 17500002) {
          continue
        }
        const message = error.message ?? `${err}`
        throw new Error(`${error.code}: ${message}`)
      }
      const info = details ? details.certInfo : undefined
      if (!info || !info.fingerprintSha256) {
        continue
      }
      if (info.fingerprintSha256.replace(/[:\s]/g, '').toUpperCase() === sha256) {
        return info.state ?? entry.state
      }
    }
    return null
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
      case 'getDeviceNames': {
        const names: string[] = []
        if (deviceInfo.marketName && deviceInfo.marketName.length > 0) {
          names.push(deviceInfo.marketName)
        }
        if (deviceInfo.productModel && deviceInfo.productModel.length > 0 && !names.includes(deviceInfo.productModel)) {
          names.push(deviceInfo.productModel)
        }
        result.success(names)
        break
      }
      case 'getPackageLabel': {
        result.success('')
        break
      }
      case 'isBootRestoreEnabled':
      case 'setBootRestore':
        result.success(false)
        break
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
      case 'setMinimizeOnExit':
        this.parent.minimizeOnExit = call.args === true
        result.success(null)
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
      case 'getPackageIcon': {
        const args = call.args as Map<string, Object> | undefined
        const packageName = (args?.get('packageName') as string | undefined) ?? ''
        this.handleGetPackageIcon(packageName, result)
        break
      }
      case 'getFileModifiedTimes': {
        const args = call.args as Map<string, Object> | undefined
        const paths = (args?.get('paths') as Array<string> | undefined) ?? []
        this.handleGetFileModifiedTimes(paths, result)
        break
      }
      case 'tip':
      case 'clearDownloads':
        result.success(true)
        break
      case 'openAppSettings':
      case 'hasRootAccess':
        result.success(false)
        break
      case 'ohosUserCaEnabled': {
        this.userCaEnabled(call.args as string).then((enabled: boolean | null) => {
          result.success(enabled)
        }).catch((err: Error) => {
          result.error('CA_QUERY_FAILED', err.message ?? `${err}`, '')
        })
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
