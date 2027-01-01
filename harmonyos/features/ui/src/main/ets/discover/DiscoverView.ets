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

interface OfficialChartPreview {
  id: string;
  title: string;
  subtitle: string;
  startHex: string;
  endHex: string;
}

const OFFICIAL_CHART_PREVIEWS: OfficialChartPreview[] = [
  { id: 'soaring', title: '飙升榜', subtitle: '每日热度疾升', startHex: '#E52D55', endHex: '#FF758C' },
  { id: 'new_songs', title: '新歌榜', subtitle: '全网首发热单', startHex: '#FF6A3D', endHex: '#FFB347' },
  { id: 'hot_songs', title: '热歌榜', subtitle: '高播精选流行', startHex: '#7B2FF7', endHex: '#C471F5' },
  { id: 'original', title: '原创榜', subtitle: '独立音乐力量', startHex: '#1296DB', endHex: '#4CD2FF' },
  { id: 'billboard', title: '欧美热榜', subtitle: '全球流行趋势', startHex: '#1B3B6F', endHex: '#4B6CB7' },
  { id: 'acg', title: '日韩新声', subtitle: '东亚潮流金曲', startHex: '#E9408A', endHex: '#F97794' }
];

/**
 * 发现页（第三屏）：
 * - 单排轻量化筛选条：单源时「音乐 | 播客」，多源时展示已启用音源 +「播客」；
 * - 承接全部在线精选歌单、官方排行榜与播客推荐（Phase 3 接入实时接口），Milestone 1 已完整提供内置 TTML 验收曲即点即播。
 */
@ComponentV2
export struct DiscoverView {
  @Param @Require store: PlayerStore;
  @Param topSafeVp: number = 0;

  @Local selectedFilterKey: string = 'music';

  private filterKeys(): string[] {
    const enabled = this.store.sourcePolicy.enabledSearchFilters;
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

  private filterLabel(key: string): string {
    if (key === 'music') { return '音乐'; }
    if (key === 'podcast') { return '播客'; }
    return getSearchSourceLabel(key as SearchSourceFilter);
  }

  build() {
    Scroll() {
      Column({ space: 20 }) {
        // 大标题 + 单一线性设置入口
        Row() {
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
                  selected: this.selectedFilterKey === key,
                  onTap: () => {
                    this.selectedFilterKey = key;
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

        // 引擎验收演示曲（Milestone 1 立即可播）
        Column({ space: 8 }) {
          Row() {
            Text(this.selectedFilterKey === 'podcast' ? '播客精选' : '引擎验收曲')
              .fontSize(LumiaTokens.TITLE_SECTION)
              .fontWeight(FontWeight.Bold)
              .fontColor(LumiaTokens.TEXT_PRIMARY)
            Blank()
            Text('离线可播')
              .fontSize(12)
              .fontColor(LumiaTokens.TEXT_SECONDARY)
          }
          .width('100%')
          .padding({ left: 16, right: 16 })

          Column() {
            ForEach(
              this.store.builtInDemoTracks,
              (track: TrackItem, idx: number) => {
                UnifiedTrackRow({
                  track,
                  isCurrent: this.store.currentTrack?.canonicalKey === track.canonicalKey,
                  isPlaying: this.store.isPlaying,
                  isFavorite: this.store.library.isFavorite(track),
                  onPlay: () => {
                    this.store.playTrack(track, {
                      queue: this.store.builtInDemoTracks,
                      index: idx,
                      openFullPlayer: true,
                      autoPlay: true
                    });
                  },
                  onToggleFavorite: () => {
                    this.store.library.toggleFavorite(track);
                  },
                  onMoreMenu: () => {
                    if (this.store.playlists.playlists.length === 0) {
                      const pl = this.store.playlists.createPlaylist('验收歌单', '', undefined, [track]);
                      this.store.showTransientBanner(`已加入「${pl.name}」`);
                    } else {
                      const target = this.store.playlists.playlists[0];
                      this.store.playlists.addTracks([track], target.id);
                      this.store.showTransientBanner(`已加入「${target.name}」`);
                    }
                  }
                })
                if (idx < this.store.builtInDemoTracks.length - 1) {
                  Divider().color(LumiaTokens.DIVIDER).margin({ left: 76, right: 16 })
                }
              },
              (track: TrackItem) => track.canonicalKey
            )
          }
          .width('calc(100% - 32vp)')
          .margin({ left: 16, right: 16 })
          .borderRadius(LumiaTokens.RADIUS_CARD)
          .backgroundColor(LumiaTokens.CARD_BG)
          .clip(true)
        }
        .width('100%')

        // 官方排行榜（2 列高饱和渐变卡片）
        Column({ space: 12 }) {
          Row() {
            Text('官方排行榜')
              .fontSize(LumiaTokens.TITLE_SECTION)
              .fontWeight(FontWeight.Bold)
              .fontColor(LumiaTokens.TEXT_PRIMARY)
            Blank()
            Text('Phase 3 接入实时榜单')
              .fontSize(12)
              .fontColor(LumiaTokens.TEXT_TERTIARY)
          }
          .width('100%')
          .padding({ left: 16, right: 16 })

          Grid() {
            ForEach(
              OFFICIAL_CHART_PREVIEWS,
              (chart: OfficialChartPreview) => {
                GridItem() {
                  Column({ space: 6 }) {
                    Text(chart.title)
                      .fontSize(18)
                      .fontWeight(FontWeight.Bold)
                      .fontColor('#FFFFFFFF')
                    Text(chart.subtitle)
                      .fontSize(12)
                      .fontColor('#CCFFFFFF')
                  }
                  .width('100%')
                  .height(86)
                  .padding(14)
                  .alignItems(HorizontalAlign.Start)
                  .justifyContent(FlexAlign.End)
                  .borderRadius(LumiaTokens.RADIUS_CARD)
                  .linearGradient({
                    angle: 135,
                    colors: [[chart.startHex, 0.0], [chart.endHex, 1.0]]
                  })
                  .onClick(() => {
                    HapticsManager.selection();
                    this.store.showTransientBanner(`${chart.title}实时数据将于 Phase 3 接入`);
                  })
                }
              },
              (chart: OfficialChartPreview) => chart.id
            )
          }
          .columnsTemplate('1fr 1fr')
          .columnsGap(12)
          .rowsGap(12)
          .width('calc(100% - 32vp)')
          .margin({ left: 16, right: 16 })
        }
        .width('100%')
        .padding({ bottom: LumiaTokens.BOTTOM_CLEARANCE })
      }
      .width('100%')
    }
    .width('100%')
    .height('100%')
    .scrollBar(BarState.Off)
    .backgroundColor(LumiaTokens.PAGE_BG)
  }
}
