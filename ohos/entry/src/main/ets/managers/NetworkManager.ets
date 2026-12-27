import { connection } from '@kit.NetworkKit'
import { Network } from '../models/Network'

const DNS_UPDATE_DELAY_MS: number = 500
const MAX_UPDATE_DELAY_MS: number = 1500
const REGISTRATION_TIMEOUT_MS: number = 5000
const RETRY_MS: number[] = [1000, 3000, 10000]

interface NetworkSnapshot {
  netId: number | null
  dns: string[]
}

export default class NetworkManager {
  private netConnection: connection.NetConnection | null = null
  private registered: boolean = false
  private registering: Promise<void> | undefined
  private cancelRegistration: (() => void) | undefined
  private networkMap: Map<number, Network> = new Map<number, Network>()
  private preDnsList: string[] = []
  private lastActiveNetId: number | null = null
  private updateTimer: number = -1
  private firstEventAt: number = 0
  private onDnsUpdate: ((servers: string[], changed: boolean) => Promise<void>) | null = null
  private pendingUpdate: Promise<void> = Promise.resolve()
  private rpcInFlight: boolean = false
  private generation: number = 0
  private retries: number = 0
  private retryScheduled: boolean = false
  private retriesExhausted: boolean = false
  private eventProbeUsed: boolean = false
  private retryNetId: number | null = null
  private retryDnsList: string[] = []
  private retryChangeVersion: number = 0
  private stateKnown: boolean = true
  private observedNetId: number | null = null
  private sawPhysicalNetwork: boolean = false
  private acknowledgedPhysicalNetwork: boolean = false
  private changeVersion: number = 0
  private acknowledgedChangeVersion: number = 0

  private asSocketAddressText(address: connection.NetAddress, port: number): string {
    if (address.family === 2 || address.address.includes(':')) {
      return `[${address.address}]:${port}`
    }
    return `${address.address}:${port}`
  }

  private bearerPriority(bearerTypes: connection.NetBearType[]): number {
    if (bearerTypes.length === 0) {
      return -1
    }
    if (bearerTypes.includes(connection.NetBearType.BEARER_VPN)) {
      return -1
    }
    let best: number = 20
    for (const bearer of bearerTypes) {
      let rank: number = 20
      if (bearer === connection.NetBearType.BEARER_WIFI) {
        rank = 0
      } else if (bearer === connection.NetBearType.BEARER_ETHERNET) {
        rank = 1
      } else if (bearer === connection.NetBearType.BEARER_BLUETOOTH) {
        rank = 3
      } else if (bearer === connection.NetBearType.BEARER_CELLULAR) {
        rank = 4
      }
      if (rank < best) {
        best = rank
      }
    }
    return best
  }

  private seedNetwork(netHandle: connection.NetHandle): void {
    const netId = netHandle?.netId
    if (!netId) {
      return
    }
    let network = this.networkMap.get(netId)
    if (!network) {
      network = new Network()
      this.networkMap.set(netId, network)
    }
    try {
      const cap = connection.getNetCapabilitiesSync(netHandle)
      if (cap?.bearerTypes) {
        network.bearerTypes = cap.bearerTypes
      }
    } catch (_err) {
    }
    try {
      const props = connection.getConnectionPropertiesSync(netHandle)
      if (props?.dnses) {
        network.dnses = props.dnses
      }
    } catch (_err) {
    }
  }

  private seedExistingNetworks(): void {
    let defaultNetId: number | null = null
    try {
      const defaultNet = connection.getDefaultNetSync()
      defaultNetId = defaultNet.netId
      this.seedNetwork(defaultNet)
    } catch (_err) {
    }
    try {
      const nets = connection.getAllNetsSync()
      const ids = new Set(nets.map((net: connection.NetHandle) => net.netId))
      for (const id of Array.from(this.networkMap.keys())) {
        if (!ids.has(id) && id !== defaultNetId) {
          if (this.observedNetId === id) this.observeNetwork(null)
          this.networkMap.delete(id)
        }
      }
      for (const netHandle of nets) {
        this.seedNetwork(netHandle)
      }
    } catch (_err) {
    }
  }

  private clearTimer(): void {
    if (this.updateTimer !== -1) {
      clearTimeout(this.updateTimer)
      this.updateTimer = -1
    }
    this.retryScheduled = false
  }

  private scheduleUpdate(delay: number = DNS_UPDATE_DELAY_MS): void {
    if (delay === DNS_UPDATE_DELAY_MS && (this.retryScheduled || this.rpcInFlight)) {
      const current = this.currentNetwork()
      if (this.sameRetryTarget(current.netId, current.dns, this.changeVersion)) return
    }
    const wasRetry = this.retryScheduled
    this.clearTimer()
    const now = Date.now()
    if (delay === DNS_UPDATE_DELAY_MS) {
      if (wasRetry || this.firstEventAt === 0 || now < this.firstEventAt) this.firstEventAt = now
    } else {
      this.firstEventAt = 0
    }
    const wait = delay === DNS_UPDATE_DELAY_MS
      ? Math.min(delay, Math.max(0, this.firstEventAt + MAX_UPDATE_DELAY_MS - now)) : delay
    const generation = this.generation
    const timer = setTimeout(() => {
      if (generation !== this.generation || this.updateTimer !== timer) return
      this.updateTimer = -1
      this.retryScheduled = false
      this.firstEventAt = 0
      this.flushNetworkUpdate()
    }, wait)
    this.updateTimer = timer
    this.retryScheduled = delay !== DNS_UPDATE_DELAY_MS
  }

  private sameDns(first: string[], second: string[]): boolean {
    return first.length === second.length && first.every((dns: string, i: number) => dns === second[i])
  }

  private sameRetryTarget(netId: number | null, dns: string[], changeVersion: number): boolean {
    return this.retryNetId === netId && this.retryChangeVersion === changeVersion &&
      this.sameDns(dns, this.retryDnsList)
  }

  private resetRetries(): void {
    this.retries = 0
    this.retriesExhausted = false
    this.eventProbeUsed = false
  }

  private observeNetwork(netId: number | null): void {
    if (this.observedNetId === netId) return
    // Preserve physical loss while its notification is coalesced or an RPC is outstanding.
    if (this.sawPhysicalNetwork) this.changeVersion++
    this.observedNetId = netId
    if (netId !== null) this.sawPhysicalNetwork = true
  }

  async prepareForStart(callback: (servers: string[], changed: boolean) => Promise<void>): Promise<void> {
    if (this.netConnection === null) {
      await this.subscribe(callback)
    } else {
      await this.refresh()
    }
    await this.pendingUpdate
    if (!this.registered || !this.stateKnown) {
      throw new Error('Network subscription or initial DNS update unavailable')
    }
  }

  cancelPendingRegistration(): void {
    if (this.cancelRegistration) {
      this.unsubscribe().catch((err: Error) => {
        console.warn(`Network unregister failed: ${err.message ?? err}`)
      })
    }
  }

  refresh(): Promise<void> {
    if (this.registering && !this.registered) {
      const active = this.netConnection
      return this.registering.then((): Promise<void> => {
        if (this.netConnection !== active || !this.registered) return Promise.resolve()
        return this.refresh()
      })
    }
    this.seedExistingNetworks()
    return this.flushNetworkUpdate(true)
  }

  private flushNetworkUpdate(refresh: boolean = false): Promise<void> {
    const generation = this.generation
    this.pendingUpdate = this.pendingUpdate.then(async (): Promise<void> => {
      if (generation === this.generation && this.registered) await this.deliver(generation, refresh)
    }).catch((err: Error) => {
      if (generation !== this.generation) return
      this.stateKnown = false
      console.error(`Concord network.update failed: ${err.message ?? err}`)
      const current = this.currentNetwork()
      if (!this.sameRetryTarget(current.netId, current.dns, this.changeVersion)) {
        if (this.updateTimer === -1) this.scheduleUpdate()
        return
      }
      if (this.retries >= RETRY_MS.length) {
        this.retriesExhausted = true
        this.clearTimer()
        this.firstEventAt = 0
      } else if (!this.retryScheduled) {
        this.scheduleUpdate(RETRY_MS[this.retries++])
      }
    })
    return this.pendingUpdate
  }

  private currentNetwork(): NetworkSnapshot {
    let bestNetId: number | null = null
    let bestNetwork: Network | null = null
    let bestRank: number = Number.MAX_SAFE_INTEGER
    let defaultNetId: number | null = null
    try {
      defaultNetId = connection.getDefaultNetSync().netId
    } catch (_err) {
    }
    if (defaultNetId !== null &&
      this.networkMap.get(defaultNetId)?.bearerTypes.includes(connection.NetBearType.BEARER_VPN)) {
      defaultNetId = this.lastActiveNetId
    }

    const netIds: number[] = Array.from(this.networkMap.keys())
    for (let i = 0; i < netIds.length; i++) {
      const netId: number = netIds[i]
      const network: Network | undefined = this.networkMap.get(netId)
      if (!network) {
        continue
      }
      const priority = this.bearerPriority(network.bearerTypes)
      if (priority < 0) {
        continue
      }
      const rank = netId === defaultNetId ? 0 : priority + 1
      const isBetter: boolean =
        bestNetwork === null ||
        rank < bestRank ||
        (rank === bestRank && network.dnses.length > 0 && bestNetwork.dnses.length === 0) ||
        (rank === bestRank && netId === this.lastActiveNetId && bestNetId !== this.lastActiveNetId &&
          (network.dnses.length > 0 || bestNetwork.dnses.length === 0))
      if (isBetter) {
        bestRank = rank
        bestNetId = netId
        bestNetwork = network
      }
    }

    const rawDnses: connection.NetAddress[] = bestNetwork !== null ? bestNetwork.dnses : []
    const dnsList: string[] = Array.from(
      new Set(
        rawDnses
          .filter((address: connection.NetAddress) => Boolean(address?.address))
          .map((address: connection.NetAddress) => this.asSocketAddressText(address, 53))
      )
    )
    return { netId: bestNetId, dns: dnsList }
  }

  private async deliver(generation: number, refresh: boolean): Promise<void> {
    const callback = this.onDnsUpdate
    if (!callback) return

    const current = this.currentNetwork()
    const bestNetId = current.netId
    const dnsList = current.dns
    this.observeNetwork(bestNetId)
    const changeVersion = this.changeVersion
    const changed = bestNetId !== null && changeVersion !== this.acknowledgedChangeVersion

    if (!this.sameRetryTarget(bestNetId, dnsList, changeVersion)) {
      if (this.retryScheduled) this.clearTimer()
      this.retryNetId = bestNetId
      this.retryDnsList = dnsList
      this.retryChangeVersion = changeVersion
      this.resetRetries()
    } else if (this.retryScheduled) {
      return
    }
    if (this.stateKnown && !changed && this.lastActiveNetId === bestNetId &&
      this.sameDns(dnsList, this.preDnsList)) {
      this.resetRetries()
      return
    }
    if (this.retriesExhausted) {
      if (refresh) {
        this.resetRetries()
      } else {
        // One external event can probe again; repeated identical events cannot restart the backoff.
        if (this.eventProbeUsed) return
        this.eventProbeUsed = true
      }
    }
    this.rpcInFlight = true
    try {
      await callback(dnsList, changed)
    } finally {
      this.rpcInFlight = false
    }
    if (generation !== this.generation) return
    this.stateKnown = true
    this.resetRetries()
    if (changed) this.acknowledgedChangeVersion = changeVersion
    if (bestNetId !== null) this.acknowledgedPhysicalNetwork = true
    this.lastActiveNetId = bestNetId
    this.preDnsList = dnsList
  }

  subscribe(callback: (servers: string[], changed: boolean) => Promise<void>): Promise<void> {
    if (this.netConnection !== null) {
      if (this.onDnsUpdate !== callback) {
        this.generation++
        this.stateKnown = false
        this.resetRetries()
        this.clearTimer()
        this.firstEventAt = 0
        this.onDnsUpdate = callback
      }
      return this.refresh()
    }
    const registering = new Promise<void>((resolve, reject) => {
      // A previous subscription may have applied an RPC even though its result is stale.
      this.stateKnown = this.generation === 0
      this.generation++
      this.clearTimer()
      this.firstEventAt = 0
      this.resetRetries()
      this.retryNetId = null
      this.retryDnsList = []
      this.retryChangeVersion = 0
      if (!this.acknowledgedPhysicalNetwork) {
        this.observedNetId = null
        this.sawPhysicalNetwork = false
        this.changeVersion = 0
        this.acknowledgedChangeVersion = 0
      }
      this.onDnsUpdate = callback
      this.networkMap.clear()
      this.preDnsList = []
      this.lastActiveNetId = null

      const netConnection = connection.createNetConnection()
      this.netConnection = netConnection
      netConnection.on('netAvailable', (netHandle: connection.NetHandle) => {
        if (this.netConnection !== netConnection) return
        if (netHandle?.netId) {
          this.seedNetwork(netHandle)
          this.scheduleUpdate()
        }
      })

      netConnection.on('netCapabilitiesChange', (netCapabilityInfo: connection.NetCapabilityInfo) => {
        if (this.netConnection !== netConnection) return
        const netHandle = netCapabilityInfo?.netHandle
        const netId = netHandle?.netId
        const bearerTypes = netCapabilityInfo?.netCap?.bearerTypes
        if (netId && bearerTypes) {
          let network = this.networkMap.get(netId)
          if (!network) {
            network = new Network()
            this.networkMap.set(netId, network)
          }
          network.bearerTypes = bearerTypes
          if (network.dnses.length === 0 && netHandle) {
            this.seedNetwork(netHandle)
          }
          if (this.observedNetId === netId && this.bearerPriority(network.bearerTypes) < 0) {
            this.observeNetwork(null)
          }
          this.scheduleUpdate()
        }
      })

      netConnection.on('netConnectionPropertiesChange', (netConnectionPropertyInfo: connection.NetConnectionPropertyInfo) => {
        if (this.netConnection !== netConnection) return
        const netHandle = netConnectionPropertyInfo?.netHandle
        const netId = netHandle?.netId
        const dnses = netConnectionPropertyInfo?.connectionProperties?.dnses
        if (netId && dnses) {
          let network = this.networkMap.get(netId)
          if (!network) {
            network = new Network()
            this.networkMap.set(netId, network)
          }
          network.dnses = dnses
          if (network.bearerTypes.length === 0 && netHandle) {
            this.seedNetwork(netHandle)
          }
          this.scheduleUpdate()
        }
      })

      netConnection.on('netLost', (netHandle: connection.NetHandle) => {
        if (this.netConnection !== netConnection) return
        if (netHandle?.netId) {
          if (this.observedNetId === netHandle.netId) this.observeNetwork(null)
          this.networkMap.delete(netHandle.netId)
          this.scheduleUpdate()
        }
      })

      const timer = setTimeout(() => {
        if (this.netConnection !== netConnection || this.registered) return
        reject(new Error('Network registration timed out'))
        this.cancelPendingRegistration()
      }, REGISTRATION_TIMEOUT_MS)
      this.cancelRegistration = (): void => {
        clearTimeout(timer)
        resolve()
      }
      const registered = (err: Error): void => {
        if (this.netConnection !== netConnection) {
          if (!err) {
            try {
              netConnection.unregister(() => {})
            } catch (_err) {
            }
          }
          resolve()
          return
        }
        clearTimeout(timer)
        this.cancelRegistration = undefined
        if (err) {
          this.clearSubscription()
          reject(err)
        } else {
          this.registered = true
          this.seedExistingNetworks()
          this.flushNetworkUpdate()
          resolve()
        }
      }
      try {
        netConnection.register(registered)
      } catch (err) {
        clearTimeout(timer)
        this.cancelRegistration = undefined
        this.clearSubscription()
        reject(err)
      }
    })
    this.registering = registering
    return registering.catch((err: Error) => {
      if (this.registering === registering) this.clearSubscription()
      throw err
    }).finally(() => {
      if (this.registering === registering) this.registering = undefined
    })
  }

  private clearSubscription(): void {
    this.cancelRegistration?.()
    this.cancelRegistration = undefined
    this.clearTimer()
    this.onDnsUpdate = null
    this.netConnection = null
    this.registered = false
    this.registering = undefined
    this.firstEventAt = 0
    this.generation++
    this.stateKnown = false
    this.networkMap.clear()
    this.preDnsList = []
    this.lastActiveNetId = null
  }

  unsubscribe(): Promise<void> {
    const active = this.netConnection
    this.clearSubscription()
    if (!active) {
      return Promise.resolve()
    }
    return new Promise<void>((resolve, reject) => {
      active.unregister((err: Error) => {
        if (err) {
          reject(err)
        } else {
          resolve()
        }
      })
    })
  }
}
