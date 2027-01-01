import { image } from '@kit.ImageKit';
import { generateBarcode, scanCore } from '@kit.ScanKit';
import {
  ALL_HAPTIC_MODES,
  ALL_MEDIA_CACHE_LIMITS,
  ALL_NETEASE_QUALITIES,
  formatBytesCompact,
  getHapticModeLabel,
  getLyricSourceShortLabel,
  getMediaCacheLimitLabel,
  getNetEaseQualityLabel,
  getStageRendererLabel,
  getStageRenderMetrics,
  getSyncPlatformLabel,
  HapticFeedbackMode,
  HapticsManager,
  LyricSourcePref,
  MediaCacheLimitOption,
  NetEaseQuality,
  PlayerStore,
  StageRendererBackend,
  StageRenderProfile,
  SyncPlatform
} from 'lumia_core';
import { TuningPanelContent } from '../player/TuningSheet';
import { LumiaTokens } from '../theme/DesignTokens';
import { GlassCapsuleActionButton } from '../theme/GlassComponents';
import { LumiaSymbols } from '../theme/SymbolMap';

enum SettingsSubPage {
  ROOT = 'root',
  ACCOUNT_LOGIN = 'accountLogin',
  SECONDARY_SOURCES = 'secondarySources',
  LYRICS_DISPLAY = 'lyricsDisplay',
  STAGE_TUNING = 'stageTuning',
  BRIDGE = 'bridge'
}

const ALL_LYRIC_SOURCE_PREFS: LyricSourcePref[] = [
  LyricSourcePref.AUTO,
  LyricSourcePref.TTML,
  LyricSourcePref.QQ,
  LyricSourcePref.KUGOU,
  LyricSourcePref.NETEASE,
  LyricSourcePref.SODA,
  LyricSourcePref.LRCLIB
];

const ALL_RENDER_BACKENDS: StageRendererBackend[] = [
  StageRendererBackend.NATIVE_GLES,
  StageRendererBackend.ARKWEB
];

const ALL_RENDER_PROFILES: StageRenderProfile[] = [
  StageRenderProfile.BALANCED,
  StageRenderProfile.COOL,
  StageRenderProfile.ULTRA
];

const PODCAST_DOWNLOAD_QUALITIES: NetEaseQuality[] = [
  NetEaseQuality.STANDARD,
  NetEaseQuality.EXHIGH
];

const DOWNLOAD_CONCURRENCY_OPTIONS: number[] = [1, 2, 3];

/**
 * 设置页（严格按使用频率重构为 5 个极简分组，零冗长说明 footer）：
 * 1) 账号与音源（网易云主源 + 扫码/Cookie 登录 + 二级页按需开启 B 站/QQ/酷狗/Apple Music 搜索）
 * 2) 音质与下载
 * 3) 封面与歌词缓存
 * 4) 歌词与显示
 * 5) 备份与连接（电脑桥接服务折叠进二级页）
 */
@ComponentV2
export struct SettingsSheet {
  @Param @Require store: PlayerStore;
  @Event onClose: () => void = () => {};

  @Local subPage: SettingsSubPage = SettingsSubPage.ROOT;
  @Local activeLoginPlatform: SyncPlatform = SyncPlatform.NETEASE;
  @Local cookieDraft: string = '';
  @Local qrPixelMap: image.PixelMap | undefined = undefined;
  @Local qrStatusText: string = '';
  @Local qrKey: string = '';
  @Local bridgeInput: string = '';

  private qrPollTimerId: number = -1;
  private qrPollingInFlight: boolean = false;

  aboutToAppear(): void {
    this.bridgeInput = this.store.bridgeHost;
    this.store.refreshCacheUsage();
  }

  aboutToDisappear(): void {
    this.stopQrPolling();
    this.releaseQrPixelMap();
  }

  private releaseQrPixelMap(): void {
    if (this.qrPixelMap !== undefined) {
      const old = this.qrPixelMap;
      this.qrPixelMap = undefined;
      void old.release();
    }
  }

  private stopQrPolling(): void {
    if (this.qrPollTimerId !== -1) {
      clearInterval(this.qrPollTimerId);
      this.qrPollTimerId = -1;
    }
    this.qrPollingInFlight = false;
  }

  private openAccountSubPage(platform: SyncPlatform): void {
    this.stopQrPolling();
    this.releaseQrPixelMap();
    this.activeLoginPlatform = platform;
    this.cookieDraft = '';
    this.qrStatusText = '';
    this.qrKey = '';
    this.subPage = SettingsSubPage.ACCOUNT_LOGIN;
  }

  private isPlatformLoggedIn(platform: SyncPlatform): boolean {
    if (platform === SyncPlatform.NETEASE) { return this.store.neteaseAccount.loggedIn; }
    if (platform === SyncPlatform.BILIBILI) { return this.store.bilibiliAccount.loggedIn; }
    if (platform === SyncPlatform.QQ) { return this.store.qqAccount.loggedIn; }
    return this.store.kugouAccount.loggedIn;
  }

  private platformStatusSummary(platform: SyncPlatform): string {
    if (platform === SyncPlatform.NETEASE) {
      return this.store.neteaseAccount.loggedIn ? this.store.neteaseAccount.nickname : '未登录';
    }
    if (platform === SyncPlatform.BILIBILI) {
      return this.store.bilibiliAccount.loggedIn ? this.store.bilibiliAccount.nickname : '未登录';
    }
    if (platform === SyncPlatform.QQ) {
      return this.store.qqAccount.loggedIn ? this.store.qqAccount.nickname : '未登录';
    }
    return this.store.kugouAccount.loggedIn ? this.store.kugouAccount.nickname : '未登录';
  }

  private async beginQrLogin(): Promise<void> {
    this.stopQrPolling();
    this.releaseQrPixelMap();
    this.qrStatusText = '正在生成二维码…';
    const platform = this.activeLoginPlatform;
    const start = await this.store.startQrLogin(platform);
    if (!start.ok || start.key === undefined) {
      this.qrStatusText = start.error ?? '二维码生成失败';
      return;
    }
    this.qrKey = start.key;
    this.qrStatusText = start.message ?? '请扫码登录';

    if (start.qrUrl !== undefined && start.qrUrl.length > 0) {
      try {
        const opts: generateBarcode.CreateOptions = {
          scanType: scanCore.ScanType.QR_CODE,
          width: 360,
          height: 360,
          margin: 2,
          level: generateBarcode.ErrorCorrectionLevel.LEVEL_M
        };
        this.qrPixelMap = await generateBarcode.createBarcode(start.qrUrl, opts);
      } catch {
        this.qrStatusText = '二维码渲染失败，可改用 Cookie 登录';
      }
    }

    this.qrPollTimerId = setInterval(() => {
      if (this.qrKey.length === 0 || this.qrPollingInFlight) { return; }
      this.qrPollingInFlight = true;
      void this.store.pollQrLogin(platform, this.qrKey).then((poll) => {
        this.qrPollingInFlight = false;
        this.qrStatusText = poll.message;
        if (poll.loggedIn) {
          this.stopQrPolling();
          this.releaseQrPixelMap();
          HapticsManager.success();
          this.store.showTransientBanner(`${getSyncPlatformLabel(platform)}登录成功`);
        } else if (poll.code === 800) {
          this.stopQrPolling();
        }
      }).catch(() => {
        this.qrPollingInFlight = false;
      });
    }, 2200);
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
          this.stopQrPolling();
          HapticsManager.selection();
          this.subPage = this.subPage === SettingsSubPage.STAGE_TUNING
            ? SettingsSubPage.LYRICS_DISPLAY
            : SettingsSubPage.ROOT;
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
        this.stopQrPolling();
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
          .maxLines(1)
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
      if (this.subPage === SettingsSubPage.ACCOUNT_LOGIN) {
        this.headerBar(getSyncPlatformLabel(this.activeLoginPlatform), true)
        Scroll() {
          Column({ space: 16 }) {
            // 账号状态 + 简洁按钮（固定 2 字不截断）
            Row({ space: 10 }) {
              Column({ space: 3 }) {
                Text(this.isPlatformLoggedIn(this.activeLoginPlatform) ? '已登录' : '未登录')
                  .fontSize(16)
                  .fontWeight(600)
                  .fontColor(LumiaTokens.TEXT_PRIMARY)
                Text(this.platformStatusSummary(this.activeLoginPlatform))
                  .fontSize(13)
                  .fontColor(LumiaTokens.TEXT_SECONDARY)
                  .maxLines(1)
              }
              .alignItems(HorizontalAlign.Start)
              .layoutWeight(1)

              if (this.activeLoginPlatform !== SyncPlatform.QQ) {
                GlassCapsuleActionButton({
                  label: '扫码',
                  primary: true,
                  onTap: () => {
                    void this.beginQrLogin();
                  }
                })
              }

              if (this.isPlatformLoggedIn(this.activeLoginPlatform)) {
                GlassCapsuleActionButton({
                  label: '退出',
                  onTap: () => {
                    void this.store.logoutPlatform(this.activeLoginPlatform);
                  }
                })
              }
            }
            .width('calc(100% - 32vp)')
            .margin({ left: 16, right: 16 })
            .padding(16)
            .borderRadius(LumiaTokens.RADIUS_CARD)
            .backgroundColor(LumiaTokens.CARD_BG)

            // 二维码展示区（ScanKit 原生 PixelMap）
            if (this.qrPixelMap !== undefined || this.qrStatusText.length > 0) {
              Column({ space: 12 }) {
                if (this.qrPixelMap !== undefined) {
                  Image(this.qrPixelMap)
                    .width(200)
                    .height(200)
                    .borderRadius(12)
                    .backgroundColor('#FFFFFFFF')
                    .padding(10)
                }
                Text(this.qrStatusText)
                  .fontSize(13)
                  .fontColor(LumiaTokens.TEXT_SECONDARY)
                  .textAlign(TextAlign.Center)
              }
              .width('calc(100% - 32vp)')
              .margin({ left: 16, right: 16 })
              .padding(18)
              .borderRadius(LumiaTokens.RADIUS_CARD)
              .backgroundColor(LumiaTokens.CARD_BG)
              .alignItems(HorizontalAlign.Center)
            }

            // 红心同步开关
            Column() {
              this.toggleRow(
                '点喜欢同步到平台',
                this.store.favoriteCoordinator.isSyncEnabled(this.activeLoginPlatform),
                (v: boolean) => {
                  this.store.favoriteCoordinator.setSyncEnabled(this.activeLoginPlatform, v);
                }
              )
            }
            .width('calc(100% - 32vp)')
            .margin({ left: 16, right: 16 })
            .borderRadius(LumiaTokens.RADIUS_CARD)
            .backgroundColor(LumiaTokens.CARD_BG)

            // Cookie 手动绑定
            Column({ space: 10 }) {
              Text('Cookie / 凭证绑定')
                .fontSize(14)
                .fontWeight(600)
                .fontColor(LumiaTokens.TEXT_PRIMARY)
                .width('100%')

              TextInput({ placeholder: '粘贴 Cookie 或令牌', text: this.cookieDraft })
                .height(44)
                .borderRadius(10)
                .backgroundColor(LumiaTokens.PAGE_BG)
                .fontColor(LumiaTokens.TEXT_PRIMARY)
                .placeholderColor(LumiaTokens.TEXT_TERTIARY)
                .onChange((val: string) => {
                  this.cookieDraft = val;
                })

              Button({ type: ButtonType.Capsule }) {
                Text('验证并保存')
                  .fontSize(14)
                  .fontWeight(600)
                  .fontColor('#FFFFFFFF')
              }
              .width('100%')
              .height(42)
              .backgroundColor(LumiaTokens.ACCENT)
              .onClick(() => {
                void this.store.savePlatformCookie(this.activeLoginPlatform, this.cookieDraft).then((ok) => {
                  if (ok) { this.cookieDraft = ''; }
                });
              })
            }
            .width('calc(100% - 32vp)')
            .margin({ left: 16, right: 16, bottom: 28 })
            .padding(16)
            .borderRadius(LumiaTokens.RADIUS_CARD)
            .backgroundColor(LumiaTokens.CARD_BG)
          }
          .width('100%')
        }
        .layoutWeight(1)
      } else if (this.subPage === SettingsSubPage.SECONDARY_SOURCES) {
        this.headerBar('其他音源', true)
        Scroll() {
          Column({ space: 12 }) {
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

            if (
              this.store.sourcePolicy.enableBilibili ||
              this.store.sourcePolicy.enableQQMusic ||
              this.store.sourcePolicy.enableKugou
            ) {
              this.sectionTitle('扩展账号登录')
              Column() {
                if (this.store.sourcePolicy.enableBilibili) {
                  this.navRow('哔哩哔哩账号', this.platformStatusSummary(SyncPlatform.BILIBILI), () => {
                    this.openAccountSubPage(SyncPlatform.BILIBILI);
                  })
                }
                if (this.store.sourcePolicy.enableQQMusic) {
                  this.navRow('QQ 音乐账号', this.platformStatusSummary(SyncPlatform.QQ), () => {
                    this.openAccountSubPage(SyncPlatform.QQ);
                  })
                }
                if (this.store.sourcePolicy.enableKugou) {
                  this.navRow('酷狗概念版账号', this.platformStatusSummary(SyncPlatform.KUGOU), () => {
                    this.openAccountSubPage(SyncPlatform.KUGOU);
                  })
                }
              }
              .width('calc(100% - 32vp)')
              .margin({ left: 16, right: 16 })
              .borderRadius(LumiaTokens.RADIUS_CARD)
              .backgroundColor(LumiaTokens.CARD_BG)
              .clip(true)
            }
          }
          .width('100%')
          .padding({ bottom: 32 })
        }
        .layoutWeight(1)
      } else if (this.subPage === SettingsSubPage.STAGE_TUNING) {
        this.headerBar('舞台物理与光学调参', true)
        Scroll() {
          TuningPanelContent({ store: this.store })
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
              this.toggleRow(
                '自动补全中文翻译',
                this.store.autoBackfillTranslation,
                (v: boolean) => {
                  this.store.setAutoBackfillTranslation(v);
                }
              )
              Divider().color(LumiaTokens.DIVIDER).margin({ left: 16 })
              this.toggleRow('系统桌面歌词', this.store.desktopLyricEnabled, (v: boolean) => {
                void this.store.toggleDesktopLyric(v);
              })
              Divider().color(LumiaTokens.DIVIDER).margin({ left: 16 })
              this.navRow('舞台物理与光学调参', '微调', () => {
                this.subPage = SettingsSubPage.STAGE_TUNING;
              })
            }
            .width('calc(100% - 32vp)')
            .margin({ left: 16, right: 16, top: 8 })
            .borderRadius(LumiaTokens.RADIUS_CARD)
            .backgroundColor(LumiaTokens.CARD_BG)
            .clip(true)

            this.sectionTitle('默认歌词来源')
            Flex({ wrap: FlexWrap.Wrap }) {
              ForEach(
                ALL_LYRIC_SOURCE_PREFS,
                (pref: LyricSourcePref) => {
                  Button({ type: ButtonType.Capsule }) {
                    Text(getLyricSourceShortLabel(pref))
                      .fontSize(13)
                      .fontColor(this.store.lyricSourcePref === pref ? '#FFFFFFFF' : LumiaTokens.TEXT_PRIMARY)
                      .padding({ left: 12, right: 12, top: 7, bottom: 7 })
                  }
                  .margin({ right: 8, bottom: 8 })
                  .backgroundColor(this.store.lyricSourcePref === pref ? LumiaTokens.ACCENT : LumiaTokens.CARD_BG)
                  .onClick(() => {
                    HapticsManager.selection();
                    this.store.setLyricSourcePref(pref);
                  })
                },
                (pref: LyricSourcePref) => pref
              )
            }
            .width('100%')
            .padding({ left: 16, right: 16 })

            this.sectionTitle('渲染引擎')
            Row({ space: 8 }) {
              ForEach(
                ALL_RENDER_BACKENDS,
                (backend: StageRendererBackend) => {
                  Button({ type: ButtonType.Capsule }) {
                    Text(getStageRendererLabel(backend))
                      .fontSize(13)
                      .fontColor(this.store.stageRendererBackend === backend ? '#FFFFFFFF' : LumiaTokens.TEXT_PRIMARY)
                      .padding({ left: 12, right: 12, top: 7, bottom: 7 })
                  }
                  .backgroundColor(
                    this.store.stageRendererBackend === backend ? LumiaTokens.ACCENT : LumiaTokens.CARD_BG
                  )
                  .onClick(() => {
                    HapticsManager.selection();
                    this.store.setStageRendererBackend(backend);
                  })
                },
                (backend: StageRendererBackend) => backend
              )
            }
            .width('100%')
            .padding({ left: 16, right: 16 })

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
          TextInput({ placeholder: 'http://192.168.x.x:5174', text: this.bridgeInput })
            .height(46)
            .borderRadius(12)
            .backgroundColor(LumiaTokens.CARD_BG)
            .fontColor(LumiaTokens.TEXT_PRIMARY)
            .placeholderColor(LumiaTokens.TEXT_TERTIARY)
            .onChange((val: string) => {
              this.bridgeInput = val;
            })

          Row({ space: 10 }) {
            Button({ type: ButtonType.Capsule }) {
              Text('保存地址')
                .fontSize(15)
                .fontWeight(600)
                .fontColor('#FFFFFFFF')
            }
            .layoutWeight(1)
            .height(44)
            .backgroundColor(LumiaTokens.ACCENT)
            .onClick(() => {
              HapticsManager.success();
              this.store.setBridgeHost(this.bridgeInput);
              this.store.showTransientBanner('已保存桥接地址');
            })

            Button({ type: ButtonType.Capsule }) {
              Text('测试连接')
                .fontSize(15)
                .fontWeight(600)
                .fontColor(LumiaTokens.TEXT_PRIMARY)
            }
            .layoutWeight(1)
            .height(44)
            .backgroundColor(LumiaTokens.CARD_BG)
            .onClick(() => {
              this.store.setBridgeHost(this.bridgeInput);
              void this.store.testBridgeConnection();
            })
          }
          .width('100%')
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
              this.navRow('网易云音乐', this.platformStatusSummary(SyncPlatform.NETEASE), () => {
                this.openAccountSubPage(SyncPlatform.NETEASE);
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
            Column({ space: 12 }) {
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
                      this.store.downloads.updateSettings((s) => { s.musicQuality = q; });
                    })
                  },
                  (q: NetEaseQuality) => q
                )
              }
              .width('100%')

              Divider().color(LumiaTokens.DIVIDER)

              Row() {
                Text('播客下载音质')
                  .fontSize(15)
                  .fontColor(LumiaTokens.TEXT_PRIMARY)
                Blank()
                Row({ space: 8 }) {
                  ForEach(
                    PODCAST_DOWNLOAD_QUALITIES,
                    (pq: NetEaseQuality) => {
                      Button({ type: ButtonType.Capsule }) {
                        Text(pq === NetEaseQuality.STANDARD ? '128k' : '320k')
                          .fontSize(12)
                          .fontColor(
                            this.store.downloads.settings.podcastQuality === pq ? '#FFFFFFFF' : LumiaTokens.TEXT_PRIMARY
                          )
                          .padding({ left: 10, right: 10, top: 5, bottom: 5 })
                      }
                      .backgroundColor(
                        this.store.downloads.settings.podcastQuality === pq ? LumiaTokens.ACCENT : LumiaTokens.CHIP_BG
                      )
                      .onClick(() => {
                        HapticsManager.selection();
                        this.store.downloads.updateSettings((s) => { s.podcastQuality = pq; });
                      })
                    },
                    (pq: NetEaseQuality) => `pod_q_${pq}`
                  )
                }
              }
              .width('100%')

              Divider().color(LumiaTokens.DIVIDER)

              Row() {
                Text('并发下载数')
                  .fontSize(15)
                  .fontColor(LumiaTokens.TEXT_PRIMARY)
                Blank()
                Row({ space: 8 }) {
                  ForEach(
                    DOWNLOAD_CONCURRENCY_OPTIONS,
                    (n: number) => {
                      Button({ type: ButtonType.Capsule }) {
                        Text(`${n}`)
                          .fontSize(12)
                          .fontColor(
                            this.store.downloads.settings.maxConcurrentDownloads === n
                              ? '#FFFFFFFF'
                              : LumiaTokens.TEXT_PRIMARY
                          )
                          .padding({ left: 12, right: 12, top: 5, bottom: 5 })
                      }
                      .backgroundColor(
                        this.store.downloads.settings.maxConcurrentDownloads === n
                          ? LumiaTokens.ACCENT
                          : LumiaTokens.CHIP_BG
                      )
                      .onClick(() => {
                        HapticsManager.selection();
                        this.store.downloads.updateSettings((s) => { s.maxConcurrentDownloads = n; });
                      })
                    },
                    (n: number) => `dl_conc_${n}`
                  )
                }
              }
              .width('100%')

              Divider().color(LumiaTokens.DIVIDER)

              Row({ space: 10 }) {
                Text('仅 Wi-Fi 下载')
                  .fontSize(15)
                  .fontColor(LumiaTokens.TEXT_PRIMARY)
                  .layoutWeight(1)
                Toggle({ type: ToggleType.Switch, isOn: this.store.downloads.settings.wifiOnly })
                  .selectedColor(LumiaTokens.ACCENT)
                  .onChange((v: boolean) => {
                    HapticsManager.selection();
                    this.store.downloads.updateSettings((s) => { s.wifiOnly = v; });
                  })
              }
              .width('100%')

              Divider().color(LumiaTokens.DIVIDER)

              Row({ space: 10 }) {
                Text('下载时缓存歌词')
                  .fontSize(15)
                  .fontColor(LumiaTokens.TEXT_PRIMARY)
                  .layoutWeight(1)
                Toggle({ type: ToggleType.Switch, isOn: this.store.downloads.settings.cacheLyricsWithAudio })
                  .selectedColor(LumiaTokens.ACCENT)
                  .onChange((v: boolean) => {
                    HapticsManager.selection();
                    this.store.downloads.updateSettings((s) => { s.cacheLyricsWithAudio = v; });
                  })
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

            // 5. 备份与连接
            this.sectionTitle('备份与连接')
            Column() {
              this.navRow('电脑桥接服务', this.store.bridgeHost.length > 0 ? '已配置' : '未配置', () => {
                this.subPage = SettingsSubPage.BRIDGE;
              })
              Divider().color(LumiaTokens.DIVIDER).margin({ left: 16 })
              this.navRow('导出资料库备份', `${this.store.library.favorites.length} 收藏`, () => {
                void this.store.exportLibraryBackupWithPicker();
              })
              Divider().color(LumiaTokens.DIVIDER).margin({ left: 16 })
              this.navRow('导入资料库备份', '合并恢复', () => {
                void this.store.importLibraryBackupWithPicker();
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
