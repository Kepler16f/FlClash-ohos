import {
  FlutterPlugin,
  FlutterPluginBinding,
  MethodCall,
  MethodCallHandler,
  MethodChannel,
  MethodResult,
} from '@ohos/flutter_ohos'

export default class LinkPlugin implements FlutterPlugin, MethodCallHandler {
  private channel: MethodChannel | null = null
  private pending: string[] = []
  private listening: boolean = false

  getUniqueClassName(): string {
    return 'LinkPlugin'
  }

  onAttachedToEngine(binding: FlutterPluginBinding): void {
    this.channel = new MethodChannel(binding.getBinaryMessenger(), 'com.follow.clash/link')
    this.channel.setMethodCallHandler(this)
  }

  onDetachedFromEngine(binding: FlutterPluginBinding): void {
    this.listening = false
    if (this.channel != null) {
      this.channel.setMethodCallHandler(null)
    }
  }

  pushLink(uri?: string): void {
    if (!uri || uri.length === 0) {
      return
    }
    if (this.listening && this.channel != null) {
      this.channel.invokeMethod('link', uri)
    } else {
      this.pending.push(uri)
    }
  }

  onMethodCall(call: MethodCall, result: MethodResult): void {
    if (call.method === 'takeLinks') {
      this.listening = true
      const items = this.pending.slice()
      this.pending = []
      result.success(items)
    } else {
      result.notImplemented()
    }
  }
}
