import {
  CatalogCard,
  getSearchSourceLabel,
  HapticsManager,
  PlayerStore,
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
 * 搜索页（第四屏）：
 * - 顶部常驻圆角胶囊搜索框（无需下拉，打开即输）；
 * - 单排音源 +「播客」筛选胶囊；
 * - 空态仅保留自动换行的「最近搜索」历史流式胶囊；
 * - 提交后触发原生多源流式搜索（网易云 / 播客 / 按需开启的 B 站、QQ、酷狗、Apple Music）。
 */
@ComponentV2
export struct SearchView {
  @Param @Require store: PlayerStore;
  @Param topSafeVp: number = 0;

  @Local queryText: string = '';
  @Local selectedScope: string = SearchSourceFilter.NETEASE;

  private availableScopes(): string[] {
    const list: string[] = [];
    const filters = this.store.getEnabledSearchFilters();
    for (let i = 0; i < filters.length; i++) {
      list.push(filters[i]);
    }
    list.push('podcast');
    return list;
  }

  private effectiveScope(): string {
    const scopes = this.availableScopes();
    if (scopes.includes(this.selectedScope)) {
      return this.selectedScope;
    }
    return scopes.length > 0 ? scopes[0] : SearchSourceFilter.NETEASE;
  }

  private scopeLabel(scope: string): string {
    if (scope === 'podcast') { return '播客'; }
    return getSearchSourceLabel(scope as SearchSourceFilter);
  }

  private submitSearch(): void {
    const trimmed = this.queryText.trim();
    if (trimmed.length === 0) {
      this.store.clearSearchResults();
      return;
    }
    const scope = this.effectiveScope();
    this.selectedScope = scope;
    void this.store.performLiveSearch(trimmed, scope);
  }

  private addTrackToFirstPlaylist(track: TrackItem): void {
    if (this.store.playlists.playlists.length === 0) {
      const created = this.store.playlists.createPlaylist('我的歌单', '', undefined, [track]);
      this.store.showTransientBanner(`已加入「${created.name}」`);
      return;
    }
    const target = this.store.playlists.playlists[0];
    this.store.playlists.addTracks([track], target.id);
    this.store.showTransientBanner(`已加入「${target.name}」`);
  }

  build() {
    Column({ space: 12 }) {
      // 大标题
      Row() {
        Text('搜索')
          .fontSize(LumiaTokens.TITLE_LARGE)
          .fontWeight(FontWeight.Bold)
          .fontColor(LumiaTokens.TEXT_PRIMARY)
          .layoutWeight(1)
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: Math.max(14, this.topSafeVp + 8) })

      // 顶部常驻圆角胶囊搜索框（免下拉）
      Row({ space: 10 }) {
        Row({ space: 8 }) {
          SymbolGlyph(LumiaSymbols.TAB_SEARCH)
            .fontSize(17)
            .fontColor([LumiaTokens.TEXT_SECONDARY])

          TextInput({ placeholder: '歌曲、艺人、专辑或播客', text: this.queryText })
            .layoutWeight(1)
            .height(40)
            .backgroundColor(Color.Transparent)
            .fontSize(15)
            .fontColor(LumiaTokens.TEXT_PRIMARY)
            .placeholderColor(LumiaTokens.TEXT_TERTIARY)
            .enterKeyType(EnterKeyType.Search)
            .onChange((val: string) => {
              this.queryText = val;
              if (val.trim().length === 0) {
                this.store.clearSearchResults();
              }
            })
            .onSubmit(() => {
              this.submitSearch();
            })

          if (this.queryText.length > 0) {
            Button({ type: ButtonType.Circle }) {
              SymbolGlyph(LumiaSymbols.XMARK_CIRCLE)
                .fontSize(16)
                .fontColor([LumiaTokens.TEXT_TERTIARY])
            }
            .width(28)
            .height(28)
            .backgroundColor(Color.Transparent)
            .onClick(() => {
              this.queryText = '';
              this.store.clearSearchResults();
            })
          }
        }
        .layoutWeight(1)
        .height(42)
        .padding({ left: 14, right: 8 })
        .borderRadius(21)
        .backgroundColor(LumiaTokens.CARD_BG)
        .border({ width: 0.6, color: LumiaTokens.CHIP_BORDER })

        if (this.queryText.trim().length > 0) {
          Text('搜索')
            .fontSize(15)
            .fontWeight(600)
            .fontColor(LumiaTokens.ACCENT)
            .flexShrink(0)
            .onClick(() => {
              HapticsManager.tap();
              this.submitSearch();
            })
        }
      }
      .width('100%')
      .padding({ left: 16, right: 16 })

      // 单排音源 + 播客筛选胶囊
      Scroll() {
        Row({ space: 8 }) {
          ForEach(
            this.availableScopes(),
            (scope: string) => {
              GlassFilterChip({
                label: this.scopeLabel(scope),
                selected: this.effectiveScope() === scope,
                onTap: () => {
                  this.selectedScope = scope;
                  if (this.queryText.trim().length > 0) {
                    this.submitSearch();
                  }
                }
              })
            },
            (scope: string) => scope
          )
        }
        .padding({ left: 16, right: 16 })
      }
      .scrollable(ScrollDirection.Horizontal)
      .scrollBar(BarState.Off)
      .width('100%')

      if (this.queryText.trim().length === 0) {
        // 空态仅展示自动换行的「最近搜索」历史流式胶囊
        Scroll() {
          Column({ space: 14 }) {
            if (this.store.searchHistory.length > 0) {
              Row() {
                Text('最近搜索')
                  .fontSize(17)
                  .fontWeight(FontWeight.Bold)
                  .fontColor(LumiaTokens.TEXT_PRIMARY)
                Blank()
                Text('清除')
                  .fontSize(13)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(LumiaTokens.ACCENT)
                  .onClick(() => {
                    HapticsManager.selection();
                    this.store.clearSearchHistory();
                  })
              }
              .width('100%')

              Flex({ wrap: FlexWrap.Wrap }) {
                ForEach(
                  this.store.searchHistory,
                  (historyItem: string) => {
                    Row({ space: 6 }) {
                      Text(historyItem)
                        .fontSize(13)
                        .fontColor(LumiaTokens.TEXT_PRIMARY)
                        .maxLines(1)
                        .onClick(() => {
                          HapticsManager.selection();
                          this.queryText = historyItem;
                          this.submitSearch();
                        })

                      SymbolGlyph(LumiaSymbols.XMARK)
                        .fontSize(11)
                        .fontColor([LumiaTokens.TEXT_TERTIARY])
                        .onClick(() => {
                          HapticsManager.selection();
                          this.store.removeSearchQuery(historyItem);
                        })
                    }
                    .padding({ left: 12, right: 10, top: 7, bottom: 7 })
                    .margin({ right: 8, bottom: 8 })
                    .borderRadius(16)
                    .backgroundColor(LumiaTokens.CARD_BG)
                    .border({ width: 0.6, color: LumiaTokens.CHIP_BORDER })
                  },
                  (historyItem: string) => historyItem
                )
              }
              .width('100%')
            } else {
              Column({ space: 8 }) {
                SymbolGlyph(LumiaSymbols.TAB_SEARCH)
                  .fontSize(34)
                  .fontColor([LumiaTokens.TEXT_TERTIARY])
                Text('输入关键词开始搜索')
                  .fontSize(14)
                  .fontColor(LumiaTokens.TEXT_SECONDARY)
              }
              .width('100%')
              .padding({ top: 72 })
            }
          }
          .width('100%')
          .padding({ left: 16, right: 16, top: 6, bottom: LumiaTokens.BOTTOM_CLEARANCE })
        }
        .layoutWeight(1)
        .scrollBar(BarState.Off)
      } else {
        // 实时在线搜索结果（单曲 / 歌单 / 播客节目 / 播客单集）
        List() {
          if (this.store.isSearching) {
            ListItem() {
              Row({ space: 10 }) {
                LoadingProgress().width(20).height(20).color(LumiaTokens.ACCENT)
                Text('正在搜索…')
                  .fontSize(13)
                  .fontColor(LumiaTokens.TEXT_SECONDARY)
              }
              .width('100%')
              .padding({ left: 16, right: 16, top: 12, bottom: 12 })
            }
          }

          if (this.effectiveScope() === 'podcast') {
            if (this.store.searchPodcastShows.length > 0) {
              ListItem() {
                Column({ space: 8 }) {
                  Text('播客节目')
                    .fontSize(16)
                    .fontWeight(FontWeight.Bold)
                    .fontColor(LumiaTokens.TEXT_PRIMARY)
                    .padding({ left: 16, right: 16, top: 6 })
                  Scroll() {
                    Row({ space: 12 }) {
                      ForEach(
                        this.store.searchPodcastShows,
                        (show: PodcastShow) => {
                          Column({ space: 5 }) {
                            ArtworkThumbnail({
                              artworkUrl: show.coverUrl,
                              sizeVp: 112,
                              radiusVp: LumiaTokens.RADIUS_ARTWORK_MD,
                              isPodcast: true
                            })
                            Text(show.name)
                              .fontSize(13)
                              .fontWeight(600)
                              .fontColor(LumiaTokens.TEXT_PRIMARY)
                              .maxLines(1)
                              .textOverflow({ overflow: TextOverflow.Ellipsis })
                              .width(112)
                            Text(show.hostName)
                              .fontSize(11)
                              .fontColor(LumiaTokens.TEXT_SECONDARY)
                              .maxLines(1)
                              .width(112)
                          }
                          .alignItems(HorizontalAlign.Start)
                          .onClick(() => {
                            void this.store.openPodcastShow(show);
                          })
                        },
                        (show: PodcastShow) => show.id
                      )
                    }
                    .padding({ left: 16, right: 16, bottom: 8 })
                  }
                  .scrollable(ScrollDirection.Horizontal)
                  .scrollBar(BarState.Off)
                }
              }
            }

            ForEach(
              this.store.searchPodcastEpisodes,
              (ep: TrackItem, idx: number) => {
                ListItem() {
                  UnifiedTrackRow({
                    track: ep,
                    isCurrent: this.store.currentTrack?.canonicalKey === ep.canonicalKey,
                    isPlaying: this.store.isPlaying,
                    isFavorite: this.store.isTrackLiked(ep),
                    onPlay: () => {
                      this.store.playTrack(ep, {
                        queue: this.store.searchPodcastEpisodes,
                        index: idx,
                        autoPlay: true
                      });
                    },
                    onToggleFavorite: () => {
                      this.store.toggleFavorite(ep);
                    },
                    onMoreMenu: () => {
                      this.addTrackToFirstPlaylist(ep);
                    }
                  })
                }
              },
              (ep: TrackItem, idx: number) => `pod_ep_${ep.canonicalKey}_${idx}`
            )
          } else {
            if (this.store.searchArtists.length > 0) {
              ListItem() {
                Column({ space: 8 }) {
                  Text('艺人 / UP 主')
                    .fontSize(16)
                    .fontWeight(FontWeight.Bold)
                    .fontColor(LumiaTokens.TEXT_PRIMARY)
                    .padding({ left: 16, right: 16, top: 6 })
                  Scroll() {
                    Row({ space: 14 }) {
                      ForEach(
                        this.store.searchArtists,
                        (artist: CatalogCard) => {
                          Column({ space: 5 }) {
                            ArtworkThumbnail({
                              artworkUrl: artist.artworkUrl,
                              sizeVp: 74,
                              radiusVp: 37
                            })
                            Text(artist.title)
                              .fontSize(12)
                              .fontWeight(600)
                              .fontColor(LumiaTokens.TEXT_PRIMARY)
                              .maxLines(1)
                              .textOverflow({ overflow: TextOverflow.Ellipsis })
                              .textAlign(TextAlign.Center)
                              .width(78)
                          }
                          .alignItems(HorizontalAlign.Center)
                          .onClick(() => {
                            HapticsManager.selection();
                            void this.store.openArtistProfile(artist.backend, artist.id, artist.title);
                          })
                        },
                        (artist: CatalogCard) => `sart_${artist.backend}_${artist.id}`
                      )
                    }
                    .padding({ left: 16, right: 16, bottom: 8 })
                  }
                  .scrollable(ScrollDirection.Horizontal)
                  .scrollBar(BarState.Off)
                }
              }
            }

            if (this.store.searchPlaylists.length > 0) {
              ListItem() {
                Column({ space: 8 }) {
                  Text('相关歌单')
                    .fontSize(16)
                    .fontWeight(FontWeight.Bold)
                    .fontColor(LumiaTokens.TEXT_PRIMARY)
                    .padding({ left: 16, right: 16, top: 6 })
                  Scroll() {
                    Row({ space: 12 }) {
                      ForEach(
                        this.store.searchPlaylists,
                        (card: CatalogCard) => {
                          Column({ space: 5 }) {
                            ArtworkThumbnail({
                              artworkUrl: card.artworkUrl,
                              sizeVp: 110,
                              radiusVp: LumiaTokens.RADIUS_ARTWORK_MD
                            })
                            Text(card.title)
                              .fontSize(13)
                              .fontWeight(600)
                              .fontColor(LumiaTokens.TEXT_PRIMARY)
                              .maxLines(1)
                              .textOverflow({ overflow: TextOverflow.Ellipsis })
                              .width(110)
                          }
                          .alignItems(HorizontalAlign.Start)
                          .onClick(() => {
                            void this.store.openCatalogCard(card);
                          })
                        },
                        (card: CatalogCard) => `spl_${card.backend}_${card.id}`
                      )
                    }
                    .padding({ left: 16, right: 16, bottom: 8 })
                  }
                  .scrollable(ScrollDirection.Horizontal)
                  .scrollBar(BarState.Off)
                }
              }
            }

            ForEach(
              this.store.searchSongs,
              (track: TrackItem, idx: number) => {
                ListItem() {
                  UnifiedTrackRow({
                    track,
                    isCurrent: this.store.currentTrack?.canonicalKey === track.canonicalKey,
                    isPlaying: this.store.isPlaying,
                    isFavorite: this.store.isTrackLiked(track),
                    onPlay: () => {
                      this.store.playTrack(track, {
                        queue: this.store.searchSongs,
                        index: idx,
                        autoPlay: true
                      });
                    },
                    onToggleFavorite: () => {
                      this.store.toggleFavorite(track);
                    },
                    onMoreMenu: () => {
                      this.addTrackToFirstPlaylist(track);
                    }
                  })
                }
              },
              (track: TrackItem, idx: number) => `ss_${track.canonicalKey}_${idx}`
            )
          }

          if (
            !this.store.isSearching &&
            this.store.searchSongs.length === 0 &&
            this.store.searchPodcastShows.length === 0 &&
            this.store.searchPodcastEpisodes.length === 0
          ) {
            ListItem() {
              Column({ space: 8 }) {
                Text(this.store.searchError ?? '按回车或点右上角「搜索」开始在线检索')
                  .fontSize(14)
                  .fontColor(LumiaTokens.TEXT_SECONDARY)
              }
              .width('100%')
              .padding({ top: 56 })
            }
          }
        }
        .width('100%')
        .layoutWeight(1)
        .padding({ bottom: LumiaTokens.BOTTOM_CLEARANCE })
        .divider({ strokeWidth: 0.5, color: LumiaTokens.DIVIDER, startMargin: 76, endMargin: 16 })
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(LumiaTokens.PAGE_BG)
  }
}
