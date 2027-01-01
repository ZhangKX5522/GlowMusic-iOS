import {
  DownloadedRecord,
  DownloadTaskState,
  formatBytesCompact,
  getDownloadStateLabel,
  HapticsManager,
  isDownloadStateActiveOrPending,
  PlayerStore,
  TrackItem
} from 'lumia_core';
import { LumiaTokens } from '../theme/DesignTokens';
import {
  ArtworkThumbnail,
  GlassCapsuleActionButton,
  GlassFilterChip,
  ListRowCircleIconButton
} from '../theme/GlassComponents';
import { LumiaSymbols } from '../theme/SymbolMap';

enum DownloadsTab {
  ACTIVE = 'active',
  MUSIC = 'music',
  PODCAST = 'podcast'
}

/**
 * 离线下载管理页（1:1 复刻 iOS `DownloadsManagerView`）：
 * - 顶部占用统计卡与歌曲/播客双色占比条；
 * - 3 个轻量筛选胶囊：`进行中` / `歌曲` / `播客`；
 * - 进行中支持全局「全部暂停 / 继续全部 / 重试失败」、单条实时进度条、暂停/恢复/重试与左滑删除；
 * - 已完成列表支持「播放全部」「存为歌单」、飞行模式零网络本地起播与左滑删除。
 */
@ComponentV2
export struct DownloadsManagerView {
  @Param @Require store: PlayerStore;
  @Param topSafeVp: number = 0;
  @Event onBack: () => void = () => {};

  @Local activeTab: DownloadsTab = DownloadsTab.MUSIC;

  aboutToAppear(): void {
    if (this.store.downloads.activeRecords.length > 0) {
      this.activeTab = DownloadsTab.ACTIVE;
    } else if (
      this.store.downloads.completedMusicRecords.length === 0 &&
      this.store.downloads.completedPodcastRecords.length > 0
    ) {
      this.activeTab = DownloadsTab.PODCAST;
    }
  }

  private activeRecords(): DownloadedRecord[] {
    const _rev = this.store.downloads.revision;
    return _rev >= 0 ? this.store.downloads.activeRecords : [];
  }

  private musicRecords(): DownloadedRecord[] {
    const _rev = this.store.downloads.revision;
    return _rev >= 0 ? this.store.downloads.completedMusicRecords : [];
  }

  private podcastRecords(): DownloadedRecord[] {
    const _rev = this.store.downloads.revision;
    return _rev >= 0 ? this.store.downloads.completedPodcastRecords : [];
  }

  private hasPausedActive(): boolean {
    const list = this.activeRecords();
    for (let i = 0; i < list.length; i++) {
      if (list[i].state === DownloadTaskState.PAUSED) { return true; }
    }
    return false;
  }

  private hasFailedActive(): boolean {
    const list = this.activeRecords();
    for (let i = 0; i < list.length; i++) {
      if (list[i].state === DownloadTaskState.FAILED) { return true; }
    }
    return false;
  }

  private hasRunningActive(): boolean {
    const list = this.activeRecords();
    for (let i = 0; i < list.length; i++) {
      if (isDownloadStateActiveOrPending(list[i].state)) { return true; }
    }
    return false;
  }

  private musicRatio(): number {
    const _rev = this.store.downloads.revision;
    const total = _rev >= 0 ? this.store.downloads.totalDownloadedBytes : 0;
    if (total <= 0) { return 0; }
    return Math.max(0, Math.min(1, this.store.downloads.musicDownloadedBytes / total));
  }

  private podcastRatio(): number {
    const _rev = this.store.downloads.revision;
    const total = _rev >= 0 ? this.store.downloads.totalDownloadedBytes : 0;
    if (total <= 0) { return 0; }
    return Math.max(0, Math.min(1, this.store.downloads.podcastDownloadedBytes / total));
  }

  private activeStatusText(rec: DownloadedRecord): string {
    if (rec.state === DownloadTaskState.DOWNLOADING) {
      const pct = Math.round(rec.progress * 100);
      if (rec.totalBytes > 0) {
        return `${formatBytesCompact(rec.bytesWritten)} / ${formatBytesCompact(rec.totalBytes)} · ${pct}%`;
      }
      return `${pct}%`;
    }
    if (rec.errorMessage !== undefined && rec.errorMessage.length > 0) {
      return rec.errorMessage;
    }
    return getDownloadStateLabel(rec.state);
  }

  private activeTabLabel(): string {
    const n = this.activeRecords().length;
    return n > 0 ? `进行中 ${n}` : '进行中';
  }

  private musicTabLabel(): string {
    const n = this.musicRecords().length;
    return n > 0 ? `歌曲 ${n}` : '歌曲';
  }

  private podcastTabLabel(): string {
    const n = this.podcastRecords().length;
    return n > 0 ? `播客 ${n}` : '播客';
  }

  private playCompletedList(records: DownloadedRecord[], startIndex: number): void {
    if (records.length === 0) { return; }
    const tracks: TrackItem[] = records.map((r: DownloadedRecord): TrackItem => r.track);
    const idx = Math.max(0, Math.min(tracks.length - 1, startIndex));
    this.store.playTrack(tracks[idx], {
      queue: tracks,
      index: idx,
      autoPlay: true
    });
  }

  private saveCompletedAsPlaylist(records: DownloadedRecord[], defaultName: string): void {
    if (records.length === 0) { return; }
    const tracks: TrackItem[] = records.map((r: DownloadedRecord): TrackItem => r.track);
    const created = this.store.playlists.createPlaylist(defaultName, '', undefined, tracks);
    this.store.showTransientBanner(`已创建歌单「${created.name}」`);
  }

  @Builder
  swipeDeleteRecordBuilder(recordId: string) {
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
      void this.store.downloads.remove(recordId);
    })
  }

  @Builder
  activeRow(rec: DownloadedRecord) {
    Row({ space: 12 }) {
      ArtworkThumbnail({
        artworkUrl: rec.track.artworkUrl,
        sizeVp: 48,
        radiusVp: LumiaTokens.RADIUS_ARTWORK_SM,
        isPodcast: rec.isPodcast
      })

      Column({ space: 5 }) {
        Text(rec.track.title)
          .fontSize(LumiaTokens.ROW_TITLE)
          .fontWeight(FontWeight.Medium)
          .fontColor(LumiaTokens.TEXT_PRIMARY)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')

        Progress({
          value: Math.round(rec.progress * 100),
          total: 100,
          type: ProgressType.Linear
        })
          .width('100%')
          .height(4)
          .color(
            rec.state === DownloadTaskState.FAILED || rec.state === DownloadTaskState.RESTRICTED
              ? '#E53935'
              : (rec.state === DownloadTaskState.PAUSED ? LumiaTokens.TEXT_TERTIARY : LumiaTokens.ACCENT)
          )
          .backgroundColor(LumiaTokens.CHIP_BG)

        Text(this.activeStatusText(rec))
          .fontSize(LumiaTokens.CAPTION)
          .fontColor(
            rec.state === DownloadTaskState.FAILED || rec.state === DownloadTaskState.RESTRICTED
              ? '#E53935'
              : LumiaTokens.TEXT_SECONDARY
          )
          .fontFeature('"tnum" 1')
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      if (isDownloadStateActiveOrPending(rec.state)) {
        ListRowCircleIconButton({
          symbol: LumiaSymbols.PAUSE_FILL,
          onTap: () => {
            void this.store.downloads.pause(rec.id);
          }
        })
      } else {
        ListRowCircleIconButton({
          symbol: LumiaSymbols.PLAY_FILL,
          active: true,
          onTap: () => {
            if (rec.state === DownloadTaskState.PAUSED) {
              this.store.downloads.resume(rec.id);
            } else {
              this.store.downloads.retry(rec.id);
            }
          }
        })
      }
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 10, bottom: 10 })
  }

  @Builder
  completedRow(rec: DownloadedRecord, list: DownloadedRecord[], idx: number) {
    Row({ space: 12 }) {
      ArtworkThumbnail({
        artworkUrl: rec.track.artworkUrl,
        sizeVp: 48,
        radiusVp: LumiaTokens.RADIUS_ARTWORK_SM,
        isPodcast: rec.isPodcast
      })

      Column({ space: 3 }) {
        Text(rec.track.title)
          .fontSize(LumiaTokens.ROW_TITLE)
          .fontWeight(
            this.store.currentTrack?.canonicalKey === rec.track.canonicalKey ? 600 : FontWeight.Medium
          )
          .fontColor(
            this.store.currentTrack?.canonicalKey === rec.track.canonicalKey
              ? LumiaTokens.ACCENT
              : LumiaTokens.TEXT_PRIMARY
          )
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })

        Row({ space: 6 }) {
          Text(rec.track.artist.length > 0 ? rec.track.artist : rec.track.backendBadge)
            .fontSize(LumiaTokens.ROW_SUBTITLE)
            .fontColor(LumiaTokens.TEXT_SECONDARY)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)

          if (rec.qualityLabel !== undefined && rec.qualityLabel.length > 0) {
            Text(rec.qualityLabel)
              .fontSize(11)
              .fontColor(LumiaTokens.ACCENT)
              .flexShrink(0)
          }

          if (rec.totalBytes > 0) {
            Text(formatBytesCompact(rec.totalBytes))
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

      ListRowCircleIconButton({
        symbol: this.store.isTrackLiked(rec.track) ? LumiaSymbols.STAR_FILL : LumiaSymbols.STAR,
        active: this.store.isTrackLiked(rec.track),
        onTap: () => {
          this.store.toggleFavorite(rec.track);
        }
      })
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 8, bottom: 8 })
    .onClick(() => {
      HapticsManager.tap();
      this.playCompletedList(list, idx);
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

        Text('下载管理')
          .fontSize(22)
          .fontWeight(FontWeight.Bold)
          .fontColor(LumiaTokens.TEXT_PRIMARY)
          .maxLines(1)
          .layoutWeight(1)

        if (this.store.downloads.completedRecords.length > 0) {
          Button({ type: ButtonType.Capsule }) {
            Text('清理')
              .fontSize(13)
              .fontWeight(FontWeight.Medium)
              .fontColor(LumiaTokens.ACCENT)
              .padding({ left: 12, right: 12, top: 6, bottom: 6 })
          }
          .backgroundColor(LumiaTokens.CHIP_BG)
          .onClick(() => {
            HapticsManager.impact();
            const scope = this.activeTab === DownloadsTab.PODCAST
              ? 'podcast'
              : (this.activeTab === DownloadsTab.MUSIC ? 'music' : 'all');
            const removed = this.store.downloads.clearCompleted(scope);
            if (removed > 0) {
              this.store.showTransientBanner(`已清理 ${removed} 项离线音频`);
            }
          })
        }
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: Math.max(12, this.topSafeVp + 6), bottom: 10 })

      // 空间占用统计卡
      Column({ space: 10 }) {
        Row() {
          Text('离线空间')
            .fontSize(14)
            .fontWeight(600)
            .fontColor(LumiaTokens.TEXT_PRIMARY)
          Blank()
          Text(formatBytesCompact(this.store.downloads.totalDownloadedBytes))
            .fontSize(15)
            .fontWeight(FontWeight.Bold)
            .fontColor(LumiaTokens.ACCENT)
            .fontFeature('"tnum" 1')
        }
        .width('100%')

        Row() {
          if (this.musicRatio() > 0) {
            Column()
              .height(6)
              .width(`${Math.max(4, Math.round(this.musicRatio() * 100))}%`)
              .backgroundColor(LumiaTokens.ACCENT)
          }
          if (this.podcastRatio() > 0) {
            Column()
              .height(6)
              .width(`${Math.max(4, Math.round(this.podcastRatio() * 100))}%`)
              .backgroundColor('#8B5CF6')
          }
        }
        .width('100%')
        .height(6)
        .borderRadius(3)
        .backgroundColor(LumiaTokens.CHIP_BG)
        .clip(true)

        Row({ space: 16 }) {
          Row({ space: 5 }) {
            Row().width(7).height(7).borderRadius(4).backgroundColor(LumiaTokens.ACCENT)
            Text(`歌曲 ${formatBytesCompact(this.store.downloads.musicDownloadedBytes)}`)
              .fontSize(12)
              .fontColor(LumiaTokens.TEXT_SECONDARY)
              .fontFeature('"tnum" 1')
          }

          Row({ space: 5 }) {
            Row().width(7).height(7).borderRadius(4).backgroundColor('#8B5CF6')
            Text(`播客 ${formatBytesCompact(this.store.downloads.podcastDownloadedBytes)}`)
              .fontSize(12)
              .fontColor(LumiaTokens.TEXT_SECONDARY)
              .fontFeature('"tnum" 1')
          }
        }
        .width('100%')
      }
      .width('calc(100% - 32vp)')
      .margin({ left: 16, right: 16, bottom: 12 })
      .padding(14)
      .borderRadius(LumiaTokens.RADIUS_CARD)
      .backgroundColor(LumiaTokens.CARD_BG)

      // 分类胶囊切换栏
      Row({ space: 8 }) {
        GlassFilterChip({
          label: this.activeTabLabel(),
          selected: this.activeTab === DownloadsTab.ACTIVE,
          onTap: () => { this.activeTab = DownloadsTab.ACTIVE; }
        })
        GlassFilterChip({
          label: this.musicTabLabel(),
          selected: this.activeTab === DownloadsTab.MUSIC,
          onTap: () => { this.activeTab = DownloadsTab.MUSIC; }
        })
        GlassFilterChip({
          label: this.podcastTabLabel(),
          selected: this.activeTab === DownloadsTab.PODCAST,
          onTap: () => { this.activeTab = DownloadsTab.PODCAST; }
        })
      }
      .width('100%')
      .padding({ left: 16, right: 16, bottom: 10 })

      // 列表主体
      if (this.activeTab === DownloadsTab.ACTIVE) {
        if (this.activeRecords().length === 0) {
          Column({ space: 10 }) {
            SymbolGlyph(LumiaSymbols.DOWNLOAD_CIRCLE)
              .fontSize(36)
              .fontColor([LumiaTokens.TEXT_TERTIARY])
            Text('当前没有进行中的下载')
              .fontSize(15)
              .fontColor(LumiaTokens.TEXT_SECONDARY)
          }
          .width('100%')
          .layoutWeight(1)
          .justifyContent(FlexAlign.Center)
        } else {
          Row({ space: 8 }) {
            if (this.hasRunningActive()) {
              GlassCapsuleActionButton({
                label: '全部暂停',
                symbol: LumiaSymbols.PAUSE_FILL,
                onTap: () => { void this.store.downloads.pauseAll(); }
              })
            }
            if (this.hasPausedActive()) {
              GlassCapsuleActionButton({
                label: '继续全部',
                symbol: LumiaSymbols.PLAY_FILL,
                primary: true,
                onTap: () => { this.store.downloads.resumeAll(); }
              })
            }
            if (this.hasFailedActive()) {
              GlassCapsuleActionButton({
                label: '重试失败',
                onTap: () => { this.store.downloads.retryAllFailed(); }
              })
            }
          }
          .width('100%')
          .padding({ left: 16, right: 16, bottom: 8 })

          List() {
            ForEach(
              this.activeRecords(),
              (rec: DownloadedRecord) => {
                ListItem() {
                  this.activeRow(rec)
                }
                .swipeAction({
                  end: {
                    builder: () => {
                      this.swipeDeleteRecordBuilder(rec.id);
                    }
                  }
                })
              },
              (rec: DownloadedRecord) => `dl_act_${rec.id}_${rec.state}_${Math.round(rec.progress * 100)}`
            )
          }
          .width('100%')
          .layoutWeight(1)
          .padding({ bottom: LumiaTokens.BOTTOM_CLEARANCE })
          .divider({ strokeWidth: 0.5, color: LumiaTokens.DIVIDER, startMargin: 76, endMargin: 16 })
        }
      } else if (this.activeTab === DownloadsTab.MUSIC) {
        if (this.musicRecords().length === 0) {
          Column({ space: 10 }) {
            SymbolGlyph(LumiaSymbols.MUSIC_FILL)
              .fontSize(36)
              .fontColor([LumiaTokens.TEXT_TERTIARY])
            Text('暂无已下载歌曲')
              .fontSize(15)
              .fontColor(LumiaTokens.TEXT_SECONDARY)
          }
          .width('100%')
          .layoutWeight(1)
          .justifyContent(FlexAlign.Center)
        } else {
          Row({ space: 10 }) {
            GlassCapsuleActionButton({
              label: '播放全部',
              symbol: LumiaSymbols.PLAY_FILL,
              primary: true,
              onTap: () => {
                this.playCompletedList(this.musicRecords(), 0);
              }
            })
            GlassCapsuleActionButton({
              label: '存为歌单',
              symbol: LumiaSymbols.ADD_SONGLIST,
              onTap: () => {
                this.saveCompletedAsPlaylist(this.musicRecords(), '离线歌曲');
              }
            })
          }
          .width('100%')
          .padding({ left: 16, right: 16, bottom: 8 })

          List() {
            ForEach(
              this.musicRecords(),
              (rec: DownloadedRecord, idx: number) => {
                ListItem() {
                  this.completedRow(rec, this.musicRecords(), idx)
                }
                .swipeAction({
                  end: {
                    builder: () => {
                      this.swipeDeleteRecordBuilder(rec.id);
                    }
                  }
                })
              },
              (rec: DownloadedRecord) => `dl_mus_${rec.id}`
            )
          }
          .width('100%')
          .layoutWeight(1)
          .padding({ bottom: LumiaTokens.BOTTOM_CLEARANCE })
          .divider({ strokeWidth: 0.5, color: LumiaTokens.DIVIDER, startMargin: 76, endMargin: 16 })
        }
      } else {
        if (this.podcastRecords().length === 0) {
          Column({ space: 10 }) {
            SymbolGlyph(LumiaSymbols.WAVEFORM)
              .fontSize(36)
              .fontColor([LumiaTokens.TEXT_TERTIARY])
            Text('暂无已下载播客')
              .fontSize(15)
              .fontColor(LumiaTokens.TEXT_SECONDARY)
          }
          .width('100%')
          .layoutWeight(1)
          .justifyContent(FlexAlign.Center)
        } else {
          Row({ space: 10 }) {
            GlassCapsuleActionButton({
              label: '播放全部',
              symbol: LumiaSymbols.PLAY_FILL,
              primary: true,
              onTap: () => {
                this.playCompletedList(this.podcastRecords(), 0);
              }
            })
            GlassCapsuleActionButton({
              label: '存为歌单',
              symbol: LumiaSymbols.ADD_SONGLIST,
              onTap: () => {
                this.saveCompletedAsPlaylist(this.podcastRecords(), '离线播客');
              }
            })
          }
          .width('100%')
          .padding({ left: 16, right: 16, bottom: 8 })

          List() {
            ForEach(
              this.podcastRecords(),
              (rec: DownloadedRecord, idx: number) => {
                ListItem() {
                  this.completedRow(rec, this.podcastRecords(), idx)
                }
                .swipeAction({
                  end: {
                    builder: () => {
                      this.swipeDeleteRecordBuilder(rec.id);
                    }
                  }
                })
              },
              (rec: DownloadedRecord) => `dl_pod_${rec.id}`
            )
          }
          .width('100%')
          .layoutWeight(1)
          .padding({ bottom: LumiaTokens.BOTTOM_CLEARANCE })
          .divider({ strokeWidth: 0.5, color: LumiaTokens.DIVIDER, startMargin: 76, endMargin: 16 })
        }
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(LumiaTokens.PAGE_BG)
  }
}
