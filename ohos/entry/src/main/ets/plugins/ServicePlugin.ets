import {
  FlutterPlugin,
  FlutterPluginBinding,
  MethodCall,
  MethodCallHandler,
  MethodChannel,
  MethodResult,
} from '@ohos/flutter_ohos'
import { CallbackStub, ResultStub } from '../entryability/EntryAbility'
import { State, VpnOptions } from '../models/State'
import { publishEvent } from '../utils/Event'
import { globalState, RunState } from '../GlobalState'
import EntryAbility from '../entryability/EntryAbility'

export default class ServicePlugin implements FlutterPlugin, MethodCallHandler {
  private parent: EntryAbility
  private channel: MethodChannel | undefined
  private coreChannel: MethodChannel | undefined
  private pending: ((runTime: number) => void) | undefined
  private runtimeRevision: number = 0

  constructor(entryAbility: EntryAbility) {
    this.parent = entryAbility
  }

  getUniqueClassName(): string {
    return 'ServicePlugin'
  }

  onAttachedToEngine(binding: FlutterPluginBinding): void {
    this.channel = new MethodChannel(binding.getBinaryMessenger(), 'com.follow.clash/service')
    this.channel.setMethodCallHandler(this)
    this.coreChannel = new MethodChannel(binding.getBinaryMessenger(), 'com.follow.clash/core')
    this.coreChannel.setMethodCallHandler(this)
  }

  onDetachedFromEngine(binding: FlutterPluginBinding): void {
    if (this.channel != null) {
      this.channel.setMethodCallHandler(null)
    }
    if (this.coreChannel != null) {
      this.coreChannel.setMethodCallHandler(null)
    }
  }

  onMethodCall(call: MethodCall, result: MethodResult): void {
    switch (call.method) {
      case 'init':
        this.initialize(result)
        break
      case 'shutdown':
        this.shutdown(result)
        break
      case 'invokeMethod':
        this.invokeMethod(call, result)
        break
      case 'getRunTime':
        this.getRunTime(result)
        break
      case 'syncState':
        this.syncState(call, result)
        break
      case 'start':
        this.transition(true, result)
        break
      case 'stop':
        this.transition(false, result)
        break
      default:
        result.notImplemented()
    }
  }

  private initialize(result: MethodResult): void {
    const callbackStub = new CallbackStub('setEventListener', (data: string | Uint8Array) => {
      this.channel?.invokeMethod('event', data)
    })
    this.parent.handleInit(callbackStub).then(() => {
      result.success('')
    }).catch((err: Error) => {
      this.parent.handleShutdown().finally(() => {
        result.success(err.message ?? `${err}`)
      })
    })
    this.parent.setOnDisconnected((message: string) => {
      this.runtimeRevision++
      this.pending?.(0)
      globalState.runTime = 0
      globalState.runState = RunState.stop
      this.channel?.invokeMethod('disconnected', message)
      publishEvent('SERVICE_STOP', '')
    })
  }

  private shutdown(result: MethodResult): void {
    this.runtimeRevision++
    this.pending?.(0)
    this.parent.handleShutdown().finally(() => {
      globalState.runTime = 0
      globalState.runState = RunState.stop
      result.success(true)
    })
  }

  private syncState(call: MethodCall, result: MethodResult): void {
    globalState.state = JSON.parse(call.args) as State
    result.success('')
  }

  private invokeMethod(call: MethodCall, result: MethodResult): void {
    const callbackStub = new CallbackStub('invokeMethod', (data: string | Uint8Array) => {
      result.success(data)
    })
    this.parent.handleInvokeMethod(call.args, callbackStub).catch((err: Error) => {
      console.log(`Core RPC failed: ${err.message}`)
      result.success(null)
    })
  }

  private transition(running: boolean, result: MethodResult): void {
    if (this.pending) {
      result.success(false)
      return
    }
    this.runtimeRevision++
    const previous = globalState.runTime
    if (running === (previous !== 0)) {
      result.success(true)
      return
    }
    globalState.runState = RunState.pending
    let timer = -1
    const finish = (runTime: number): void => {
      if (this.pending !== finish) return
      clearTimeout(timer)
      this.runtimeRevision++
      this.pending = undefined
      globalState.runTime = runTime
      globalState.runState = runTime === 0 ? RunState.stop : RunState.start
      result.success(running === (runTime !== 0))
    }
    this.pending = finish
    timer = setTimeout(() => {
      finish(previous)
      this.channel?.invokeMethod('disconnected', 'VpnExtAbility timed out')
    }, 15000)
    const callback = new ResultStub(running ? 'handleStart' : 'handleStop', finish)
    const request = running
      ? this.parent.handleStartService(globalState.state?.vpnOptions ?? new VpnOptions(), previous, callback)
      : this.parent.handleStopService(callback)
    request.catch((err: Error) => {
      console.log(`VPN transition failed: ${err.message}`)
      finish(previous)
    })
  }

  private getRunTime(result: MethodResult): void {
    const revision = this.runtimeRevision
    this.parent.handleGetRunTime().then((runTime: number) => {
      if (!this.pending && revision === this.runtimeRevision) {
        globalState.runTime = runTime
        globalState.runState = runTime === 0 ? RunState.stop : RunState.start
      }
    }).catch((err: Error) => {
      console.log(`Get VPN runtime failed: ${err.message}`)
    }).finally(() => {
      result.success(globalState.runTime)
    })
  }
}
