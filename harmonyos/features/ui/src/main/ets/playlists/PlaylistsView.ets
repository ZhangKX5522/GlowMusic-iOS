import {
  ALL_PLAYLIST_KINDS,
  formatTimeMMSS,
  getPlaylistKindLabel,
  HapticsManager,
  PlayerStore,
  UserPlaylist,
  UserPlaylistKind
} from 'lumia_core';
import { LumiaTokens } from '../theme/DesignTokens';
import { ArtworkThumbnail, GlassCapsuleActionButton } from '../theme/GlassComponents';
import { LumiaSymbols } from '../theme/SymbolMap';
import { PlaylistDetailView } from './PlaylistDetailView';

/**
 * 多播放列表页（第二屏）：
 * - 已移除「当前待播队列未归档」提示；
 * - 列表卡片仅点入详情，绝不提供一键「切换并立即播放」按钮；
 * - 新建歌单确认按钮简明为「创建歌单」。
 */
@ComponentV2
export struct PlaylistsView {
  @Param @Require store: PlayerStore;
  @Param topSafeVp: number = 0;

  @Local selectedPlaylistId: string | undefined = undefined;
  @Local showCreateSheet: boolean = false;
  @Local draftName: string = '';
  @Local draftKind: UserPlaylistKind = UserPlaylistKind.MUSIC;
  @Local includeDemoTracks: boolean = true;

  private playlistBreakpointCaption(pl: UserPlaylist): string {
    const resolved = pl.resolvedSavedTrack();
    if (!pl.playbackState.hasSavedBreakpoint || resolved === undefined) {
      return `${getPlaylistKindLabel(pl.kind)} · ${pl.tracks.length} 首`;
    }
    const state = pl.playbackState.wasPlaying ? '播至' : '停在';
    return `${pl.tracks.length} 首 · ${state} ${formatTimeMMSS(pl.playbackState.positionSec)}`;
  }

  @Builder
  swipeDeletePlaylistBuilder(pl: UserPlaylist) {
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
      this.store.playlists.deletePlaylist(pl.id);
    })
  }

  @Builder
  createPlaylistSheetContent() {
    Column({ space: 18 }) {
      Row() {
        Text('新建播放列表')
          .fontSize(20)
          .fontWeight(FontWeight.Bold)
          .fontColor(LumiaTokens.TEXT_PRIMARY)
          .layoutWeight(1)

        Button({ type: ButtonType.Circle }) {
          SymbolGlyph(LumiaSymbols.XMARK)
            .fontSize(15)
            .fontColor([LumiaTokens.TEXT_SECONDARY])
        }
        .width(32)
        .height(32)
        .backgroundColor(LumiaTokens.CHIP_BG)
        .onClick(() => {
          this.showCreateSheet = false;
        })
      }
      .width('100%')

      TextInput({ placeholder: '输入播放列表名称', text: this.draftName })
        .height(46)
        .borderRadius(12)
        .backgroundColor(LumiaTokens.CARD_BG)
        .fontColor(LumiaTokens.TEXT_PRIMARY)
        .placeholderColor(LumiaTokens.TEXT_TERTIARY)
        .onChange((val: string) => {
          this.draftName = val;
        })

      Row({ space: 8 }) {
        ForEach(
          ALL_PLAYLIST_KINDS,
          (kind: UserPlaylistKind) => {
            Button({ type: ButtonType.Capsule }) {
              Text(getPlaylistKindLabel(kind))
                .fontSize(13)
                .fontColor(this.draftKind === kind ? '#FFFFFFFF' : LumiaTokens.TEXT_PRIMARY)
                .padding({ left: 12, right: 12, top: 6, bottom: 6 })
            }
            .backgroundColor(this.draftKind === kind ? LumiaTokens.ACCENT : LumiaTokens.CHIP_BG)
            .onClick(() => {
              HapticsManager.selection();
              this.draftKind = kind;
            })
          },
          (kind: UserPlaylistKind) => kind
        )
      }
      .width('100%')

      Row() {
        Text('预置内置 TTML 验收曲')
          .fontSize(15)
          .fontColor(LumiaTokens.TEXT_PRIMARY)
          .layoutWeight(1)
        Toggle({ type: ToggleType.Switch, isOn: this.includeDemoTracks })
          .selectedColor(LumiaTokens.ACCENT)
          .onChange((isOn: boolean) => {
            this.includeDemoTracks = isOn;
          })
      }
      .width('100%')
      .padding({ left: 14, right: 14, top: 10, bottom: 10 })
      .borderRadius(12)
      .backgroundColor(LumiaTokens.CARD_BG)

      Button({ type: ButtonType.Capsule }) {
        Text('创建歌单')
          .fontSize(16)
          .fontWeight(600)
          .fontColor('#FFFFFFFF')
      }
      .width('100%')
      .height(48)
      .backgroundColor(LumiaTokens.ACCENT)
      .onClick(() => {
        HapticsManager.success();
        const created = this.store.playlists.createPlaylist(
          this.draftName,
          '',
          this.draftKind,
          this.includeDemoTracks ? this.store.builtInDemoTracks : []
        );
        this.draftName = '';
        this.showCreateSheet = false;
        this.selectedPlaylistId = created.id;
      })
    }
    .width('100%')
    .padding({ left: 20, right: 20, top: 20, bottom: 28 })
    .backgroundColor(LumiaTokens.PAGE_BG)
  }

  build() {
    if (this.selectedPlaylistId !== undefined) {
      PlaylistDetailView({
        store: this.store,
        playlistId: this.selectedPlaylistId,
        topSafeVp: this.topSafeVp,
        onBack: () => {
          this.selectedPlaylistId = undefined;
        }
      })
    } else {
      Column() {
        // 顶部大标题 + 新建按钮
        Row() {
          Text('播放列表')
            .fontSize(LumiaTokens.TITLE_LARGE)
            .fontWeight(FontWeight.Bold)
            .fontColor(LumiaTokens.TEXT_PRIMARY)
            .layoutWeight(1)

          Button({ type: ButtonType.Circle }) {
            SymbolGlyph(LumiaSymbols.PLUS)
              .fontSize(20)
              .fontColor([LumiaTokens.ACCENT])
          }
          .width(38)
          .height(38)
          .backgroundColor(LumiaTokens.CHIP_BG)
          .onClick(() => {
            HapticsManager.tap();
            this.showCreateSheet = true;
          })
        }
        .width('100%')
        .padding({ left: 16, right: 16, top: Math.max(14, this.topSafeVp + 8), bottom: 12 })

        if (this.store.playlists.playlists.length === 0) {
          Column({ space: 14 }) {
            SymbolGlyph(LumiaSymbols.TAB_PLAYLISTS)
              .fontSize(42)
              .fontColor([LumiaTokens.TEXT_TERTIARY])
            Text('暂无播放列表')
              .fontSize(17)
              .fontWeight(600)
              .fontColor(LumiaTokens.TEXT_PRIMARY)
            Text('每个播放列表独立记忆曲目与播放断点，互不清空')
              .fontSize(13)
              .fontColor(LumiaTokens.TEXT_SECONDARY)

            GlassCapsuleActionButton({
              label: '创建歌单',
              symbol: LumiaSymbols.PLUS,
              primary: true,
              onTap: () => {
                this.showCreateSheet = true;
              }
            })
          }
          .width('100%')
          .layoutWeight(1)
          .justifyContent(FlexAlign.Center)
        } else {
          List({ space: 10 }) {
            ForEach(
              this.store.playlists.playlists,
              (pl: UserPlaylist) => {
                ListItem() {
                  Row({ space: 14 }) {
                    ArtworkThumbnail({
                      artworkUrl: pl.coverArtworkUrls.length > 0 ? pl.coverArtworkUrls[0] : '',
                      sizeVp: 58,
                      radiusVp: LumiaTokens.RADIUS_ARTWORK_MD
                    })

                    Column({ space: 4 }) {
                      Row({ space: 6 }) {
                        Text(pl.name)
                          .fontSize(16)
                          .fontWeight(600)
                          .fontColor(
                            this.store.playlists.activePlaylistId === pl.id
                              ? LumiaTokens.ACCENT
                              : LumiaTokens.TEXT_PRIMARY
                          )
                          .maxLines(1)
                          .textOverflow({ overflow: TextOverflow.Ellipsis })
                          .layoutWeight(1)
                      }
                      .width('100%')

                      Text(this.playlistBreakpointCaption(pl))
                        .fontSize(13)
                        .fontColor(LumiaTokens.TEXT_SECONDARY)
                        .fontFeature('"tnum" 1')
                        .maxLines(1)
                        .textOverflow({ overflow: TextOverflow.Ellipsis })
                    }
                    .alignItems(HorizontalAlign.Start)
                    .layoutWeight(1)

                    SymbolGlyph(LumiaSymbols.CHEVRON_RIGHT)
                      .fontSize(14)
                      .fontColor([LumiaTokens.TEXT_TERTIARY])
                  }
                  .width('100%')
                  .padding({ left: 14, right: 14, top: 12, bottom: 12 })
                  .borderRadius(LumiaTokens.RADIUS_CARD)
                  .backgroundColor(LumiaTokens.CARD_BG)
                  .onClick(() => {
                    HapticsManager.selection();
                    this.selectedPlaylistId = pl.id;
                  })
                }
                .swipeAction({
                  end: {
                    builder: () => {
                      this.swipeDeletePlaylistBuilder(pl);
                    }
                  }
                })
              },
              (pl: UserPlaylist) => `${pl.id}_${pl.updatedAt}_${pl.playbackState.updatedAt}`
            )
          }
          .width('100%')
          .layoutWeight(1)
          .padding({ left: 16, right: 16, bottom: LumiaTokens.BOTTOM_CLEARANCE })
        }
      }
      .width('100%')
      .height('100%')
      .backgroundColor(LumiaTokens.PAGE_BG)
      .bindSheet($$this.showCreateSheet, this.createPlaylistSheetContent(), {
        detents: [SheetSize.MEDIUM],
        dragBar: true,
        backgroundColor: LumiaTokens.PAGE_BG
      })
    }
  }
}
