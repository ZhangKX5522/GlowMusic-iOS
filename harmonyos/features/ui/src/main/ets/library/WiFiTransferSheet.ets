import { pasteboard } from '@kit.BasicServicesKit';
import { image } from '@kit.ImageKit';
import { generateBarcode, scanCore } from '@kit.ScanKit';
import {
  HapticsManager,
  PlayerStore,
  WiFiTransferEvent
} from 'lumia_core';
import { LumiaTokens } from '../theme/DesignTokens';
import { GlassCapsuleActionButton } from '../theme/GlassComponents';
import { LumiaSymbols } from '../theme/SymbolMap';

/**
 * 局域网 Wi-Fi 传歌控制抽屉（1:1 复刻 iOS `WiFiTransferSheetView`）：
 * - 打开即启动 `@kit.NetworkKit` TCP HTTP 传歌服务并渲染 `@kit.ScanKit` 局域网二维码；
 * - 传输期间自动保持屏幕常亮与 `DATA_TRANSFER` 后台保活，关闭抽屉立即释放端口。
 */
@ComponentV2
export struct WiFiTransferSheet {
  @Param @Require store: PlayerStore;
  @Event onClose: () => void = () => {};

  @Local qrPixelMap: image.PixelMap | undefined = undefined;
  @Local copiedHint: boolean = false;

  private copyResetTimer: number = -1;

  aboutToAppear(): void {
    this.store.setWiFiTransferOpen(true);
    void this.startServerAndQr();
  }

  aboutToDisappear(): void {
    if (this.copyResetTimer !== -1) {
      clearTimeout(this.copyResetTimer);
      this.copyResetTimer = -1;
    }
    this.releaseQr();
    this.store.setWiFiTransferOpen(false);
    void this.store.wifiServer.stop();
  }

  private releaseQr(): void {
    if (this.qrPixelMap !== undefined) {
      const old = this.qrPixelMap;
      this.qrPixelMap = undefined;
      void old.release();
    }
  }

  private async startServerAndQr(): Promise<void> {
    const ok = await this.store.wifiServer.start(8088);
    if (ok) {
      await this.rebuildQrCode();
    }
  }

  private async rebuildQrCode(): Promise<void> {
    const url = this.store.wifiServer.serverUrl;
    if (url.length === 0) { return; }
    this.releaseQr();
    try {
      const opts: generateBarcode.CreateOptions = {
        scanType: scanCore.ScanType.QR_CODE,
        width: 320,
        height: 320,
        margin: 2,
        level: generateBarcode.ErrorCorrectionLevel.LEVEL_M
      };
      this.qrPixelMap = await generateBarcode.createBarcode(url, opts);
    } catch {
      // QR preview unavailable in non-device previewer; URL text remains selectable/copyable
    }
  }

  private copyAddress(): void {
    const url = this.store.wifiServer.serverUrl;
    if (url.length === 0) { return; }
    try {
      const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, url);
      void pasteboard.getSystemPasteboard().setData(data);
      HapticsManager.success();
      this.copiedHint = true;
      if (this.copyResetTimer !== -1) {
        clearTimeout(this.copyResetTimer);
      }
      this.copyResetTimer = setTimeout(() => {
        this.copiedHint = false;
        this.copyResetTimer = -1;
      }, 2000);
    } catch {
      this.store.showTransientBanner(`访问地址：${url}`);
    }
  }

  @Builder
  statColumn(valueText: string, label: string) {
    Column({ space: 2 }) {
      Text(valueText)
        .fontSize(18)
        .fontWeight(FontWeight.Bold)
        .fontColor(LumiaTokens.TEXT_PRIMARY)
        .fontFeature('"tnum" 1')
      Text(label)
        .fontSize(12)
        .fontColor(LumiaTokens.TEXT_SECONDARY)
    }
    .layoutWeight(1)
    .alignItems(HorizontalAlign.Center)
  }

  build() {
    Column() {
      // 顶栏
      Row({ space: 10 }) {
        Text('Wi-Fi 传歌')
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
          HapticsManager.selection();
          this.onClose();
        })
      }
      .width('100%')
      .padding({ left: 20, right: 20, top: 18, bottom: 12 })

      Scroll() {
        Column({ space: 14 }) {
          // 1. 服务状态、地址与二维码卡片
          Column({ space: 14 }) {
            Row({ space: 8 }) {
              Row()
                .width(9)
                .height(9)
                .borderRadius(5)
                .backgroundColor(this.store.wifiServer.isRunning ? '#30D158' : '#FF9F0A')

              Text(this.store.wifiServer.isRunning ? '局域网传歌服务运行中' : '正在启动传歌服务…')
                .fontSize(14)
                .fontWeight(600)
                .fontColor(LumiaTokens.TEXT_PRIMARY)
                .layoutWeight(1)

              Button({ type: ButtonType.Capsule }) {
                Text('刷新地址')
                  .fontSize(12)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(LumiaTokens.ACCENT)
                  .padding({ left: 10, right: 10, top: 5, bottom: 5 })
              }
              .backgroundColor(LumiaTokens.CHIP_BG)
              .onClick(() => {
                HapticsManager.selection();
                this.store.wifiServer.refreshIPAddress();
                void this.rebuildQrCode();
              })
            }
            .width('100%')

            if (this.store.wifiServer.errorMessage !== undefined) {
              Text(this.store.wifiServer.errorMessage)
                .fontSize(13)
                .fontColor('#E53935')
                .width('100%')
            } else if (this.store.wifiServer.serverUrl.length > 0) {
              Text(this.store.wifiServer.serverUrl)
                .fontSize(19)
                .fontWeight(FontWeight.Bold)
                .fontColor(LumiaTokens.ACCENT)
                .fontFeature('"tnum" 1')
                .maxLines(1)
                .minFontSize(13)

              if (this.qrPixelMap !== undefined) {
                Image(this.qrPixelMap)
                  .width(156)
                  .height(156)
                  .borderRadius(14)
                  .backgroundColor('#FFFFFFFF')
                  .padding(10)
              }

              GlassCapsuleActionButton({
                label: this.copiedHint ? '已复制地址' : '复制地址',
                symbol: this.copiedHint ? LumiaSymbols.CHECKMARK : LumiaSymbols.WIFI,
                primary: true,
                onTap: () => {
                  this.copyAddress();
                }
              })
            }
          }
          .width('calc(100% - 32vp)')
          .margin({ left: 16, right: 16 })
          .padding(16)
          .borderRadius(LumiaTokens.RADIUS_CARD)
          .backgroundColor(LumiaTokens.CARD_BG)
          .alignItems(HorizontalAlign.Center)

          // 2. 自动建单开关 + 实时计数
          Column({ space: 12 }) {
            Row({ space: 10 }) {
              Text('按文件夹自动生成播放列表')
                .fontSize(15)
                .fontColor(LumiaTokens.TEXT_PRIMARY)
                .layoutWeight(1)
              Toggle({ type: ToggleType.Switch, isOn: this.store.wifiServer.autoCreatePlaylistsByFolder })
                .selectedColor(LumiaTokens.ACCENT)
                .onChange((val: boolean) => {
                  HapticsManager.selection();
                  this.store.wifiServer.setAutoCreatePlaylistsByFolder(val);
                })
            }
            .width('100%')

            Divider().color(LumiaTokens.DIVIDER)

            Row() {
              this.statColumn(`${this.store.wifiServer.receivedFileCount}`, '已接收')
              Divider().vertical(true).height(28).color(LumiaTokens.DIVIDER)
              this.statColumn(`${this.store.wifiServer.importedTrackCount}`, '已入库')
              Divider().vertical(true).height(28).color(LumiaTokens.DIVIDER)
              this.statColumn(`${this.store.wifiServer.createdPlaylistCount}`, '新歌单')
            }
            .width('100%')
            .padding({ top: 4, bottom: 2 })
          }
          .width('calc(100% - 32vp)')
          .margin({ left: 16, right: 16 })
          .padding(16)
          .borderRadius(LumiaTokens.RADIUS_CARD)
          .backgroundColor(LumiaTokens.CARD_BG)

          // 3. 实时传输动态
          if (this.store.wifiServer.recentEvents.length > 0) {
            Column({ space: 8 }) {
              Text('传输动态')
                .fontSize(13)
                .fontWeight(600)
                .fontColor(LumiaTokens.TEXT_SECONDARY)
                .width('100%')
                .padding({ left: 20, right: 20 })

              Column() {
                ForEach(
                  this.store.wifiServer.recentEvents.slice(0, 15),
                  (ev: WiFiTransferEvent, idx: number) => {
                    Row({ space: 10 }) {
                      SymbolGlyph(ev.isHighlight ? LumiaSymbols.CHECKMARK : LumiaSymbols.DOWNLOAD_CIRCLE)
                        .fontSize(15)
                        .fontColor([ev.isHighlight ? LumiaTokens.ACCENT : LumiaTokens.TEXT_SECONDARY])
                      Column({ space: 2 }) {
                        Text(ev.title)
                          .fontSize(14)
                          .fontWeight(ev.isHighlight ? 600 : FontWeight.Normal)
                          .fontColor(LumiaTokens.TEXT_PRIMARY)
                          .maxLines(1)
                          .textOverflow({ overflow: TextOverflow.Ellipsis })
                        if (ev.detail.length > 0) {
                          Text(ev.detail)
                            .fontSize(12)
                            .fontColor(LumiaTokens.TEXT_SECONDARY)
                            .maxLines(1)
                            .textOverflow({ overflow: TextOverflow.Ellipsis })
                        }
                      }
                      .alignItems(HorizontalAlign.Start)
                      .layoutWeight(1)
                    }
                    .width('100%')
                    .padding({ left: 14, right: 14, top: 10, bottom: 10 })

                    if (idx < Math.min(15, this.store.wifiServer.recentEvents.length) - 1) {
                      Divider().color(LumiaTokens.DIVIDER).margin({ left: 40, right: 14 })
                    }
                  },
                  (ev: WiFiTransferEvent) => ev.id
                )
              }
              .width('calc(100% - 32vp)')
              .margin({ left: 16, right: 16 })
              .borderRadius(LumiaTokens.RADIUS_CARD)
              .backgroundColor(LumiaTokens.CARD_BG)
              .clip(true)
            }
          }
        }
        .width('100%')
        .padding({ bottom: 28 })
      }
      .layoutWeight(1)
      .scrollBar(BarState.Off)
    }
    .width('100%')
    .height('100%')
    .backgroundColor(LumiaTokens.PAGE_BG)
  }
}
