import {
  CatalogCard,
  CatalogShelf,
  getSearchSourceLabel,
  HapticsManager,
  PlayerStore,
  PodcastHomeSection,
  PodcastShow,
  SearchSourceFilter,
  TrackItem
} from 'lumia_core';
import { LumiaTokens } from '../theme/DesignTokens';
import {
  ArtworkThumbnail,
  GlassFilterChip,
  UnifiedTrackRow
} from '../theme/GlassComponents';
import { LumiaSymbols } from '../theme/SymbolMap';

/**
 * 发现页（第三屏）：
 * - 单排轻量化筛选条：单源时「音乐 | 播客」，多源时按已启用音源展示 +「播客」；
 * - 实时承接网易云/哔哩哔哩/QQ/酷狗在线精选歌单、官方排行榜、推荐新歌与网易云播客；
 * - 保留离线内置验收演示曲，无网也能即点即播。
 */
@ComponentV2
export struct DiscoverView {
  @Param @Require store: PlayerStore;
  @Param topSafeVp: number = 0;

  @Local selectedFilterKey: string = 'music';

  aboutToAppear(): void {
    void this.store.loadDiscoverFeed(this.selectedFilterKey, false);
  }

  private filterKeys(): string[] {
    const enabled = this.store.sourcePolicy.enabledCatalogBackends;
    if (enabled.length <= 1) {
      return ['music', 'podcast'];
    }
    const keys: string[] = [];
    for (let i = 0; i < enabled.length; i++) {
      keys.push(enabled[i]);
    }
    keys.push('podcast');
    return keys;
  }

  private effectiveFilterKey(): string {
    const keys = this.filterKeys();
    if (keys.includes(this.selectedFilterKey)) {
      return this.selectedFilterKey;
    }
    return keys.length > 0 ? keys[0] : 'music';
  }

  private filterLabel(key: string): string {
    if (key === 'music') { return '音乐'; }
    if (key === 'podcast') { return '播客'; }
    return getSearchSourceLabel(key as SearchSourceFilter);
  }

  private addToFirstPlaylist(track: TrackItem): void {
    if (this.store.playlists.playlists.length === 0) {
      const pl = this.store.playlists.createPlaylist('我的歌单', '', undefined, [track]);
      this.store.showTransientBanner(`已加入「${pl.name}」`);
    } else {
      const target = this.store.playlists.playlists[0];
      this.store.playlists.addTracks([track], target.id);
      this.store.showTransientBanner(`已加入「${target.name}」`);
    }
  }

  @Builder
  horizontalCardShelf(title: string, cards: CatalogCard[]) {
    Column({ space: 10 }) {
      Text(title)
        .fontSize(LumiaTokens.TITLE_SECTION)
        .fontWeight(FontWeight.Bold)
        .fontColor(LumiaTokens.TEXT_PRIMARY)
        .width('100%')
        .padding({ left: 16, right: 16 })

      Scroll() {
        Row({ space: 12 }) {
          ForEach(
            cards,
            (card: CatalogCard) => {
              Column({ space: 6 }) {
                ArtworkThumbnail({
                  artworkUrl: card.artworkUrl,
                  sizeVp: 138,
                  radiusVp: LumiaTokens.RADIUS_ARTWORK_MD,
                  isPodcast: card.kind === 'ne-podcast'
                })
                Text(card.title)
                  .fontSize(14)
                  .fontWeight(600)
                  .fontColor(LumiaTokens.TEXT_PRIMARY)
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .width(138)
                Text(card.subtitle)
                  .fontSize(12)
                  .fontColor(LumiaTokens.TEXT_SECONDARY)
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .width(138)
              }
              .alignItems(HorizontalAlign.Start)
              .onClick(() => {
                HapticsManager.selection();
                void this.store.openCatalogCard(card);
              })
            },
            (card: CatalogCard) => `${card.backend}_${card.kind}_${card.id}`
          )
        }
        .padding({ left: 16, right: 16 })
      }
      .scrollable(ScrollDirection.Horizontal)
      .scrollBar(BarState.Off)
      .width('100%')
    }
    .width('100%')
  }

  @Builder
  trackListShelf(title: string, tracks: TrackItem[]) {
    Column({ space: 8 }) {
      Text(title)
        .fontSize(LumiaTokens.TITLE_SECTION)
        .fontWeight(FontWeight.Bold)
        .fontColor(LumiaTokens.TEXT_PRIMARY)
        .width('100%')
        .padding({ left: 16, right: 16 })

      Column() {
        ForEach(
          tracks,
          (track: TrackItem, idx: number) => {
            UnifiedTrackRow({
              track,
              isCurrent: this.store.currentTrack?.canonicalKey === track.canonicalKey,
              isPlaying: this.store.isPlaying,
              isFavorite: this.store.isTrackLiked(track),
              onPlay: () => {
                this.store.playTrack(track, {
                  queue: tracks,
                  index: idx,
                  autoPlay: true
                });
              },
              onToggleFavorite: () => {
                this.store.toggleFavorite(track);
              },
              onMoreMenu: () => {
                this.addToFirstPlaylist(track);
              }
            })
            if (idx < tracks.length - 1) {
              Divider().color(LumiaTokens.DIVIDER).margin({ left: 76, right: 16 })
            }
          },
          (track: TrackItem, idx: number) => `disc_${track.canonicalKey}_${idx}`
        )
      }
      .width('calc(100% - 32vp)')
      .margin({ left: 16, right: 16 })
      .borderRadius(LumiaTokens.RADIUS_CARD)
      .backgroundColor(LumiaTokens.CARD_BG)
      .clip(true)
    }
    .width('100%')
  }

  build() {
    Scroll() {
      Column({ space: 20 }) {
        // 顶部大标题 + 刷新 + 设置
        Row({ space: 10 }) {
          Text('发现')
            .fontSize(LumiaTokens.TITLE_LARGE)
            .fontWeight(FontWeight.Bold)
            .fontColor(LumiaTokens.TEXT_PRIMARY)
            .layoutWeight(1)

          Button({ type: ButtonType.Circle }) {
            SymbolGlyph(LumiaSymbols.SETTINGS)
              .fontSize(20)
              .fontColor([LumiaTokens.ACCENT])
          }
          .width(38)
          .height(38)
          .backgroundColor(LumiaTokens.CHIP_BG)
          .onClick(() => {
            HapticsManager.selection();
            this.store.isSettingsSheetOpen = true;
          })
        }
        .width('100%')
        .padding({ left: 16, right: 16, top: Math.max(14, this.topSafeVp + 8) })

        // 单排轻量化筛选条
        Scroll() {
          Row({ space: 8 }) {
            ForEach(
              this.filterKeys(),
              (key: string) => {
                GlassFilterChip({
                  label: this.filterLabel(key),
                  selected: this.effectiveFilterKey() === key,
                  onTap: () => {
                    this.selectedFilterKey = key;
                    void this.store.loadDiscoverFeed(key, true);
                  }
                })
              },
              (key: string) => key
            )
          }
          .padding({ left: 16, right: 16 })
        }
        .scrollable(ScrollDirection.Horizontal)
        .scrollBar(BarState.Off)
        .width('100%')

        if (this.store.isLoadingDiscover) {
          Row({ space: 10 }) {
            LoadingProgress()
              .width(22)
              .height(22)
              .color(LumiaTokens.ACCENT)
            Text('正在加载在线推荐…')
              .fontSize(13)
              .fontColor(LumiaTokens.TEXT_SECONDARY)
          }
          .width('100%')
          .padding({ left: 16, right: 16 })
        }

        if (this.effectiveFilterKey() === 'podcast') {
          // 实时网易云播客发现
          ForEach(
            this.store.discoverPodcastSections,
            (section: PodcastHomeSection) => {
              if (section.shows.length > 0) {
                this.horizontalCardShelf(
                  section.title,
                  section.shows.map((s: PodcastShow) => s.toCatalogCard())
                )
              }
              if (section.episodes.length > 0) {
                this.trackListShelf(section.title, section.episodes)
              }
            },
            (section: PodcastHomeSection) => section.id
          )
        } else {
          // 实时音乐书架（精选歌单 / 官方排行榜 / 推荐歌曲）
          ForEach(
            this.store.discoverShelves,
            (shelf: CatalogShelf) => {
              if (shelf.cards.length > 0) {
                this.horizontalCardShelf(shelf.title, shelf.cards)
              }
              if (shelf.tracks.length > 0) {
                this.trackListShelf(shelf.title, shelf.tracks)
              }
            },
            (shelf: CatalogShelf) => shelf.id
          )
        }

        // 内置 TTML 验收演示曲（离线可用）
        this.trackListShelf('离线演示曲', this.store.builtInDemoTracks)

        Column().height(LumiaTokens.BOTTOM_CLEARANCE)
      }
      .width('100%')
    }
    .width('100%')
    .height('100%')
    .scrollBar(BarState.Off)
    .backgroundColor(LumiaTokens.PAGE_BG)
  }
}
