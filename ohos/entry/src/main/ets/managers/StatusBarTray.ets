import { common } from '@kit.AbilityKit'
import { drawing } from '@kit.ArkGraphics2D'
import { window } from '@kit.ArkUI'
import { deviceInfo } from '@kit.BasicServicesKit'
import { statusBarManager } from '@kit.DeskTopExtensionKit'
import { image } from '@kit.ImageKit'

// Monochrome geometry from assets_source/images/icon/glyph.svg.
function trayIcon(size: number, color: number): image.PixelMap {
  const icon = image.createPixelMapSync({
    size: { width: size, height: size },
    pixelFormat: image.PixelMapFormat.RGBA_8888,
    alphaType: image.AlphaType.PREMUL,
    editable: true,
  })
  const canvas = new drawing.Canvas(icon)
  canvas.clear(0x00000000)
  canvas.scale(size / 240, size / 240)
  const pen = new drawing.Pen()
  pen.setAntiAlias(true)
  pen.setColor(color)
  pen.setStrokeWidth(46.32)
  pen.setCapStyle(drawing.CapStyle.ROUND_CAP)
  canvas.attachPen(pen)
  canvas.drawLine(59.68, 100.95, 180.02, 31.47)
  canvas.drawLine(90.56, 154.43, 150.74, 119.69)
  canvas.drawPoint(121.44, 207.92)
  canvas.detachPen()
  return icon
}

export default class StatusBarTray {
  private context: common.UIAbilityContext
  private mainWindow: window.Window
  private minimizeOnExit: () => boolean
  private registered: boolean = false
  private disposed: boolean = false

  constructor(context: common.UIAbilityContext, mainWindow: window.Window, minimizeOnExit: () => boolean) {
    this.context = context
    this.mainWindow = mainWindow
    this.minimizeOnExit = minimizeOnExit
  }

  async attach(): Promise<void> {
    let white: image.PixelMap | undefined
    let black: image.PixelMap | undefined
    try {
      if (canIUse('SystemCapability.PCService.StatusBarManager')) {
        if (deviceInfo.sdkApiVersion >= 26 &&
          !await statusBarManager.isStatusBarCapabilitySupported(this.context)) return
        if (this.disposed) return
        const size = Math.round(this.mainWindow.getUIContext().vp2px(24))
        white = trayIcon(size, 0xFFFFFFFF)
        black = trayIcon(size, 0xFF000000)
        const item: statusBarManager.StatusBarItem = {
          icons: { white, black },
          quickOperation: { title: 'FlClash', height: 1, abilityName: '' },
        }
        await new Promise<void>((resolve, reject) => {
          statusBarManager.addToStatusBar(this.context, item, (err) => {
            if (err) reject(err)
            else resolve()
          })
        })
        if (this.disposed) {
          statusBarManager.removeFromStatusBar(this.context)
          return
        }
        this.registered = true
        statusBarManager.on('statusBarIconClick', this.show)
        this.mainWindow.on('windowWillClose', this.onClose)
      }
    } catch (err) {
      console.warn(`Cannot attach status bar tray: ${err}`)
      this.dispose()
    } finally {
      white?.release()
      black?.release()
    }
  }

  show = (): void => {
    if (!this.registered) return
    this.context.showAbility().catch((err: Error) => {
      console.warn(`Cannot restore FlClash: ${err.message}`)
    })
  }

  private onClose = async (): Promise<boolean> => {
    return this.minimizeOnExit() && await this.hide()
  }

  private async hide(): Promise<boolean> {
    if (!this.registered) return false
    try {
      await this.context.hideAbility()
      return true
    } catch (err) {
      console.warn(`Cannot hide FlClash: ${err}`)
      return false
    }
  }

  async moveToBack(): Promise<boolean> {
    if (await this.hide()) return true
    try {
      await this.mainWindow.minimize()
      return true
    } catch (err) {
      console.warn(`Cannot minimize FlClash: ${err}`)
      return false
    }
  }

  dispose(): void {
    this.disposed = true
    if (!this.registered) return
    this.registered = false
    try {
      this.mainWindow.off('windowWillClose', this.onClose)
    } catch (_err) {
      // The window can already be gone in onWindowStageDestroy.
    }
    if (canIUse('SystemCapability.PCService.StatusBarManager')) {
      try {
        statusBarManager.off('statusBarIconClick', this.show)
        statusBarManager.removeFromStatusBar(this.context)
      } catch (err) {
        console.warn(`Cannot remove status bar tray: ${err}`)
      }
    }
  }
}
