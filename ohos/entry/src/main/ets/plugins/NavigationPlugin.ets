import {
  FlutterPlugin,
  FlutterPluginBinding,
  MethodCall,
  MethodCallHandler,
  MethodChannel,
  MethodResult,
} from '@ohos/flutter_ohos'
import { deviceInfo } from '@kit.BasicServicesKit'
import { common, ConfigurationConstant } from '@kit.AbilityKit'
import { hdsMaterial } from '@kit.UIDesignKit'
import { NATIVE_NAV_STATE_KEY, nativeNavBridge } from '../models/NativeNav'

export default class NavigationPlugin implements FlutterPlugin, MethodCallHandler {
  private channel: MethodChannel | undefined
  private context: common.UIAbilityContext | undefined
  private lastColorMode: string = ''

  constructor(context?: common.UIAbilityContext) {
    this.context = context
  }

  getUniqueClassName(): string {
    return 'NavigationPlugin'
  }

  onAttachedToEngine(binding: FlutterPluginBinding): void {
    this.channel = new MethodChannel(
      binding.getBinaryMessenger(),
      'com.follow.clash/native_navigation',
    )
    this.channel.setMethodCallHandler(this)
    nativeNavBridge.bind(
      (id: string, index: number) => {
        const args = new Map<string, Object>()
        args.set('id', id)
        args.set('index', index)
        this.channel?.invokeMethod('onTabSelected', args)
      },
      (inset: number) => {
        const args = new Map<string, Object>()
        args.set('inset', inset)
        this.channel?.invokeMethod('onBarMetrics', args)
      },
    )
  }

  onDetachedFromEngine(_binding: FlutterPluginBinding): void {
    nativeNavBridge.unbind()
    if (this.channel != null) {
      this.channel.setMethodCallHandler(null)
    }
    this.channel = undefined
  }

  private supportsImmersiveMaterial(): boolean {
    if (deviceInfo.sdkApiVersion < 23) {
      return false
    }
    try {
      const types: Array<hdsMaterial.MaterialType> = hdsMaterial.getSystemMaterialTypes()
      return types.indexOf(hdsMaterial.MaterialType.IMMERSIVE) >= 0 ||
        types.indexOf(hdsMaterial.MaterialType.ADAPTIVE) >= 0
    } catch (_err) {
      return false
    }
  }

  onMethodCall(call: MethodCall, result: MethodResult): void {
    switch (call.method) {
      case 'syncState': {
        const raw = typeof call.args === 'string'
          ? call.args
          : (call.args != null ? JSON.stringify(call.args) : '')
        AppStorage.setOrCreate(NATIVE_NAV_STATE_KEY, raw)
        result.success(true)
        break
      }
      case 'setColorMode': {
        const mode = typeof call.args === 'string' ? call.args : 'system'
        if (mode !== this.lastColorMode && this.context != null) {
          this.lastColorMode = mode
          const colorMode = mode === 'dark'
            ? ConfigurationConstant.ColorMode.COLOR_MODE_DARK
            : mode === 'light'
              ? ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT
              : ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET
          try {
            this.context.getApplicationContext().setColorMode(colorMode)
          } catch (err) {
            console.warn(`setColorMode failed: ${JSON.stringify(err)}`)
          }
        }
        result.success(true)
        break
      }
      case 'getCapabilities': {
        const caps = new Map<string, Object>()
        caps.set('sdkApiVersion', deviceInfo.sdkApiVersion)
        caps.set('supportsImmersiveMaterial', this.supportsImmersiveMaterial())
        result.success(caps)
        break
      }
      default:
        result.notImplemented()
    }
  }
}
