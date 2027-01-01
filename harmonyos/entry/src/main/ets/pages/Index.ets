import {
  HdsBarStyle,
  HdsSideBar,
  HdsTabs,
  HdsTabsController,
  HdsTabsFloatingStyle
} from '@kit.UIDesignKit';
import {
  ALL_APP_TABS,
  AppTab,
  appTabFromIndex,
  getAppTabIndex,
  getAppTabTitle,
  HapticsManager,
  PlayerStore
} from 'lumia_core';
import {
  CatalogDetailSheet,
  DiscoverView,
  LibraryView,
  LumiaSymbols,
  LumiaTokens,
  MiniPlayerBar,
  NowPlayingSheet,
  PlaylistsView,
  QueueSheet,
  SearchView,
  SettingsSheet
} from 'lumia_ui';
import { LumiaRuntime, WindowLayoutState } from '../state/AppShellState';

/**
 * Lumia HarmonyOS 根容器：
 * - 手机端：基于 `@kit.UIDesignKit` `HdsTabs` + `HdsTabsFloatingStyle` + `HdsTabsMiniBar`，
 *   默认首屏「资料库」，顺序为：资料库｜播放列表｜发现｜搜索；
 * - 折叠屏展开 / 平板端（>= 760vp 且宽高比 > 0.92）：自动切换为 `HdsSideBar` 可折叠侧边栏 + 底部居中 696vp 悬浮玻璃迷你栏；
 * - 全局承接全屏沉浸播放页（`NowPlayingSheet`）、待播队列弹窗（`QueueSheet`）与设置弹窗（`SettingsSheet`）。
 */
@Entry
@ComponentV2
struct Index {
  private readonly store: PlayerStore = LumiaRuntime.getStore();
  private readonly layout: WindowLayoutState = LumiaRuntime.layout;
  private readonly tabsController: HdsTabsController = new HdsTabsController();

  @Local showSideBar: boolean = true;

  @Builder
  phoneTabBarItem(tab: AppTab) {
    Column({ space: 3 }) {
      SymbolGlyph(LumiaSymbols.forTab(tab))
        .fontSize(21)
        .fontColor([
          this.store.selectedTab === tab
            ? LumiaTokens.ACCENT
            : LumiaTokens.TEXT_SECONDARY
        ])
      Text(getAppTabTitle(tab))
        .fontSize(10)
        .fontWeight(this.store.selectedTab === tab ? 600 : FontWeight.Medium)
        .fontColor(
          this.store.selectedTab === tab
            ? LumiaTokens.ACCENT
            : LumiaTokens.TEXT_SECONDARY
        )
        .maxLines(1)
    }
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
    .padding({ top: 4, bottom: 4 })
  }

  @Builder
  phoneFloatingMiniBar() {
    MiniPlayerBar({
      store: this.store,
      wide: false
    })
  }

  @Builder
  sideBarPanel() {
    Column({ space: 8 }) {
      Row() {
        Text('Lumia')
          .fontSize(26)
          .fontWeight(FontWeight.Bold)
          .fontColor(LumiaTokens.TEXT_PRIMARY)
          .layoutWeight(1)

        Button({ type: ButtonType.Circle }) {
          SymbolGlyph(LumiaSymbols.SETTINGS)
            .fontSize(19)
            .fontColor([LumiaTokens.ACCENT])
        }
        .width(34)
        .height(34)
        .backgroundColor(LumiaTokens.CHIP_BG)
        .onClick(() => {
          HapticsManager.selection();
          this.store.isSettingsSheetOpen = true;
        })
      }
      .width('100%')
      .padding({ left: 18, right: 16, top: Math.max(20, this.layout.topSafeVp + 8), bottom: 12 })

      ForEach(
        ALL_APP_TABS,
        (tab: AppTab) => {
          Row({ space: 12 }) {
            SymbolGlyph(LumiaSymbols.forTab(tab))
              .fontSize(19)
              .fontColor([
                this.store.selectedTab === tab
                  ? '#FFFFFFFF'
                  : LumiaTokens.ACCENT
              ])
            Text(getAppTabTitle(tab))
              .fontSize(15)
              .fontWeight(this.store.selectedTab === tab ? 600 : FontWeight.Medium)
              .fontColor(
                this.store.selectedTab === tab
                  ? '#FFFFFFFF'
                  : LumiaTokens.TEXT_PRIMARY
              )
              .layoutWeight(1)
          }
          .width('calc(100% - 24vp)')
          .height(44)
          .padding({ left: 14, right: 14 })
          .margin({ left: 12, right: 12 })
          .borderRadius(12)
          .backgroundColor(this.store.selectedTab === tab ? LumiaTokens.ACCENT : Color.Transparent)
          .onClick(() => {
            HapticsManager.selection();
            this.store.selectedTab = tab;
          })
        },
        (tab: AppTab) => tab
      )
    }
    .width('100%')
    .height('100%')
    .backgroundColor(LumiaTokens.CARD_BG)
  }

  @Builder
  tabletMainContent() {
    Stack({ alignContent: Alignment.Bottom }) {
      Column() {
        if (this.store.selectedTab === AppTab.LIBRARY) {
          LibraryView({ store: this.store, topSafeVp: this.layout.topSafeVp })
        } else if (this.store.selectedTab === AppTab.PLAYLISTS) {
          PlaylistsView({ store: this.store, topSafeVp: this.layout.topSafeVp })
        } else if (this.store.selectedTab === AppTab.HOME) {
          DiscoverView({ store: this.store, topSafeVp: this.layout.topSafeVp })
        } else {
          SearchView({ store: this.store, topSafeVp: this.layout.topSafeVp })
        }
      }
      .width('100%')
      .height('100%')

      // 折叠屏/平板底部居中 696vp 悬浮玻璃迷你播控栏
      Row() {
        MiniPlayerBar({
          store: this.store,
          wide: true
        })
      }
      .width('100%')
      .justifyContent(FlexAlign.Center)
      .padding({ left: 24, right: 24, bottom: Math.max(18, this.layout.bottomSafeVp + 8) })
    }
    .width('100%')
    .height('100%')
  }

  @Builder
  nowPlayingModalContent() {
    NowPlayingSheet({
      store: this.store,
      topSafeVp: this.layout.topSafeVp,
      bottomSafeVp: this.layout.bottomSafeVp,
      windowWidthVp: this.layout.windowWidthVp,
      onDismiss: () => {
        this.store.setPlayerExpanded(false);
      }
    })
  }

  @Builder
  queueSheetContent() {
    QueueSheet({
      store: this.store,
      onClose: () => {
        this.store.isQueueSheetOpen = false;
      }
    })
  }

  @Builder
  settingsSheetContent() {
    SettingsSheet({
      store: this.store,
      onClose: () => {
        this.store.isSettingsSheetOpen = false;
      }
    })
  }

  @Builder
  detailSheetContent() {
    CatalogDetailSheet({
      store: this.store,
      onClose: () => {
        this.store.isDetailSheetOpen = false;
      }
    })
  }

  private phoneFloatingTabStyle(): HdsTabsFloatingStyle {
    return {
      barSideMargin: 12,
      barBottomMargin: Math.max(8, this.layout.bottomSafeVp),
      miniBar: {
        miniBarBuilder: () => {
          this.phoneFloatingMiniBar();
        },
        miniBarStyle: HdsBarStyle.EXPAND
      }
    };
  }

  build() {
    Stack({ alignContent: Alignment.Top }) {
      if (this.layout.useSideBarLayout) {
        HdsSideBar({
          isShowSideBar: this.showSideBar,
          $isShowSideBar: (val: boolean) => {
            this.showSideBar = val;
          },
          sideBarWidth: 252,
          minSideBarWidth: 220,
          maxSideBarWidth: 300,
          isSideBarBlur: true,
          sideBarPanelBuilder: () => {
            this.sideBarPanel();
          },
          contentPanelBuilder: () => {
            this.tabletMainContent();
          }
        })
          .width('100%')
          .height('100%')
      } else {
        HdsTabs({
          barPosition: BarPosition.End,
          index: getAppTabIndex(this.store.selectedTab),
          controller: this.tabsController
        }) {
          TabContent() {
            LibraryView({ store: this.store, topSafeVp: this.layout.topSafeVp })
          }
          .tabBar(this.phoneTabBarItem(AppTab.LIBRARY))

          TabContent() {
            PlaylistsView({ store: this.store, topSafeVp: this.layout.topSafeVp })
          }
          .tabBar(this.phoneTabBarItem(AppTab.PLAYLISTS))

          TabContent() {
            DiscoverView({ store: this.store, topSafeVp: this.layout.topSafeVp })
          }
          .tabBar(this.phoneTabBarItem(AppTab.HOME))

          TabContent() {
            SearchView({ store: this.store, topSafeVp: this.layout.topSafeVp })
          }
          .tabBar(this.phoneTabBarItem(AppTab.SEARCH))
        }
        .scrollable(false)
        .barOverlap(true)
        .barBackgroundBlurStyle(BlurStyle.COMPONENT_THICK)
        .barFloatingStyle(this.phoneFloatingTabStyle())
        .onChange((index: number) => {
          HapticsManager.selection();
          this.store.selectedTab = appTabFromIndex(index);
        })
        .width('100%')
        .height('100%')
      }

      // 顶部轻提示胶囊
      if (this.store.transientBanner !== undefined) {
        Row() {
          Text(this.store.transientBanner)
            .fontSize(13)
            .fontWeight(FontWeight.Medium)
            .fontColor('#FFFFFFFF')
            .maxLines(2)
            .textAlign(TextAlign.Center)
            .padding({ left: 16, right: 16, top: 9, bottom: 9 })
        }
        .margin({ top: Math.max(44, this.layout.topSafeVp + 8), left: 24, right: 24 })
        .borderRadius(20)
        .backgroundColor('#D916161E')
        .shadow({ radius: 14, color: '#33000000', offsetX: 0, offsetY: 6 })
        .hitTestBehavior(HitTestMode.None)
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(LumiaTokens.PAGE_BG)
    .bindContentCover(this.store.isPlayerExpanded, this.nowPlayingModalContent(), {
      modalTransition: ModalTransition.DEFAULT,
      onDisappear: () => {
        this.store.setPlayerExpanded(false);
      }
    })
    .bindSheet(this.store.isQueueSheetOpen, this.queueSheetContent(), {
      detents: [SheetSize.MEDIUM, SheetSize.LARGE],
      dragBar: true,
      backgroundColor: '#14141C',
      onDisappear: () => {
        this.store.isQueueSheetOpen = false;
      }
    })
    .bindSheet(this.store.isSettingsSheetOpen, this.settingsSheetContent(), {
      detents: [SheetSize.LARGE],
      dragBar: true,
      backgroundColor: LumiaTokens.PAGE_BG,
      onDisappear: () => {
        this.store.isSettingsSheetOpen = false;
      }
    })
    .bindSheet(this.store.isDetailSheetOpen, this.detailSheetContent(), {
      detents: [SheetSize.LARGE],
      dragBar: true,
      backgroundColor: LumiaTokens.PAGE_BG,
      onDisappear: () => {
        this.store.isDetailSheetOpen = false;
      }
    })
  }
}
