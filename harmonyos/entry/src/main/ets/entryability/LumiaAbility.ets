import { AbilityConstant, UIAbility, Want } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { window } from '@kit.ArkUI';
import { PlayerStore } from 'lumia_core';
import { LumiaRuntime } from '../state/AppShellState';

const DOMAIN = 0x0000;
const TAG = 'LumiaAbility';

export default class LumiaAbility extends UIAbility {
  private mainWindow?: window.Window;

  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    hilog.info(DOMAIN, TAG, 'onCreate launchReason=%{public}d', launchParam.launchReason);
    const storageDir = `${this.context.filesDir}/lumia`;
    const store = new PlayerStore(storageDir, this.context);
    LumiaRuntime.setStore(store);
    this.handleIncomingWant(want);
  }

  onNewWant(want: Want, _launchParam: AbilityConstant.LaunchParam): void {
    this.handleIncomingWant(want);
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    windowStage.getMainWindow((err, win) => {
      if (err.code || win === undefined) {
        hilog.error(DOMAIN, TAG, 'getMainWindow failed: %{public}s', JSON.stringify(err));
        return;
      }
      this.mainWindow = win;
      this.configureImmersiveWindow(win);
      LumiaRuntime.getStore().setKeepScreenOnHandler((keepOn: boolean) => {
        if (this.mainWindow !== undefined) {
          void this.mainWindow.setWindowKeepScreenOn(keepOn).catch(() => {
            // ignore keepScreenOn failure
          });
        }
      });
    });

    windowStage.loadContent('pages/Index', (err) => {
      if (err.code) {
        hilog.error(DOMAIN, TAG, 'loadContent failed: %{public}s', JSON.stringify(err));
      }
    });
  }

  onForeground(): void {
    if (LumiaRuntime.hasStore()) {
      LumiaRuntime.getStore().onAppForegroundChanged(true);
    }
  }

  onBackground(): void {
    if (LumiaRuntime.hasStore()) {
      LumiaRuntime.getStore().onAppForegroundChanged(false);
    }
  }

  onDestroy(): void {
    if (LumiaRuntime.hasStore()) {
      void LumiaRuntime.getStore().teardown();
    }
  }

  private configureImmersiveWindow(win: window.Window): void {
    try {
      void win.setWindowLayoutFullScreen(true);
      this.syncWindowMetrics(win);
      win.on('windowSizeChange', () => {
        this.syncWindowMetrics(win);
      });
      win.on('avoidAreaChange', () => {
        this.syncWindowMetrics(win);
      });
    } catch (err) {
      const msg = err instanceof Error ? err.message : String(err);
      hilog.warn(DOMAIN, TAG, 'configureImmersiveWindow failed: %{public}s', msg);
    }
  }

  private syncWindowMetrics(win: window.Window): void {
    try {
      const props = win.getWindowProperties();
      const rect = props.windowRect;
      const uiCtx = win.getUIContext();
      LumiaRuntime.layout.windowWidthVp = uiCtx.px2vp(rect.width);
      LumiaRuntime.layout.windowHeightVp = uiCtx.px2vp(rect.height);

      const sysArea = win.getWindowAvoidArea(window.AvoidAreaType.TYPE_SYSTEM);
      const navArea = win.getWindowAvoidArea(window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR);
      LumiaRuntime.layout.topSafeVp = Math.max(24, uiCtx.px2vp(sysArea.topRect.height));
      LumiaRuntime.layout.bottomSafeVp = Math.max(12, uiCtx.px2vp(navArea.bottomRect.height));
    } catch {
      // keep safe defaults before UIContext is ready
    }
  }

  private handleIncomingWant(want: Want): void {
    const uri = want.uri;
    if (uri === undefined || uri.trim().length === 0) {
      return;
    }
    void LumiaRuntime.getStore().importAndPlayExternalUri(uri);
  }
}
