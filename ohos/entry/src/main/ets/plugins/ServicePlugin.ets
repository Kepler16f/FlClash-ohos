import {
  FlutterPlugin,
  FlutterPluginBinding,
  MethodCall,
  MethodCallHandler,
  MethodChannel,
  MethodResult,
} from '@ohos/flutter_ohos'
import { ResultStub } from '../entryability/EntryAbility'
import { State, VpnOptions } from '../models/State'
import { publishEvent } from '../utils/Event'
import { globalState, RunState } from '../GlobalState'
import EntryAbility from '../entryability/EntryAbility'

export default class ServicePlugin implements FlutterPlugin, MethodCallHandler {
  private parent: EntryAbility
  private channel: MethodChannel | undefined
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
  }

  onDetachedFromEngine(binding: FlutterPluginBinding): void {
    if (this.channel != null) {
      this.channel.setMethodCallHandler(null)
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
      case 'openFrameSession':
        this.openFrameSession(result)
        break
      case 'sendFrame':
        this.sendFrame(call, result)
        break
      case 'closeFrameSession':
        this.closeFrameSession(call, result)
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
      case 'listUsage':
        result.success([])
        break
      case 'readUsage':
        result.success('')
        break
      case 'setUsageRecording':
      case 'collectUsage':
      case 'dropUsage':
      case 'clearUsage':
        result.success(null)
        break
      default:
        result.notImplemented()
    }
  }

  private initialize(result: MethodResult): void {
    this.parent.setOnDisconnected((message: string) => {
      this.runtimeRevision++
      this.pending?.(0)
      globalState.runTime = 0
      globalState.runState = RunState.stop
      this.channel?.invokeMethod('disconnected', message)
      publishEvent('SERVICE_STOP', '')
    })
    this.parent.handleInit().then((error: string) => {
      if (error.length > 0) {
        this.parent.handleShutdown().finally(() => {
          result.success(error)
        })
      } else {
        result.success('')
      }
    }).catch((err: Error) => {
      this.parent.handleShutdown().finally(() => {
        result.success(err.message ?? `${err}`)
      })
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

  private openFrameSession(result: MethodResult): void {
    this.parent.handleOpenFrameSession((session: number, frame: Uint8Array) => {
      const payload = new Map<string, Object>()
      payload.set('session', session)
      payload.set('frame', frame)
      this.channel?.invokeMethod('frame', payload)
    }).then((session: number) => {
      result.success(session)
    }).catch((err: Error) => {
      console.log(`Open Concord session failed: ${err.message ?? err}`)
      result.success(0)
    })
  }

  private toUint8Array(raw: Object | undefined): Uint8Array | undefined {
    if (raw instanceof Uint8Array) {
      return raw
    }
    if (raw instanceof ArrayBuffer) {
      return new Uint8Array(raw)
    }
    if (raw instanceof Int8Array) {
      return new Uint8Array(raw.buffer, raw.byteOffset, raw.byteLength)
    }
    return undefined
  }

  private sendFrame(call: MethodCall, result: MethodResult): void {
    const args = call.args as Map<string, Object> | undefined
    const session = (args?.get('session') as number | undefined) ?? 0
    const frame = this.toUint8Array(args?.get('frame'))
    if (session <= 0 || !frame) {
      result.error('INVALID_FRAME', `Invalid Concord frame args: session=${session}`, '')
      return
    }
    this.parent.handleSendFrame(session, frame).then((ok: boolean) => {
      result.success(ok)
    }).catch((err: Error) => {
      console.error(`Send Concord frame failed: ${err.message ?? err}`)
      result.error('SEND_FRAME_FAILED', err.message ?? `${err}`, '')
    })
  }

  private closeFrameSession(call: MethodCall, result: MethodResult): void {
    const session = typeof call.args === 'number' ? call.args : 0
    if (session > 0) {
      this.parent.handleCloseFrameSession(session).catch(() => {
      }).finally(() => {
        result.success(null)
      })
      return
    }
    result.success(null)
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
