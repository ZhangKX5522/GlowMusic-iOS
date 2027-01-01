import { AVCastPicker, AVCastPickerStyle } from '@kit.AVSessionKit';
import {
  formatTimeMMSS,
  HapticsManager,
  monotonicTimeSec,
  PlaybackProgressAnchor,
  PlayerLayout,
  PlayerStore,
  RepeatMode,
  SimpleLyricPreviewLine
} from 'lumia_core';
import { LumiaTokens } from '../theme/DesignTokens';
import { ArtworkThumbnail } from '../theme/GlassComponents';
import { LumiaSymbols } from '../theme/SymbolMap';

const PODCAST_RATES: number[] = [0.75, 1.0, 1.25, 1.5, 2.0];

/**
 * 全屏沉浸式播放页（Phase 2 底座版，Phase 5 将无缝替换为 120Hz NDK OpenGL ES 3.0 舞台）：
 * - 固定沉浸深色态 + 动态 6 色暗丝绒流光背景；
 * - 单调平滑进度条（PlaybackProgressAnchor，严格同步翻转 elapsed / -remaining）；
 * - 封面态 ⇄ 逐行歌词预览态切换（含点击歌词行立即跳转开播、暂停缩至 0.85× 弹簧）；
 * - 歌曲模式（上一曲/播放/下一曲）与播客模式（-15s / 播放 / +30s + 倍速胶囊）自适应切换；
 * - 集成鸿蒙原生 `AVCastPicker` 音频投播/蓝牙路由切换器。
 */
@ComponentV2
export struct NowPlayingSheet {
  @Param @Require store: PlayerStore;
  @Param topSafeVp: number = 40;
  @Param bottomSafeVp: number = 24;
  @Event onDismiss: () => void = () => {};

  @Local displayPosSec: number = 0;
  @Local isScrubbing: boolean = false;
  @Local scrubPosSec: number = 0;
  private clockTimerId: number = -1;

  aboutToAppear(): void {
    this.displayPosSec = this.store.livePositionSec();
    this.clockTimerId = setInterval(() => {
      if (!this.isScrubbing) {
        this.displayPosSec = this.store.progressAnchor.interpolatedTime(monotonicTimeSec());
      }
    }, 60);
  }

  aboutToDisappear(): void {
    if (this.clockTimerId !== -1) {
      clearInterval(this.clockTimerId);
      this.clockTimerId = -1;
    }
  }

  private effectivePosSec(): number {
    return this.isScrubbing ? this.scrubPosSec : this.displayPosSec;
  }

  private activeLyricIndex(posSec: number): number {
    const lines = this.store.inlineLyrics;
    let active = -1;
    for (let i = 0; i < lines.length; i++) {
      if (posSec >= lines[i].startSec - 0.08) {
        active = i;
      }
    }
    return active;
  }

  private cyclePlaybackRate(): void {
    const cur = this.store.playbackRate;
    let nextIdx = 0;
    for (let i = 0; i < PODCAST_RATES.length; i++) {
      if (Math.abs(PODCAST_RATES[i] - cur) < 0.05) {
        nextIdx = (i + 1) % PODCAST_RATES.length;
        break;
      }
    }
    HapticsManager.selection();
    this.store.setPlaybackRate(PODCAST_RATES[nextIdx]);
  }

  private paletteStops(): [ResourceColor, number][] {
    const colors = this.store.activePalette.colors;
    const c0 = colors.length > 0 ? colors[0] : '#1C1B33';
    const c1 = colors.length > 1 ? colors[1] : '#30234A';
    const c2 = colors.length > 4 ? colors[4] : '#10121B';
    return [[c0, 0.0], [c1, 0.48], [c2, 1.0]];
  }

  @Builder
  castButtonVisual() {
    SymbolGlyph(LumiaSymbols.DESKTOP)
      .fontSize(20)
      .fontColor([LumiaTokens.PLAYER_TEXT_SECONDARY])
  }

  build() {
    Stack() {
      // 动态暗丝绒流体底色
      Column()
        .width('100%')
        .height('100%')
        .linearGradient({
          angle: 155,
          colors: this.paletteStops()
        })

      Column() {
        // 顶栏（下拉把手 + 标题 + 收藏）
        Row() {
          Button({ type: ButtonType.Circle }) {
            SymbolGlyph(LumiaSymbols.CHEVRON_DOWN)
              .fontSize(18)
              .fontColor([LumiaTokens.PLAYER_TEXT_PRIMARY])
          }
          .width(36)
          .height(36)
          .backgroundColor(LumiaTokens.PLAYER_GLASS_BG)
          .onClick(() => {
            HapticsManager.selection();
            this.onDismiss();
          })

          Column({ space: 2 }) {
            Text(
              this.store.currentQualityBadge.length > 0
                ? `${this.store.currentTrack?.backendBadge ?? 'Lumia'} · ${this.store.currentQualityBadge}`
                : (this.store.currentTrack?.backendBadge ?? 'Lumia')
            )
              .fontSize(12)
              .fontWeight(FontWeight.Medium)
              .fontColor(LumiaTokens.PLAYER_TEXT_SECONDARY)
              .maxLines(1)
            if (this.store.playlists.activePlaylist !== undefined) {
              Text(this.store.playlists.activePlaylist.name)
                .fontSize(11)
                .fontColor(LumiaTokens.PLAYER_TEXT_MUTED)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
            }
          }
          .layoutWeight(1)
          .alignItems(HorizontalAlign.Center)

          Button({ type: ButtonType.Circle }) {
            SymbolGlyph(
              this.store.currentTrack !== undefined && this.store.isTrackLiked(this.store.currentTrack)
                ? LumiaSymbols.STAR_FILL
                : LumiaSymbols.STAR
            )
              .fontSize(18)
              .fontColor([
                this.store.currentTrack !== undefined && this.store.isTrackLiked(this.store.currentTrack)
                  ? LumiaTokens.ACCENT_HEX
                  : LumiaTokens.PLAYER_TEXT_PRIMARY
              ])
          }
          .width(36)
          .height(36)
          .backgroundColor(LumiaTokens.PLAYER_GLASS_BG)
          .onClick(() => {
            if (this.store.currentTrack !== undefined) {
              this.store.toggleFavorite(this.store.currentTrack);
            }
          })
        }
        .width('100%')
        .padding({ left: 20, right: 20, top: Math.max(16, this.topSafeVp), bottom: 12 })

        // 主体区：封面态 ⇄ 歌词预览态
        if (this.store.playerLayout === PlayerLayout.COVER) {
          Column() {
            ArtworkThumbnail({
              artworkUrl: this.store.currentTrack?.artworkUrl ?? '',
              sizeVp: 296,
              radiusVp: LumiaTokens.RADIUS_ARTWORK_LG,
              isPodcast: this.store.currentTrack?.isPodcastEpisode ?? false
            })
              .scale({
                x: this.store.isPlaying ? 1.0 : 0.86,
                y: this.store.isPlaying ? 1.0 : 0.86
              })
              .animation({ curve: LumiaTokens.springCoverScale() })
              .shadow({
                radius: this.store.isPlaying ? 36 : 18,
                color: '#55000000',
                offsetX: 0,
                offsetY: 16
              })
          }
          .width('100%')
          .layoutWeight(1)
          .justifyContent(FlexAlign.Center)
          .alignItems(HorizontalAlign.Center)
        } else {
          // 歌词态顶部紧凑抬头 + 同步歌词预览列表（Phase 5 将升级为 NDK 120Hz GPU 舞台）
          Column({ space: 14 }) {
            Row({ space: 12 }) {
              ArtworkThumbnail({
                artworkUrl: this.store.currentTrack?.artworkUrl ?? '',
                sizeVp: 56,
                radiusVp: 10,
                isPodcast: this.store.currentTrack?.isPodcastEpisode ?? false
              })
              Column({ space: 3 }) {
                Text(this.store.currentTrack?.title ?? '未在播放')
                  .fontSize(17)
                  .fontWeight(FontWeight.Bold)
                  .fontColor(LumiaTokens.PLAYER_TEXT_PRIMARY)
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                Text(this.store.currentTrack?.artist ?? '')
                  .fontSize(13)
                  .fontColor(LumiaTokens.PLAYER_TEXT_SECONDARY)
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
              }
              .alignItems(HorizontalAlign.Start)
              .layoutWeight(1)
            }
            .width('100%')
            .padding({ left: 24, right: 24 })

            if (this.store.inlineLyrics.length === 0) {
              Column({ space: 8 }) {
                Text('暂无内嵌逐字歌词')
                  .fontSize(16)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(LumiaTokens.PLAYER_TEXT_SECONDARY)
                Text('多源逐字歌词竞速与 120Hz OpenGL ES 舞台将于 Phase 5 启用')
                  .fontSize(12)
                  .fontColor(LumiaTokens.PLAYER_TEXT_MUTED)
              }
              .width('100%')
              .layoutWeight(1)
              .justifyContent(FlexAlign.Center)
            } else {
              List({ space: 18 }) {
                ForEach(
                  this.store.inlineLyrics,
                  (line: SimpleLyricPreviewLine, idx: number) => {
                    ListItem() {
                      Column({ space: 4 }) {
                        Text(line.text)
                          .fontSize(idx === this.activeLyricIndex(this.effectivePosSec()) ? 25 : 21)
                          .fontWeight(FontWeight.Bold)
                          .fontColor(
                            idx === this.activeLyricIndex(this.effectivePosSec())
                              ? '#FFFFFFFF'
                              : '#66FFFFFF'
                          )
                          .textAlign(line.isRightAligned ? TextAlign.End : TextAlign.Start)
                          .width('100%')
                          .animation({ curve: LumiaTokens.springA() })

                        if (this.store.showTranslation && line.translation.length > 0) {
                          Text(line.translation)
                            .fontSize(14)
                            .fontColor(
                              idx === this.activeLyricIndex(this.effectivePosSec())
                                ? '#CCFFFFFF'
                                : '#48FFFFFF'
                            )
                            .textAlign(line.isRightAligned ? TextAlign.End : TextAlign.Start)
                            .width('100%')
                        }
                      }
                      .width('100%')
                      .padding({ left: 24, right: 24, top: 4, bottom: 4 })
                      .onClick(() => {
                        HapticsManager.tap();
                        this.store.seek(line.startSec);
                        if (!this.store.isPlaying) {
                          this.store.togglePlayPause(true);
                        }
                      })
                    }
                  },
                  (line: SimpleLyricPreviewLine, idx: number) => `${idx}_${line.startSec}`
                )
              }
              .width('100%')
              .layoutWeight(1)
            }
          }
          .width('100%')
          .layoutWeight(1)
        }

        // 封面态歌名与歌手区
        if (this.store.playerLayout === PlayerLayout.COVER) {
          Row() {
            Column({ space: 4 }) {
              Text(this.store.currentTrack?.title ?? '未在播放')
                .fontSize(22)
                .fontWeight(FontWeight.Bold)
                .fontColor(LumiaTokens.PLAYER_TEXT_PRIMARY)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
              Text(this.store.currentTrack?.artist ?? 'Lumia')
                .fontSize(16)
                .fontColor(LumiaTokens.PLAYER_TEXT_SECONDARY)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)

            if (this.store.currentTrack?.isPodcastEpisode === true) {
              Button({ type: ButtonType.Capsule }) {
                Text(`${this.store.playbackRate.toFixed(this.store.playbackRate % 1 === 0 ? 1 : 2)}x`)
                  .fontSize(13)
                  .fontWeight(600)
                  .fontColor('#FFFFFFFF')
                  .fontFeature('"tnum" 1')
                  .padding({ left: 10, right: 10, top: 5, bottom: 5 })
              }
              .backgroundColor(LumiaTokens.PLAYER_GLASS_BG)
              .onClick(() => {
                this.cyclePlaybackRate();
              })
            }
          }
          .width('100%')
          .padding({ left: 26, right: 26, bottom: 14 })
        }

        // 单调平滑进度条与同步翻转时间标签
        Column({ space: 6 }) {
          Slider({
            value: this.effectivePosSec(),
            min: 0,
            max: Math.max(1, this.store.durationSec),
            step: 0.1,
            style: SliderStyle.OutSet
          })
            .blockColor('#FFFFFFFF')
            .trackColor('#36FFFFFF')
            .selectedColor('#FFFFFFFF')
            .trackThickness(4)
            .onChange((val: number, mode: SliderChangeMode) => {
              if (mode === SliderChangeMode.Begin || mode === SliderChangeMode.Moving) {
                this.isScrubbing = true;
                this.scrubPosSec = val;
              } else {
                this.isScrubbing = false;
                this.displayPosSec = val;
                this.store.seek(val);
              }
            })

          Row() {
            Text(
              formatTimeMMSS(
                PlaybackProgressAnchor.displayTimeComponents(
                  this.effectivePosSec(),
                  this.store.durationSec
                ).elapsedSec
              )
            )
              .fontSize(12)
              .fontColor(LumiaTokens.PLAYER_TEXT_SECONDARY)
              .fontFeature('"tnum" 1')

            Blank()

            Text(
              `-${formatTimeMMSS(
                PlaybackProgressAnchor.displayTimeComponents(
                  this.effectivePosSec(),
                  this.store.durationSec
                ).remainingSec
              )}`
            )
              .fontSize(12)
              .fontColor(LumiaTokens.PLAYER_TEXT_SECONDARY)
              .fontFeature('"tnum" 1')
          }
          .width('100%')
          .padding({ left: 4, right: 4 })
        }
        .width('100%')
        .padding({ left: 22, right: 22, bottom: 18 })

        // 播控主按钮行（歌曲 / 播客自适应）
        Row() {
          Button({ type: ButtonType.Circle }) {
            SymbolGlyph(LumiaSymbols.SHUFFLE)
              .fontSize(18)
              .fontColor([this.store.isShuffled ? LumiaTokens.ACCENT_HEX : LumiaTokens.PLAYER_TEXT_SECONDARY])
          }
          .width(42)
          .height(42)
          .backgroundColor(Color.Transparent)
          .onClick(() => {
            this.store.toggleShuffle();
          })

          Blank()

          Button({ type: ButtonType.Circle }) {
            SymbolGlyph(
              this.store.currentTrack?.isPodcastEpisode === true
                ? LumiaSymbols.GOBACKWARD_15
                : LumiaSymbols.BACKWARD_END
            )
              .fontSize(28)
              .fontColor([LumiaTokens.PLAYER_TEXT_PRIMARY])
          }
          .width(56)
          .height(56)
          .backgroundColor(Color.Transparent)
          .onClick(() => {
            if (this.store.currentTrack?.isPodcastEpisode === true) {
              this.store.skipBy(-15);
            } else {
              this.store.playPrevious();
            }
          })

          Blank()

          Button({ type: ButtonType.Circle }) {
            SymbolGlyph(this.store.isPlaying ? LumiaSymbols.PAUSE_FILL : LumiaSymbols.PLAY_FILL)
              .fontSize(32)
              .fontColor(['#111114'])
          }
          .width(68)
          .height(68)
          .backgroundColor('#FFFFFFFF')
          .onClick(() => {
            this.store.togglePlayPause();
          })

          Blank()

          Button({ type: ButtonType.Circle }) {
            SymbolGlyph(
              this.store.currentTrack?.isPodcastEpisode === true
                ? LumiaSymbols.GOFORWARD_30
                : LumiaSymbols.FORWARD_END
            )
              .fontSize(28)
              .fontColor([LumiaTokens.PLAYER_TEXT_PRIMARY])
          }
          .width(56)
          .height(56)
          .backgroundColor(Color.Transparent)
          .onClick(() => {
            if (this.store.currentTrack?.isPodcastEpisode === true) {
              this.store.skipBy(30);
            } else {
              this.store.playNext(true);
            }
          })

          Blank()

          Button({ type: ButtonType.Circle }) {
            SymbolGlyph(LumiaSymbols.forRepeat(this.store.repeatMode))
              .fontSize(18)
              .fontColor([
                this.store.repeatMode !== RepeatMode.OFF
                  ? LumiaTokens.ACCENT_HEX
                  : LumiaTokens.PLAYER_TEXT_SECONDARY
              ])
          }
          .width(42)
          .height(42)
          .backgroundColor(Color.Transparent)
          .onClick(() => {
            this.store.cycleRepeatMode();
          })
        }
        .width('100%')
        .padding({ left: 26, right: 26, bottom: 22 })

        // 底部三键：歌词开关 · 原生 AVCastPicker 音频路由 · 待播队列
        Row() {
          Button({ type: ButtonType.Circle }) {
            SymbolGlyph(LumiaSymbols.QUOTE)
              .fontSize(20)
              .fontColor([
                this.store.playerLayout === PlayerLayout.LYRICS
                  ? '#FFFFFFFF'
                  : LumiaTokens.PLAYER_TEXT_SECONDARY
              ])
          }
          .width(44)
          .height(44)
          .backgroundColor(
            this.store.playerLayout === PlayerLayout.LYRICS
              ? '#36FFFFFF'
              : Color.Transparent
          )
          .onClick(() => {
            HapticsManager.selection();
            this.store.setPlayerLayout(
              this.store.playerLayout === PlayerLayout.COVER
                ? PlayerLayout.LYRICS
                : PlayerLayout.COVER
            );
          })

          Blank()

          AVCastPicker({
            normalColor: '#B8FFFFFF',
            activeColor: LumiaTokens.ACCENT_HEX,
            pickerStyle: AVCastPickerStyle.STYLE_PANEL,
            customPicker: () => {
              this.castButtonVisual();
            }
          })
            .width(44)
            .height(44)

          Blank()

          Button({ type: ButtonType.Circle }) {
            SymbolGlyph(LumiaSymbols.TAB_PLAYLISTS)
              .fontSize(20)
              .fontColor([LumiaTokens.PLAYER_TEXT_SECONDARY])
          }
          .width(44)
          .height(44)
          .backgroundColor(Color.Transparent)
          .onClick(() => {
            HapticsManager.selection();
            this.store.isQueueSheetOpen = true;
          })
        }
        .width('100%')
        .padding({ left: 48, right: 48, bottom: Math.max(20, this.bottomSafeVp + 8) })
      }
      .width('100%')
      .height('100%')
    }
    .width('100%')
    .height('100%')
  }
}
