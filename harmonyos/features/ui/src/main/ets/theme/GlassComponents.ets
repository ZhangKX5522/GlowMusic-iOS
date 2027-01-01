import { ArtworkCacheManager, formatTimeMMSS, HapticsManager, TrackItem } from 'lumia_core';
import { LumiaTokens } from './DesignTokens';
import { LumiaSymbols } from './SymbolMap';

/**
 * 统一封面缩略图：离线优先读取持久化磁盘缓存（飞行模式秒出图），未命中则静默拉取并原子落盘；
 * 同时支持内置演示渐变封面（demo://aurora | demo://crimson）与优雅占位符。
 */
@ComponentV2
export struct ArtworkThumbnail {
  @Param artworkUrl: string = '';
  @Param sizeVp: number = 48;
  @Param radiusVp: number = LumiaTokens.RADIUS_ARTWORK_SM;
  @Param isPodcast: boolean = false;

  private lastPrefetchedUrl: string = '';

  aboutToAppear(): void {
    this.scheduleOfflineCacheIfNeeded();
  }

  private gradientColors(): [ResourceColor, number][] {
    if (this.artworkUrl === 'demo://aurora') {
      return [['#1B3B6F', 0.0], ['#3D2B63', 0.52], ['#4CD2FF', 1.0]];
    }
    if (this.artworkUrl === 'demo://crimson') {
      return [['#581934', 0.0], ['#B8284B', 0.55], ['#FF6B7B', 1.0]];
    }
    if (this.isPodcast) {
      return [['#3C2358', 0.0], ['#7E2A5C', 1.0]];
    }
    return [['#252532', 0.0], ['#3B2335', 1.0]];
  }

  private scheduleOfflineCacheIfNeeded(): void {
    const trimmed = this.artworkUrl.trim();
    if (!trimmed.startsWith('http://') && !trimmed.startsWith('https://')) {
      return;
    }
    const cache = ArtworkCacheManager.getSharedInstance();
    if (cache === undefined) { return; }
    if (cache.resolveLocalCachedUri(trimmed) !== undefined) { return; }
    if (this.lastPrefetchedUrl === trimmed) { return; }
    this.lastPrefetchedUrl = trimmed;
    void cache.loadOrFetchBytes(trimmed);
  }

  private resolvedImageUri(): string | undefined {
    const trimmed = this.artworkUrl.trim();
    if (trimmed.length === 0 || trimmed.startsWith('demo://')) {
      return undefined;
    }
    const cache = ArtworkCacheManager.getSharedInstance();
    if (cache !== undefined) {
      // 订阅缓存修订号，落盘完成后自动无感切换为本地 file:// 离线路径
      const rev = cache.cacheRevision;
      if (rev >= 0) {
        const localUri = cache.resolveLocalCachedUri(trimmed);
        if (localUri !== undefined) {
          return localUri;
        }
      }
      if (trimmed.startsWith('http://') || trimmed.startsWith('https://')) {
        if (this.lastPrefetchedUrl !== trimmed) {
          this.lastPrefetchedUrl = trimmed;
          void cache.loadOrFetchBytes(trimmed);
        }
        return trimmed;
      }
    }
    if (trimmed.startsWith('http://') || trimmed.startsWith('https://') || trimmed.startsWith('file://')) {
      return trimmed;
    }
    return undefined;
  }

  build() {
    Stack({ alignContent: Alignment.Center }) {
      if (this.resolvedImageUri() !== undefined) {
        Image(this.resolvedImageUri()!)
          .width(this.sizeVp)
          .height(this.sizeVp)
          .objectFit(ImageFit.Cover)
          .borderRadius(this.radiusVp)
      } else {
        Column() {
          SymbolGlyph(this.isPodcast ? LumiaSymbols.WAVEFORM : LumiaSymbols.MUSIC_FILL)
            .fontSize(Math.max(16, Math.round(this.sizeVp * 0.42)))
            .fontColor(['#D9FFFFFF'])
        }
        .width(this.sizeVp)
        .height(this.sizeVp)
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center)
        .borderRadius(this.radiusVp)
        .linearGradient({
          angle: 135,
          colors: this.gradientColors()
        })
      }
    }
    .width(this.sizeVp)
    .height(this.sizeVp)
    .borderRadius(this.radiusVp)
    .clip(true)
    .border({ width: 0.5, color: LumiaTokens.DIVIDER })
  }
}

/**
 * 列表行内轻量化圆形按钮（严禁在列表行内使用重型实时模糊，确保 120Hz 滑动零掉帧）。
 */
@ComponentV2
export struct ListRowCircleIconButton {
  @Param symbol: Resource = LumiaSymbols.MORE;
  @Param active: boolean = false;
  @Param darkSurface: boolean = false;
  @Event onTap: () => void = () => {};

  build() {
    Button({ type: ButtonType.Circle }) {
      SymbolGlyph(this.symbol)
        .fontSize(15)
        .fontColor([
          this.active
            ? LumiaTokens.ACCENT
            : (this.darkSurface ? '#D0FFFFFF' : LumiaTokens.TEXT_SECONDARY)
        ])
    }
    .width(32)
    .height(32)
    .flexShrink(0)
    .backgroundColor(this.darkSurface ? LumiaTokens.PLAYER_GLASS_BG : LumiaTokens.ROW_BTN_BG)
    .onClick(() => {
      HapticsManager.selection();
      this.onTap();
    })
  }
}

/**
 * 防拥挤单行胶囊动作按钮（最多 2-4 字、不换行、不截断）。
 */
@ComponentV2
export struct GlassCapsuleActionButton {
  @Param label: string = '';
  @Param symbol?: Resource = undefined;
  @Param primary: boolean = false;
  @Param darkSurface: boolean = false;
  @Event onTap: () => void = () => {};

  build() {
    Button({ type: ButtonType.Capsule }) {
      Row({ space: 6 }) {
        if (this.symbol !== undefined) {
          SymbolGlyph(this.symbol)
            .fontSize(14)
            .fontColor([
              this.primary
                ? '#FFFFFFFF'
                : (this.darkSurface ? '#F2FFFFFF' : LumiaTokens.TEXT_PRIMARY)
            ])
        }
        Text(this.label)
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .maxLines(1)
          .minFontSize(11)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .fontColor(
            this.primary
              ? '#FFFFFFFF'
              : (this.darkSurface ? '#F2FFFFFF' : LumiaTokens.TEXT_PRIMARY)
          )
      }
      .padding({ left: 14, right: 14, top: 8, bottom: 8 })
    }
    .flexShrink(0)
    .backgroundColor(
      this.primary
        ? LumiaTokens.ACCENT
        : (this.darkSurface ? LumiaTokens.PLAYER_GLASS_BG : LumiaTokens.CHIP_BG)
    )
    .border({
      width: this.primary ? 0 : 0.6,
      color: this.darkSurface ? LumiaTokens.PLAYER_GLASS_BORDER : LumiaTokens.CHIP_BORDER
    })
    .onClick(() => {
      HapticsManager.tap();
      this.onTap();
    })
  }
}

/**
 * 单排轻量化筛选胶囊（发现页 / 搜索页共用）。
 */
@ComponentV2
export struct GlassFilterChip {
  @Param label: string = '';
  @Param selected: boolean = false;
  @Event onTap: () => void = () => {};

  build() {
    Button({ type: ButtonType.Capsule }) {
      Text(this.label)
        .fontSize(13)
        .fontWeight(this.selected ? 600 : FontWeight.Medium)
        .maxLines(1)
        .minFontSize(11)
        .fontColor(this.selected ? '#FFFFFFFF' : LumiaTokens.TEXT_PRIMARY)
        .padding({ left: 13, right: 13, top: 6, bottom: 6 })
    }
    .flexShrink(0)
    .backgroundColor(this.selected ? LumiaTokens.ACCENT : LumiaTokens.CHIP_BG)
    .border({
      width: this.selected ? 0 : 0.6,
      color: LumiaTokens.CHIP_BORDER
    })
    .onClick(() => {
      HapticsManager.selection();
      this.onTap();
    })
  }
}

/**
 * 全站统一曲目行：左侧封面 + 单行主副标题 + 等宽时长 + 行尾最多 1 个主按钮（☆）+ 中性灰（…）菜单。
 */
@ComponentV2
export struct UnifiedTrackRow {
  @Param @Require track: TrackItem;
  @Param isCurrent: boolean = false;
  @Param isPlaying: boolean = false;
  @Param isFavorite: boolean = false;
  @Param darkSurface: boolean = false;
  @Event onPlay: () => void = () => {};
  @Event onToggleFavorite: () => void = () => {};
  @Event onMoreMenu: () => void = () => {};

  build() {
    Row({ space: 12 }) {
      ArtworkThumbnail({
        artworkUrl: this.track.artworkUrl,
        sizeVp: 48,
        radiusVp: LumiaTokens.RADIUS_ARTWORK_SM,
        isPodcast: this.track.isPodcastEpisode
      })

      Column({ space: 3 }) {
        Text(this.track.title)
          .fontSize(LumiaTokens.ROW_TITLE)
          .fontWeight(this.isCurrent ? 600 : FontWeight.Medium)
          .fontColor(
            this.isCurrent
              ? LumiaTokens.ACCENT
              : (this.darkSurface ? LumiaTokens.PLAYER_TEXT_PRIMARY : LumiaTokens.TEXT_PRIMARY)
          )
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })

        Row({ space: 6 }) {
          Text(this.track.artist.length > 0 ? this.track.artist : this.track.backendBadge)
            .fontSize(LumiaTokens.ROW_SUBTITLE)
            .fontColor(this.darkSurface ? LumiaTokens.PLAYER_TEXT_SECONDARY : LumiaTokens.TEXT_SECONDARY)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)

          if (this.track.durationSec > 0) {
            Text(formatTimeMMSS(this.track.durationSec))
              .fontSize(LumiaTokens.CAPTION)
              .fontColor(this.darkSurface ? LumiaTokens.PLAYER_TEXT_MUTED : LumiaTokens.TEXT_TERTIARY)
              .fontFeature('"tnum" 1')
              .flexShrink(0)
          }
        }
        .width('100%')
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      Row({ space: 8 }) {
        ListRowCircleIconButton({
          symbol: this.isFavorite ? LumiaSymbols.STAR_FILL : LumiaSymbols.STAR,
          active: this.isFavorite,
          darkSurface: this.darkSurface,
          onTap: () => {
            this.onToggleFavorite();
          }
        })

        ListRowCircleIconButton({
          symbol: LumiaSymbols.MORE,
          active: false,
          darkSurface: this.darkSurface,
          onTap: () => {
            this.onMoreMenu();
          }
        })
      }
      .flexShrink(0)
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 8, bottom: 8 })
    .onClick(() => {
      this.onPlay();
    })
  }
}
