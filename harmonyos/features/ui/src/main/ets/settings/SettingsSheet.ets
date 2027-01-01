import {
  ALL_HAPTIC_MODES,
  ALL_MEDIA_CACHE_LIMITS,
  ALL_NETEASE_QUALITIES,
  formatBytesCompact,
  getHapticModeLabel,
  getMediaCacheLimitLabel,
  getNetEaseQualityLabel,
  getStageRenderMetrics,
  HapticFeedbackMode,
  HapticsManager,
  MediaCacheLimitOption,
  NetEaseQuality,
  PlayerStore,
  StageRenderProfile
} from 'lumia_core';
import { LumiaTokens } from '../theme/DesignTokens';
import { LumiaSymbols } from '../theme/SymbolMap';

enum SettingsSubPage {
  ROOT = 'root',
  SECONDARY_SOURCES = 'secondarySources',
  LYRICS_DISPLAY = 'lyricsDisplay',
  BRIDGE = 'bridge'
}

const ALL_RENDER_PROFILES: StageRenderProfile[] = [
  StageRenderProfile.BALANCED,
  StageRenderProfile.COOL,
  StageRenderProfile.ULTRA
];

/**
 * 设置页（严格按使用频率重构为 5 个极简分组，零冗长说明 footer）：
 * 1) 账号与音源（网易云主源 + 二级页按需开启 QQ/酷狗/哔哩哔哩/Apple Music 搜索）
 * 2) 音质与下载
 * 3) 封面与歌词缓存（上限配置 + 实时体积 + 分类清理）
 * 4) 歌词与显示（二级页：全平台歌词竞速开关 / 桌面歌词 / 舞台档位 / 触感）
 * 5) 备份与连接（资料库备份 + 折叠进二级页的电脑桥接服务）
 */
@ComponentV2
export struct SettingsSheet {
  @Param @Require store: PlayerStore;
  @Event onClose: () => void = () => {};

  @Local subPage: SettingsSubPage = SettingsSubPage.ROOT;
  @Local bridgeInput: string = '';

  aboutToAppear(): void {
    this.bridgeInput = this.store.bridgeHost;
    this.store.refreshCacheUsage();
  }

  private secondaryCountLabel(): string {
    let count = 0;
    if (this.store.sourcePolicy.enableQQMusic) { count += 1; }
    if (this.store.sourcePolicy.enableKugou) { count += 1; }
    if (this.store.sourcePolicy.enableBilibili) { count += 1; }
    if (this.store.sourcePolicy.enableAppleMusicSearch) { count += 1; }
    return count > 0 ? `已开 ${count} 项` : '默认关闭';
  }

  @Builder
  headerBar(title: string, canGoBack: boolean) {
    Row({ space: 10 }) {
      if (canGoBack) {
        Button({ type: ButtonType.Circle }) {
          SymbolGlyph(LumiaSymbols.CHEVRON_LEFT)
            .fontSize(18)
            .fontColor([LumiaTokens.ACCENT])
        }
        .width(34)
        .height(34)
        .backgroundColor(LumiaTokens.CHIP_BG)
        .onClick(() => {
          HapticsManager.selection();
          this.subPage = SettingsSubPage.ROOT;
        })
      }

      Text(title)
        .fontSize(20)
        .fontWeight(FontWeight.Bold)
        .fontColor(LumiaTokens.TEXT_PRIMARY)
        .layoutWeight(1)

      Button({ type: ButtonType.Capsule }) {
        Text('完成')
          .fontSize(14)
          .fontWeight(600)
          .fontColor(LumiaTokens.ACCENT)
          .padding({ left: 12, right: 12, top: 6, bottom: 6 })
      }
      .backgroundColor(LumiaTokens.CHIP_BG)
      .onClick(() => {
        this.onClose();
      })
    }
    .width('100%')
    .padding({ left: 20, right: 20, top: 18, bottom: 12 })
  }

  @Builder
  sectionTitle(title: string) {
    Text(title)
      .fontSize(13)
      .fontWeight(600)
      .fontColor(LumiaTokens.TEXT_SECONDARY)
      .width('100%')
      .padding({ left: 20, right: 20, top: 14, bottom: 6 })
  }

  @Builder
  navRow(title: string, valueText: string, onClick: () => void) {
    Row({ space: 10 }) {
      Text(title)
        .fontSize(16)
        .fontColor(LumiaTokens.TEXT_PRIMARY)
        .layoutWeight(1)
      if (valueText.length > 0) {
        Text(valueText)
          .fontSize(14)
          .fontColor(LumiaTokens.TEXT_SECONDARY)
          .flexShrink(0)
      }
      SymbolGlyph(LumiaSymbols.CHEVRON_RIGHT)
        .fontSize(13)
        .fontColor([LumiaTokens.TEXT_TERTIARY])
    }
    .width('100%')
    .height(50)
    .padding({ left: 16, right: 16 })
    .onClick(() => {
      HapticsManager.selection();
      onClick();
    })
  }

  @Builder
  toggleRow(title: string, isOn: boolean, onChange: (val: boolean) => void) {
    Row({ space: 10 }) {
      Text(title)
        .fontSize(16)
        .fontColor(LumiaTokens.TEXT_PRIMARY)
        .layoutWeight(1)
      Toggle({ type: ToggleType.Switch, isOn })
        .selectedColor(LumiaTokens.ACCENT)
        .onChange((val: boolean) => {
          HapticsManager.selection();
          onChange(val);
        })
    }
    .width('100%')
    .height(50)
    .padding({ left: 16, right: 16 })
  }

  build() {
    Column() {
      if (this.subPage === SettingsSubPage.SECONDARY_SOURCES) {
        this.headerBar('其他音源', true)
        Scroll() {
          Column() {
            Column() {
              this.toggleRow('哔哩哔哩', this.store.sourcePolicy.enableBilibili, (v: boolean) => {
                this.store.updateSourcePolicy((p) => { p.enableBilibili = v; });
              })
              Divider().color(LumiaTokens.DIVIDER).margin({ left: 16 })
              this.toggleRow('QQ 音乐', this.store.sourcePolicy.enableQQMusic, (v: boolean) => {
                this.store.updateSourcePolicy((p) => { p.enableQQMusic = v; });
              })
              Divider().color(LumiaTokens.DIVIDER).margin({ left: 16 })
              this.toggleRow('酷狗概念版', this.store.sourcePolicy.enableKugou, (v: boolean) => {
                this.store.updateSourcePolicy((p) => { p.enableKugou = v; });
              })
              Divider().color(LumiaTokens.DIVIDER).margin({ left: 16 })
              this.toggleRow('Apple Music 搜索', this.store.sourcePolicy.enableAppleMusicSearch, (v: boolean) => {
                this.store.updateSourcePolicy((p) => { p.enableAppleMusicSearch = v; });
              })
            }
            .width('calc(100% - 32vp)')
            .margin({ left: 16, right: 16, top: 8 })
            .borderRadius(LumiaTokens.RADIUS_CARD)
            .backgroundColor(LumiaTokens.CARD_BG)
            .clip(true)
          }
          .width('100%')
          .padding({ bottom: 32 })
        }
        .layoutWeight(1)
      } else if (this.subPage === SettingsSubPage.LYRICS_DISPLAY) {
        this.headerBar('歌词与显示', true)
        Scroll() {
          Column() {
            Column() {
              this.toggleRow(
                '全平台逐字歌词竞速',
                this.store.sourcePolicy.enableMultiPlatformLyricRacing,
                (v: boolean) => {
                  this.store.updateSourcePolicy((p) => { p.enableMultiPlatformLyricRacing = v; });
                }
              )
              Divider().color(LumiaTokens.DIVIDER).margin({ left: 16 })
              this.toggleRow('系统桌面歌词', this.store.desktopLyricEnabled, (v: boolean) => {
                void this.store.toggleDesktopLyric(v);
              })
            }
            .width('calc(100% - 32vp)')
            .margin({ left: 16, right: 16, top: 8 })
            .borderRadius(LumiaTokens.RADIUS_CARD)
            .backgroundColor(LumiaTokens.CARD_BG)
            .clip(true)

            this.sectionTitle('舞台渲染档位')
            Row({ space: 8 }) {
              ForEach(
                ALL_RENDER_PROFILES,
                (profile: StageRenderProfile) => {
                  Button({ type: ButtonType.Capsule }) {
                    Text(getStageRenderMetrics(profile).label)
                      .fontSize(13)
                      .fontColor(this.store.stageRenderProfile === profile ? '#FFFFFFFF' : LumiaTokens.TEXT_PRIMARY)
                      .padding({ left: 12, right: 12, top: 7, bottom: 7 })
                  }
                  .backgroundColor(
                    this.store.stageRenderProfile === profile ? LumiaTokens.ACCENT : LumiaTokens.CARD_BG
                  )
                  .onClick(() => {
                    HapticsManager.selection();
                    this.store.setStageRenderProfile(profile);
                  })
                },
                (profile: StageRenderProfile) => profile
              )
            }
            .width('100%')
            .padding({ left: 16, right: 16 })

            this.sectionTitle('触感反馈')
            Row({ space: 8 }) {
              ForEach(
                ALL_HAPTIC_MODES,
                (mode: HapticFeedbackMode) => {
                  Button({ type: ButtonType.Capsule }) {
                    Text(getHapticModeLabel(mode))
                      .fontSize(13)
                      .fontColor(this.store.hapticMode === mode ? '#FFFFFFFF' : LumiaTokens.TEXT_PRIMARY)
                      .padding({ left: 12, right: 12, top: 7, bottom: 7 })
                  }
                  .backgroundColor(this.store.hapticMode === mode ? LumiaTokens.ACCENT : LumiaTokens.CARD_BG)
                  .onClick(() => {
                    this.store.setHapticMode(mode);
                    HapticsManager.tap();
                  })
                },
                (mode: HapticFeedbackMode) => mode
              )
            }
            .width('100%')
            .padding({ left: 16, right: 16, bottom: 32 })
          }
          .width('100%')
        }
        .layoutWeight(1)
      } else if (this.subPage === SettingsSubPage.BRIDGE) {
        this.headerBar('电脑桥接服务', true)
        Column({ space: 14 }) {
          TextInput({ placeholder: 'http://192.168.x.x:3210', text: this.bridgeInput })
            .height(46)
            .borderRadius(12)
            .backgroundColor(LumiaTokens.CARD_BG)
            .fontColor(LumiaTokens.TEXT_PRIMARY)
            .placeholderColor(LumiaTokens.TEXT_TERTIARY)
            .onChange((val: string) => {
              this.bridgeInput = val;
            })

          Button({ type: ButtonType.Capsule }) {
            Text('保存地址')
              .fontSize(15)
              .fontWeight(600)
              .fontColor('#FFFFFFFF')
          }
          .width('100%')
          .height(44)
          .backgroundColor(LumiaTokens.ACCENT)
          .onClick(() => {
            HapticsManager.success();
            this.store.setBridgeHost(this.bridgeInput);
            this.store.showTransientBanner('已保存桥接服务地址');
            this.subPage = SettingsSubPage.ROOT;
          })
        }
        .width('100%')
        .padding({ left: 16, right: 16, top: 12 })
      } else {
        this.headerBar('设置', false)
        Scroll() {
          Column() {
            // 1. 账号与音源
            this.sectionTitle('账号与音源')
            Column() {
              this.navRow('网易云音乐', '主音源', () => {
                this.store.showTransientBanner('网易云扫码与 Cookie 登录将于 Phase 3 接入');
              })
              Divider().color(LumiaTokens.DIVIDER).margin({ left: 16 })
              this.navRow('其他音源', this.secondaryCountLabel(), () => {
                this.subPage = SettingsSubPage.SECONDARY_SOURCES;
              })
            }
            .width('calc(100% - 32vp)')
            .margin({ left: 16, right: 16 })
            .borderRadius(LumiaTokens.RADIUS_CARD)
            .backgroundColor(LumiaTokens.CARD_BG)
            .clip(true)

            // 2. 音质与下载
            this.sectionTitle('音质与下载')
            Column({ space: 10 }) {
              Row() {
                Text('在线试听音质')
                  .fontSize(15)
                  .fontColor(LumiaTokens.TEXT_PRIMARY)
                Blank()
                Text(getNetEaseQualityLabel(this.store.neteaseQuality))
                  .fontSize(13)
                  .fontColor(LumiaTokens.ACCENT)
              }
              .width('100%')

              Row({ space: 8 }) {
                ForEach(
                  ALL_NETEASE_QUALITIES,
                  (q: NetEaseQuality) => {
                    Button({ type: ButtonType.Capsule }) {
                      Text(getNetEaseQualityLabel(q))
                        .fontSize(12)
                        .maxLines(1)
                        .fontColor(this.store.neteaseQuality === q ? '#FFFFFFFF' : LumiaTokens.TEXT_PRIMARY)
                        .padding({ left: 10, right: 10, top: 6, bottom: 6 })
                    }
                    .backgroundColor(this.store.neteaseQuality === q ? LumiaTokens.ACCENT : LumiaTokens.CHIP_BG)
                    .onClick(() => {
                      HapticsManager.selection();
                      this.store.setNetEaseQuality(q);
                    })
                  },
                  (q: NetEaseQuality) => q
                )
              }
              .width('100%')
            }
            .width('calc(100% - 32vp)')
            .margin({ left: 16, right: 16 })
            .padding(16)
            .borderRadius(LumiaTokens.RADIUS_CARD)
            .backgroundColor(LumiaTokens.CARD_BG)

            // 3. 封面与歌词缓存
            this.sectionTitle('封面与歌词缓存')
            Column({ space: 12 }) {
              Row() {
                Text('缓存上限')
                  .fontSize(15)
                  .fontColor(LumiaTokens.TEXT_PRIMARY)
                Blank()
                Text(getMediaCacheLimitLabel(this.store.cacheLimitOption))
                  .fontSize(13)
                  .fontColor(LumiaTokens.ACCENT)
              }
              .width('100%')

              Flex({ wrap: FlexWrap.Wrap }) {
                ForEach(
                  ALL_MEDIA_CACHE_LIMITS,
                  (opt: MediaCacheLimitOption) => {
                    Button({ type: ButtonType.Capsule }) {
                      Text(getMediaCacheLimitLabel(opt))
                        .fontSize(12)
                        .fontColor(this.store.cacheLimitOption === opt ? '#FFFFFFFF' : LumiaTokens.TEXT_PRIMARY)
                        .padding({ left: 10, right: 10, top: 6, bottom: 6 })
                    }
                    .margin({ right: 8, bottom: 8 })
                    .backgroundColor(this.store.cacheLimitOption === opt ? LumiaTokens.ACCENT : LumiaTokens.CHIP_BG)
                    .onClick(() => {
                      HapticsManager.selection();
                      this.store.setCacheLimitOption(opt);
                    })
                  },
                  (opt: MediaCacheLimitOption) => `${opt}`
                )
              }
              .width('100%')

              Divider().color(LumiaTokens.DIVIDER)

              Row({ space: 10 }) {
                Column({ space: 2 }) {
                  Text('离线封面')
                    .fontSize(14)
                    .fontColor(LumiaTokens.TEXT_PRIMARY)
                  Text(formatBytesCompact(this.store.cacheUsage.artworkBytes))
                    .fontSize(12)
                    .fontColor(LumiaTokens.TEXT_SECONDARY)
                    .fontFeature('"tnum" 1')
                }
                .alignItems(HorizontalAlign.Start)
                .layoutWeight(1)

                Button({ type: ButtonType.Capsule }) {
                  Text('清理')
                    .fontSize(12)
                    .fontColor(LumiaTokens.ACCENT)
                    .padding({ left: 12, right: 12, top: 5, bottom: 5 })
                }
                .backgroundColor(LumiaTokens.CHIP_BG)
                .onClick(() => {
                  this.store.clearArtworkCache();
                })
              }
              .width('100%')

              Row({ space: 10 }) {
                Column({ space: 2 }) {
                  Text('歌词缓存')
                    .fontSize(14)
                    .fontColor(LumiaTokens.TEXT_PRIMARY)
                  Text(formatBytesCompact(this.store.cacheUsage.lyricBytes))
                    .fontSize(12)
                    .fontColor(LumiaTokens.TEXT_SECONDARY)
                    .fontFeature('"tnum" 1')
                }
                .alignItems(HorizontalAlign.Start)
                .layoutWeight(1)

                Button({ type: ButtonType.Capsule }) {
                  Text('清理')
                    .fontSize(12)
                    .fontColor(LumiaTokens.ACCENT)
                    .padding({ left: 12, right: 12, top: 5, bottom: 5 })
                }
                .backgroundColor(LumiaTokens.CHIP_BG)
                .onClick(() => {
                  this.store.clearLyricCache();
                })
              }
              .width('100%')
            }
            .width('calc(100% - 32vp)')
            .margin({ left: 16, right: 16 })
            .padding(16)
            .borderRadius(LumiaTokens.RADIUS_CARD)
            .backgroundColor(LumiaTokens.CARD_BG)

            // 4. 歌词与显示
            this.sectionTitle('歌词与显示')
            Column() {
              this.navRow(
                '歌词与渲染设置',
                getStageRenderMetrics(this.store.stageRenderProfile).label,
                () => {
                  this.subPage = SettingsSubPage.LYRICS_DISPLAY;
                }
              )
            }
            .width('calc(100% - 32vp)')
            .margin({ left: 16, right: 16 })
            .borderRadius(LumiaTokens.RADIUS_CARD)
            .backgroundColor(LumiaTokens.CARD_BG)
            .clip(true)

            // 5. 备份与连接（电脑桥接服务折叠进二级页）
            this.sectionTitle('备份与连接')
            Column() {
              this.navRow('电脑桥接服务', this.store.bridgeHost.length > 0 ? '已配置' : '未配置', () => {
                this.subPage = SettingsSubPage.BRIDGE;
              })
              Divider().color(LumiaTokens.DIVIDER).margin({ left: 16 })
              this.navRow('资料库 JSON 备份', `${this.store.library.favorites.length} 收藏`, () => {
                const jsonLen = this.store.library.exportBackupJson().length;
                this.store.showTransientBanner(`已就绪兼容 iOS 备份（${formatBytesCompact(jsonLen)}）`);
              })
            }
            .width('calc(100% - 32vp)')
            .margin({ left: 16, right: 16, bottom: 32 })
            .borderRadius(LumiaTokens.RADIUS_CARD)
            .backgroundColor(LumiaTokens.CARD_BG)
            .clip(true)
          }
          .width('100%')
        }
        .layoutWeight(1)
        .scrollBar(BarState.Off)
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(LumiaTokens.PAGE_BG)
  }
}
