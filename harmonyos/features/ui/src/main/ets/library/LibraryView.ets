import {
  CatalogCard,
  formatTimeMMSS,
  getSyncPlatformLabel,
  HapticsManager,
  PlatformLibrarySnapshot,
  PlayerStore,
  SyncPlatform,
  TrackItem
} from 'lumia_core';
import { LumiaTokens } from '../theme/DesignTokens';
import {
  ArtworkThumbnail,
  GlassCapsuleActionButton,
  UnifiedTrackRow
} from '../theme/GlassComponents';
import { LumiaSymbols } from '../theme/SymbolMap';

enum LibrarySubPage {
  ROOT = 'root',
  RECENT = 'recent',
  LOCAL = 'local',
  DOWNLOADS = 'downloads',
  PLATFORM = 'platform'
}

/**
 * 资料库（首屏）：
 * - 右上角仅保留单一线性 `gearshape` 设置按钮；
 * - 顶部精简为 4 行统一品牌红入口（本地音乐 / 下载管理 / 最近播放 / 平台曲库）；
 * - 平台曲库接入真实 `LibraryMirrorStore`（展示「我喜欢」+ 自建歌单 + 收藏歌单）；
 * - 下方 2 列圆角封面网格展示「我的收藏」。
 */
@ComponentV2
export struct LibraryView {
  @Param @Require store: PlayerStore;
  @Param topSafeVp: number = 0;

  @Local subPage: LibrarySubPage = LibrarySubPage.ROOT;
  @Local activePlatform: SyncPlatform = SyncPlatform.NETEASE;

  private platformEntryTitle(): string {
    const platforms = this.store.sourcePolicy.enabledSyncPlatforms;
    return platforms.length === 1 ? getSyncPlatformLabel(platforms[0]) : '平台曲库';
  }

  private platformAccountLabel(platform: SyncPlatform): string {
    if (platform === SyncPlatform.NETEASE) {
      return this.store.neteaseAccount.loggedIn ? this.store.neteaseAccount.message : '未登录';
    }
    if (platform === SyncPlatform.BILIBILI) {
      return this.store.bilibiliAccount.loggedIn ? this.store.bilibiliAccount.message : '未登录';
    }
    if (platform === SyncPlatform.QQ) {
      return this.store.qqAccount.loggedIn ? this.store.qqAccount.message : '未登录';
    }
    return this.store.kugouAccount.loggedIn ? this.store.kugouAccount.message : '未登录';
  }

  private activeMirrorSnapshot(): PlatformLibrarySnapshot | undefined {
    return this.store.mirrorStore.snapshot(this.activePlatform);
  }

  private addTrackToFirstOrNewPlaylist(track: TrackItem): void {
    if (this.store.playlists.playlists.length === 0) {
      const created = this.store.playlists.createPlaylist('我的歌单', '', undefined, [track]);
      this.store.showTransientBanner(`已加入「${created.name}」`);
      return;
    }
    const target = this.store.playlists.playlists[0];
    const added = this.store.playlists.addTracks([track], target.id);
    this.store.showTransientBanner(added > 0 ? `已加入「${target.name}」` : `已在「${target.name}」中`);
  }

  @Builder
  entryRow(symbol: Resource, title: string, trailingText: string, onClick: () => void) {
    Row({ space: 14 }) {
      SymbolGlyph(symbol)
        .fontSize(20)
        .fontColor([LumiaTokens.ACCENT])
        .width(26)

      Text(title)
        .fontSize(17)
        .fontWeight(FontWeight.Medium)
        .fontColor(LumiaTokens.TEXT_PRIMARY)
        .maxLines(1)
        .layoutWeight(1)

      if (trailingText.length > 0) {
        Text(trailingText)
          .fontSize(14)
          .fontColor(LumiaTokens.TEXT_SECONDARY)
          .fontFeature('"tnum" 1')
          .flexShrink(0)
      }

      SymbolGlyph(LumiaSymbols.CHEVRON_RIGHT)
        .fontSize(14)
        .fontColor([LumiaTokens.TEXT_TERTIARY])
        .flexShrink(0)
    }
    .width('100%')
    .height(52)
    .padding({ left: 16, right: 16 })
    .onClick(() => {
      HapticsManager.selection();
      onClick();
    })
  }

  @Builder
  swipeDeleteRecentBuilder(index: number) {
    Button({ type: ButtonType.Normal }) {
      Text('删除')
        .fontSize(14)
        .fontColor('#FFFFFFFF')
        .padding({ left: 16, right: 16 })
    }
    .height('100%')
    .backgroundColor('#E53935')
    .onClick(() => {
      HapticsManager.impact();
      this.store.library.removeRecentAt(index);
    })
  }

  @Builder
  subPageHeader(title: string, trailingLabel: string, onTrailing?: () => void) {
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
        this.subPage = LibrarySubPage.ROOT;
      })

      Text(title)
        .fontSize(22)
        .fontWeight(FontWeight.Bold)
        .fontColor(LumiaTokens.TEXT_PRIMARY)
        .maxLines(1)
        .layoutWeight(1)

      if (trailingLabel.length > 0 && onTrailing !== undefined) {
        Button({ type: ButtonType.Capsule }) {
          Text(trailingLabel)
            .fontSize(13)
            .fontWeight(FontWeight.Medium)
            .fontColor(LumiaTokens.ACCENT)
            .padding({ left: 12, right: 12, top: 6, bottom: 6 })
        }
        .backgroundColor(LumiaTokens.CHIP_BG)
        .onClick(() => {
          onTrailing();
        })
      }
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: Math.max(12, this.topSafeVp + 6), bottom: 12 })
  }

  build() {
    if (this.subPage === LibrarySubPage.RECENT) {
      Column() {
        this.subPageHeader(
          '最近播放',
          this.store.library.recent.length > 0 ? '清空' : '',
          () => {
            HapticsManager.impact();
            this.store.library.clearRecent();
          }
        )

        if (this.store.library.recent.length === 0) {
          Column({ space: 10 }) {
            SymbolGlyph(LumiaSymbols.CLOCK_FILL)
              .fontSize(36)
              .fontColor([LumiaTokens.TEXT_TERTIARY])
            Text('暂无播放记录')
              .fontSize(15)
              .fontColor(LumiaTokens.TEXT_SECONDARY)
          }
          .width('100%')
          .layoutWeight(1)
          .justifyContent(FlexAlign.Center)
        } else {
          List() {
            ForEach(
              this.store.library.recent,
              (item: TrackItem, idx: number) => {
                ListItem() {
                  UnifiedTrackRow({
                    track: item,
                    isCurrent: this.store.currentTrack?.canonicalKey === item.canonicalKey,
                    isPlaying: this.store.isPlaying,
                    isFavorite: this.store.isTrackLiked(item),
                    onPlay: () => {
                      this.store.playTrack(item, {
                        queue: this.store.library.recent,
                        index: idx,
                        autoPlay: true
                      });
                    },
                    onToggleFavorite: () => {
                      this.store.toggleFavorite(item);
                    },
                    onMoreMenu: () => {
                      this.addTrackToFirstOrNewPlaylist(item);
                    }
                  })
                }
                .swipeAction({
                  end: {
                    builder: () => {
                      this.swipeDeleteRecentBuilder(idx);
                    }
                  }
                })
              },
              (item: TrackItem, idx: number) => `recent_${item.canonicalKey}_${idx}`
            )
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
    } else if (this.subPage === LibrarySubPage.LOCAL) {
      Column() {
        this.subPageHeader('本地音乐', '')
        Column({ space: 12 }) {
          SymbolGlyph(LumiaSymbols.FOLDER_FILL)
            .fontSize(42)
            .fontColor([LumiaTokens.ACCENT])
          Text('本地音乐库')
            .fontSize(18)
            .fontWeight(600)
            .fontColor(LumiaTokens.TEXT_PRIMARY)
          Text('支持系统音频导入与局域网 Wi-Fi 传歌（Phase 7 接入）')
            .fontSize(13)
            .fontColor(LumiaTokens.TEXT_SECONDARY)
            .textAlign(TextAlign.Center)
            .padding({ left: 32, right: 32 })

          GlassCapsuleActionButton({
            label: '试听验收曲',
            symbol: LumiaSymbols.PLAY_FILL,
            primary: true,
            onTap: () => {
              const demos = this.store.builtInDemoTracks;
              if (demos.length > 0) {
                this.store.playTrack(demos[0], {
                  queue: demos,
                  index: 0,
                  openFullPlayer: true,
                  autoPlay: true
                });
              }
            }
          })
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
      }
      .width('100%')
      .height('100%')
      .backgroundColor(LumiaTokens.PAGE_BG)
    } else if (this.subPage === LibrarySubPage.DOWNLOADS) {
      Column() {
        this.subPageHeader('下载管理', '')
        Column({ space: 12 }) {
          SymbolGlyph(LumiaSymbols.DOWNLOAD_CIRCLE)
            .fontSize(42)
            .fontColor([LumiaTokens.ACCENT])
          Text('离线下载管理')
            .fontSize(18)
            .fontWeight(600)
            .fontColor(LumiaTokens.TEXT_PRIMARY)
          Text('后台批量流式落盘与实况窗进度将于 Phase 6 接入')
            .fontSize(13)
            .fontColor(LumiaTokens.TEXT_SECONDARY)
            .textAlign(TextAlign.Center)
            .padding({ left: 32, right: 32 })
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
      }
      .width('100%')
      .height('100%')
      .backgroundColor(LumiaTokens.PAGE_BG)
    } else if (this.subPage === LibrarySubPage.PLATFORM) {
      Column() {
        this.subPageHeader(this.platformEntryTitle(), '同步', () => {
          HapticsManager.tap();
          void this.store.mirrorStore.refresh(this.activePlatform, true);
        })

        // 多平台切换胶囊（仅开启扩展音源时展示）
        if (this.store.sourcePolicy.enabledSyncPlatforms.length > 1) {
          Row({ space: 8 }) {
            ForEach(
              this.store.sourcePolicy.enabledSyncPlatforms,
              (platform: SyncPlatform) => {
                Button({ type: ButtonType.Capsule }) {
                  Text(getSyncPlatformLabel(platform))
                    .fontSize(13)
                    .fontColor(this.activePlatform === platform ? '#FFFFFFFF' : LumiaTokens.TEXT_PRIMARY)
                    .padding({ left: 12, right: 12, top: 6, bottom: 6 })
                }
                .backgroundColor(this.activePlatform === platform ? LumiaTokens.ACCENT : LumiaTokens.CHIP_BG)
                .onClick(() => {
                  this.activePlatform = platform;
                })
              },
              (platform: SyncPlatform) => platform
            )
          }
          .width('100%')
          .padding({ left: 16, right: 16, bottom: 10 })
        }

        Scroll() {
          Column({ space: 14 }) {
            // 账号状态顶卡
            Row({ space: 12 }) {
              SymbolGlyph(LumiaSymbols.HEART_FILL)
                .fontSize(26)
                .fontColor([LumiaTokens.ACCENT])
              Column({ space: 3 }) {
                Text(getSyncPlatformLabel(this.activePlatform))
                  .fontSize(17)
                  .fontWeight(FontWeight.Bold)
                  .fontColor(LumiaTokens.TEXT_PRIMARY)
                Text(this.platformAccountLabel(this.activePlatform))
                  .fontSize(13)
                  .fontColor(LumiaTokens.TEXT_SECONDARY)
                  .maxLines(1)
              }
              .alignItems(HorizontalAlign.Start)
              .layoutWeight(1)

              GlassCapsuleActionButton({
                label: '账号',
                onTap: () => {
                  this.store.isSettingsSheetOpen = true;
                }
              })
            }
            .width('calc(100% - 32vp)')
            .margin({ left: 16, right: 16 })
            .padding(16)
            .borderRadius(LumiaTokens.RADIUS_CARD)
            .backgroundColor(LumiaTokens.CARD_BG)

            if (this.activeMirrorSnapshot() !== undefined) {
              // 我喜欢
              if (this.activeMirrorSnapshot()!.likedTracks.length > 0) {
                Column({ space: 8 }) {
                  Row() {
                    Text('我喜欢')
                      .fontSize(18)
                      .fontWeight(FontWeight.Bold)
                      .fontColor(LumiaTokens.TEXT_PRIMARY)
                    Blank()
                    Text(`${this.activeMirrorSnapshot()!.likedTracks.length} 首`)
                      .fontSize(13)
                      .fontColor(LumiaTokens.TEXT_SECONDARY)
                      .fontFeature('"tnum" 1')
                  }
                  .width('100%')
                  .padding({ left: 16, right: 16 })

                  Column() {
                    ForEach(
                      this.activeMirrorSnapshot()!.likedTracks.slice(0, 20),
                      (track: TrackItem, idx: number) => {
                        UnifiedTrackRow({
                          track,
                          isCurrent: this.store.currentTrack?.canonicalKey === track.canonicalKey,
                          isPlaying: this.store.isPlaying,
                          isFavorite: this.store.isTrackLiked(track),
                          onPlay: () => {
                            const full = this.activeMirrorSnapshot()!.likedTracks;
                            this.store.playTrack(track, { queue: full, index: idx, autoPlay: true });
                          },
                          onToggleFavorite: () => {
                            this.store.toggleFavorite(track);
                          },
                          onMoreMenu: () => {
                            this.addTrackToFirstOrNewPlaylist(track);
                          }
                        })
                        if (idx < Math.min(20, this.activeMirrorSnapshot()!.likedTracks.length) - 1) {
                          Divider().color(LumiaTokens.DIVIDER).margin({ left: 76, right: 16 })
                        }
                      },
                      (track: TrackItem) => `ml_${track.canonicalKey}`
                    )
                  }
                  .width('calc(100% - 32vp)')
                  .margin({ left: 16, right: 16 })
                  .borderRadius(LumiaTokens.RADIUS_CARD)
                  .backgroundColor(LumiaTokens.CARD_BG)
                  .clip(true)
                }
              }

              // 自建与收藏歌单
              if (this.activeMirrorSnapshot()!.createdPlaylists.length > 0 || this.activeMirrorSnapshot()!.collectedPlaylists.length > 0) {
                Column({ space: 8 }) {
                  Text('同步歌单')
                    .fontSize(18)
                    .fontWeight(FontWeight.Bold)
                    .fontColor(LumiaTokens.TEXT_PRIMARY)
                    .width('100%')
                    .padding({ left: 16, right: 16 })

                  Column() {
                    ForEach(
                      [...this.activeMirrorSnapshot()!.createdPlaylists, ...this.activeMirrorSnapshot()!.collectedPlaylists],
                      (pl: CatalogCard) => {
                        Row({ space: 12 }) {
                          ArtworkThumbnail({ artworkUrl: pl.artworkUrl, sizeVp: 48, radiusVp: 8 })
                          Column({ space: 3 }) {
                            Text(pl.title)
                              .fontSize(15)
                              .fontWeight(FontWeight.Medium)
                              .fontColor(LumiaTokens.TEXT_PRIMARY)
                              .maxLines(1)
                              .textOverflow({ overflow: TextOverflow.Ellipsis })
                            Text(pl.subtitle)
                              .fontSize(12)
                              .fontColor(LumiaTokens.TEXT_SECONDARY)
                              .maxLines(1)
                          }
                          .alignItems(HorizontalAlign.Start)
                          .layoutWeight(1)

                          SymbolGlyph(LumiaSymbols.CHEVRON_RIGHT)
                            .fontSize(13)
                            .fontColor([LumiaTokens.TEXT_TERTIARY])
                        }
                        .width('100%')
                        .padding({ left: 14, right: 14, top: 10, bottom: 10 })
                        .onClick(() => {
                          void this.store.openCatalogCard(pl);
                        })
                      },
                      (pl: CatalogCard) => `mpl_${pl.backend}_${pl.id}`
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
          }
          .width('100%')
          .padding({ bottom: LumiaTokens.BOTTOM_CLEARANCE })
        }
        .layoutWeight(1)
      }
      .width('100%')
      .height('100%')
      .backgroundColor(LumiaTokens.PAGE_BG)
    } else {
      Scroll() {
        Column({ space: 18 }) {
          Row() {
            Text('资料库')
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

          Column() {
            this.entryRow(LumiaSymbols.FOLDER_FILL, '本地音乐', '', () => {
              this.subPage = LibrarySubPage.LOCAL;
            })
            Divider().color(LumiaTokens.DIVIDER).margin({ left: 56 })
            this.entryRow(LumiaSymbols.DOWNLOAD_CIRCLE, '下载管理', '', () => {
              this.subPage = LibrarySubPage.DOWNLOADS;
            })
            Divider().color(LumiaTokens.DIVIDER).margin({ left: 56 })
            this.entryRow(
              LumiaSymbols.CLOCK_FILL,
              '最近播放',
              this.store.library.recent.length > 0 ? `${this.store.library.recent.length}` : '',
              () => {
                this.subPage = LibrarySubPage.RECENT;
              }
            )
            Divider().color(LumiaTokens.DIVIDER).margin({ left: 56 })
            this.entryRow(
              LumiaSymbols.TAB_LIBRARY,
              this.platformEntryTitle(),
              this.store.neteaseAccount.loggedIn ? this.store.neteaseAccount.nickname : '',
              () => {
                this.activePlatform = this.store.sourcePolicy.enabledSyncPlatforms[0];
                this.subPage = LibrarySubPage.PLATFORM;
              }
            )
          }
          .width('calc(100% - 32vp)')
          .margin({ left: 16, right: 16 })
          .borderRadius(LumiaTokens.RADIUS_CARD)
          .backgroundColor(LumiaTokens.GROUPED_ROW_BG)
          .clip(true)

          // 我的收藏（2 列圆角封面网格）
          Column({ space: 12 }) {
            Row() {
              Text('我的收藏')
                .fontSize(LumiaTokens.TITLE_SECTION)
                .fontWeight(FontWeight.Bold)
                .fontColor(LumiaTokens.TEXT_PRIMARY)
              Blank()
              if (this.store.library.favorites.length > 0) {
                Text(`${this.store.library.favorites.length} 首`)
                  .fontSize(13)
                  .fontColor(LumiaTokens.TEXT_SECONDARY)
                  .fontFeature('"tnum" 1')
              }
            }
            .width('100%')
            .padding({ left: 16, right: 16 })

            if (this.store.library.favorites.length === 0) {
              Column({ space: 12 }) {
                Text('还没有收藏歌曲')
                  .fontSize(15)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(LumiaTokens.TEXT_SECONDARY)

                GlassCapsuleActionButton({
                  label: '收藏内置验收曲',
                  symbol: LumiaSymbols.STAR_FILL,
                  primary: true,
                  onTap: () => {
                    const demos = this.store.builtInDemoTracks;
                    for (let i = 0; i < demos.length; i++) {
                      this.store.library.setLocalFavorite(true, demos[i]);
                    }
                    this.store.showTransientBanner('已收藏内置 TTML 验收曲');
                  }
                })
              }
              .width('calc(100% - 32vp)')
              .margin({ left: 16, right: 16 })
              .padding({ top: 28, bottom: 28 })
              .borderRadius(LumiaTokens.RADIUS_CARD)
              .backgroundColor(LumiaTokens.CARD_BG)
            } else {
              Grid() {
                ForEach(
                  this.store.library.favorites,
                  (item: TrackItem, idx: number) => {
                    GridItem() {
                      Column({ space: 6 }) {
                        ArtworkThumbnail({
                          artworkUrl: item.artworkUrl,
                          sizeVp: 156,
                          radiusVp: LumiaTokens.RADIUS_ARTWORK_MD,
                          isPodcast: item.isPodcastEpisode
                        })

                        Text(item.title)
                          .fontSize(14)
                          .fontWeight(FontWeight.Medium)
                          .fontColor(
                            this.store.currentTrack?.canonicalKey === item.canonicalKey
                              ? LumiaTokens.ACCENT
                              : LumiaTokens.TEXT_PRIMARY
                          )
                          .maxLines(1)
                          .textOverflow({ overflow: TextOverflow.Ellipsis })
                          .width('100%')

                        Row() {
                          Text(item.artist.length > 0 ? item.artist : item.backendBadge)
                            .fontSize(12)
                            .fontColor(LumiaTokens.TEXT_SECONDARY)
                            .maxLines(1)
                            .textOverflow({ overflow: TextOverflow.Ellipsis })
                            .layoutWeight(1)
                          if (item.durationSec > 0) {
                            Text(formatTimeMMSS(item.durationSec))
                              .fontSize(11)
                              .fontColor(LumiaTokens.TEXT_TERTIARY)
                              .fontFeature('"tnum" 1')
                          }
                        }
                        .width('100%')
                      }
                      .alignItems(HorizontalAlign.Start)
                      .onClick(() => {
                        HapticsManager.tap();
                        this.store.playTrack(item, {
                          queue: this.store.library.favorites,
                          index: idx,
                          autoPlay: true
                        });
                      })
                    }
                  },
                  (item: TrackItem) => item.canonicalKey
                )
              }
              .columnsTemplate('1fr 1fr')
              .columnsGap(14)
              .rowsGap(16)
              .width('calc(100% - 32vp)')
              .margin({ left: 16, right: 16 })
            }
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
}
