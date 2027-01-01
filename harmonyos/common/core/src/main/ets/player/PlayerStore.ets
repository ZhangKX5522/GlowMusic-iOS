import { common } from '@kit.AbilityKit';
import { fileIo } from '@kit.CoreFileKit';
import { AudioEngine, AudioPlaybackState } from '../audio/AudioEngine';
import { AVSessionCoordinator } from '../audio/AVSessionCoordinator';
import { BackgroundRunningCoordinator } from '../audio/BackgroundRunningCoordinator';
import { HapticFeedbackMode, HapticsManager } from '../audio/HapticsManager';
import { monotonicTimeSec, PlaybackProgressAnchor } from '../audio/PlaybackProgressAnchor';
import { DownloadSettings } from '../models/DownloadModels';
import { BuiltInDemoTracks, EngineConfig } from '../models/EngineConfigModel';
import { AudioSourcePolicy, AudioSourcePolicyData } from '../models/SourcePolicy';
import {
  AlbumPalette,
  AppTab,
  BilibiliQuality,
  ChineseScriptMode,
  getNextRepeatMode,
  KugouQuality,
  LyricSourcePref,
  NetEaseQuality,
  PlayerLayout,
  QQQuality,
  RepeatMode,
  SearchSourceFilter,
  StageRendererBackend,
  StageRenderProfile,
  TrackItem
} from '../models/TrackModels';
import { AssetCredentialStore } from '../storage/AssetCredentialStore';
import {
  AtomicJsonFileWriter,
  FileSystemJsonStorageAdapter,
  JsonStorageAdapter
} from '../storage/AtomicJsonFileWriter';
import { LibraryStore } from '../storage/LibraryStore';
import {
  CacheDirectoryUsage,
  MediaCacheConfig,
  MediaCacheLimitOption
} from '../storage/MediaCacheConfig';
import { PlaylistStore } from '../storage/PlaylistStore';

export interface PlayTrackOptions {
  queue?: TrackItem[];
  index?: number;
  openFullPlayer?: boolean;
  playlistId?: string;
  initialPositionSec?: number;
  autoPlay?: boolean;
  playbackRate?: number;
}

interface SettingsSnapshotData {
  sourcePolicy?: AudioSourcePolicyData;
  neteaseQuality?: string;
  qqQuality?: string;
  kugouQuality?: string;
  bilibiliQuality?: string;
  lyricSourcePref?: string;
  stageRendererBackend?: string;
  stageRenderProfile?: string;
  hapticMode?: string;
  searchHistory?: string[];
  desktopLyricEnabled?: boolean;
  bridgeHost?: string;
}

/**
 * 解析内嵌 TTML/LRC 的简易预览行（Phase 2 过渡预览，Phase 5 将替换为 120Hz NDK OpenGL ES 舞台）
 */
export interface SimpleLyricPreviewLine {
  startSec: number;
  endSec: number;
  text: string;
  translation: string;
  isRightAligned: boolean;
}

function parseTimestampSec(raw: string): number {
  const cleaned = raw.trim();
  const parts = cleaned.split(':');
  if (parts.length === 2) {
    const m = parseFloat(parts[0]);
    const s = parseFloat(parts[1]);
    return (Number.isFinite(m) ? m * 60 : 0) + (Number.isFinite(s) ? s : 0);
  }
  if (parts.length === 3) {
    const h = parseFloat(parts[0]);
    const m = parseFloat(parts[1]);
    const s = parseFloat(parts[2]);
    return (Number.isFinite(h) ? h * 3600 : 0) + (Number.isFinite(m) ? m * 60 : 0) + (Number.isFinite(s) ? s : 0);
  }
  const single = parseFloat(cleaned);
  return Number.isFinite(single) ? single : 0;
}

export function extractInlineLyricPreview(track: TrackItem | undefined): SimpleLyricPreviewLine[] {
  if (track === undefined || track.inlineLyricContent === undefined || track.inlineLyricContent.length === 0) {
    return [];
  }
  const translations = new Map<number, string>();
  if (track.inlineTranslationLrc !== undefined) {
    const transLines = track.inlineTranslationLrc.split('\n');
    for (let i = 0; i < transLines.length; i++) {
      const m = transLines[i].match(/^\[(\d+:\d+(?:\.\d+)?)\](.*)$/);
      if (m) {
        const keySec = Math.round(parseTimestampSec(m[1]) * 10);
        translations.set(keySec, m[2].trim());
      }
    }
  }

  const lines: SimpleLyricPreviewLine[] = [];
  const raw = track.inlineLyricContent;
  const pRegex = /<p\s+([^>]*)>([\s\S]*?)<\/p>/gi;
  let match: RegExpExecArray | null = pRegex.exec(raw);
  while (match !== null) {
    const attrs = match[1];
    const body = match[2];
    const beginMatch = attrs.match(/begin="([^"]+)"/i);
    const endMatch = attrs.match(/end="([^"]+)"/i);
    const agentMatch = attrs.match(/ttm:agent="([^"]+)"/i);
    const startSec = beginMatch ? parseTimestampSec(beginMatch[1]) : 0;
    const endSec = endMatch ? parseTimestampSec(endMatch[1]) : startSec + 3.0;
    const plainText = body.replace(/<[^>]+>/g, '').replace(/\s+/g, ' ').trim();
    if (plainText.length > 0) {
      const transKey = Math.round(startSec * 10);
      lines.push({
        startSec,
        endSec,
        text: plainText,
        translation: translations.get(transKey) ?? '',
        isRightAligned: agentMatch !== null && agentMatch[1] === 'v2'
      });
    }
    match = pRegex.exec(raw);
  }
  return lines;
}

/**
 * Lumia HarmonyOS 核心全局协调器（对标 iOS `PlayerStore` + `PlayerPlaybackCoordinator` + `PlayerPlaylistCoordinator`）：
 * 统一管理播放引擎、单调平滑时钟、队列、多播放列表独立断点、系统播控、后台保活、资料库与设置。
 */
@ObservedV2
export class PlayerStore {
  readonly storageDir: string;
  readonly library: LibraryStore;
  readonly playlists: PlaylistStore;
  readonly audio: AudioEngine;
  readonly avSession: AVSessionCoordinator;
  readonly bgRunning: BackgroundRunningCoordinator;
  readonly credentials: AssetCredentialStore;
  readonly cacheConfig: MediaCacheConfig;

  @Trace selectedTab: AppTab = AppTab.LIBRARY;
  @Trace isPlayerExpanded: boolean = false;
  @Trace playerLayout: PlayerLayout = PlayerLayout.COVER;
  @Trace isQueueSheetOpen: boolean = false;
  @Trace isSettingsSheetOpen: boolean = false;

  @Trace currentTrack: TrackItem | undefined = undefined;
  @Trace queue: TrackItem[] = [];
  @Trace queueIndex: number = 0;
  @Trace isPlaying: boolean = false;
  @Trace isClockAdvancing: boolean = false;
  @Trace playbackStatus: AudioPlaybackState = AudioPlaybackState.IDLE;
  @Trace currentTimeSec: number = 0;
  @Trace durationSec: number = 0;
  @Trace playbackRate: number = 1.0;
  @Trace isShuffled: boolean = false;
  @Trace repeatMode: RepeatMode = RepeatMode.OFF;
  @Trace progressAnchor: PlaybackProgressAnchor = PlaybackProgressAnchor.zero();
  @Trace activePalette: AlbumPalette = AlbumPalette.defaultVelvet();
  @Trace inlineLyrics: SimpleLyricPreviewLine[] = [];
  @Trace showTranslation: boolean = true;
  @Trace chineseScriptMode: ChineseScriptMode = ChineseScriptMode.ORIGINAL;

  @Trace sourcePolicy: AudioSourcePolicy = AudioSourcePolicy.createDefault();
  @Trace neteaseQuality: NetEaseQuality = NetEaseQuality.EXHIGH;
  @Trace qqQuality: QQQuality = QQQuality.MP3_320;
  @Trace kugouQuality: KugouQuality = KugouQuality.MP3_320;
  @Trace bilibiliQuality: BilibiliQuality = BilibiliQuality.HIGH_192K;
  @Trace downloadSettings: DownloadSettings = DownloadSettings.createDefault();
  @Trace lyricSourcePref: LyricSourcePref = LyricSourcePref.AUTO;
  @Trace stageRendererBackend: StageRendererBackend = StageRendererBackend.NATIVE_GLES;
  @Trace stageRenderProfile: StageRenderProfile = StageRenderProfile.BALANCED;
  @Trace engineConfig: EngineConfig = EngineConfig.createDefault();
  @Trace hapticMode: HapticFeedbackMode = HapticFeedbackMode.MEDIUM;
  @Trace cacheLimitOption: MediaCacheLimitOption = MediaCacheLimitOption.MB_512;
  @Trace cacheUsage: CacheDirectoryUsage = {
    artworkBytes: 0,
    artworkFiles: 0,
    lyricBytes: 0,
    lyricFiles: 0
  };
  @Trace desktopLyricEnabled: boolean = false;
  @Trace bridgeHost: string = '';

  @Trace searchHistory: string[] = [];
  @Trace transientBanner: string | undefined = undefined;
  @Trace isAppForeground: boolean = true;

  private readonly settingsWriter: AtomicJsonFileWriter;
  private keepScreenOnHandler?: (keepOn: boolean) => void;
  private lastScreenKeepOn: boolean = false;
  private lastPlaylistProgressPersistAt: number = 0;
  private bannerTimerId: number = -1;
  private demoTracksCache: TrackItem[] = BuiltInDemoTracks.all();

  constructor(
    storageDir: string,
    context?: common.UIAbilityContext,
    storageAdapter: JsonStorageAdapter = new FileSystemJsonStorageAdapter()
  ) {
    this.storageDir = storageDir;
    this.library = new LibraryStore(storageDir, storageAdapter);
    this.playlists = new PlaylistStore(storageDir, storageAdapter);
    this.audio = new AudioEngine();
    this.avSession = new AVSessionCoordinator();
    this.bgRunning = new BackgroundRunningCoordinator();
    this.credentials = new AssetCredentialStore();
    this.cacheConfig = new MediaCacheConfig(storageDir, context);
    this.cacheLimitOption = this.cacheConfig.limitOption;

    this.settingsWriter = new AtomicJsonFileWriter(
      `${storageDir}/settings-state.json`,
      `${storageDir}/settings-state.backup.json`,
      storageAdapter
    );
    this.loadSettings();
    this.bindAudioEngineCallbacks();
    this.refreshCacheUsage();

    if (context !== undefined) {
      this.attachAbilityContext(context);
    }

    // 首次冷启动如果尚无活动播放曲目，先预载第一首内置验收曲为暂停态，便于用户立即体验播控与断点
    this.restoreInitialSessionIfNeeded();
  }

  get builtInDemoTracks(): TrackItem[] {
    return this.demoTracksCache;
  }

  attachAbilityContext(context: common.UIAbilityContext): void {
    this.bgRunning.attachContext(context);
    void this.avSession.initialize(context, {
      onPlay: () => {
        this.togglePlayPause(true);
      },
      onPause: () => {
        this.togglePlayPause(false);
      },
      onPlayNext: () => {
        this.playNext();
      },
      onPlayPrevious: () => {
        this.playPrevious();
      },
      onSeek: (posSec: number) => {
        this.seek(posSec);
      },
      onSetSpeed: (speed: number) => {
        this.setPlaybackRate(speed);
      },
      onSetLoopMode: (repeat: RepeatMode, shuffled: boolean) => {
        this.repeatMode = repeat;
        this.isShuffled = shuffled;
        this.snapshotActivePlaylistState(true);
        this.syncAVSessionState();
      },
      onToggleFavorite: () => {
        if (this.currentTrack !== undefined) {
          this.library.toggleFavorite(this.currentTrack);
          this.syncAVSessionState();
        }
      }
    });
  }

  setKeepScreenOnHandler(handler: (keepOn: boolean) => void): void {
    this.keepScreenOnHandler = handler;
    this.updateKeepScreenOnState();
  }

  onAppForegroundChanged(isForeground: boolean): void {
    this.isAppForeground = isForeground;
    if (!isForeground) {
      this.snapshotActivePlaylistState(true);
      this.playlists.flushPendingWrites();
      this.library.flushPendingWrites();
    }
    this.updateKeepScreenOnState();
  }

  setPlayerExpanded(expanded: boolean): void {
    this.isPlayerExpanded = expanded;
    this.updateKeepScreenOnState();
  }

  setPlayerLayout(layout: PlayerLayout): void {
    this.playerLayout = layout;
    this.updateKeepScreenOnState();
  }

  showTransientBanner(message: string, durationMs: number = 2400): void {
    this.transientBanner = message;
    if (this.bannerTimerId !== -1) {
      clearTimeout(this.bannerTimerId);
    }
    this.bannerTimerId = setTimeout(() => {
      this.bannerTimerId = -1;
      this.transientBanner = undefined;
    }, durationMs);
  }

  // MARK: - Playback Core

  playTrack(track: TrackItem, options?: PlayTrackOptions): void {
    const newPlaylistId = options?.playlistId;
    const isSwitchingPlaylist =
      this.playlists.activePlaylistId !== undefined && this.playlists.activePlaylistId !== newPlaylistId;
    if (isSwitchingPlaylist) {
      this.snapshotActivePlaylistState(true);
    }

    const nextQueue = options?.queue && options.queue.length > 0 ? options.queue.slice() : [track];
    let nextIndex = options?.index ?? 0;
    if (nextIndex < 0 || nextIndex >= nextQueue.length) {
      nextIndex = 0;
    }

    const initialPos = Math.max(0, options?.initialPositionSec ?? 0);
    const autoPlay = options?.autoPlay ?? true;
    const rate = options?.playbackRate ?? this.playbackRate;

    this.queue = nextQueue;
    this.queueIndex = nextIndex;
    this.currentTrack = track.clone();
    this.durationSec = Math.max(1, track.durationSec > 0 ? track.durationSec : 36.0);
    this.currentTimeSec = Math.min(this.durationSec, initialPos);
    this.playbackRate = Math.max(0.5, Math.min(2.5, rate));
    this.isPlaying = autoPlay;
    this.inlineLyrics = extractInlineLyricPreview(track);
    this.activePalette = this.resolvePaletteForTrack(track);

    this.playlists.setActivePlaylistId(newPlaylistId, true);
    if (autoPlay) {
      this.library.recordRecent(track);
    }
    if (options?.openFullPlayer === true) {
      this.isPlayerExpanded = true;
    }

    this.reconcileProgressAnchor(this.currentTimeSec, this.durationSec, false, true);
    this.snapshotActivePlaylistState(true, autoPlay, this.currentTimeSec);
    this.updateKeepScreenOnState();
    void this.avSession.updateMetadata(track, this.durationSec, track.inlineLyricContent);

    // 播放源优先级：Priority 0 本地文件 -> Priority 1 演示曲时钟 -> Priority 2 在线流 URL
    const localPath = this.resolveLocalAudioPath(track);
    if (localPath !== undefined) {
      void this.audio.loadLocalFile(localPath, this.durationSec, initialPos, autoPlay, this.playbackRate);
    } else if (track.backend === 'local' && track.previewUrl === undefined) {
      void this.audio.loadDemoClock(this.durationSec, initialPos, autoPlay, this.playbackRate);
    } else if (track.previewUrl !== undefined && track.previewUrl.length > 0) {
      const headers = this.buildStreamHeaders(track);
      void this.audio.loadStreamUrl({
        url: track.previewUrl,
        headers,
        expectedDurationSec: this.durationSec,
        initialPositionSec: initialPos,
        autoPlay,
        playbackRate: this.playbackRate
      });
    } else {
      // Phase 3 接入在线直链解析前，无本地文件且无 previewUrl 的曲目优雅降级为演示时钟并提示
      void this.audio.loadDemoClock(this.durationSec, initialPos, autoPlay, this.playbackRate);
      if (track.backend !== 'local') {
        this.showTransientBanner('当前为 Milestone 1 播放底座，在线直链解析将于 Phase 3 接入');
      }
    }

    if (autoPlay) {
      void this.bgRunning.ensureAudioPlaybackRunning();
    } else {
      this.bgRunning.scheduleReleaseAfterIdle();
    }
    this.syncAVSessionState();
  }

  togglePlayPause(explicitPlaying?: boolean): void {
    if (this.currentTrack === undefined) {
      if (this.demoTracksCache.length > 0) {
        this.playTrack(this.demoTracksCache[0], {
          queue: this.demoTracksCache,
          index: 0,
          autoPlay: true
        });
      }
      return;
    }

    const desired = explicitPlaying !== undefined ? explicitPlaying : !this.isPlaying;
    HapticsManager.tap();
    if (desired) {
      this.isPlaying = true;
      this.audio.play();
      void this.bgRunning.ensureAudioPlaybackRunning();
    } else {
      this.isPlaying = false;
      this.audio.pause();
      this.bgRunning.scheduleReleaseAfterIdle();
    }
    this.snapshotActivePlaylistState(true, desired);
    this.updateKeepScreenOnState();
    this.syncAVSessionState();
  }

  seek(positionSec: number): void {
    if (this.currentTrack === undefined) {
      return;
    }
    const clamped = Math.max(0, Math.min(Math.max(1, this.durationSec), positionSec));
    this.currentTimeSec = clamped;
    this.audio.seek(clamped);
    this.reconcileProgressAnchor(clamped, this.durationSec, this.audio.isClockAdvancing, true);
    this.snapshotActivePlaylistState(true, this.isPlaying, clamped);
    this.syncAVSessionState();
  }

  skipBy(deltaSec: number): void {
    const base = this.livePositionSec();
    this.seek(base + deltaSec);
  }

  playNext(userInitiated: boolean = true): void {
    if (this.queue.length === 0) {
      return;
    }
    if (!userInitiated && this.repeatMode === RepeatMode.ONE && this.currentTrack !== undefined) {
      this.seek(0);
      this.togglePlayPause(true);
      return;
    }
    let nextIdx = this.queueIndex + 1;
    if (this.isShuffled && this.queue.length > 1) {
      let pick = Math.floor(Math.random() * this.queue.length);
      if (pick === this.queueIndex) {
        pick = (pick + 1) % this.queue.length;
      }
      nextIdx = pick;
    } else if (nextIdx >= this.queue.length) {
      if (this.repeatMode === RepeatMode.ALL || userInitiated) {
        nextIdx = 0;
      } else {
        this.togglePlayPause(false);
        return;
      }
    }
    HapticsManager.selection();
    this.playTrack(this.queue[nextIdx], {
      queue: this.queue,
      index: nextIdx,
      playlistId: this.playlists.activePlaylistId,
      initialPositionSec: 0,
      autoPlay: true,
      playbackRate: this.playbackRate
    });
  }

  playPrevious(): void {
    if (this.queue.length === 0) {
      return;
    }
    if (this.livePositionSec() > 3.5) {
      this.seek(0);
      return;
    }
    const prevIdx = this.queueIndex > 0 ? this.queueIndex - 1 : this.queue.length - 1;
    HapticsManager.selection();
    this.playTrack(this.queue[prevIdx], {
      queue: this.queue,
      index: prevIdx,
      playlistId: this.playlists.activePlaylistId,
      initialPositionSec: 0,
      autoPlay: true,
      playbackRate: this.playbackRate
    });
  }

  toggleShuffle(): void {
    HapticsManager.selection();
    this.isShuffled = !this.isShuffled;
    this.snapshotActivePlaylistState(true);
    this.syncAVSessionState();
  }

  cycleRepeatMode(): void {
    HapticsManager.selection();
    this.repeatMode = getNextRepeatMode(this.repeatMode);
    this.snapshotActivePlaylistState(true);
    this.syncAVSessionState();
  }

  setPlaybackRate(rate: number): void {
    const clamped = Math.max(0.5, Math.min(2.5, Number.isFinite(rate) ? rate : 1.0));
    this.playbackRate = clamped;
    this.audio.setPlaybackRate(clamped);
    this.reconcileProgressAnchor(this.livePositionSec(), this.durationSec, this.audio.isClockAdvancing, true);
    this.snapshotActivePlaylistState(true);
    this.syncAVSessionState();
  }

  // MARK: - Queue Editing (Swipe Delete + Clear All)

  removeFromQueueAt(index: number): void {
    if (index < 0 || index >= this.queue.length) {
      return;
    }
    const next = this.queue.slice();
    next.splice(index, 1);
    if (next.length === 0) {
      this.clearQueue();
      return;
    }
    if (index < this.queueIndex) {
      this.queue = next;
      this.queueIndex -= 1;
    } else if (index === this.queueIndex) {
      const clampedIdx = Math.min(index, next.length - 1);
      this.playTrack(next[clampedIdx], {
        queue: next,
        index: clampedIdx,
        playlistId: this.playlists.activePlaylistId,
        autoPlay: this.isPlaying
      });
    } else {
      this.queue = next;
    }
  }

  clearQueue(): void {
    void this.audio.stop();
    this.queue = [];
    this.queueIndex = 0;
    this.currentTrack = undefined;
    this.isPlaying = false;
    this.isClockAdvancing = false;
    this.currentTimeSec = 0;
    this.durationSec = 0;
    this.inlineLyrics = [];
    this.playlists.setActivePlaylistId(undefined, true);
    this.reconcileProgressAnchor(0, 1, false, true);
    this.bgRunning.scheduleReleaseAfterIdle(2000);
    this.updateKeepScreenOnState();
    this.syncAVSessionState();
  }

  // MARK: - Multi-Playlist Independent Breakpoint Coordination

  snapshotActivePlaylistState(
    immediate: boolean,
    explicitPlaying?: boolean,
    explicitPosition?: number
  ): void {
    const activeId = this.playlists.activePlaylistId;
    if (activeId === undefined) {
      return;
    }
    const rawPos = explicitPosition !== undefined ? explicitPosition : this.livePositionSec();
    const clampedPos = Math.max(0, this.durationSec > 0 ? Math.min(this.durationSec, rawPos) : rawPos);
    this.playlists.savePlaybackSnapshot(
      activeId,
      this.currentTrack?.canonicalKey,
      this.queueIndex,
      clampedPos,
      explicitPlaying !== undefined ? explicitPlaying : this.isPlaying,
      this.isShuffled,
      this.repeatMode,
      this.playbackRate,
      immediate
    );
    if (immediate) {
      this.lastPlaylistProgressPersistAt = monotonicTimeSec();
    }
  }

  /**
   * 精准恢复目标播放列表保存的独立断点：
   * - 先完整保存当前活动列表的进度与播放态，绝不清空旧历史；
   * - 若未传 `forcePlay`，严格还原目标列表的 `wasPlaying` 状态（例如列表 B 停在 15:40 暂停态，恢复后仍保持 15:40 暂停态，绝不强行出声）。
   */
  restorePlaylist(
    playlistId: string,
    forcePlay?: boolean,
    openFullPlayer: boolean = false
  ): void {
    const target = this.playlists.playlist(playlistId);
    if (target === undefined) {
      return;
    }
    const ordered = target.orderedTracks;
    const resolved = target.resolvedSavedTrack();
    if (ordered.length === 0 || resolved === undefined) {
      this.showTransientBanner(`「${target.name}」暂无可播放曲目`);
      return;
    }

    if (
      this.playlists.activePlaylistId === playlistId &&
      this.currentTrack?.canonicalKey === resolved.track.canonicalKey
    ) {
      if (forcePlay !== undefined && forcePlay !== this.isPlaying) {
        this.togglePlayPause(forcePlay);
      }
      if (openFullPlayer) {
        this.setPlayerExpanded(true);
      }
      return;
    }

    this.snapshotActivePlaylistState(true);

    const saved = target.playbackState;
    const shouldPlay = forcePlay !== undefined ? forcePlay : saved.wasPlaying;
    this.isShuffled = saved.isShuffled;
    this.repeatMode = saved.repeatMode;

    this.playTrack(resolved.track, {
      queue: ordered,
      index: resolved.index,
      openFullPlayer,
      playlistId: target.id,
      initialPositionSec: saved.positionSec,
      autoPlay: shouldPlay,
      playbackRate: saved.playbackRate
    });
  }

  playTrackInPlaylist(
    playlistId: string,
    orderedIndex: number,
    restartFromBeginning: boolean = false,
    openFullPlayer: boolean = false
  ): void {
    const target = this.playlists.playlist(playlistId);
    if (target === undefined) {
      return;
    }
    const ordered = target.orderedTracks;
    if (orderedIndex < 0 || orderedIndex >= ordered.length) {
      return;
    }
    const track = ordered[orderedIndex];
    const saved = target.playbackState;
    const isSavedTrack =
      !restartFromBeginning &&
      saved.currentTrackKey === track.canonicalKey &&
      saved.positionSec > 1.0 &&
      this.playlists.activePlaylistId !== playlistId;

    const startPos = isSavedTrack ? saved.positionSec : 0;
    this.isShuffled = saved.isShuffled;
    this.repeatMode = saved.repeatMode;

    this.playTrack(track, {
      queue: ordered,
      index: orderedIndex,
      openFullPlayer,
      playlistId: target.id,
      initialPositionSec: startPos,
      autoPlay: true,
      playbackRate: saved.playbackRate
    });
  }

  playPlaylistFromBeginning(
    playlistId: string,
    shuffled: boolean = false,
    openFullPlayer: boolean = false
  ): void {
    const target = this.playlists.playlist(playlistId);
    if (target === undefined) {
      return;
    }
    const ordered = target.orderedTracks;
    if (ordered.length === 0) {
      return;
    }
    const startIdx = shuffled ? Math.floor(Math.random() * ordered.length) : 0;
    this.isShuffled = shuffled;
    this.repeatMode = target.playbackState.repeatMode;
    this.playTrack(ordered[startIdx], {
      queue: ordered,
      index: startIdx,
      openFullPlayer,
      playlistId: target.id,
      initialPositionSec: 0,
      autoPlay: true,
      playbackRate: target.playbackState.playbackRate
    });
  }

  syncQueueIfActivePlaylistChanged(playlistId: string): void {
    if (this.playlists.activePlaylistId !== playlistId) {
      return;
    }
    const pl = this.playlists.playlist(playlistId);
    if (pl === undefined) {
      return;
    }
    const ordered = pl.orderedTracks;
    this.queue = ordered;
    const curKey = this.currentTrack?.canonicalKey;
    if (curKey !== undefined) {
      for (let i = 0; i < ordered.length; i++) {
        if (ordered[i].canonicalKey === curKey) {
          this.queueIndex = i;
          return;
        }
      }
    }
    this.queueIndex = ordered.length === 0 ? 0 : Math.min(this.queueIndex, ordered.length - 1);
  }

  // MARK: - Settings & Search History

  updateSourcePolicy(updater: (policy: AudioSourcePolicy) => void): void {
    const next = this.sourcePolicy.clone();
    updater(next);
    this.sourcePolicy = next;
    this.saveSettings();
  }

  setNetEaseQuality(q: NetEaseQuality): void {
    this.neteaseQuality = q;
    this.saveSettings();
  }

  setHapticMode(mode: HapticFeedbackMode): void {
    this.hapticMode = mode;
    HapticsManager.setMode(mode);
    this.saveSettings();
  }

  setStageRenderProfile(profile: StageRenderProfile): void {
    this.stageRenderProfile = profile;
    this.saveSettings();
  }

  setStageRendererBackend(backend: StageRendererBackend): void {
    this.stageRendererBackend = backend;
    this.saveSettings();
  }

  setLyricSourcePref(pref: LyricSourcePref): void {
    this.lyricSourcePref = pref;
    this.saveSettings();
  }

  setCacheLimitOption(option: MediaCacheLimitOption): void {
    this.cacheLimitOption = option;
    this.cacheConfig.setLimitOption(option);
    this.refreshCacheUsage();
  }

  refreshCacheUsage(): void {
    this.cacheUsage = this.cacheConfig.measureUsage();
  }

  clearArtworkCache(): void {
    this.cacheConfig.clearArtworkCache();
    this.refreshCacheUsage();
    this.showTransientBanner('已清理离线封面缓存');
  }

  clearLyricCache(): void {
    this.cacheConfig.clearLyricCache();
    this.refreshCacheUsage();
    this.showTransientBanner('已清理歌词缓存');
  }

  async toggleDesktopLyric(enabled: boolean): Promise<void> {
    this.desktopLyricEnabled = enabled;
    await this.avSession.setDesktopLyricEnabled(enabled);
    this.saveSettings();
  }

  setBridgeHost(host: string): void {
    this.bridgeHost = host.trim();
    this.saveSettings();
  }

  recordSearchQuery(query: string): void {
    const trimmed = query.trim();
    if (trimmed.length === 0) {
      return;
    }
    const filtered = this.searchHistory.filter((item: string) => item !== trimmed);
    const next = [trimmed, ...filtered];
    this.searchHistory = next.length > 20 ? next.slice(0, 20) : next;
    this.saveSettings();
  }

  removeSearchQuery(query: string): void {
    this.searchHistory = this.searchHistory.filter((item: string) => item !== query);
    this.saveSettings();
  }

  clearSearchHistory(): void {
    this.searchHistory = [];
    this.saveSettings();
  }

  livePositionSec(): number {
    return this.progressAnchor.interpolatedTime(monotonicTimeSec());
  }

  getEnabledSearchFilters(): SearchSourceFilter[] {
    return this.sourcePolicy.enabledSearchFilters;
  }

  async teardown(): Promise<void> {
    this.snapshotActivePlaylistState(true);
    this.playlists.flushPendingWrites();
    this.library.flushPendingWrites();
    await this.audio.release();
    await this.avSession.destroy();
    await this.bgRunning.stopRunningNow();
  }

  // MARK: - Internal Helpers

  private bindAudioEngineCallbacks(): void {
    this.audio.callbacks = {
      onTimeUpdate: (pos: number, dur: number, playingIntent: boolean) => {
        this.currentTimeSec = pos;
        if (dur > 0) {
          this.durationSec = dur;
        }
        this.isPlaying = playingIntent;
        const now = monotonicTimeSec();
        if (this.playlists.activePlaylistId !== undefined && now - this.lastPlaylistProgressPersistAt >= 5.0) {
          this.lastPlaylistProgressPersistAt = now;
          this.snapshotActivePlaylistState(false, playingIntent, pos);
        }
      },
      onClockStateChanged: (pos: number, dur: number, advancing: boolean, discontinuity: boolean) => {
        this.isClockAdvancing = advancing;
        this.reconcileProgressAnchor(pos, dur, advancing, discontinuity);
      },
      onStatusChanged: (status: AudioPlaybackState) => {
        this.playbackStatus = status;
        this.syncAVSessionState();
      },
      onTrackEnded: () => {
        this.playNext(false);
      },
      onPlaybackFailed: (msg: string) => {
        this.isPlaying = false;
        this.showTransientBanner(`播放失败：${msg}`);
        this.snapshotActivePlaylistState(true, false);
        this.updateKeepScreenOnState();
        this.syncAVSessionState();
      }
    };
  }

  private reconcileProgressAnchor(
    reportedPos: number,
    durationSec: number,
    isAdvancing: boolean,
    discontinuity: boolean
  ): void {
    this.progressAnchor = this.progressAnchor.reconciled(
      reportedPos,
      durationSec,
      isAdvancing,
      this.playbackRate,
      monotonicTimeSec(),
      discontinuity
    );
  }

  private syncAVSessionState(): void {
    const isFav = this.currentTrack !== undefined ? this.library.isFavorite(this.currentTrack) : false;
    void this.avSession.updatePlaybackState(
      this.isPlaying,
      this.playbackStatus === AudioPlaybackState.LOADING,
      this.livePositionSec(),
      this.durationSec,
      this.playbackRate,
      this.repeatMode,
      this.isShuffled,
      isFav
    );
  }

  private updateKeepScreenOnState(): void {
    const shouldKeepOn =
      this.isAppForeground &&
      this.isPlayerExpanded &&
      this.playerLayout === PlayerLayout.LYRICS &&
      this.isPlaying;
    if (shouldKeepOn === this.lastScreenKeepOn) {
      return;
    }
    this.lastScreenKeepOn = shouldKeepOn;
    if (this.keepScreenOnHandler !== undefined) {
      this.keepScreenOnHandler(shouldKeepOn);
    }
  }

  private resolveLocalAudioPath(track: TrackItem): string | undefined {
    const rel = track.localFileRelativePath;
    if (rel === undefined || rel.trim().length === 0) {
      return undefined;
    }
    const full = rel.startsWith('/') ? rel : `${this.storageDir}/${rel}`;
    try {
      if (fileIo.accessSync(full)) {
        return full;
      }
    } catch {
      return undefined;
    }
    return undefined;
  }

  private buildStreamHeaders(track: TrackItem): Record<string, string> | undefined {
    if (track.backend === 'bilibili') {
      return {
        'Referer': 'https://www.bilibili.com/',
        'User-Agent': 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15'
      };
    }
    return undefined;
  }

  private resolvePaletteForTrack(track: TrackItem): AlbumPalette {
    if (track.artworkUrl === 'demo://aurora') {
      return new AlbumPalette(
        ['#13203A', '#1F3A5C', '#1C254A', '#2E2352', '#101829', '#203C54'],
        '#4CD2FF'
      );
    }
    if (track.artworkUrl === 'demo://crimson') {
      return new AlbumPalette(
        ['#2D1626', '#4A1D35', '#261838', '#52222E', '#181020', '#3C2240'],
        '#FF4E6B'
      );
    }
    return AlbumPalette.defaultVelvet();
  }

  private restoreInitialSessionIfNeeded(): void {
    const activePl = this.playlists.activePlaylist;
    if (activePl !== undefined) {
      const resolved = activePl.resolvedSavedTrack();
      if (resolved !== undefined) {
        this.playTrack(resolved.track, {
          queue: activePl.orderedTracks,
          index: resolved.index,
          playlistId: activePl.id,
          initialPositionSec: activePl.playbackState.positionSec,
          autoPlay: false,
          playbackRate: activePl.playbackState.playbackRate
        });
        return;
      }
    }
    if (this.demoTracksCache.length > 0) {
      this.playTrack(this.demoTracksCache[0], {
        queue: this.demoTracksCache,
        index: 0,
        initialPositionSec: 0,
        autoPlay: false
      });
    }
  }

  private loadSettings(): void {
    const res = this.settingsWriter.readWithBackupFallback();
    if (res.text === undefined) {
      return;
    }
    try {
      const parsed = JSON.parse(res.text) as SettingsSnapshotData;
      if (parsed.sourcePolicy !== undefined) {
        this.sourcePolicy = AudioSourcePolicy.fromJSON(parsed.sourcePolicy);
      }
      if (parsed.neteaseQuality === NetEaseQuality.STANDARD) { this.neteaseQuality = NetEaseQuality.STANDARD; }
      else if (parsed.neteaseQuality === NetEaseQuality.EXHIGH) { this.neteaseQuality = NetEaseQuality.EXHIGH; }
      else if (parsed.neteaseQuality === NetEaseQuality.LOSSLESS) { this.neteaseQuality = NetEaseQuality.LOSSLESS; }
      else if (parsed.neteaseQuality === NetEaseQuality.HIRES) { this.neteaseQuality = NetEaseQuality.HIRES; }

      if (parsed.hapticMode === HapticFeedbackMode.OFF) { this.hapticMode = HapticFeedbackMode.OFF; }
      else if (parsed.hapticMode === HapticFeedbackMode.LIGHT) { this.hapticMode = HapticFeedbackMode.LIGHT; }
      else if (parsed.hapticMode === HapticFeedbackMode.CRISP) { this.hapticMode = HapticFeedbackMode.CRISP; }
      else { this.hapticMode = HapticFeedbackMode.MEDIUM; }
      HapticsManager.setMode(this.hapticMode);

      if (parsed.stageRenderProfile === StageRenderProfile.COOL) {
        this.stageRenderProfile = StageRenderProfile.COOL;
      } else if (parsed.stageRenderProfile === StageRenderProfile.ULTRA) {
        this.stageRenderProfile = StageRenderProfile.ULTRA;
      }

      if (parsed.stageRendererBackend === StageRendererBackend.ARKWEB) {
        this.stageRendererBackend = StageRendererBackend.ARKWEB;
      }

      if (Array.isArray(parsed.searchHistory)) {
        this.searchHistory = parsed.searchHistory.slice(0, 20);
      }
      if (typeof parsed.desktopLyricEnabled === 'boolean') {
        this.desktopLyricEnabled = parsed.desktopLyricEnabled;
      }
      if (typeof parsed.bridgeHost === 'string') {
        this.bridgeHost = parsed.bridgeHost;
      }
    } catch {
      // Ignore malformed settings snapshot
    }
  }

  private saveSettings(): void {
    const data: SettingsSnapshotData = {
      sourcePolicy: this.sourcePolicy.toJSON(),
      neteaseQuality: this.neteaseQuality,
      qqQuality: this.qqQuality,
      kugouQuality: this.kugouQuality,
      bilibiliQuality: this.bilibiliQuality,
      lyricSourcePref: this.lyricSourcePref,
      stageRendererBackend: this.stageRendererBackend,
      stageRenderProfile: this.stageRenderProfile,
      hapticMode: this.hapticMode,
      searchHistory: this.searchHistory,
      desktopLyricEnabled: this.desktopLyricEnabled,
      bridgeHost: this.bridgeHost
    };
    this.settingsWriter.writeImmediate(JSON.stringify(data, null, 2));
  }
}
