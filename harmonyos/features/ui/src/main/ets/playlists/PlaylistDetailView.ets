import {
  ALL_TRACK_SORT_ORDERS,
  formatTimeMMSS,
  getPlaylistKindLabel,
  getTrackSortOrderLabel,
  HapticsManager,
  PlayerStore,
  TrackItem,
  TrackSortOrder,
  UserPlaylist
} from 'lumia_core';
import { LumiaTokens } from '../theme/DesignTokens';
import {
  ArtworkThumbnail,
  GlassCapsuleActionButton,
  UnifiedTrackRow
} from '../theme/GlassComponents';
import { LumiaSymbols } from '../theme/SymbolMap';

/**
 * 播放列表详情页（严格对齐 iOS v4.5.0）：
 * - 头部简洁展示歌单封面、标题、曲目数与断点续播入口（无「离线 xx/xx」标志）；
 * - 曲目行下方不放红色「停在 xx:xx」标签，保持清爽无拥挤；
 * - 支持排序、左滑删除曲目、添加内置曲目与保留独立断点续播/暂停态恢复。
 */
@ComponentV2
export struct PlaylistDetailView {
  @Param @Require store: PlayerStore;
  @Param playlistId: string = '';
  @Param topSafeVp: number = 0;
  @Event onBack: () => void = () => {};

  @Local showSortPicker: boolean = false;

  private currentPlaylist(): UserPlaylist | undefined {
    return this.store.playlists.playlist(this.playlistId);
  }

  private breakpointSummary(pl: UserPlaylist): string {
    const resolved = pl.resolvedSavedTrack();
    if (!pl.playbackState.hasSavedBreakpoint || resolved === undefined) {
      return '';
    }
    const stateLabel = pl.playbackState.wasPlaying ? '上次播放到' : '上次暂停在';
    return `${stateLabel} ${formatTimeMMSS(pl.playbackState.positionSec)} · ${resolved.track.title}`;
  }

  @Builder
  swipeDeleteTrackBuilder(orderedIndex: number) {
    Button({ type: ButtonType.Normal }) {
      Text('移出')
        .fontSize(14)
        .fontColor('#FFFFFFFF')
        .padding({ left: 16, right: 16 })
    }
    .height('100%')
    .backgroundColor('#E53935')
    .onClick(() => {
      HapticsManager.impact();
      this.store.playlists.removeTrackAt(orderedIndex, this.playlistId);
      this.store.syncQueueIfActivePlaylistChanged(this.playlistId);
    })
  }

  build() {
    Column() {
      // 顶部返回与排序栏
      Row({ space: 10 }) {
        Button({ type: ButtonType.Circle }) {
          SymbolGlyph(LumiaSymbols.CHEVRON_LEFT)
            .fontSize(18)
            .fontColor([LumiaTokens.ACCENT])
        }
        .width(36)
        .height(36)
        .backgroundColor(LumiaTokens.CHIP_BG)
        .onClick(() => {
          HapticsManager.selection();
          this.onBack();
        })

        Blank()

        Button({ type: ButtonType.Circle }) {
          SymbolGlyph(LumiaSymbols.PLUS)
            .fontSize(16)
            .fontColor([LumiaTokens.ACCENT])
        }
        .width(34)
        .height(34)
        .backgroundColor(LumiaTokens.CHIP_BG)
        .onClick(() => {
          HapticsManager.tap();
          const added = this.store.playlists.addTracks(
            this.store.builtInDemoTracks,
            this.playlistId
          );
          this.store.syncQueueIfActivePlaylistChanged(this.playlistId);
          this.store.showTransientBanner(
            added > 0 ? `已添加 ${added} 首演示曲` : '内置演示曲已在列表中'
          );
        })

        Button({ type: ButtonType.Capsule }) {
          Row({ space: 4 }) {
            SymbolGlyph(LumiaSymbols.SORT)
              .fontSize(14)
              .fontColor([LumiaTokens.ACCENT])
            Text(getTrackSortOrderLabel(this.currentPlaylist()?.sortOrder ?? TrackSortOrder.MANUAL))
              .fontSize(13)
              .fontWeight(FontWeight.Medium)
              .fontColor(LumiaTokens.TEXT_PRIMARY)
              .maxLines(1)
          }
          .padding({ left: 12, right: 12, top: 7, bottom: 7 })
        }
        .backgroundColor(LumiaTokens.CHIP_BG)
        .onClick(() => {
          HapticsManager.selection();
          this.showSortPicker = !this.showSortPicker;
        })
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: Math.max(12, this.topSafeVp + 6), bottom: 8 })

      if (this.currentPlaylist() === undefined) {
        Column() {
          Text('播放列表不存在')
            .fontSize(15)
            .fontColor(LumiaTokens.TEXT_SECONDARY)
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
      } else {
        // 排序切换栏（折叠展开）
        if (this.showSortPicker) {
          Flex({ wrap: FlexWrap.Wrap }) {
            ForEach(
              ALL_TRACK_SORT_ORDERS,
              (order: TrackSortOrder) => {
                Button({ type: ButtonType.Capsule }) {
                  Text(getTrackSortOrderLabel(order))
                    .fontSize(12)
                    .fontColor(
                      this.currentPlaylist()?.sortOrder === order ? '#FFFFFFFF' : LumiaTokens.TEXT_PRIMARY
                    )
                    .padding({ left: 12, right: 12, top: 6, bottom: 6 })
                }
                .margin({ right: 8, bottom: 8 })
                .backgroundColor(
                  this.currentPlaylist()?.sortOrder === order ? LumiaTokens.ACCENT : LumiaTokens.CHIP_BG
                )
                .onClick(() => {
                  HapticsManager.selection();
                  this.store.playlists.setSortOrder(order, this.playlistId);
                  this.store.syncQueueIfActivePlaylistChanged(this.playlistId);
                  this.showSortPicker = false;
                })
              },
              (order: TrackSortOrder) => order
            )
          }
          .width('100%')
          .padding({ left: 16, right: 16, bottom: 8 })
        }

        List() {
          // 顶部信息卡片
          ListItem() {
            Column({ space: 14 }) {
              Row({ space: 16 }) {
                ArtworkThumbnail({
                  artworkUrl: this.currentPlaylist()!.coverArtworkUrls.length > 0
                    ? this.currentPlaylist()!.coverArtworkUrls[0]
                    : '',
                  sizeVp: 96,
                  radiusVp: LumiaTokens.RADIUS_ARTWORK_MD
                })

                Column({ space: 6 }) {
                  Text(this.currentPlaylist()!.name)
                    .fontSize(22)
                    .fontWeight(FontWeight.Bold)
                    .fontColor(LumiaTokens.TEXT_PRIMARY)
                    .maxLines(2)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })

                  Text(
                    `${getPlaylistKindLabel(this.currentPlaylist()!.kind)} · ${this.currentPlaylist()!.tracks.length} 首 · ${formatTimeMMSS(this.currentPlaylist()!.totalDurationSec)}`
                  )
                    .fontSize(13)
                    .fontColor(LumiaTokens.TEXT_SECONDARY)
                    .fontFeature('"tnum" 1')

                  if (this.breakpointSummary(this.currentPlaylist()!).length > 0) {
                    Text(this.breakpointSummary(this.currentPlaylist()!))
                      .fontSize(12)
                      .fontColor(LumiaTokens.ACCENT)
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                  }
                }
                .alignItems(HorizontalAlign.Start)
                .layoutWeight(1)
              }
              .width('100%')

              // 简洁操作按钮行（最多 3 个短文案胶囊，绝不拥挤换行）
              Row({ space: 10 }) {
                GlassCapsuleActionButton({
                  label: this.currentPlaylist()!.playbackState.hasSavedBreakpoint ? '继续播放' : '播放全部',
                  symbol: LumiaSymbols.PLAY_FILL,
                  primary: true,
                  onTap: () => {
                    if (this.currentPlaylist()!.playbackState.hasSavedBreakpoint) {
                      this.store.restorePlaylist(this.playlistId, true, false);
                    } else {
                      this.store.playPlaylistFromBeginning(this.playlistId, false, false);
                    }
                  }
                })

                if (this.currentPlaylist()!.playbackState.hasSavedBreakpoint) {
                  GlassCapsuleActionButton({
                    label: '恢复断点',
                    symbol: LumiaSymbols.CLOCK_FILL,
                    onTap: () => {
                      // 严格按保存时的播放/暂停态恢复，例如暂停在 15:40 则仍停在 15:40 暂停态
                      this.store.restorePlaylist(this.playlistId, undefined, false);
                    }
                  })
                } else {
                  GlassCapsuleActionButton({
                    label: '随机播放',
                    symbol: LumiaSymbols.SHUFFLE,
                    onTap: () => {
                      this.store.playPlaylistFromBeginning(this.playlistId, true, false);
                    }
                  })
                }

                GlassCapsuleActionButton({
                  label: '下载',
                  symbol: LumiaSymbols.DOWNLOAD_CIRCLE,
                  onTap: () => {
                    const pl = this.currentPlaylist();
                    if (pl !== undefined && pl.orderedTracks.length > 0) {
                      this.store.downloadTracks(pl.orderedTracks, pl.name);
                    } else {
                      this.store.showTransientBanner('列表为空，暂无可下载曲目');
                    }
                  }
                })
              }
              .width('100%')
            }
            .width('100%')
            .padding({ left: 16, right: 16, top: 6, bottom: 16 })
          }

          if (this.currentPlaylist()!.orderedTracks.length === 0) {
            ListItem() {
              Column({ space: 8 }) {
                Text('列表还是空的')
                  .fontSize(15)
                  .fontColor(LumiaTokens.TEXT_SECONDARY)
                Text('点击右上角「+」即可加入演示曲测试独立断点')
                  .fontSize(12)
                  .fontColor(LumiaTokens.TEXT_TERTIARY)
              }
              .width('100%')
              .padding({ top: 44, bottom: 44 })
            }
          } else {
            ForEach(
              this.currentPlaylist()!.orderedTracks,
              (track: TrackItem, idx: number) => {
                ListItem() {
                  UnifiedTrackRow({
                    track,
                    isCurrent:
                      this.store.playlists.activePlaylistId === this.playlistId &&
                      this.store.currentTrack?.canonicalKey === track.canonicalKey,
                    isPlaying: this.store.isPlaying,
                    isFavorite: this.store.library.isFavorite(track),
                    onPlay: () => {
                      this.store.playTrackInPlaylist(this.playlistId, idx, false, false);
                    },
                    onToggleFavorite: () => {
                      this.store.library.toggleFavorite(track);
                    },
                    onMoreMenu: () => {
                      this.store.playTrackInPlaylist(this.playlistId, idx, true, true);
                    }
                  })
                }
                .swipeAction({
                  end: {
                    builder: () => {
                      this.swipeDeleteTrackBuilder(idx);
                    }
                  }
                })
              },
              (track: TrackItem, idx: number) => `${this.playlistId}_${track.canonicalKey}_${idx}`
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
