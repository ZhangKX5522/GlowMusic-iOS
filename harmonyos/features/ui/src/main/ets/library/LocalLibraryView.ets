import {
  ALL_LOCAL_TRACK_SORT_ORDERS,
  formatBytesCompact,
  formatTimeMMSS,
  getLocalTrackSortOrderLabel,
  HapticsManager,
  LocalTrackSortOrder,
  PlayerStore,
  TrackItem,
  UserPlaylistKind
} from 'lumia_core';
import { LumiaTokens } from '../theme/DesignTokens';
import {
  ArtworkThumbnail,
  GlassCapsuleActionButton,
  ListRowCircleIconButton
} from '../theme/GlassComponents';
import { LumiaSymbols } from '../theme/SymbolMap';
import { WiFiTransferSheet } from './WiFiTransferSheet';

/**
 * 本地音乐核心管理页（1:1 复刻 iOS `LocalLibraryView`）：
 * - 支持系统文件/文件夹批量导入与局域网 Wi-Fi 传歌，自动提取标签、内嵌封面与同名外挂歌词；
 * - 支持多维排序、实时检索、多选批量加入歌单/删除、元数据编辑与左滑删除。
 */
@ComponentV2
export struct LocalLibraryView {
  @Param @Require store: PlayerStore;
  @Param topSafeVp: number = 0;
  @Event onBack: () => void = () => {};

  @Local searchText: string = '';
  @Local sortOrder: LocalTrackSortOrder = LocalTrackSortOrder.IMPORTED_NEWEST;
  @Local showSortPicker: boolean = false;
  @Local isMultiSelecting: boolean = false;
  @Local selectedKeys: string[] = [];
  @Local isWiFiSheetOpen: boolean = false;

  @Local editingTrackKey: string = '';
  @Local editTitleDraft: string = '';
  @Local editArtistDraft: string = '';
  @Local editAlbumDraft: string = '';
  @Local isEditSheetOpen: boolean = false;

  private displayedTracks(): TrackItem[] {
    const _rev = this.store.localAudio.revision;
    if (_rev < 0) { return []; }
    return this.store.localAudio.sortedTracks(this.sortOrder, this.searchText);
  }

  private isKeySelected(key: string): boolean {
    return this.selectedKeys.includes(key);
  }

  private toggleKeySelection(key: string): void {
    if (this.isKeySelected(key)) {
      this.selectedKeys = this.selectedKeys.filter((k: string) => k !== key);
    } else {
      this.selectedKeys = [...this.selectedKeys, key];
    }
  }

  private openMetadataEditor(track: TrackItem): void {
    this.editingTrackKey = track.canonicalKey;
    this.editTitleDraft = track.title;
    this.editArtistDraft = track.artist;
    this.editAlbumDraft = track.album;
    this.isEditSheetOpen = true;
  }

  private addTracksToPlaylist(tracks: TrackItem[]): void {
    if (tracks.length === 0) { return; }
    if (this.store.playlists.playlists.length === 0) {
      const created = this.store.playlists.createPlaylist('本地音乐', '', UserPlaylistKind.LOCAL, tracks);
      this.store.showTransientBanner(`已创建歌单「${created.name}」`);
      return;
    }
    const target = this.store.playlists.playlists[0];
    const added = this.store.playlists.addTracks(tracks, target.id);
    this.store.syncQueueIfActivePlaylistChanged(target.id);
    this.store.showTransientBanner(added > 0 ? `已加入「${target.name}」（${added} 首）` : `已在「${target.name}」中`);
  }

  @Builder
  wifiSheetBuilder() {
    WiFiTransferSheet({
      store: this.store,
      onClose: () => {
        this.isWiFiSheetOpen = false;
      }
    })
  }

  @Builder
  editMetaSheetBuilder() {
    Column({ space: 14 }) {
      Row() {
        Text('编辑歌曲信息')
          .fontSize(18)
          .fontWeight(FontWeight.Bold)
          .fontColor(LumiaTokens.TEXT_PRIMARY)
          .layoutWeight(1)

        Button({ type: ButtonType.Capsule }) {
          Text('保存')
            .fontSize(14)
            .fontWeight(600)
            .fontColor('#FFFFFFFF')
            .padding({ left: 14, right: 14, top: 6, bottom: 6 })
        }
        .backgroundColor(LumiaTokens.ACCENT)
        .onClick(() => {
          HapticsManager.success();
          this.store.localAudio.updateMetadata(
            this.editingTrackKey,
            this.editTitleDraft,
            this.editArtistDraft,
            this.editAlbumDraft
          );
          this.isEditSheetOpen = false;
          this.store.showTransientBanner('已更新曲目信息');
        })
      }
      .width('100%')

      Column({ space: 10 }) {
        TextInput({ placeholder: '歌名', text: this.editTitleDraft })
          .height(44)
          .borderRadius(10)
          .backgroundColor(LumiaTokens.CARD_BG)
          .fontColor(LumiaTokens.TEXT_PRIMARY)
          .placeholderColor(LumiaTokens.TEXT_TERTIARY)
          .onChange((v: string) => { this.editTitleDraft = v; })

        TextInput({ placeholder: '艺人', text: this.editArtistDraft })
          .height(44)
          .borderRadius(10)
          .backgroundColor(LumiaTokens.CARD_BG)
          .fontColor(LumiaTokens.TEXT_PRIMARY)
          .placeholderColor(LumiaTokens.TEXT_TERTIARY)
          .onChange((v: string) => { this.editArtistDraft = v; })

        TextInput({ placeholder: '专辑', text: this.editAlbumDraft })
          .height(44)
          .borderRadius(10)
          .backgroundColor(LumiaTokens.CARD_BG)
          .fontColor(LumiaTokens.TEXT_PRIMARY)
          .placeholderColor(LumiaTokens.TEXT_TERTIARY)
          .onChange((v: string) => { this.editAlbumDraft = v; })
      }
      .width('100%')
    }
    .width('100%')
    .padding({ left: 20, right: 20, top: 20, bottom: 28 })
    .backgroundColor(LumiaTokens.PAGE_BG)
  }

  @Builder
  swipeDeleteLocalBuilder(trackKey: string) {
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
      this.store.localAudio.deleteTracks(new Set<string>([trackKey]));
    })
  }

  @Builder
  localTrackRow(track: TrackItem, list: TrackItem[], idx: number) {
    Row({ space: 12 }) {
      if (this.isMultiSelecting) {
        SymbolGlyph(this.isKeySelected(track.canonicalKey) ? LumiaSymbols.CHECKMARK : LumiaSymbols.PLUS_CIRCLE)
          .fontSize(20)
          .fontColor([this.isKeySelected(track.canonicalKey) ? LumiaTokens.ACCENT : LumiaTokens.TEXT_TERTIARY])
          .flexShrink(0)
      }

      ArtworkThumbnail({
        artworkUrl: track.artworkUrl,
        sizeVp: 48,
        radiusVp: LumiaTokens.RADIUS_ARTWORK_SM
      })

      Column({ space: 3 }) {
        Text(track.title)
          .fontSize(LumiaTokens.ROW_TITLE)
          .fontWeight(this.store.currentTrack?.canonicalKey === track.canonicalKey ? 600 : FontWeight.Medium)
          .fontColor(
            this.store.currentTrack?.canonicalKey === track.canonicalKey
              ? LumiaTokens.ACCENT
              : LumiaTokens.TEXT_PRIMARY
          )
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })

        Row({ space: 6 }) {
          Text(track.artist.length > 0 ? track.artist : '本地音频')
            .fontSize(LumiaTokens.ROW_SUBTITLE)
            .fontColor(LumiaTokens.TEXT_SECONDARY)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)

          if (track.downloadedQuality !== undefined && track.downloadedQuality.length > 0) {
            Text(track.downloadedQuality)
              .fontSize(11)
              .fontColor(LumiaTokens.ACCENT)
              .flexShrink(0)
          }

          if (track.fileSizeBytes !== undefined && track.fileSizeBytes > 0) {
            Text(formatBytesCompact(track.fileSizeBytes))
              .fontSize(11)
              .fontColor(LumiaTokens.TEXT_TERTIARY)
              .fontFeature('"tnum" 1')
              .flexShrink(0)
          }

          if (track.durationSec > 0) {
            Text(formatTimeMMSS(track.durationSec))
              .fontSize(11)
              .fontColor(LumiaTokens.TEXT_TERTIARY)
              .fontFeature('"tnum" 1')
              .flexShrink(0)
          }
        }
        .width('100%')
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      if (!this.isMultiSelecting) {
        ListRowCircleIconButton({
          symbol: LumiaSymbols.PENCIL,
          onTap: () => {
            this.openMetadataEditor(track);
          }
        })
      }
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 8, bottom: 8 })
    .onClick(() => {
      if (this.isMultiSelecting) {
        HapticsManager.selection();
        this.toggleKeySelection(track.canonicalKey);
      } else {
        HapticsManager.tap();
        this.store.playTrack(track, {
          queue: list,
          index: idx,
          openFullPlayer: true,
          autoPlay: true
        });
      }
    })
  }

  build() {
    Column() {
      // 顶栏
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

        Text('本地音乐')
          .fontSize(22)
          .fontWeight(FontWeight.Bold)
          .fontColor(LumiaTokens.TEXT_PRIMARY)
          .maxLines(1)
          .layoutWeight(1)

        if (this.store.localAudio.tracks.length > 0) {
          Button({ type: ButtonType.Capsule }) {
            Text(this.isMultiSelecting ? '完成' : '多选')
              .fontSize(13)
              .fontWeight(FontWeight.Medium)
              .fontColor(LumiaTokens.ACCENT)
              .padding({ left: 12, right: 12, top: 6, bottom: 6 })
          }
          .backgroundColor(LumiaTokens.CHIP_BG)
          .onClick(() => {
            HapticsManager.selection();
            this.isMultiSelecting = !this.isMultiSelecting;
            if (!this.isMultiSelecting) {
              this.selectedKeys = [];
            }
          })
        }
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: Math.max(12, this.topSafeVp + 6), bottom: 10 })

      // 概览与导入动作卡
      Column({ space: 12 }) {
        Row() {
          Text(`本机曲库 · ${this.store.localAudio.tracks.length} 首`)
            .fontSize(15)
            .fontWeight(600)
            .fontColor(LumiaTokens.TEXT_PRIMARY)
          Blank()
          Text(formatBytesCompact(this.store.localAudio.totalBytes))
            .fontSize(13)
            .fontColor(LumiaTokens.ACCENT)
            .fontFeature('"tnum" 1')
        }
        .width('100%')

        Row({ space: 8 }) {
          GlassCapsuleActionButton({
            label: this.store.localAudio.isImporting ? '导入中' : '导入文件',
            symbol: LumiaSymbols.FOLDER_FILL,
            primary: true,
            onTap: () => {
              if (!this.store.localAudio.isImporting) {
                void this.store.importAudioFromSystemPicker('documents');
              }
            }
          })

          GlassCapsuleActionButton({
            label: 'Wi-Fi 传歌',
            symbol: LumiaSymbols.WIFI,
            onTap: () => {
              this.isWiFiSheetOpen = true;
            }
          })

          if (this.displayedTracks().length > 0) {
            GlassCapsuleActionButton({
              label: '播放全部',
              symbol: LumiaSymbols.PLAY_FILL,
              onTap: () => {
                const items = this.displayedTracks();
                if (items.length > 0) {
                  this.store.playTrack(items[0], {
                    queue: items,
                    index: 0,
                    openFullPlayer: true,
                    autoPlay: true
                  });
                }
              }
            })
          }
        }
        .width('100%')

        if (this.store.localAudio.isImporting) {
          Row({ space: 8 }) {
            LoadingProgress().width(16).height(16).color(LumiaTokens.ACCENT)
            Text(
              this.store.localAudio.importProgressText.length > 0
                ? this.store.localAudio.importProgressText
                : '正在解析音频与封面…'
            )
              .fontSize(12)
              .fontColor(LumiaTokens.TEXT_SECONDARY)
          }
          .width('100%')
        }
      }
      .width('calc(100% - 32vp)')
      .margin({ left: 16, right: 16, bottom: 10 })
      .padding(14)
      .borderRadius(LumiaTokens.RADIUS_CARD)
      .backgroundColor(LumiaTokens.CARD_BG)

      if (this.store.localAudio.tracks.length === 0) {
        Column({ space: 12 }) {
          SymbolGlyph(LumiaSymbols.FOLDER_FILL)
            .fontSize(40)
            .fontColor([LumiaTokens.TEXT_TERTIARY])
          Text('尚未导入本地音乐')
            .fontSize(16)
            .fontWeight(600)
            .fontColor(LumiaTokens.TEXT_PRIMARY)

          Row({ space: 10 }) {
            GlassCapsuleActionButton({
              label: '导入文件夹',
              symbol: LumiaSymbols.FOLDER_FILL,
              onTap: () => {
                void this.store.importAudioFromSystemPicker('folder');
              }
            })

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
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
      } else {
        // 检索与排序条
        Row({ space: 8 }) {
          Row({ space: 6 }) {
            SymbolGlyph(LumiaSymbols.TAB_SEARCH)
              .fontSize(14)
              .fontColor([LumiaTokens.TEXT_TERTIARY])
            TextInput({ placeholder: '搜索歌名、艺人或专辑', text: this.searchText })
              .height(34)
              .fontSize(13)
              .backgroundColor(Color.Transparent)
              .fontColor(LumiaTokens.TEXT_PRIMARY)
              .placeholderColor(LumiaTokens.TEXT_TERTIARY)
              .layoutWeight(1)
              .onChange((val: string) => {
                this.searchText = val;
              })
            if (this.searchText.length > 0) {
              SymbolGlyph(LumiaSymbols.XMARK_CIRCLE)
                .fontSize(15)
                .fontColor([LumiaTokens.TEXT_TERTIARY])
                .onClick(() => { this.searchText = ''; })
            }
          }
          .layoutWeight(1)
          .height(36)
          .padding({ left: 10, right: 10 })
          .borderRadius(10)
          .backgroundColor(LumiaTokens.CARD_BG)

          Button({ type: ButtonType.Capsule }) {
            Row({ space: 4 }) {
              SymbolGlyph(LumiaSymbols.SORT)
                .fontSize(13)
                .fontColor([LumiaTokens.ACCENT])
              Text(getLocalTrackSortOrderLabel(this.sortOrder))
                .fontSize(12)
                .fontColor(LumiaTokens.TEXT_PRIMARY)
                .maxLines(1)
            }
            .padding({ left: 10, right: 10, top: 7, bottom: 7 })
          }
          .backgroundColor(LumiaTokens.CARD_BG)
          .onClick(() => {
            HapticsManager.selection();
            this.showSortPicker = !this.showSortPicker;
          })
        }
        .width('100%')
        .padding({ left: 16, right: 16, bottom: 8 })

        if (this.showSortPicker) {
          Flex({ wrap: FlexWrap.Wrap }) {
            ForEach(
              ALL_LOCAL_TRACK_SORT_ORDERS,
              (ord: LocalTrackSortOrder) => {
                Button({ type: ButtonType.Capsule }) {
                  Text(getLocalTrackSortOrderLabel(ord))
                    .fontSize(12)
                    .fontColor(this.sortOrder === ord ? '#FFFFFFFF' : LumiaTokens.TEXT_PRIMARY)
                    .padding({ left: 10, right: 10, top: 5, bottom: 5 })
                }
                .margin({ right: 8, bottom: 8 })
                .backgroundColor(this.sortOrder === ord ? LumiaTokens.ACCENT : LumiaTokens.CHIP_BG)
                .onClick(() => {
                  HapticsManager.selection();
                  this.sortOrder = ord;
                  this.showSortPicker = false;
                })
              },
              (ord: LocalTrackSortOrder) => ord
            )
          }
          .width('100%')
          .padding({ left: 16, right: 16, bottom: 4 })
        }

        if (this.isMultiSelecting) {
          Row({ space: 8 }) {
            Button({ type: ButtonType.Capsule }) {
              Text(this.selectedKeys.length === this.displayedTracks().length ? '全不选' : '全选')
                .fontSize(12)
                .fontWeight(600)
                .fontColor(LumiaTokens.ACCENT)
                .padding({ left: 10, right: 10, top: 6, bottom: 6 })
            }
            .backgroundColor(LumiaTokens.CHIP_BG)
            .onClick(() => {
              const all = this.displayedTracks();
              if (this.selectedKeys.length === all.length) {
                this.selectedKeys = [];
              } else {
                this.selectedKeys = all.map((t: TrackItem): string => t.canonicalKey);
              }
            })

            Blank()

            GlassCapsuleActionButton({
              label: `加歌单(${this.selectedKeys.length})`,
              primary: true,
              onTap: () => {
                const chosen = this.displayedTracks().filter((t: TrackItem) => this.isKeySelected(t.canonicalKey));
                this.addTracksToPlaylist(chosen);
                this.isMultiSelecting = false;
                this.selectedKeys = [];
              }
            })

            GlassCapsuleActionButton({
              label: '删除',
              symbol: LumiaSymbols.TRASH,
              onTap: () => {
                if (this.selectedKeys.length > 0) {
                  this.store.localAudio.deleteTracks(new Set<string>(this.selectedKeys));
                  this.selectedKeys = [];
                  this.isMultiSelecting = false;
                }
              }
            })
          }
          .width('100%')
          .padding({ left: 16, right: 16, bottom: 8 })
        }

        List() {
          ForEach(
            this.displayedTracks(),
            (track: TrackItem, idx: number) => {
              ListItem() {
                this.localTrackRow(track, this.displayedTracks(), idx)
              }
              .swipeAction({
                end: {
                  builder: () => {
                    this.swipeDeleteLocalBuilder(track.canonicalKey);
                  }
                }
              })
            },
            (track: TrackItem) => `loc_${track.canonicalKey}_${this.store.localAudio.revision}`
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
    .bindSheet($$this.isWiFiSheetOpen, this.wifiSheetBuilder(), {
      height: SheetSize.LARGE,
      dragBar: true,
      backgroundColor: LumiaTokens.PAGE_BG
    })
    .bindSheet($$this.isEditSheetOpen, this.editMetaSheetBuilder(), {
      height: SheetSize.MEDIUM,
      dragBar: true,
      backgroundColor: LumiaTokens.PAGE_BG
    })
  }
}
