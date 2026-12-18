import { connection } from '@kit.NetworkKit'
import { Network } from '../models/Network'

const DNS_UPDATE_DELAY_MS: number = 200

export default class NetworkManager {
  private netConnection: connection.NetConnection | null = null
  private networkMap: Map<number, Network> = new Map<number, Network>()
  private preDnsList: string[] = []
  private lastActiveNetId: number | null = null
  private updateTimer: number = -1
  private onDnsUpdate: ((servers: string[], changed: boolean) => Promise<void>) | null = null
  private pendingUpdate: Promise<void> | undefined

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
  }

  private scheduleUpdate(): void {
    this.clearTimer()
    this.updateTimer = setTimeout(() => {
      this.updateTimer = -1
      this.flushNetworkUpdate()
    }, DNS_UPDATE_DELAY_MS)
  }

  refresh(): Promise<void> {
    this.seedExistingNetworks()
    return this.flushNetworkUpdate()
  }

  private async flushNetworkUpdate(): Promise<void> {
    const callback = this.onDnsUpdate
    if (!callback) {
      return
    }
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

    const previousId = this.lastActiveNetId
    const previousDns = this.preDnsList
    const changed = previousId !== null && previousId !== bestNetId

    const rawDnses: connection.NetAddress[] = bestNetwork !== null ? bestNetwork.dnses : []
    const dnsList: string[] = Array.from(
      new Set(
        rawDnses
          .filter((address: connection.NetAddress) => Boolean(address?.address))
          .map((address: connection.NetAddress) => this.asSocketAddressText(address, 53))
      )
    )
    if (!changed && dnsList.length === this.preDnsList.length &&
      dnsList.every((dns: string, i: number) => dns === this.preDnsList[i])) {
      await this.pendingUpdate
      return
    }
    this.lastActiveNetId = bestNetId
    this.preDnsList = dnsList
    this.pendingUpdate = callback(dnsList, changed).catch((err: Error) => {
      if (this.preDnsList === dnsList) {
        this.preDnsList = previousDns
        this.lastActiveNetId = previousId
      }
      console.error(`Concord network.update failed: ${err.message ?? err}`)
    })
    await this.pendingUpdate
  }

  subscribe(callback: (servers: string[], changed: boolean) => Promise<void>): Promise<void> {
    if (this.netConnection !== null) {
      this.onDnsUpdate = callback
      return this.refresh()
    }
    return new Promise<void>((resolve, reject) => {
      this.onDnsUpdate = callback
      this.networkMap.clear()
      this.preDnsList = []
      this.lastActiveNetId = null

      const netConnection = connection.createNetConnection()
      this.netConnection = netConnection

      netConnection.on('netAvailable', (netHandle: connection.NetHandle) => {
        if (netHandle?.netId) {
          this.seedNetwork(netHandle)
          this.flushNetworkUpdate()
        }
      })

      netConnection.on('netCapabilitiesChange', (netCapabilityInfo: connection.NetCapabilityInfo) => {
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
          this.scheduleUpdate()
        }
      })

      netConnection.on('netConnectionPropertiesChange', (netConnectionPropertyInfo: connection.NetConnectionPropertyInfo) => {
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
        if (netHandle?.netId) {
          this.networkMap.delete(netHandle.netId)
          this.scheduleUpdate()
        }
      })

      this.seedExistingNetworks()
      this.flushNetworkUpdate()

      netConnection.register((err: Error) => {
        if (err) {
          this.netConnection = null
          reject(err)
        } else {
          this.flushNetworkUpdate()
          resolve()
        }
      })
    })
  }

  unsubscribe(): Promise<void> {
    this.clearTimer()
    this.onDnsUpdate = null
    this.pendingUpdate = undefined
    this.networkMap.clear()
    this.preDnsList = []
    this.lastActiveNetId = null
    const active = this.netConnection
    this.netConnection = null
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
