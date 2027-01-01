import { PlayerStore } from 'lumia_core';

/**
 * 窗口尺寸与安全区响应式状态（供手机 HdsTabs 与折叠屏/平板 HdsSideBar 实时响应）。
 */
@ObservedV2
export class WindowLayoutState {
  @Trace windowWidthVp: number = 390;
  @Trace windowHeightVp: number = 844;
  @Trace topSafeVp: number = 40;
  @Trace bottomSafeVp: number = 24;

  get useSideBarLayout(): boolean {
    if (this.windowWidthVp < 760) {
      return false;
    }
    const aspect = this.windowHeightVp > 0 ? this.windowWidthVp / this.windowHeightVp : 1.0;
    return aspect > 0.92;
  }
}

/**
 * 应用进程级运行时容器（由 LumiaAbility 初始化并注入给页面层）。
 */
export class LumiaRuntime {
  private static storeInstance?: PlayerStore;
  static readonly layout: WindowLayoutState = new WindowLayoutState();

  static setStore(store: PlayerStore): void {
    LumiaRuntime.storeInstance = store;
  }

  static getStore(): PlayerStore {
    if (LumiaRuntime.storeInstance === undefined) {
      LumiaRuntime.storeInstance = new PlayerStore('/data/storage/el2/base/haps/entry/files');
    }
    return LumiaRuntime.storeInstance;
  }

  static hasStore(): boolean {
    return LumiaRuntime.storeInstance !== undefined;
  }
}
