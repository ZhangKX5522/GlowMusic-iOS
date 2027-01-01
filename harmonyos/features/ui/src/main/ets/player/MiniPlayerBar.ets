import { HapticsManager, PlayerStore } from 'lumia_core';
import { LumiaTokens } from '../theme/DesignTokens';
import { ArtworkThumbnail } from '../theme/GlassComponents';
import { LumiaSymbols } from '../theme/SymbolMap';

/**
 * 悬浮玻璃迷你播控栏：
 * - 手机模式：嵌入 `HdsTabs` 的 `HdsTabsMiniBar` 或底部悬浮胶囊，固定高对比文字（浅/深色清晰可见）；
 * - 折叠屏/平板模式（`wide = true`）：居中 696vp 宽悬浮玻璃栏，提供完整上一曲/播放/下一曲 + 队列入口。
 */
@ComponentV2
export struct MiniPlayerBar {
  @Param @Require store: PlayerStore;
  @Param wide: boolean = false;

  build() {
    Row({ space: 10 }) {
      ArtworkThumbnail({
        artworkUrl: this.store.currentTrack?.artworkUrl ?? '',
        sizeVp: this.wide ? 42 : 36,
        radiusVp: 8,
        isPodcast: this.store.currentTrack?.isPodcastEpisode ?? false
      })

      Column({ space: 2 }) {
        Text(this.store.currentTrack?.title ?? '未在播放')
          .fontSize(this.wide ? 15 : 14)
          .fontWeight(600)
          .fontColor(LumiaTokens.TEXT_PRIMARY)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })

        Text(this.store.currentTrack?.artist ?? 'Lumia')
          .fontSize(12)
          .fontColor(LumiaTokens.TEXT_SECONDARY)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      Row({ space: this.wide ? 10 : 6 }) {
        if (this.wide) {
          Button({ type: ButtonType.Circle }) {
            SymbolGlyph(LumiaSymbols.BACKWARD_END)
              .fontSize(16)
              .fontColor([LumiaTokens.TEXT_PRIMARY])
          }
          .width(34)
          .height(34)
          .backgroundColor(Color.Transparent)
          .onClick(() => {
            this.store.playPrevious();
          })
        }

        Button({ type: ButtonType.Circle }) {
          SymbolGlyph(this.store.isPlaying ? LumiaSymbols.PAUSE_FILL : LumiaSymbols.PLAY_FILL)
            .fontSize(this.wide ? 18 : 16)
            .fontColor([LumiaTokens.TEXT_PRIMARY])
        }
        .width(34)
        .height(34)
        .backgroundColor(Color.Transparent)
        .onClick(() => {
          this.store.togglePlayPause();
        })

        Button({ type: ButtonType.Circle }) {
          SymbolGlyph(LumiaSymbols.FORWARD_END)
            .fontSize(16)
            .fontColor([LumiaTokens.TEXT_PRIMARY])
        }
        .width(34)
        .height(34)
        .backgroundColor(Color.Transparent)
        .onClick(() => {
          this.store.playNext(true);
        })

        if (this.wide) {
          Button({ type: ButtonType.Circle }) {
            SymbolGlyph(LumiaSymbols.TAB_PLAYLISTS)
              .fontSize(16)
              .fontColor([LumiaTokens.TEXT_SECONDARY])
          }
          .width(34)
          .height(34)
          .backgroundColor(Color.Transparent)
          .onClick(() => {
            HapticsManager.selection();
            this.store.isQueueSheetOpen = true;
          })
        }
      }
      .flexShrink(0)
    }
    .width(this.wide ? '100%' : '100%')
    .constraintSize(this.wide ? { maxWidth: 696 } : {})
    .height(this.wide ? 60 : 52)
    .padding({ left: 10, right: 10 })
    .borderRadius(this.wide ? 28 : 24)
    .backgroundBlurStyle(BlurStyle.COMPONENT_THICK)
    .backgroundColor(LumiaTokens.MINI_BAR_BG)
    .border({ width: 0.6, color: LumiaTokens.CHIP_BORDER })
    .shadow({
      radius: 18,
      color: '#22000000',
      offsetX: 0,
      offsetY: 6
    })
    .onClick(() => {
      HapticsManager.tap();
      this.store.setPlayerExpanded(true);
    })
  }
}
