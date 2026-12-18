import { vpnExtension, VpnExtensionAbility, connection } from '@kit.NetworkKit'
import { Want } from '@kit.AbilityKit'
import { rpc } from '@kit.IPCKit'
import { initDiagnostics, openSession, sendFrameDiag, closeSession } from 'core'
import { AccessControlMode, VpnOptions } from '../models/State'
import { ChunkedSender, ChunkedReader } from '../utils/Rpc'
import { ConcordClient } from '../utils/ConcordClient'
import AbilityConstant from '@ohos.app.ability.AbilityConstant'
import NetworkManager from '../managers/NetworkManager'

const IPV4_ADDRESS = '198.18.0.1/30'
const IPV6_ADDRESS = 'fdfe:dcba:9876::1/126'
const DNS = '198.18.0.2'
const DNS6 = 'fdfe:dcba:9876::2'
const NET_ANY = '0.0.0.0'
const NET_ANY6 = '::'
const DEFAULT_TUN_MTU = 1400
const UPSTREAM_DEFAULT_TUN_MTU = 9000
const MIN_TUN_MTU = 1280
const MAX_TUN_MTU = 1500

export enum RPCType {
  initCore,
  openFrameSession,
  sendFrame,
  closeFrameSession,
  startService,
  stopService,
  getRunTime,
  quickSetup,
}

class BridgedSession {
  session: number = 0
  remote: rpc.RemoteObject
  sender: ChunkedSender = new ChunkedSender()
  queue: Promise<void> = Promise.resolve()

  constructor(remote: rpc.RemoteObject) {
    this.remote = remote
  }
}

export class ServiceStub extends rpc.RemoteObject {
  private parent: VpnExtAbility
  private reader: ChunkedReader = new ChunkedReader()

  constructor(descriptor: string, parent: VpnExtAbility) {
    super(descriptor)
    this.parent = parent
  }

  onRemoteMessageRequest(code: number, send: rpc.MessageSequence, reply: rpc.MessageSequence, option: rpc.MessageOption): boolean | Promise<boolean> {
    if (code === RPCType.initCore) {
      this.parent.handleInitCore(reply)
      return true
    } else if (code === RPCType.openFrameSession) {
      const remote = send.readRemoteObject() as rpc.RemoteObject
      this.parent.handleOpenFrameSession(remote, reply)
      return true
    } else if (code === RPCType.sendFrame) {
      try {
        const bytes = this.reader.readBytes(send)
        if (bytes === null) {
          reply.writeString('OK')
          return true
        }
        const session = send.readLong()
        this.parent.handleSendFrame(session, bytes, reply)
      } catch (err) {
        const msg = err instanceof Error ? err.message : `${err}`
        reply.writeString(`ERR:stub:${msg}`)
      }
      return true
    } else if (code === RPCType.closeFrameSession) {
      const session = send.readLong()
      this.parent.handleCloseFrameSession(session)
      return true
    } else if (code === RPCType.startService) {
      const raw = this.reader.read(send)
      if (raw === null) return true
      const vpnOptions = JSON.parse(raw) as VpnOptions
      const runTime = send.readLong()
      const remote = send.readRemoteObject() as rpc.RemoteObject
      this.parent.handleStartService(vpnOptions, runTime, remote)
      return true
    } else if (code === RPCType.stopService) {
      const remote = send.readRemoteObject() as rpc.RemoteObject
      this.parent.handleStopService(remote)
      return true
    } else if (code === RPCType.getRunTime) {
      this.parent.handleGetRunTime(reply)
      return true
    } else if (code === RPCType.quickSetup) {
      const setupParams = this.reader.read(send)
      if (setupParams === null) return true
      const initParams = send.readString()
      const remote = send.readRemoteObject() as rpc.RemoteObject
      this.parent.handleQuickSetup(initParams, setupParams, remote)
      return true
    } else {
      return false
    }
  }
}

export default class VpnExtAbility extends VpnExtensionAbility {
  private service: ServiceStub | undefined
  private vpnConnection: vpnExtension.VpnConnection | undefined
  private tunRunning: boolean = false
  private networkManager: NetworkManager | undefined
  private runTime: number = 0
  private sender: ChunkedSender = new ChunkedSender()
  private concord: ConcordClient = new ConcordClient()
  private frameSessions: Map<number, BridgedSession> = new Map<number, BridgedSession>()

  onCreate(want: Want): void {
    try {
      const diagPath = `${this.context.getApplicationContext().cacheDir}/vpn_diag.log`
      initDiagnostics(diagPath)
    } catch (_err) {
    }
    this.concord.ensureStarted()
    this.vpnConnection = vpnExtension.createVpnConnection(this.context)
    this.networkManager = new NetworkManager()
    this.networkManager.subscribe(
      (servers: string[], changed: boolean): Promise<void> => this.concord.updateNetwork(servers, changed),
    ).catch((err: Error) => {
      console.log(`NetworkManager subscribe failed <= ${err.message ?? err}`)
    })
  }

  onDestroy(): void {
    this.closeAllFrameSessions()
    this.teardownTun().finally(() => {
      this.concord.close()
      this.networkManager?.unsubscribe().catch(() => {
      })
    })
  }

  onConnect(want: Want): rpc.RemoteObject {
    if (!this.service) this.service = new ServiceStub('ServiceStub', this)
    return this.service
  }

  onDisconnect(want: Want): void {
  }

  onMemoryLevel(level: AbilityConstant.MemoryLevel): void {
    if (level === AbilityConstant.MemoryLevel.MEMORY_LEVEL_CRITICAL) {
      this.concord.forceGC()
    }
  }

  private toLinkAddress(cidr: string, family: number): vpnExtension.LinkAddress {
    const parts = cidr.split('/')
    const address: connection.NetAddress = { address: parts[0], family }
    return { address, prefixLength: Number(parts[1]) }
  }

  private toRouteInfo(cidr: string, family: number): vpnExtension.RouteInfo {
    const destination = this.toLinkAddress(cidr, family)
    const gateway: connection.NetAddress = { address: '', family }
    return {
      interface: 'vpn-tun',
      destination,
      gateway,
      hasGateway: false,
      isDefaultRoute: destination.prefixLength === 0,
    }
  }

  private resolveMtu(mtu: number): number {
    if (mtu <= 0 || mtu === UPSTREAM_DEFAULT_TUN_MTU) {
      return DEFAULT_TUN_MTU
    }
    return Math.min(Math.max(mtu, MIN_TUN_MTU), MAX_TUN_MTU)
  }

  private toVpnConfig(options: VpnOptions): vpnExtension.VpnConfig {
    const configuredRoutes = (options.routes && options.routes.length > 0)
      ? options.routes
      : (options.routeAddress ?? [])
    const routeAll = configuredRoutes.length === 0
    const ipv4RouteAddress = configuredRoutes.filter((it: string) => !it.includes(':'))
    const ipv6RouteAddress = configuredRoutes.filter((it: string) => it.includes(':'))

    const addresses: vpnExtension.LinkAddress[] = [this.toLinkAddress(IPV4_ADDRESS, 1)]
    const routes: vpnExtension.RouteInfo[] = routeAll
      ? [this.toRouteInfo(`${NET_ANY}/0`, 1)]
      : ipv4RouteAddress.map((it: string) => this.toRouteInfo(it, 1))
    const dnsAddresses: string[] = [DNS]

    if (options.ipv6) {
      addresses.push(this.toLinkAddress(IPV6_ADDRESS, 2))
      routes.push(...(routeAll
        ? [this.toRouteInfo(`${NET_ANY6}/0`, 2)]
        : ipv6RouteAddress.map((it: string) => this.toRouteInfo(it, 2))))
      dnsAddresses.push(DNS6)
    }

    // Split routes can exclude the VPN's own resolver, notably fdfe::/16 under fc00::/7.
    if (!routeAll) {
      if (!ipv4RouteAddress.includes(`${DNS}/32`)) {
        routes.push(this.toRouteInfo(`${DNS}/32`, 1))
      }
      if (options.ipv6 && !ipv6RouteAddress.includes(`${DNS6}/128`)) {
        routes.push(this.toRouteInfo(`${DNS6}/128`, 2))
      }
    }

    const config: vpnExtension.VpnConfig = {
      addresses,
      routes,
      dnsAddresses,
      mtu: this.resolveMtu(options.mtu),
      isIPv4Accepted: true,
      isIPv6Accepted: options.ipv6,
      isBlocking: false,
    }

    const accessControl = options.accessControlProps
    if (accessControl && accessControl.enable) {
      if (accessControl.mode === AccessControlMode.ACCEPT_SELECTED) {
        config.trustedApplications = [...accessControl.acceptList, this.context.applicationInfo.name]
      } else {
        config.blockedApplications = accessControl.rejectList.filter((it: string) => it !== this.context.applicationInfo.name)
      }
    }

    return config
  }

  private toTunAddresses(options: VpnOptions): string[] {
    const addresses: string[] = [IPV4_ADDRESS]
    if (options.ipv6) {
      addresses.push(IPV6_ADDRESS)
    }
    return addresses
  }

  private toTunDns(options: VpnOptions): string[] {
    if (options.dnsHijacking) {
      return [NET_ANY]
    }
    const servers: string[] = [DNS]
    if (options.ipv6) {
      servers.push(DNS6)
    }
    return servers
  }

  private protect(socketFd: number): Promise<boolean> {
    const conn = this.vpnConnection
    if (!conn) {
      return Promise.resolve(false)
    }
    return conn.protect(socketFd).then(() => true).catch((err: Error) => {
      console.log(`Call protect failed <= ${err.message ?? err}`)
      return false
    })
  }

  private sendCallback(remote: rpc.RemoteObject, data: string): void {
    this.sender.send(remote, 0, data, null).catch(() => {
    })
  }

  private sendResult(remote: rpc.RemoteObject, runTime: number): void {
    const options = new rpc.MessageOption()
    const send = rpc.MessageSequence.create()
    const reply = rpc.MessageSequence.create()
    options.setAsync(false)
    send.writeLong(runTime)
    remote.sendMessageRequest(0, send, reply, options).finally(() => {
      send.reclaim()
      reply.reclaim()
    })
  }

  private closeAllFrameSessions(): void {
    const sessions = Array.from(this.frameSessions.keys())
    this.frameSessions.clear()
    for (let i = 0; i < sessions.length; i++) {
      try {
        closeSession(sessions[i])
      } catch (_err) {
      }
    }
  }

  handleInitCore(reply: rpc.MessageSequence): void {
    const started = this.concord.ensureStarted()
    reply.writeString(started ? '' : 'Concord core failed to start')
  }

  handleOpenFrameSession(remote: rpc.RemoteObject, reply: rpc.MessageSequence): void {
    if (!this.concord.ensureStarted()) {
      reply.writeLong(0)
      return
    }
    const entry = new BridgedSession(remote)
    const session = openSession((frame: Uint8Array) => {
      entry.queue = entry.queue.then(() => {
        return entry.sender.sendBytes(entry.remote, 0, frame, null).then(() => {
        }).catch(() => {
        })
      })
    })
    if (session > 0) {
      entry.session = session
      this.frameSessions.set(session, entry)
    }
    reply.writeLong(session)
  }

  handleSendFrame(session: number, frame: Uint8Array, reply: rpc.MessageSequence): void {
    if (session <= 0) {
      reply.writeString(`ERR:vpn_session=${session},len=${frame.length}`)
      return
    }
    try {
      const diag = sendFrameDiag(session, frame)
      reply.writeString(diag.length === 0 ? 'OK' : diag)
    } catch (err) {
      const msg = err instanceof Error ? err.message : `${err}`
      reply.writeString(`ERR:vpn_throw:${msg}`)
    }
  }

  handleCloseFrameSession(session: number): void {
    if (session <= 0) {
      return
    }
    this.frameSessions.delete(session)
    try {
      closeSession(session)
    } catch (_err) {
    }
  }

  private teardownTun(): Promise<void> {
    if (!this.tunRunning) {
      return Promise.resolve()
    }
    this.tunRunning = false
    return this.concord.stopTun().catch(() => {
    }).then((): Promise<void> => {
      const conn = this.vpnConnection
      if (!conn) {
        return Promise.resolve()
      }
      return conn.destroy().catch(() => {
      })
    })
  }

  handleStartService(vpnOptions: VpnOptions, runTime: number, remote: rpc.RemoteObject): void {
    if (vpnOptions.enable) {
      const mtu = this.resolveMtu(vpnOptions.mtu)
      const vpnConfig = this.toVpnConfig(vpnOptions)

      this.teardownTun().then(async (): Promise<number> => {
        await this.networkManager?.refresh()
        const conn = this.vpnConnection
        if (!conn) {
          return Promise.reject(new Error('VpnConnection is unavailable'))
        }
        return conn.create(vpnConfig)
      }).then((fd: number) => this.concord.startTun(
        fd,
        (socketFd: number): Promise<boolean> => this.protect(socketFd),
        {
          mtu,
          address: this.toTunAddresses(vpnOptions),
          dns: this.toTunDns(vpnOptions),
          congestionController: vpnOptions.congestionController ?? '',
        },
      )).then(() => {
        this.tunRunning = true
        this.runTime = runTime !== 0 ? runTime : Date.now()
      }).catch((err: Error) => {
        console.log(`Call startTun failed <= ${err.message ?? err}`)
        this.vpnConnection?.destroy().catch(() => {
        })
        this.tunRunning = false
        this.runTime = 0
      }).finally(() => {
        this.sendResult(remote, this.runTime)
      })
    } else {
      this.tunRunning = false
      this.runTime = runTime !== 0 ? runTime : Date.now()
      this.sendResult(remote, this.runTime)
    }
  }

  handleStopService(remote: rpc.RemoteObject): void {
    this.teardownTun().finally(() => {
      this.runTime = 0
      this.sendResult(remote, this.runTime)
    })
  }

  handleGetRunTime(reply: rpc.MessageSequence): void {
    reply.writeLong(this.runTime)
  }

  handleQuickSetup(initParams: string, setupParams: string, remote: rpc.RemoteObject): void {
    this.concord.quickSetup(initParams, setupParams).then((err: string) => {
      this.sendCallback(remote, err)
    }).catch((err: Error) => {
      this.sendCallback(remote, err.message ?? `${err}`)
    })
  }
}
