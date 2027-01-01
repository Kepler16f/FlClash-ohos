import { HdsTabs, HdsTabsController, hdsMaterial } from '@kit.UIDesignKit'
import { SymbolGlyphModifier } from '@kit.ArkUI'
import { deviceInfo } from '@kit.BasicServicesKit'
import {
  NativeNavItem,
  NativeNavState,
  nativeNavBridge,
  parseNativeNavState,
} from '../models/NativeNav'

const FLOATING_BAR_HEIGHT = 60
const DOCKED_BAR_HEIGHT = 56
const FLOATING_SHADOW_HEADROOM = 12
const MIN_FLOATING_BOTTOM_MARGIN = 16
const FALLBACK_EDGE_MARGIN = 20

@Component
export struct NativeBottomBar {
  @Prop @Watch('onStateJsonChange') stateJson: string = ''
  @Prop @Watch('onAvoidChange') bottomAvoidVp: number = 0
  @State private navState: NativeNavState = parseNativeNavState('')
  private tabsController: HdsTabsController = new HdsTabsController()
  private syncingFromFlutter: boolean = false
  private supportsHdsImmersive: boolean = false
  private lastReportedInset: number = -1

  aboutToAppear(): void {
    this.supportsHdsImmersive = this.probeImmersiveSupport()
    this.navState = parseNativeNavState(this.stateJson)
    this.reportMetrics()
  }

  private probeImmersiveSupport(): boolean {
    if (deviceInfo.sdkApiVersion < 23) {
      return false
    }
    try {
      const types: Array<hdsMaterial.MaterialType> = hdsMaterial.getSystemMaterialTypes()
      return types.indexOf(hdsMaterial.MaterialType.IMMERSIVE) >= 0
    } catch (_err) {
      return false
    }
  }

  private onStateJsonChange(): void {
    const next = parseNativeNavState(this.stateJson)
    const indexChanged = next.currentIndex !== this.navState.currentIndex
    const layoutChanged = next.floating !== this.navState.floating ||
      next.visible !== this.navState.visible
    this.navState = next
    if (indexChanged && next.visible && next.items.length > 0 && deviceInfo.sdkApiVersion >= 23) {
      this.syncingFromFlutter = true
      try {
        this.tabsController.changeIndex(next.currentIndex)
      } catch (_err) {
      } finally {
        this.syncingFromFlutter = false
      }
    }
    if (layoutChanged) {
      this.reportMetrics()
    }
  }

  private onAvoidChange(): void {
    this.reportMetrics()
  }

  private floatingBottomMargin(): number {
    return Math.max(MIN_FLOATING_BOTTOM_MARGIN, this.bottomAvoidVp)
  }

  private reportedInsetVp(): number {
    if (this.navState.floating) {
      return FLOATING_BAR_HEIGHT + this.floatingBottomMargin()
    }
    return DOCKED_BAR_HEIGHT + this.bottomAvoidVp
  }

  private reportMetrics(): void {
    const inset = this.reportedInsetVp()
    if (Math.abs(inset - this.lastReportedInset) < 0.5) {
      return
    }
    this.lastReportedInset = inset
    nativeNavBridge.notifyBarMetrics(inset)
  }

  private resolveMaterialType(): hdsMaterial.MaterialType {
    if (this.navState.glassMode === 'none') {
      return hdsMaterial.MaterialType.NONE
    }
    if (this.navState.glassMode === 'ultra' && this.supportsHdsImmersive) {
      return hdsMaterial.MaterialType.IMMERSIVE
    }
    // Standard tier: system-adaptive material, mirroring the official HDS
    // floating bar recipe. The immersive material carries a dark-mode scrim
    // by design and is reserved for the ultra tier.
    return hdsMaterial.MaterialType.ADAPTIVE
  }

  private resolveMaterialLevel(): hdsMaterial.MaterialLevel {
    if (this.navState.glassMode === 'none') {
      return hdsMaterial.MaterialLevel.SMOOTH
    }
    if (this.navState.glassMode === 'ultra' && this.supportsHdsImmersive) {
      return hdsMaterial.MaterialLevel.EXQUISITE
    }
    // Pin the standard tier to the gentle level instead of ADAPTIVE, which
    // lets the system escalate to the heaviest material on capable devices
    // and makes the bottom scrim look as strong as the ultra tier.
    if (this.navState.glassMode === 'standard' && this.supportsHdsImmersive) {
      return hdsMaterial.MaterialLevel.GENTLE
    }
    return hdsMaterial.MaterialLevel.ADAPTIVE
  }

  private resolveBlurStyle(): BlurStyle {
    if (this.navState.glassMode === 'ultra') {
      return BlurStyle.COMPONENT_ULTRA_THICK
    }
    if (this.navState.glassMode === 'standard') {
      return this.navState.immersiveControls
        ? BlurStyle.COMPONENT_THICK
        : BlurStyle.COMPONENT_REGULAR
    }
    return BlurStyle.NONE
  }

  private symbolResource(id: string, selected: boolean): Resource {
    switch (id) {
      case 'dashboard':
        return $r('sys.symbol.square_grid_2x2')
      case 'proxies':
        return selected ? $r('sys.symbol.worldclock_fill') : $r('sys.symbol.worldclock')
      case 'requests':
        return $r('sys.symbol.mobiledata')
      case 'profiles':
        return selected ? $r('sys.symbol.doc_plaintext_fill') : $r('sys.symbol.doc_plaintext')
      case 'tools':
        return selected ? $r('sys.symbol.gearshape_fill') : $r('sys.symbol.gearshape')
      default:
        return $r('sys.symbol.square_grid_2x2')
    }
  }

  private buildSymbolModifier(id: string, selected: boolean): SymbolGlyphModifier {
    const color = selected ? this.navState.primaryColor : this.navState.unselectedColor
    return new SymbolGlyphModifier(this.symbolResource(id, selected))
      .fontSize(24)
      .fontColor([color])
      .fontWeight(selected ? FontWeight.Medium : FontWeight.Regular)
  }

  private buildTabBarStyle(item: NativeNavItem): BottomTabBarStyle {
    const symbol: TabBarSymbol = {
      normal: this.buildSymbolModifier(item.id, false),
      selected: this.buildSymbolModifier(item.id, true),
    }
    return new BottomTabBarStyle(symbol, item.label)
      .labelStyle({
        unselectedColor: this.navState.unselectedColor,
        selectedColor: this.navState.primaryColor,
      })
  }

  private onTabIndexChanged(index: number): void {
    if (this.syncingFromFlutter) {
      return
    }
    if (index < 0 || index >= this.navState.items.length) {
      return
    }
    if (index === this.navState.currentIndex) {
      return
    }
    const target = this.navState.items[index]
    this.navState = {
      visible: this.navState.visible,
      floating: this.navState.floating,
      glassMode: this.navState.glassMode,
      immersiveControls: this.navState.immersiveControls,
      currentIndex: index,
      items: this.navState.items,
      isDark: this.navState.isDark,
      pureBlack: this.navState.pureBlack,
      primaryColor: this.navState.primaryColor,
      surfaceColor: this.navState.surfaceColor,
      unselectedColor: this.navState.unselectedColor,
    }
    nativeNavBridge.notifyTabSelected(target.id, index)
  }

  private fallbackConstraintSize(): ConstraintSizeOptions {
    if (this.navState.floating) {
      return { minWidth: 260, maxWidth: 420 }
    }
    return {}
  }

  private fallbackPadding(): Padding {
    if (this.navState.floating) {
      return { left: 6, right: 6, top: 4, bottom: 4 }
    }
    return { left: 8, right: 8, top: 4, bottom: this.bottomAvoidVp }
  }

  private fallbackMargin(): Margin {
    if (this.navState.floating) {
      return {
        left: FALLBACK_EDGE_MARGIN,
        right: FALLBACK_EDGE_MARGIN,
        bottom: this.floatingBottomMargin(),
      }
    }
    return { left: 0, right: 0, top: 0, bottom: 0 }
  }

  private fallbackShadow(): ShadowOptions {
    if (this.navState.floating) {
      return {
        radius: 20,
        color: this.navState.isDark ? '#40000000' : '#1F000000',
        offsetX: 0,
        offsetY: 6,
      }
    }
    return {
      radius: 0,
      color: Color.Transparent,
      offsetX: 0,
      offsetY: 0,
    }
  }

  @Builder
  private buildHdsFloatingTabs() {
    HdsTabs({ controller: this.tabsController, index: this.navState.currentIndex }) {
      ForEach(
        this.navState.items,
        (item: NativeNavItem) => {
          TabContent() {
            Column()
              .width('100%')
              .height('100%')
              .backgroundColor(Color.Transparent)
              .hitTestBehavior(HitTestMode.None)
          }
          .backgroundColor(Color.Transparent)
          .tabBar(this.buildTabBarStyle(item))
        },
        (item: NativeNavItem) =>
          `${item.id}_${item.label}_${this.navState.primaryColor}_${this.navState.unselectedColor}`,
      )
    }
    .barPosition(BarPosition.End)
    .vertical(false)
    .barOverlap(true)
    .scrollable(false)
    .animationDuration(0)
    .barHeight(FLOATING_BAR_HEIGHT)
    .barBackgroundColor(
      this.navState.glassMode === 'none' ? this.navState.surfaceColor : Color.Transparent,
    )
    .barFloatingStyle({
      barBottomMargin: this.floatingBottomMargin(),
      // The floating bar paints a default bottom gradient mask that follows
      // the color mode — white in light, black in dark — which reads as a
      // band across the bottom edge regardless of the material tier. The
      // official HDS recipe disables it entirely.
      gradientMask: { maskColor: 'rgba(0, 0, 0, 0.0)' },
      systemMaterialEffect: {
        materialType: this.resolveMaterialType(),
        materialLevel: this.resolveMaterialLevel(),
      },
    })
    .width('100%')
    .height(FLOATING_BAR_HEIGHT + this.floatingBottomMargin() + FLOATING_SHADOW_HEADROOM)
    .clip(false)
    .backgroundColor(Color.Transparent)
    .onChange((index: number) => this.onTabIndexChanged(index))
  }

  @Builder
  private buildHdsDockedTabs() {
    HdsTabs({ controller: this.tabsController, index: this.navState.currentIndex }) {
      ForEach(
        this.navState.items,
        (item: NativeNavItem) => {
          TabContent() {
            Column()
              .width('100%')
              .height('100%')
              .backgroundColor(Color.Transparent)
              .hitTestBehavior(HitTestMode.None)
          }
          .backgroundColor(Color.Transparent)
          .tabBar(this.buildTabBarStyle(item))
        },
        (item: NativeNavItem) =>
          `${item.id}_${item.label}_${this.navState.primaryColor}_${this.navState.unselectedColor}`,
      )
    }
    .barPosition(BarPosition.End)
    .vertical(false)
    .barOverlap(false)
    .scrollable(false)
    .animationDuration(0)
    .barHeight(DOCKED_BAR_HEIGHT + this.bottomAvoidVp)
    .barBackgroundColor(
      this.navState.glassMode === 'none' ? this.navState.surfaceColor : Color.Transparent,
    )
    .barBackgroundBlurStyle(this.resolveBlurStyle())
    .width('100%')
    .height(DOCKED_BAR_HEIGHT + this.bottomAvoidVp)
    .backgroundColor(Color.Transparent)
    .onChange((index: number) => this.onTabIndexChanged(index))
  }

  @Builder
  private buildFallbackBar() {
    Row() {
      ForEach(
        this.navState.items,
        (item: NativeNavItem, index: number) => {
          Column({ space: 2 }) {
            SymbolGlyph(this.symbolResource(item.id, index === this.navState.currentIndex))
              .fontSize(24)
              .fontColor([
                index === this.navState.currentIndex
                  ? this.navState.primaryColor
                  : this.navState.unselectedColor,
              ])
            Text(item.label)
              .fontSize(10)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .fontWeight(
                index === this.navState.currentIndex ? FontWeight.Medium : FontWeight.Regular,
              )
              .fontColor(
                index === this.navState.currentIndex
                  ? this.navState.primaryColor
                  : this.navState.unselectedColor,
              )
          }
          .layoutWeight(1)
          .height('100%')
          .justifyContent(FlexAlign.Center)
          .borderRadius(this.navState.floating ? 26 : 0)
          .backgroundColor(
            this.navState.floating && index === this.navState.currentIndex
              ? (this.navState.isDark ? '#24FFFFFF' : '#14000000')
              : Color.Transparent,
          )
          .onClick(() => this.onTabIndexChanged(index))
        },
        (item: NativeNavItem) => `${item.id}_${item.label}`,
      )
    }
    .width(this.navState.floating ? 'auto' : '100%')
    .constraintSize(this.fallbackConstraintSize())
    .height(this.navState.floating ? FLOATING_BAR_HEIGHT : DOCKED_BAR_HEIGHT + this.bottomAvoidVp)
    .padding(this.fallbackPadding())
    .margin(this.fallbackMargin())
    .borderRadius(this.navState.floating ? FLOATING_BAR_HEIGHT / 2 : 0)
    .backgroundColor(
      this.navState.glassMode === 'none' ? this.navState.surfaceColor : Color.Transparent,
    )
    .backgroundBlurStyle(this.resolveBlurStyle())
    .shadow(this.fallbackShadow())
  }

  build() {
    if (this.navState.visible && this.navState.items.length > 0) {
      Column() {
        if (this.navState.floating && this.navState.glassMode === 'none') {
          // Solid tier: render the standalone capsule instead of HdsTabs,
          // whose solid full-width bar background would paint a band.
          this.buildFallbackBar()
        } else if (deviceInfo.sdkApiVersion >= 23) {
          if (this.navState.floating) {
            this.buildHdsFloatingTabs()
          } else {
            this.buildHdsDockedTabs()
          }
        } else {
          this.buildFallbackBar()
        }
      }
      .width('100%')
      .alignItems(HorizontalAlign.Center)
      .hitTestBehavior(HitTestMode.Transparent)
      .transition(TransitionEffect.OPACITY.animation({ duration: 160, curve: Curve.EaseOut }))
    }
  }
}
