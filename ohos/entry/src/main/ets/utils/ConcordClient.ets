import { util } from '@kit.ArkTS'
import {
  startCore,
  openSession,
  sendFrame,
  closeSession,
  setPlatformHost,
  adoptFd,
} from 'core'

const RPC_TIMEOUT_MS = 30000
const PROTOCOL_VERSION = 1

interface RpcIssue {
  message?: string
}

interface RpcErrorData {
  kind?: string
  issues?: RpcIssue[]
}

interface RpcError {
  code?: number
  message?: string
  data?: RpcErrorData
}

interface RpcResponse {
  id?: number | null
  result?: Object | null
  error?: RpcError
}

interface PendingRequest {
  resolve: (result: Object | null) => void
  reject: (err: Error) => void
  timer: number
}

interface TunSource {
  kind: string
  handle: number
}

export interface TunStartConfig {
  mtu: number
  address: string[]
  dns: string[]
  congestionController?: string
}

interface TunStartParams {
  source: TunSource
  mtu: number
  address: string[]
  dns: string[]
  congestionController?: string
}

interface HelloProtocol {
  min: number
  max: number
}

interface HelloClient {
  name: string
  version: string
}

interface HelloParams {
  protocol: HelloProtocol
  client: HelloClient
}

interface RpcRequestEnvelope {
  jsonrpc: string
  id: number
  method: string
  params?: Object
}

export class ConcordClient {
  private session: number = 0
  private ready: Promise<number> | undefined
  private nextId: number = 1
  private pending: Map<number, PendingRequest> = new Map<number, PendingRequest>()
  private releasing: boolean = false
  private encoder: util.TextEncoder = util.TextEncoder.create()
  private decoder: util.TextDecoder = util.TextDecoder.create()

  ensureStarted(): boolean {
    return startCore() === 0
  }

  private ensureReady(): Promise<number> {
    if (this.session !== 0) {
      return Promise.resolve(this.session)
    }
    if (this.ready) {
      return this.ready
    }
    this.ready = this.connect()
    return this.ready
  }

  private async connect(): Promise<number> {
    if (!this.ensureStarted()) {
      this.ready = undefined
      throw new Error('Concord core failed to start')
    }
    const opened = openSession((frame: Uint8Array) => {
      this.onFrame(frame)
    })
    if (opened <= 0) {
      this.ready = undefined
      throw new Error('Concord core failed to open session')
    }
    this.session = opened
    try {
      const params: HelloParams = {
        protocol: { min: PROTOCOL_VERSION, max: PROTOCOL_VERSION },
        client: { name: 'flclash-ohos-vpn', version: '1' },
      }
      await this.dispatch(opened, 'core.hello', params, RPC_TIMEOUT_MS)
      return opened
    } catch (err) {
      this.dropSession(err instanceof Error ? err : new Error(`${err}`))
      throw err instanceof Error ? err : new Error(`${err}`)
    } finally {
      this.ready = undefined
    }
  }

  private onFrame(bytes: Uint8Array): void {
    let message: RpcResponse
    try {
      const text = this.decoder.decodeToString(bytes)
      message = JSON.parse(text) as RpcResponse
    } catch (_err) {
      return
    }
    const id = message.id
    if (id === undefined || id === null) {
      return
    }
    const entry = this.pending.get(id)
    if (!entry) {
      return
    }
    this.pending.delete(id)
    clearTimeout(entry.timer)
    if (message.error) {
      entry.reject(new Error(this.formatRpcError(message.error)))
      return
    }
    entry.resolve(message.result ?? null)
  }

  private formatRpcError(error: RpcError): string {
    const issues = error.data?.issues
    if (issues && issues.length > 0 && issues[0]?.message) {
      return issues[0].message as string
    }
    return error.message ?? 'Unknown Concord RPC error'
  }

  private dropSession(reason: Error): void {
    const active = this.session
    this.session = 0
    if (active > 0) {
      try {
        closeSession(active)
      } catch (_err) {
      }
    }
    const entries = Array.from(this.pending.values())
    this.pending.clear()
    for (let i = 0; i < entries.length; i++) {
      clearTimeout(entries[i].timer)
      entries[i].reject(reason)
    }
  }

  private dispatch(session: number, method: string, params: Object | undefined, timeoutMs: number): Promise<Object | null> {
    const id = this.nextId++
    const envelope: RpcRequestEnvelope = {
      jsonrpc: '2.0',
      id,
      method,
    }
    if (params !== undefined) {
      envelope.params = params
    }
    const payload = this.encoder.encodeInto(JSON.stringify(envelope))
    return new Promise<Object | null>((resolve, reject) => {
      const timer = setTimeout(() => {
        if (this.pending.delete(id)) {
          reject(new Error(`Concord RPC timed out: ${method}`))
        }
      }, timeoutMs)
      this.pending.set(id, { resolve, reject, timer })
      let accepted = false
      try {
        accepted = sendFrame(session, payload)
      } catch (err) {
        accepted = false
      }
      if (!accepted) {
        this.pending.delete(id)
        clearTimeout(timer)
        this.dropSession(new Error(`Concord session refused ${method}`))
        reject(new Error(`Concord core refused ${method}`))
      }
    })
  }

  async call(method: string, params?: Object, timeoutMs: number = RPC_TIMEOUT_MS): Promise<Object | null> {
    const active = await this.ensureReady()
    return this.dispatch(active, method, params, timeoutMs)
  }

  send(method: string, params?: Object): void {
    this.call(method, params).catch((err: Error) => {
      console.log(`Concord RPC ${method} failed <= ${err.message ?? err}`)
    })
  }

  forceGC(): void {
    if (this.releasing || this.session === 0) {
      return
    }
    this.releasing = true
    this.call('core.releaseMemory').catch(() => {
    }).finally(() => {
      this.releasing = false
    })
  }

  updateDns(servers: string[]): void {
    const payload: Record<string, Object> = {}
    payload['dnsServers'] = servers
    this.send('network.update', payload)
  }

  resetNetwork(): void {
    const payload: Record<string, Object> = {}
    payload['interfaceChanged'] = true
    this.send('network.update', payload)
  }

  async startTun(
    fd: number,
    protect: (socketFd: number) => Promise<boolean>,
    options: TunStartConfig,
  ): Promise<void> {
    setPlatformHost(protect)
    try {
      if (!this.ensureStarted()) {
        throw new Error('Concord core is not running')
      }
      const handle = adoptFd(fd)
      if (handle <= 0) {
        throw new Error('Concord core failed to adopt TUN descriptor')
      }
      const params: TunStartParams = {
        source: { kind: 'inherited', handle },
        mtu: options.mtu,
        address: options.address,
        dns: options.dns,
      }
      if (options.congestionController && options.congestionController.length > 0) {
        params.congestionController = options.congestionController
      }
      await this.call('tun.start', params)
    } catch (err) {
      setPlatformHost(null)
      throw err instanceof Error ? err : new Error(`${err}`)
    }
  }

  async stopTun(): Promise<void> {
    try {
      await this.call('tun.stop')
    } catch (err) {
      console.log(`Call tun.stop failed <= ${err instanceof Error ? err.message : err}`)
    } finally {
      setPlatformHost(null)
    }
  }

  async quickSetup(initParamsJson: string, setupParamsJson: string): Promise<string> {
    try {
      const initObj = JSON.parse(initParamsJson) as Object
      const setupObj = JSON.parse(setupParamsJson) as Object
      await this.call('core.init', initObj)
      await this.call('config.apply', setupObj)
      return ''
    } catch (err) {
      return err instanceof Error ? err.message : `${err}`
    }
  }

  close(): void {
    setPlatformHost(null)
    this.dropSession(new Error('Concord client closed'))
  }
}
