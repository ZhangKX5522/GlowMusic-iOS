import { formatTimeMMSS, HapticsManager, PlayerStore, TrackItem } from 'lumia_core';
import { LumiaTokens } from '../theme/DesignTokens';
import { ArtworkThumbnail } from '../theme/GlassComponents';
import { LumiaSymbols } from '../theme/SymbolMap';

/**
 * 待播队列弹窗（沉浸深色态）：支持左滑单条删除、一键清空队列与点按即刻切歌。
 */
@ComponentV2
export struct QueueSheet {
  @Param @Require store: PlayerStore;
  @Event onClose: () => void = () => {};

  @Builder
  swipeDeleteBuilder(index: number) {
    Button({ type: ButtonType.Normal }) {
      Row({ space: 4 }) {
        SymbolGlyph(LumiaSymbols.TRASH)
          .fontSize(15)
          .fontColor(['#FFFFFFFF'])
        Text('移除')
          .fontSize(13)
          .fontColor('#FFFFFFFF')
      }
      .padding({ left: 14, right: 14 })
    }
    .height('100%')
    .backgroundColor('#E53935')
    .onClick(() => {
      HapticsManager.impact();
      this.store.removeFromQueueAt(index);
    })
  }

  build() {
    Column() {
      // Header
      Row() {
        Column({ space: 2 }) {
          Text('待播队列')
            .fontSize(20)
            .fontWeight(FontWeight.Bold)
            .fontColor(LumiaTokens.PLAYER_TEXT_PRIMARY)
          Text(`${this.store.queue.length} 首曲目`)
            .fontSize(12)
            .fontColor(LumiaTokens.PLAYER_TEXT_SECONDARY)
            .fontFeature('"tnum" 1')
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)

        if (this.store.queue.length > 0) {
          Button({ type: ButtonType.Capsule }) {
            Text('清空')
              .fontSize(13)
              .fontWeight(FontWeight.Medium)
              .fontColor('#FF6B7B')
              .padding({ left: 12, right: 12, top: 6, bottom: 6 })
          }
          .backgroundColor('#22FF3B56')
          .onClick(() => {
            HapticsManager.impact();
            this.store.clearQueue();
          })
        }

        Button({ type: ButtonType.Circle }) {
          SymbolGlyph(LumiaSymbols.XMARK)
            .fontSize(16)
            .fontColor([LumiaTokens.PLAYER_TEXT_PRIMARY])
        }
        .width(34)
        .height(34)
        .margin({ left: 10 })
        .backgroundColor(LumiaTokens.PLAYER_GLASS_BG)
        .onClick(() => {
          this.onClose();
        })
      }
      .width('100%')
      .padding({ left: 20, right: 20, top: 18, bottom: 12 })

      if (this.store.queue.length === 0) {
        Column({ space: 10 }) {
          SymbolGlyph(LumiaSymbols.TAB_PLAYLISTS)
            .fontSize(36)
            .fontColor([LumiaTokens.PLAYER_TEXT_MUTED])
          Text('待播队列为空')
            .fontSize(15)
            .fontColor(LumiaTokens.PLAYER_TEXT_SECONDARY)
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
      } else {
        List() {
          ForEach(
            this.store.queue,
            (item: TrackItem, index: number) => {
              ListItem() {
                Row({ space: 12 }) {
                  ArtworkThumbnail({
                    artworkUrl: item.artworkUrl,
                    sizeVp: 44,
                    radiusVp: 8,
                    isPodcast: item.isPodcastEpisode
                  })

                  Column({ space: 2 }) {
                    Text(item.title)
                      .fontSize(15)
                      .fontWeight(index === this.store.queueIndex ? 600 : FontWeight.Medium)
                      .fontColor(
                        index === this.store.queueIndex
                          ? LumiaTokens.ACCENT_HEX
                          : LumiaTokens.PLAYER_TEXT_PRIMARY
                      )
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })

                    Text(item.artist.length > 0 ? item.artist : item.backendBadge)
                      .fontSize(12)
                      .fontColor(LumiaTokens.PLAYER_TEXT_SECONDARY)
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                  }
                  .alignItems(HorizontalAlign.Start)
                  .layoutWeight(1)

                  if (item.durationSec > 0) {
                    Text(formatTimeMMSS(item.durationSec))
                      .fontSize(12)
                      .fontColor(LumiaTokens.PLAYER_TEXT_MUTED)
                      .fontFeature('"tnum" 1')
                  }
                }
                .width('100%')
                .padding({ left: 20, right: 20, top: 10, bottom: 10 })
                .onClick(() => {
                  HapticsManager.tap();
                  this.store.playTrack(item, {
                    queue: this.store.queue,
                    index,
                    playlistId: this.store.playlists.activePlaylistId,
                    autoPlay: true
                  });
                })
              }
              .swipeAction({
                end: {
                  builder: () => {
                    this.swipeDeleteBuilder(index);
                  }
                }
              })
            },
            (item: TrackItem, index: number) => `${item.canonicalKey}_${index}`
          )
        }
        .width('100%')
        .layoutWeight(1)
        .divider({ strokeWidth: 0.5, color: '#18FFFFFF', startMargin: 76, endMargin: 20 })
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#14141C')
  }
}
