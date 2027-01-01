import {
  getSearchSourceLabel,
  HapticsManager,
  PlayerStore,
  SearchSourceFilter,
  TrackItem
} from 'lumia_core';
import { LumiaTokens } from '../theme/DesignTokens';
import { GlassFilterChip, UnifiedTrackRow } from '../theme/GlassComponents';
import { LumiaSymbols } from '../theme/SymbolMap';

/**
 * 搜索页（第四屏）：
 * - 顶部常驻圆角胶囊搜索框（无需下拉，打开即输）；
 * - 单排音源 +「播客」筛选胶囊；
 * - 空态仅保留自动换行的「最近搜索」历史流式胶囊，绝不堆叠推荐流。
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

  private scopeLabel(scope: string): string {
    if (scope === 'podcast') {
      return '播客';
    }
    return getSearchSourceLabel(scope as SearchSourceFilter);
  }

  private localMatchedTracks(): TrackItem[] {
    const q = this.queryText.trim().toLowerCase();
    if (q.length === 0) {
      return [];
    }
    const pool: TrackItem[] = [];
    const seen = new Set<string>();
    const appendPool = (items: TrackItem[]): void => {
      for (let i = 0; i < items.length; i++) {
        const key = items[i].canonicalKey;
        if (!seen.has(key)) {
          seen.add(key);
          pool.push(items[i]);
        }
      }
    };
    appendPool(this.store.library.favorites);
    appendPool(this.store.library.recent);
    appendPool(this.store.builtInDemoTracks);

    return pool.filter((item: TrackItem) => {
      return (
        item.title.toLowerCase().includes(q) ||
        item.artist.toLowerCase().includes(q) ||
        item.album.toLowerCase().includes(q)
      );
    });
  }

  private submitSearch(): void {
    const trimmed = this.queryText.trim();
    if (trimmed.length === 0) {
      return;
    }
    this.store.recordSearchQuery(trimmed);
  }

  build() {
    Column({ space: 12 }) {
      // 顶部大标题
      Row() {
        Text('搜索')
          .fontSize(LumiaTokens.TITLE_LARGE)
          .fontWeight(FontWeight.Bold)
          .fontColor(LumiaTokens.TEXT_PRIMARY)
          .layoutWeight(1)
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: Math.max(14, this.topSafeVp + 8) })

      // 顶部常驻圆角胶囊搜索框（免下拉直接输入）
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
            })
          }
        }
        .layoutWeight(1)
        .height(42)
        .padding({ left: 14, right: 8 })
        .borderRadius(21)
        .backgroundColor(LumiaTokens.CARD_BG)
        .border({ width: 0.6, color: LumiaTokens.CHIP_BORDER })

        if (this.queryText.length > 0) {
          Text('取消')
            .fontSize(15)
            .fontWeight(FontWeight.Medium)
            .fontColor(LumiaTokens.ACCENT)
            .flexShrink(0)
            .onClick(() => {
              HapticsManager.selection();
              this.queryText = '';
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
                selected: this.selectedScope === scope,
                onTap: () => {
                  this.selectedScope = scope;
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
        // 空态仅展示自动换行的「最近搜索」历史胶囊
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
        // 搜索结果（Milestone 1 实时过滤本地与内置曲库，Phase 3 叠加全平台实时远程搜索）
        List() {
          if (this.localMatchedTracks().length === 0) {
            ListItem() {
              Column({ space: 8 }) {
                Text('本地资料库未命中结果')
                  .fontSize(15)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(LumiaTokens.TEXT_SECONDARY)
                Text('在线音乐与播客实时检索将于 Phase 3 接入')
                  .fontSize(12)
                  .fontColor(LumiaTokens.TEXT_TERTIARY)
              }
              .width('100%')
              .padding({ top: 64 })
            }
          } else {
            ForEach(
              this.localMatchedTracks(),
              (track: TrackItem, idx: number) => {
                ListItem() {
                  UnifiedTrackRow({
                    track,
                    isCurrent: this.store.currentTrack?.canonicalKey === track.canonicalKey,
                    isPlaying: this.store.isPlaying,
                    isFavorite: this.store.library.isFavorite(track),
                    onPlay: () => {
                      this.submitSearch();
                      const list = this.localMatchedTracks();
                      this.store.playTrack(track, {
                        queue: list,
                        index: idx,
                        autoPlay: true
                      });
                    },
                    onToggleFavorite: () => {
                      this.store.library.toggleFavorite(track);
                    },
                    onMoreMenu: () => {
                      if (this.store.playlists.playlists.length > 0) {
                        const target = this.store.playlists.playlists[0];
                        this.store.playlists.addTracks([track], target.id);
                        this.store.showTransientBanner(`已加入「${target.name}」`);
                      }
                    }
                  })
                }
              },
              (track: TrackItem) => `search_${track.canonicalKey}`
            )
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
