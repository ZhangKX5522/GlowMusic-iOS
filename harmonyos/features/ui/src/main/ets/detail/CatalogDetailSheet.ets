import {
  CatalogCard,
  HapticsManager,
  PlayerStore,
  TrackItem
} from 'lumia_core';
import { LumiaTokens } from '../theme/DesignTokens';
import {
  ArtworkThumbnail,
  GlassCapsuleActionButton,
  UnifiedTrackRow
} from '../theme/GlassComponents';
import { LumiaSymbols } from '../theme/SymbolMap';

/**
 * 统一二级详情弹窗：
 * - 承接在线歌单、官方排行榜、B 站多 P / 合集、网易云播客节目单、艺人 / UP 主主页与专辑详情页。
 */
@ComponentV2
export struct CatalogDetailSheet {
  @Param @Require store: PlayerStore;
  @Event onClose: () => void = () => {};

  private sheetNavTitle(): string {
    if (this.store.activePodcastShow !== undefined) { return '播客节目'; }
    if (this.store.activeArtistProfile !== undefined) {
      return this.store.activeArtistProfile.backend === 'bilibili' ? 'UP 主主页' : '艺人主页';
    }
    if (this.store.activeAlbumProfile !== undefined) { return '专辑详情'; }
    return '曲目详情';
  }

  private currentTracks(): TrackItem[] {
    if (this.store.activePodcastShow !== undefined) {
      return this.store.activePodcastEpisodes;
    }
    if (this.store.activeArtistProfile !== undefined) {
      return this.store.activeArtistProfile.topTracks;
    }
    if (this.store.activeAlbumProfile !== undefined) {
      return this.store.activeAlbumProfile.tracks;
    }
    return this.store.activeCatalogDetail?.tracks ?? [];
  }

  private headerTitle(): string {
    if (this.store.activePodcastShow !== undefined) {
      return this.store.activePodcastShow.name;
    }
    if (this.store.activeArtistProfile !== undefined) {
      return this.store.activeArtistProfile.name;
    }
    if (this.store.activeAlbumProfile !== undefined) {
      return this.store.activeAlbumProfile.title;
    }
    return this.store.activeCatalogDetail?.title ?? '详情';
  }

  private headerSubtitle(): string {
    if (this.store.activePodcastShow !== undefined) {
      const show = this.store.activePodcastShow;
      const sub = show.formattedSubCount;
      return sub.length > 0 ? `${show.hostName} · ${sub}` : show.hostName;
    }
    if (this.store.activeArtistProfile !== undefined) {
      const p = this.store.activeArtistProfile;
      return `热门 ${p.topTracks.length} 首 · ${p.albums.length} 张专辑`;
    }
    if (this.store.activeAlbumProfile !== undefined) {
      const al = this.store.activeAlbumProfile;
      return al.releaseDate.length > 0 ? `${al.artist} · ${al.releaseDate}` : al.artist;
    }
    return this.store.activeCatalogDetail?.subtitle ?? '';
  }

  private headerArtwork(): string {
    if (this.store.activePodcastShow !== undefined) {
      return this.store.activePodcastShow.coverUrl;
    }
    if (this.store.activeArtistProfile !== undefined) {
      return this.store.activeArtistProfile.avatarUrl;
    }
    if (this.store.activeAlbumProfile !== undefined) {
      return this.store.activeAlbumProfile.artworkUrl;
    }
    return this.store.activeCatalogDetail?.artworkUrl ?? '';
  }

  private headerDescription(): string {
    if (this.store.activePodcastShow !== undefined) {
      return this.store.activePodcastShow.description;
    }
    if (this.store.activeArtistProfile !== undefined) {
      return this.store.activeArtistProfile.bio;
    }
    if (this.store.activeAlbumProfile !== undefined) {
      return this.store.activeAlbumProfile.description;
    }
    return this.store.activeCatalogDetail?.description ?? '';
  }

  private isArtistMode(): boolean {
    return this.store.activeArtistProfile !== undefined;
  }

  private addToFirstPlaylist(track: TrackItem): void {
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
    Column() {
      // 顶栏
      Row({ space: 10 }) {
        Text(this.sheetNavTitle())
          .fontSize(18)
          .fontWeight(FontWeight.Bold)
          .fontColor(LumiaTokens.TEXT_PRIMARY)
          .layoutWeight(1)

        Button({ type: ButtonType.Circle }) {
          SymbolGlyph(LumiaSymbols.XMARK)
            .fontSize(16)
            .fontColor([LumiaTokens.TEXT_SECONDARY])
        }
        .width(34)
        .height(34)
        .backgroundColor(LumiaTokens.CHIP_BG)
        .onClick(() => {
          this.onClose();
        })
      }
      .width('100%')
      .padding({ left: 20, right: 20, top: 16, bottom: 10 })

      if (this.store.isLoadingDetail) {
        Column({ space: 12 }) {
          LoadingProgress()
            .width(36)
            .height(36)
            .color(LumiaTokens.ACCENT)
          Text('正在加载…')
            .fontSize(14)
            .fontColor(LumiaTokens.TEXT_SECONDARY)
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
      } else if (
        this.store.detailError !== undefined &&
        this.currentTracks().length === 0 &&
        (this.store.activeArtistProfile?.albums.length ?? 0) === 0
      ) {
        Column({ space: 10 }) {
          Text(this.store.detailError)
            .fontSize(14)
            .fontColor(LumiaTokens.TEXT_SECONDARY)
            .textAlign(TextAlign.Center)
            .padding({ left: 24, right: 24 })
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
      } else {
        List() {
          // 头部卡片
          ListItem() {
            Column({ space: 14 }) {
              Row({ space: 14 }) {
                ArtworkThumbnail({
                  artworkUrl: this.headerArtwork(),
                  sizeVp: 92,
                  radiusVp: this.isArtistMode() ? 46 : LumiaTokens.RADIUS_ARTWORK_MD,
                  isPodcast: this.store.activePodcastShow !== undefined
                })

                Column({ space: 5 }) {
                  Text(this.headerTitle())
                    .fontSize(20)
                    .fontWeight(FontWeight.Bold)
                    .fontColor(LumiaTokens.TEXT_PRIMARY)
                    .maxLines(2)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })

                  if (this.headerSubtitle().length > 0) {
                    Text(this.headerSubtitle())
                      .fontSize(13)
                      .fontColor(
                        this.store.activeAlbumProfile !== undefined ? LumiaTokens.ACCENT : LumiaTokens.TEXT_SECONDARY
                      )
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                      .onClick(() => {
                        if (this.store.activeAlbumProfile !== undefined) {
                          const al = this.store.activeAlbumProfile;
                          HapticsManager.selection();
                          void this.store.openArtistProfile(al.backend, al.artistId ?? '', al.artist);
                        }
                      })
                  }

                  Text(`共 ${this.currentTracks().length} 项`)
                    .fontSize(12)
                    .fontColor(LumiaTokens.TEXT_TERTIARY)
                    .fontFeature('"tnum" 1')
                }
                .alignItems(HorizontalAlign.Start)
                .layoutWeight(1)
              }
              .width('100%')

              if (this.headerDescription().length > 0) {
                Text(this.headerDescription())
                  .fontSize(12)
                  .fontColor(LumiaTokens.TEXT_SECONDARY)
                  .maxLines(3)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .width('100%')
              }

              // 简洁动作行（单排短文案胶囊，横向溢出可滑动，绝不换行截断）
              Scroll() {
                Row({ space: 8 }) {
                  GlassCapsuleActionButton({
                    label: this.isArtistMode() ? '播放热门' : '播放全部',
                    symbol: LumiaSymbols.PLAY_FILL,
                    primary: true,
                    onTap: () => {
                      const list = this.currentTracks();
                      if (list.length > 0) {
                        this.store.playTrack(list[0], {
                          queue: list,
                          index: 0,
                          autoPlay: true
                        });
                      }
                    }
                  })

                  if (this.currentTracks().length > 0) {
                    GlassCapsuleActionButton({
                      label: '下载',
                      symbol: LumiaSymbols.DOWNLOAD_CIRCLE,
                      onTap: () => {
                        this.store.downloadTracks(this.currentTracks(), this.headerTitle());
                      }
                    })
                  }

                  if (this.store.activePodcastShow !== undefined) {
                    GlassCapsuleActionButton({
                      label: this.store.activePodcastShow.isSubscribed ? '已订阅' : '订阅',
                      symbol: this.store.activePodcastShow.isSubscribed
                        ? LumiaSymbols.CHECKMARK
                        : LumiaSymbols.PLUS,
                      onTap: () => {
                        void this.store.togglePodcastSubscription();
                      }
                    })

                    GlassCapsuleActionButton({
                      label: this.store.activePodcastAscending ? '正序' : '倒序',
                      symbol: LumiaSymbols.SORT,
                      onTap: () => {
                        void this.store.togglePodcastSortOrder();
                      }
                    })
                  } else if (this.currentTracks().length > 0) {
                    GlassCapsuleActionButton({
                      label: '存为歌单',
                      symbol: LumiaSymbols.ADD_SONGLIST,
                      onTap: () => {
                        const list = this.currentTracks();
                        if (list.length > 0) {
                          const created = this.store.playlists.createPlaylist(this.headerTitle(), '', undefined, list);
                          this.store.showTransientBanner(`已保存歌单「${created.name}」`);
                        }
                      }
                    })
                  }
                }
              }
              .scrollable(ScrollDirection.Horizontal)
              .scrollBar(BarState.Off)
              .width('100%')
            }
            .width('100%')
            .padding({ left: 16, right: 16, top: 4, bottom: 14 })
          }

          // 艺人 / UP 主主页：专辑 / 合集横向书架
          if (
            this.store.activeArtistProfile !== undefined &&
            this.store.activeArtistProfile.albums.length > 0
          ) {
            ListItem() {
              Column({ space: 8 }) {
                Text(this.store.activeArtistProfile.backend === 'bilibili' ? '合集与作品' : '专辑')
                  .fontSize(16)
                  .fontWeight(FontWeight.Bold)
                  .fontColor(LumiaTokens.TEXT_PRIMARY)
                  .padding({ left: 16, right: 16, top: 2 })

                Scroll() {
                  Row({ space: 12 }) {
                    ForEach(
                      this.store.activeArtistProfile.albums,
                      (al: CatalogCard) => {
                        Column({ space: 5 }) {
                          ArtworkThumbnail({
                            artworkUrl: al.artworkUrl,
                            sizeVp: 112,
                            radiusVp: LumiaTokens.RADIUS_ARTWORK_MD
                          })
                          Text(al.title)
                            .fontSize(13)
                            .fontWeight(600)
                            .fontColor(LumiaTokens.TEXT_PRIMARY)
                            .maxLines(1)
                            .textOverflow({ overflow: TextOverflow.Ellipsis })
                            .width(112)
                          if (al.subtitle.length > 0) {
                            Text(al.subtitle)
                              .fontSize(11)
                              .fontColor(LumiaTokens.TEXT_SECONDARY)
                              .maxLines(1)
                              .textOverflow({ overflow: TextOverflow.Ellipsis })
                              .width(112)
                          }
                        }
                        .alignItems(HorizontalAlign.Start)
                        .onClick(() => {
                          HapticsManager.selection();
                          void this.store.openAlbumProfile(
                            al.backend,
                            al.id,
                            al.title,
                            this.store.activeArtistProfile?.name ?? ''
                          );
                        })
                      },
                      (al: CatalogCard) => `art_al_${al.backend}_${al.id}`
                    )
                  }
                  .padding({ left: 16, right: 16, bottom: 10 })
                }
                .scrollable(ScrollDirection.Horizontal)
                .scrollBar(BarState.Off)
              }
              .width('100%')
            }
          }

          ForEach(
            this.currentTracks(),
            (track: TrackItem, idx: number) => {
              ListItem() {
                UnifiedTrackRow({
                  track,
                  isCurrent: this.store.currentTrack?.canonicalKey === track.canonicalKey,
                  isPlaying: this.store.isPlaying,
                  isFavorite: this.store.isTrackLiked(track),
                  onPlay: () => {
                    HapticsManager.tap();
                    const list = this.currentTracks();
                    this.store.playTrack(track, {
                      queue: list,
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
              }
            },
            (track: TrackItem, idx: number) => `detail_${track.canonicalKey}_${idx}`
          )

          if (this.store.activePodcastShow !== undefined && this.store.activePodcastHasMore) {
            ListItem() {
              Row() {
                Button({ type: ButtonType.Capsule }) {
                  Text(this.store.isLoadingMoreEpisodes ? '加载中…' : '加载更多剧集')
                    .fontSize(13)
                    .fontWeight(600)
                    .fontColor(LumiaTokens.ACCENT)
                    .padding({ left: 18, right: 18, top: 8, bottom: 8 })
                }
                .backgroundColor(LumiaTokens.CHIP_BG)
                .enabled(!this.store.isLoadingMoreEpisodes)
                .onClick(() => {
                  void this.store.loadMorePodcastEpisodes();
                })
              }
              .width('100%')
              .justifyContent(FlexAlign.Center)
              .padding({ top: 14, bottom: 14 })
            }
          }
        }
        .width('100%')
        .layoutWeight(1)
        .padding({ bottom: 24 })
        .divider({ strokeWidth: 0.5, color: LumiaTokens.DIVIDER, startMargin: 76, endMargin: 16 })
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(LumiaTokens.PAGE_BG)
  }
}
