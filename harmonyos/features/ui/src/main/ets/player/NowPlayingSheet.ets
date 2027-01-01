import { AVCastPicker, AVCastPickerStyle } from '@kit.AVSessionKit';
import {
  formatTimeMMSS,
  getLyricSourceLabel,
  getLyricSourceShortLabel,
  HapticsManager,
  LyricSourcePref,
  monotonicTimeSec,
  PlaybackProgressAnchor,
  PlayerLayout,
  PlayerStore,
  RepeatMode
} from 'lumia_core';
import { NativeLyricStageView } from '../stage/NativeLyricStageView';
import { LumiaTokens } from '../theme/DesignTokens';
import { ArtworkThumbnail } from '../theme/GlassComponents';
import { LumiaSymbols } from '../theme/SymbolMap';
import { ManualGlowEditorSheet } from './ManualGlowEditorSheet';

const PODCAST_RATES: number[] = [0.75, 1.0, 1.25, 1.5, 2.0];
const ALL_LYRIC_PREFS: LyricSourcePref[] = [
  LyricSourcePref.AUTO,
  LyricSourcePref.TTML,
  LyricSourcePref.QQ,
  LyricSourcePref.KUGOU,
  LyricSourcePref.NETEASE,
  LyricSourcePref.SODA,
  LyricSourcePref.LRCLIB
];

/**
 * 全屏沉浸式播放页（Phase 4 完整版）：
 * - 全屏底层挂载 `NativeLyricStageView`（C++20 NDK OpenGL ES 3.0 四层旋转流体背景 + 120Hz displaySync 逐字扫光舞台）；
 * - 封面态 ⇄ 逐字歌词态双形态无缝切换；
 * - 歌词态底部提供玻璃「译」开关、单曲词源切换（TTML/QQ/酷狗/网易云/汽水/LRCLIB）、智能繁简切换与手动长音特效编辑器；
 * - 120Hz 拖动进度条实时预览逐字歌词与同步翻转时间标签；
 * - 集成原生 `AVCastPicker` 音频投播/蓝牙路由切换器。
 */
@ComponentV2
export struct NowPlayingSheet {
  @Param @Require store: PlayerStore;
  @Param topSafeVp: number = 40;
  @Param bottomSafeVp: number = 24;
  @Param windowWidthVp: number = 390;
  @Event onDismiss: () => void = () => {};

  @Local displayPosSec: number = 0;
  @Local isScrubbing: boolean = false;
  @Local scrubPosSec: number = 0;
  @Local isLyricToolsOpen: boolean = false;
  @Local isManualGlowOpen: boolean = false;
  @Local chromeDimmed: boolean = false;
  private clockTimerId: number = -1;
  private idleDimTimerId: number = -1;

  aboutToAppear(): void {
    this.displayPosSec = this.store.livePositionSec();
    this.clockTimerId = setInterval(() => {
      if (!this.isScrubbing) {
        this.displayPosSec = this.store.progressAnchor.interpolatedTime(monotonicTimeSec());
      }
    }, 50);
    this.scheduleChromeAutoDimIfNeeded();
  }

  aboutToDisappear(): void {
    if (this.clockTimerId !== -1) {
      clearInterval(this.clockTimerId);
      this.clockTimerId = -1;
    }
    this.cancelChromeAutoDim();
  }

  private isSplitTabletLayout(): boolean {
    return this.windowWidthVp >= 720;
  }

  private cancelChromeAutoDim(): void {
    if (this.idleDimTimerId !== -1) {
      clearTimeout(this.idleDimTimerId);
      this.idleDimTimerId = -1;
    }
  }

  private scheduleChromeAutoDimIfNeeded(): void {
    this.cancelChromeAutoDim();
    if (this.isSplitTabletLayout() || this.store.playerLayout !== PlayerLayout.LYRICS || !this.store.isPlaying) {
      return;
    }
    this.idleDimTimerId = setTimeout(() => {
      this.idleDimTimerId = -1;
      if (
        !this.isSplitTabletLayout() &&
        this.store.playerLayout === PlayerLayout.LYRICS &&
        this.store.isPlaying &&
        !this.isScrubbing
      ) {
        this.chromeDimmed = true;
      }
    }, 4000);
  }

  private openCurrentTrackArtist(): void {
    const track = this.store.currentTrack;
    if (track === undefined || track.backend === 'local' || track.artist.trim().length === 0) {
      return;
    }
    HapticsManager.selection();
    this.onDismiss();
    void this.store.openArtistProfile(track.backend, '', track.artist);
  }

  private effectivePosSec(): number {
    return this.isScrubbing ? this.scrubPosSec : this.displayPosSec;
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

  private hasTranslationsInCurrentLyrics(): boolean {
    const lines = this.store.parsedLyrics;
    for (let i = 0; i < lines.length; i++) {
      if (lines[i].translation.length > 0) { return true; }
    }
    return false;
  }

  @Builder
  castButtonVisual() {
    SymbolGlyph(LumiaSymbols.DESKTOP)
      .fontSize(20)
      .fontColor([LumiaTokens.PLAYER_TEXT_SECONDARY])
  }

  @Builder
  lyricToolsSheet() {
    Column({ space: 14 }) {
      Row() {
        Text('词源与歌词选项')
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
          this.isLyricToolsOpen = false;
        })
      }
      .width('100%')
      .padding({ left: 20, right: 20, top: 16 })

      if (this.store.lyricStatusText.length > 0) {
        Text(this.store.lyricStatusText)
          .fontSize(13)
          .fontColor(LumiaTokens.TEXT_SECONDARY)
          .width('100%')
          .padding({ left: 20, right: 20 })
      }

      // 单曲词源切换胶囊
      Flex({ wrap: FlexWrap.Wrap }) {
        ForEach(
          ALL_LYRIC_PREFS,
          (pref: LyricSourcePref) => {
            Button({ type: ButtonType.Capsule }) {
              Text(getLyricSourceLabel(pref))
                .fontSize(13)
                .fontColor(
                  this.store.lyricSourcePrefForTrack(this.store.currentTrack) === pref
                    ? '#FFFFFFFF'
                    : LumiaTokens.TEXT_PRIMARY
                )
                .padding({ left: 12, right: 12, top: 7, bottom: 7 })
            }
            .margin({ right: 8, bottom: 8 })
            .backgroundColor(
              this.store.lyricSourcePrefForTrack(this.store.currentTrack) === pref
                ? LumiaTokens.ACCENT
                : LumiaTokens.CARD_BG
            )
            .onClick(() => {
              if (this.store.currentTrack !== undefined) {
                HapticsManager.selection();
                this.store.setTrackLyricSourcePref(this.store.currentTrack, pref);
                this.isLyricToolsOpen = false;
              }
            })
          },
          (pref: LyricSourcePref) => pref
        )
      }
      .width('100%')
      .padding({ left: 20, right: 20 })

      // 快捷操作行：重新匹配 · 繁简切换 · 手动长音特效
      Row({ space: 10 }) {
        Button({ type: ButtonType.Capsule }) {
          Text('重新匹配')
            .fontSize(13)
            .fontWeight(600)
            .fontColor(LumiaTokens.TEXT_PRIMARY)
        }
        .layoutWeight(1)
        .height(40)
        .backgroundColor(LumiaTokens.CARD_BG)
        .onClick(() => {
          if (this.store.currentTrack !== undefined) {
            HapticsManager.tap();
            this.store.loadLyricsForTrack(this.store.currentTrack, true);
            this.isLyricToolsOpen = false;
          }
        })

        if (this.store.chineseScriptToggleAction(this.store.currentTrack) !== undefined) {
          Button({ type: ButtonType.Capsule }) {
            Text(this.store.chineseScriptToggleAction(this.store.currentTrack)?.title ?? '繁简')
              .fontSize(13)
              .fontWeight(600)
              .fontColor(LumiaTokens.TEXT_PRIMARY)
          }
          .layoutWeight(1)
          .height(40)
          .backgroundColor(LumiaTokens.CARD_BG)
          .onClick(() => {
            const track = this.store.currentTrack;
            const act = this.store.chineseScriptToggleAction(track);
            if (track !== undefined && act !== undefined) {
              HapticsManager.selection();
              this.store.setTrackChineseScriptMode(track, act.targetMode);
              this.isLyricToolsOpen = false;
            }
          })
        }

        Button({ type: ButtonType.Capsule }) {
          Text('手动长音')
            .fontSize(13)
            .fontWeight(600)
            .fontColor(LumiaTokens.ACCENT)
        }
        .layoutWeight(1)
        .height(40)
        .backgroundColor(LumiaTokens.CHIP_BG)
        .onClick(() => {
          this.isLyricToolsOpen = false;
          this.isManualGlowOpen = true;
        })
      }
      .width('100%')
      .padding({ left: 20, right: 20, bottom: 24 })
    }
    .width('100%')
    .backgroundColor(LumiaTokens.PAGE_BG)
  }

  @Builder
  manualGlowSheetBuilder() {
    ManualGlowEditorSheet({
      store: this.store,
      onClose: () => {
        this.isManualGlowOpen = false;
      }
    })
  }

  build() {
    Stack() {
      // 全屏原生 120Hz GPU 流体背景 + 逐字扫光舞台（宽屏自动置右栏，手机端全屏沉浸）
      NativeLyricStageView({
        store: this.store,
        isScrubbing: this.isScrubbing,
        scrubPosSec: this.scrubPosSec,
        topInsetVp: this.isSplitTabletLayout()
          ? (Math.max(20, this.topSafeVp) + 28)
          : (Math.max(16, this.topSafeVp) + 74),
        bottomInsetVp: this.isSplitTabletLayout()
          ? (Math.max(24, this.bottomSafeVp) + 64)
          : (this.chromeDimmed ? (Math.max(20, this.bottomSafeVp) + 72) : (Math.max(20, this.bottomSafeVp) + 216)),
        lyricsLeftInsetVp: this.isSplitTabletLayout() ? Math.round(this.windowWidthVp * 0.44) : 0,
        forceShowLyrics: this.isSplitTabletLayout(),
        onSeekToLine: (timeSec: number) => {
          this.store.seek(timeSec);
          if (!this.store.isPlaying) {
            this.store.togglePlayPause(true);
          }
          this.scheduleChromeAutoDimIfNeeded();
        },
        onTapEmptyStage: () => {
          if (!this.isSplitTabletLayout() && this.store.playerLayout === PlayerLayout.LYRICS) {
            this.chromeDimmed = !this.chromeDimmed;
            if (!this.chromeDimmed) {
              this.scheduleChromeAutoDimIfNeeded();
            }
          }
        }
      })

      if (this.isSplitTabletLayout()) {
        // 折叠屏展开 / 平板宽屏双栏沉浸播放页：左侧封面与播控，右侧常驻 120Hz 逐字歌词与翻译工具条
        Row() {
          Column() {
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

              Blank()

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
            .padding({ left: 24, right: 20, top: Math.max(18, this.topSafeVp), bottom: 10 })

            Column() {
              ArtworkThumbnail({
                artworkUrl: this.store.currentTrack?.artworkUrl ?? '',
                sizeVp: Math.min(280, Math.max(200, Math.round(this.windowWidthVp * 0.28))),
                radiusVp: LumiaTokens.RADIUS_ARTWORK_LG,
                isPodcast: this.store.currentTrack?.isPodcastEpisode ?? false
              })
                .scale({
                  x: this.store.isPlaying ? 1.0 : 0.88,
                  y: this.store.isPlaying ? 1.0 : 0.88
                })
                .animation({ curve: LumiaTokens.springCoverScale() })
                .shadow({ radius: 30, color: '#55000000', offsetX: 0, offsetY: 14 })
            }
            .width('100%')
            .layoutWeight(1)
            .justifyContent(FlexAlign.Center)
            .alignItems(HorizontalAlign.Center)

            Column({ space: 4 }) {
              Text(this.store.currentTrack?.title ?? '未在播放')
                .fontSize(20)
                .fontWeight(FontWeight.Bold)
                .fontColor(LumiaTokens.PLAYER_TEXT_PRIMARY)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
              Text(this.store.currentTrack?.artist ?? 'Lumia')
                .fontSize(15)
                .fontColor(LumiaTokens.PLAYER_TEXT_SECONDARY)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .onClick(() => {
                  this.openCurrentTrackArtist();
                })
            }
            .width('100%')
            .alignItems(HorizontalAlign.Start)
            .padding({ left: 24, right: 20, bottom: 12 })

            // 宽屏左栏进度条与主控按钮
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
                    PlaybackProgressAnchor.displayTimeComponents(this.effectivePosSec(), this.store.durationSec).elapsedSec
                  )
                )
                  .fontSize(12)
                  .fontColor(LumiaTokens.PLAYER_TEXT_SECONDARY)
                  .fontFeature('"tnum" 1')
                Blank()
                Text(
                  `-${formatTimeMMSS(
                    PlaybackProgressAnchor.displayTimeComponents(this.effectivePosSec(), this.store.durationSec).remainingSec
                  )}`
                )
                  .fontSize(12)
                  .fontColor(LumiaTokens.PLAYER_TEXT_SECONDARY)
                  .fontFeature('"tnum" 1')
              }
              .width('100%')
            }
            .width('100%')
            .padding({ left: 22, right: 20, bottom: 12 })

            Row() {
              Button({ type: ButtonType.Circle }) {
                SymbolGlyph(LumiaSymbols.SHUFFLE)
                  .fontSize(17)
                  .fontColor([this.store.isShuffled ? LumiaTokens.ACCENT_HEX : LumiaTokens.PLAYER_TEXT_SECONDARY])
              }
              .width(38)
              .height(38)
              .backgroundColor(Color.Transparent)
              .onClick(() => { this.store.toggleShuffle(); })

              Blank()

              Button({ type: ButtonType.Circle }) {
                SymbolGlyph(
                  this.store.currentTrack?.isPodcastEpisode === true ? LumiaSymbols.GOBACKWARD_15 : LumiaSymbols.BACKWARD_END
                )
                  .fontSize(26)
                  .fontColor([LumiaTokens.PLAYER_TEXT_PRIMARY])
              }
              .width(48)
              .height(48)
              .backgroundColor(Color.Transparent)
              .onClick(() => {
                if (this.store.currentTrack?.isPodcastEpisode === true) { this.store.skipBy(-15); }
                else { this.store.playPrevious(); }
              })

              Blank()

              Button({ type: ButtonType.Circle }) {
                SymbolGlyph(this.store.isPlaying ? LumiaSymbols.PAUSE_FILL : LumiaSymbols.PLAY_FILL)
                  .fontSize(30)
                  .fontColor(['#111114'])
              }
              .width(60)
              .height(60)
              .backgroundColor('#FFFFFFFF')
              .onClick(() => { this.store.togglePlayPause(); })

              Blank()

              Button({ type: ButtonType.Circle }) {
                SymbolGlyph(
                  this.store.currentTrack?.isPodcastEpisode === true ? LumiaSymbols.GOFORWARD_30 : LumiaSymbols.FORWARD_END
                )
                  .fontSize(26)
                  .fontColor([LumiaTokens.PLAYER_TEXT_PRIMARY])
              }
              .width(48)
              .height(48)
              .backgroundColor(Color.Transparent)
              .onClick(() => {
                if (this.store.currentTrack?.isPodcastEpisode === true) { this.store.skipBy(30); }
                else { this.store.playNext(true); }
              })

              Blank()

              Button({ type: ButtonType.Circle }) {
                SymbolGlyph(LumiaSymbols.forRepeat(this.store.repeatMode))
                  .fontSize(17)
                  .fontColor([this.store.repeatMode !== RepeatMode.OFF ? LumiaTokens.ACCENT_HEX : LumiaTokens.PLAYER_TEXT_SECONDARY])
              }
              .width(38)
              .height(38)
              .backgroundColor(Color.Transparent)
              .onClick(() => { this.store.cycleRepeatMode(); })
            }
            .width('100%')
            .padding({ left: 22, right: 20, bottom: 14 })

            Row({ space: 16 }) {
              AVCastPicker({
                normalColor: '#B8FFFFFF',
                activeColor: LumiaTokens.ACCENT_HEX,
                pickerStyle: AVCastPickerStyle.STYLE_PANEL,
                customPicker: () => {
                  this.castButtonVisual();
                }
              })
                .width(40)
                .height(40)

              Blank()

              if (this.store.currentTrack?.isPodcastEpisode === true) {
                Button({ type: ButtonType.Capsule }) {
                  Text(`${this.store.playbackRate.toFixed(this.store.playbackRate % 1 === 0 ? 1 : 2)}x`)
                    .fontSize(12)
                    .fontWeight(600)
                    .fontColor('#FFFFFFFF')
                    .padding({ left: 10, right: 10, top: 5, bottom: 5 })
                }
                .backgroundColor(LumiaTokens.PLAYER_GLASS_BG)
                .onClick(() => { this.cyclePlaybackRate(); })
              }

              Button({ type: ButtonType.Circle }) {
                SymbolGlyph(LumiaSymbols.TAB_PLAYLISTS)
                  .fontSize(19)
                  .fontColor([LumiaTokens.PLAYER_TEXT_SECONDARY])
              }
              .width(40)
              .height(40)
              .backgroundColor(Color.Transparent)
              .onClick(() => {
                HapticsManager.selection();
                this.store.isQueueSheetOpen = true;
              })
            }
            .width('100%')
            .padding({ left: 28, right: 24, bottom: Math.max(20, this.bottomSafeVp + 8) })
          }
          .width('44%')
          .height('100%')

          // 右栏底部透明覆盖翻译与词源工具条（中段透明穿透给右侧 120Hz 歌词舞台）
          Column() {
            Blank()
              .layoutWeight(1)
              .hitTestBehavior(HitTestMode.None)

            Row({ space: 8 }) {
              if (this.hasTranslationsInCurrentLyrics()) {
                Button({ type: ButtonType.Capsule }) {
                  Text('译')
                    .fontSize(13)
                    .fontWeight(FontWeight.Bold)
                    .fontColor(this.store.showTranslation ? '#111114' : '#E6FFFFFF')
                    .padding({ left: 12, right: 12, top: 5, bottom: 5 })
                }
                .backgroundColor(this.store.showTranslation ? '#EBFFFFFF' : LumiaTokens.PLAYER_GLASS_BG)
                .onClick(() => {
                  HapticsManager.selection();
                  this.store.showTranslation = !this.store.showTranslation;
                })
              }

              Button({ type: ButtonType.Capsule }) {
                Text(getLyricSourceShortLabel(this.store.lyricSourcePrefForTrack(this.store.currentTrack)))
                  .fontSize(12)
                  .fontWeight(600)
                  .fontColor('#E6FFFFFF')
                  .padding({ left: 12, right: 12, top: 5, bottom: 5 })
              }
              .backgroundColor(LumiaTokens.PLAYER_GLASS_BG)
              .onClick(() => {
                HapticsManager.selection();
                this.isLyricToolsOpen = true;
              })

              Blank()
            }
            .width('100%')
            .padding({ left: 24, right: 24, bottom: Math.max(20, this.bottomSafeVp + 10) })
          }
          .width('56%')
          .height('100%')
          .hitTestBehavior(HitTestMode.Transparent)
        }
        .width('100%')
        .height('100%')
        .hitTestBehavior(HitTestMode.Transparent)
      } else {
      Column() {
        // 顶栏：封面态为常规下拉+信息+收藏；歌词态为紧凑专辑封面+歌名歌手+收藏
        if (this.store.playerLayout === PlayerLayout.LYRICS) {
          Row({ space: 12 }) {
            ArtworkThumbnail({
              artworkUrl: this.store.currentTrack?.artworkUrl ?? '',
              sizeVp: 52,
              radiusVp: 10,
              isPodcast: this.store.currentTrack?.isPodcastEpisode ?? false
            })
              .onClick(() => {
                HapticsManager.selection();
                this.chromeDimmed = false;
                this.store.setPlayerLayout(PlayerLayout.COVER);
              })

            Column({ space: 2 }) {
              Text(this.store.currentTrack?.title ?? '未在播放')
                .fontSize(16)
                .fontWeight(FontWeight.Bold)
                .fontColor(LumiaTokens.PLAYER_TEXT_PRIMARY)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
              Text(
                this.store.lyricSourceLabel.length > 0
                  ? `${this.store.currentTrack?.artist ?? ''} · ${this.store.lyricSourceLabel}`
                  : (this.store.currentTrack?.artist ?? '')
              )
                .fontSize(12)
                .fontColor(LumiaTokens.PLAYER_TEXT_SECONDARY)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .onClick(() => {
                  this.openCurrentTrackArtist();
                })
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)

            Button({ type: ButtonType.Circle }) {
              SymbolGlyph(
                this.store.currentTrack !== undefined && this.store.isTrackLiked(this.store.currentTrack)
                  ? LumiaSymbols.STAR_FILL
                  : LumiaSymbols.STAR
              )
                .fontSize(17)
                .fontColor([
                  this.store.currentTrack !== undefined && this.store.isTrackLiked(this.store.currentTrack)
                    ? LumiaTokens.ACCENT_HEX
                    : LumiaTokens.PLAYER_TEXT_PRIMARY
                ])
            }
            .width(34)
            .height(34)
            .backgroundColor(LumiaTokens.PLAYER_GLASS_BG)
            .onClick(() => {
              if (this.store.currentTrack !== undefined) {
                this.store.toggleFavorite(this.store.currentTrack);
              }
            })

            Button({ type: ButtonType.Circle }) {
              SymbolGlyph(LumiaSymbols.CHEVRON_DOWN)
                .fontSize(17)
                .fontColor([LumiaTokens.PLAYER_TEXT_PRIMARY])
            }
            .width(34)
            .height(34)
            .backgroundColor(LumiaTokens.PLAYER_GLASS_BG)
            .onClick(() => {
              HapticsManager.selection();
              this.onDismiss();
            })
          }
          .width('100%')
          .padding({ left: 20, right: 20, top: Math.max(16, this.topSafeVp), bottom: 8 })
        } else {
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
        }

        // 中部主体：封面态展示呼吸大封面；歌词态透明穿透让底层 120Hz 舞台承接全部触控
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
          Blank()
            .layoutWeight(1)
            .hitTestBehavior(HitTestMode.None)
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
                .onClick(() => {
                  this.openCurrentTrackArtist();
                })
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

        // 歌词态左下翻译 & 词源浮层条
        if (this.store.playerLayout === PlayerLayout.LYRICS && !this.chromeDimmed) {
          Row({ space: 8 }) {
            if (this.hasTranslationsInCurrentLyrics()) {
              Button({ type: ButtonType.Capsule }) {
                Text('译')
                  .fontSize(13)
                  .fontWeight(FontWeight.Bold)
                  .fontColor(this.store.showTranslation ? '#111114' : '#E6FFFFFF')
                  .padding({ left: 12, right: 12, top: 5, bottom: 5 })
              }
              .backgroundColor(this.store.showTranslation ? '#EBFFFFFF' : LumiaTokens.PLAYER_GLASS_BG)
              .onClick(() => {
                HapticsManager.selection();
                this.store.showTranslation = !this.store.showTranslation;
              })
            }

            Button({ type: ButtonType.Capsule }) {
              Text(getLyricSourceShortLabel(this.store.lyricSourcePrefForTrack(this.store.currentTrack)))
                .fontSize(12)
                .fontWeight(600)
                .fontColor('#E6FFFFFF')
                .padding({ left: 12, right: 12, top: 5, bottom: 5 })
            }
            .backgroundColor(LumiaTokens.PLAYER_GLASS_BG)
            .onClick(() => {
              HapticsManager.selection();
              this.isLyricToolsOpen = true;
            })

            Blank()
          }
          .width('100%')
          .padding({ left: 24, right: 24, bottom: 6 })
        }

        // 播控区（歌词沉浸隐藏态仅留底栏三键）
        if (this.store.playerLayout === PlayerLayout.COVER || !this.chromeDimmed) {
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
          .padding({ left: 22, right: 22, bottom: 14 })

          // 播控主按钮行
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
            .width(66)
            .height(66)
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
          .padding({ left: 26, right: 26, bottom: 18 })
        }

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
            this.chromeDimmed = false;
            const nextLayout = this.store.playerLayout === PlayerLayout.COVER
              ? PlayerLayout.LYRICS
              : PlayerLayout.COVER;
            this.store.setPlayerLayout(nextLayout);
            if (nextLayout === PlayerLayout.LYRICS) {
              this.scheduleChromeAutoDimIfNeeded();
            } else {
              this.cancelChromeAutoDim();
            }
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
      .hitTestBehavior(HitTestMode.Transparent)
      }
    }
    .width('100%')
    .height('100%')
    .bindSheet($$this.isLyricToolsOpen, this.lyricToolsSheet(), {
      height: SheetSize.FIT_CONTENT,
      dragBar: true,
      backgroundColor: LumiaTokens.PAGE_BG,
      onDisappear: () => {
        this.isLyricToolsOpen = false;
      }
    })
    .bindSheet($$this.isManualGlowOpen, this.manualGlowSheetBuilder(), {
      height: SheetSize.LARGE,
      dragBar: true,
      backgroundColor: LumiaTokens.PAGE_BG,
      onDisappear: () => {
        this.isManualGlowOpen = false;
      }
    })
  }
}
