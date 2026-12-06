export const NATIVE_NAV_STATE_KEY = 'native_nav_state_json'

export interface NativeNavItem {
  id: string
  label: string
}

export interface NativeNavState {
  visible: boolean
  floating: boolean
  glassMode: string
  immersiveControls: boolean
  currentIndex: number
  items: NativeNavItem[]
  isDark: boolean
  pureBlack: boolean
  primaryColor: string
  surfaceColor: string
  unselectedColor: string
}

export function createDefaultNativeNavState(): NativeNavState {
  return {
    visible: false,
    floating: true,
    glassMode: 'none',
    immersiveControls: false,
    currentIndex: 0,
    items: [],
    isDark: false,
    pureBlack: false,
    primaryColor: '#FF007AFF',
    surfaceColor: '#FFF2F2F7',
    unselectedColor: '#FF636366',
  }
}

export function parseNativeNavState(raw: string): NativeNavState {
  const fallback = createDefaultNativeNavState()
  if (!raw || raw.length === 0) {
    return fallback
  }
  try {
    const parsed = JSON.parse(raw) as Partial<NativeNavState>
    const items: NativeNavItem[] = Array.isArray(parsed.items) ? parsed.items : []
    const rawIndex = typeof parsed.currentIndex === 'number' ? parsed.currentIndex : 0
    const clampedIndex = items.length > 0 ? Math.max(0, Math.min(rawIndex, items.length - 1)) : 0
    return {
      visible: parsed.visible === true,
      floating: parsed.floating !== false,
      glassMode: typeof parsed.glassMode === 'string' ? parsed.glassMode : 'none',
      immersiveControls: parsed.immersiveControls === true,
      currentIndex: clampedIndex,
      items: items,
      isDark: parsed.isDark === true,
      pureBlack: parsed.pureBlack === true,
      primaryColor: typeof parsed.primaryColor === 'string' ? parsed.primaryColor : fallback.primaryColor,
      surfaceColor: typeof parsed.surfaceColor === 'string' ? parsed.surfaceColor : fallback.surfaceColor,
      unselectedColor: typeof parsed.unselectedColor === 'string' ? parsed.unselectedColor : fallback.unselectedColor,
    }
  } catch (_err) {
    return fallback
  }
}

export class NativeNavBridge {
  private tabHandler: ((id: string, index: number) => void) | undefined = undefined
  private metricsHandler: ((inset: number) => void) | undefined = undefined
  lastInsetVp: number = 0

  bind(
    onTabSelected: (id: string, index: number) => void,
    onBarMetrics: (inset: number) => void,
  ): void {
    this.tabHandler = onTabSelected
    this.metricsHandler = onBarMetrics
    if (this.lastInsetVp > 0) {
      this.metricsHandler(this.lastInsetVp)
    }
  }

  unbind(): void {
    this.tabHandler = undefined
    this.metricsHandler = undefined
  }

  notifyTabSelected(id: string, index: number): void {
    this.tabHandler?.(id, index)
  }

  notifyBarMetrics(inset: number): void {
    this.lastInsetVp = inset
    this.metricsHandler?.(inset)
  }
}

export const nativeNavBridge: NativeNavBridge = new NativeNavBridge()
