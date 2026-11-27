import common from '@ohos.app.ability.common'
import { window } from '@kit.ArkUI'
import { FlutterPage } from '@ohos/flutter_ohos'
import { NativeBottomBar } from '../components/NativeBottomBar'
import { NATIVE_NAV_STATE_KEY } from '../models/NativeNav'

let storage = LocalStorage.getShared()
const EVENT_BACK_PRESS = 'EVENT_BACK_PRESS'

@Entry(storage)
@Component
struct Index {
  private context = getContext(this) as common.UIAbilityContext
  @LocalStorageLink('viewId') viewId: string = ''
  @StorageProp(NATIVE_NAV_STATE_KEY) navStateJson: string = ''
  @State private bottomAvoidVp: number = 0
  private mainWindow: window.Window | undefined = undefined
  private avoidAreaListener: ((data: window.AvoidAreaOptions) => void) | undefined = undefined

  aboutToAppear(): void {
    window.getLastWindow(this.context).then((win: window.Window) => {
      this.mainWindow = win
      const area = win.getWindowAvoidArea(window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR)
      this.bottomAvoidVp = px2vp(area.bottomRect.height)
      this.avoidAreaListener = (data: window.AvoidAreaOptions) => {
        if (data.type === window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR) {
          this.bottomAvoidVp = px2vp(data.area.bottomRect.height)
        }
      }
      win.on('avoidAreaChange', this.avoidAreaListener)
    }).catch(() => {
    })
  }

  aboutToDisappear(): void {
    if (this.mainWindow && this.avoidAreaListener) {
      try {
        this.mainWindow.off('avoidAreaChange', this.avoidAreaListener)
      } catch (_err) {
      }
    }
    this.mainWindow = undefined
    this.avoidAreaListener = undefined
  }

  build() {
    Stack({ alignContent: Alignment.Bottom }) {
      FlutterPage({ viewId: this.viewId })
        .width('100%')
        .height('100%')
      NativeBottomBar({
        stateJson: this.navStateJson,
        bottomAvoidVp: this.bottomAvoidVp,
      })
    }
    .width('100%')
    .height('100%')
  }

  onBackPress(): boolean {
    this.context.eventHub.emit(EVENT_BACK_PRESS)
    return true
  }
}
