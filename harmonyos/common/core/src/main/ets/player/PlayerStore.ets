import { common } from '@kit.AbilityKit';
import { util } from '@kit.ArkTS';
import { fileIo, picker } from '@kit.CoreFileKit';
import { AudioEngine, AudioPlaybackState } from '../audio/AudioEngine';
import { AVSessionCoordinator } from '../audio/AVSessionCoordinator';
import { BackgroundRunningCoordinator } from '../audio/BackgroundRunningCoordinator';
import { HapticFeedbackMode, HapticsManager } from '../audio/HapticsManager';
import { monotonicTimeSec, PlaybackProgressAnchor } from '../audio/PlaybackProgressAnchor';
import { DownloadSettings } from '../models/DownloadModels';
import { BuiltInDemoTracks, EngineConfig, EngineConfigData, ManualGlowMark, ManualGlowMarkData } from '../models/EngineConfigModel';
import { PodcastHomeSection, PodcastShow } from '../models/PodcastModels';
import { AudioSourcePolicy, AudioSourcePolicyData, SyncPlatform } from '../models/SourcePolicy';
import {
  AlbumPalette,
  AlbumProfile,
  AppTab,
  ArtistProfile,
  BilibiliQuality,
  CatalogCard,
  CatalogDetail,
  CatalogShelf,
  ChineseScriptMode,
  DetectedChineseScript,
  getNextRepeatMode,
  KugouQuality,
  LyricFormat,
  LyricSourcePref,
  NetEaseQuality,
  PlayerLayout,
  QQQuality,
  RepeatMode,
  SearchEntityScope,
  SearchSourceFilter,
  StageRendererBackend,
  StageRenderProfile,
  StorefrontCode,
  TrackItem
} from '../models/TrackModels';
import { detectDefaultChineseScript } from '../lyrics/LyricCrypto';
import { AutoLyricsResponse, LyricLine } from '../lyrics/LyricModels';
import { LyricParser } from '../lyrics/LyricParser';
import { NativeLyricsService } from '../lyrics/NativeLyricsService';
import { DownloadManager } from '../download/DownloadManager';
import { LocalAudioStore, LocalImportReport } from '../local/LocalAudioStore';
import { WiFiTransferServer } from '../local/WiFiTransferServer';
import { ArtworkCacheManager } from '../media/ArtworkCacheManager';
import { BilibiliService } from '../music/BilibiliService';
import { BridgeAPIClient } from '../music/BridgeAPIClient';
import {
  BilibiliAccountInfo,
  CatalogSearchSourceUpdate,
  emptyBilibiliAccount,
  emptyKugouAccount,
  emptyNetEaseAccount,
  emptyQQAccount,
  KugouAccountInfo,
  NetEaseAccountInfo,
  QQAccountInfo,
  QRPollResponse,
  QRStartResponse
} from '../music/MusicTypes';
import { NativeMusicHub } from '../music/NativeMusicHub';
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
import {
  attachLiveSyncProviders,
  FavoriteCoordinator,
  LibraryMirrorStore
} from '../sync/AccountLibrarySync';

export interface PlayTrackOptions {
  queue?: TrackItem[];
  index?: number;
  openFullPlayer?: boolean;
  playlistId?: string;
  initialPositionSec?: number;
  autoPlay?: boolean;
  playbackRate?: number;
}

export interface ChineseScriptToggleAction {
  title: string;
  targetMode: ChineseScriptMode;
}

interface CachedProfileEntry<T> {
  value: T;
  fetchedAtMs: number;
}

interface SettingsSnapshotData {
  sourcePolicy?: AudioSourcePolicyData;
  neteaseQuality?: string;
  qqQuality?: string;
  kugouQuality?: string;
  bilibiliQuality?: string;
  lyricSourcePref?: string;
  autoBackfillTranslation?: boolean;
  stageRendererBackend?: string;
  stageRenderProfile?: string;
  engineConfig?: EngineConfigData;
  hapticMode?: string;
  searchHistory?: string[];
  desktopLyricEnabled?: boolean;
  bridgeHost?: string;
  trackLyricPrefs?: Record<string, string>;
  trackChineseModes?: Record<string, string>;
  manualGlowByTrack?: Record<string, ManualGlowMarkData[]>;
}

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
 * Lumia HarmonyOS 全局核心协调器：
 * 统筹原生音频引擎、多播放列表断点、多源音乐/播客聚合中心、三方账号隔离镜像与红心同步 Outbox。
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
  readonly musicHub: NativeMusicHub;
  readonly lyricsService: NativeLyricsService;
  readonly artworkCache: ArtworkCacheManager;
  readonly downloads: DownloadManager;
  readonly localAudio: LocalAudioStore;
  readonly wifiServer: WiFiTransferServer;
  readonly mirrorStore: LibraryMirrorStore;
  readonly favoriteCoordinator: FavoriteCoordinator;

  @Trace selectedTab: AppTab = AppTab.LIBRARY;
  @Trace isPlayerExpanded: boolean = false;
  @Trace playerLayout: PlayerLayout = PlayerLayout.COVER;
  @Trace isQueueSheetOpen: boolean = false;
  @Trace isSettingsSheetOpen: boolean = false;
  @Trace isDetailSheetOpen: boolean = false;
  @Trace isWiFiTransferOpen: boolean = false;

  // 当前播放态
  @Trace currentTrack: TrackItem | undefined = undefined;
  @Trace currentQualityBadge: string = '';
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
  @Trace parsedLyrics: LyricLine[] = [];
  @Trace lyricRevision: number = 0;
  @Trace manualGlowRevision: number = 0;
  @Trace lyricSourceLabel: string = '';
  @Trace lyricStatusText: string = '';
  @Trace currentLyricFormat: LyricFormat = LyricFormat.TTML;
  @Trace currentLyricContent: string = '';
  @Trace currentTranslationLrc: string | undefined = undefined;
  @Trace autoBackfillTranslation: boolean = true;
  @Trace currentTrackDefaultChineseScript: DetectedChineseScript = DetectedChineseScript.NONE;
  @Trace showTranslation: boolean = true;
  @Trace chineseScriptMode: ChineseScriptMode = ChineseScriptMode.ORIGINAL;

  // 账号状态
  @Trace neteaseAccount: NetEaseAccountInfo = emptyNetEaseAccount();
  @Trace bilibiliAccount: BilibiliAccountInfo = emptyBilibiliAccount();
  @Trace qqAccount: QQAccountInfo = emptyQQAccount();
  @Trace kugouAccount: KugouAccountInfo = emptyKugouAccount();

  // 发现页实时数据
  @Trace discoverShelves: CatalogShelf[] = [];
  @Trace discoverPodcastSections: PodcastHomeSection[] = [];
  @Trace isLoadingDiscover: boolean = false;
  @Trace discoverError: string | undefined = undefined;

  // 搜索页实时结果
  @Trace isSearching: boolean = false;
  @Trace searchSongs: TrackItem[] = [];
  @Trace searchPlaylists: CatalogCard[] = [];
  @Trace searchArtists: CatalogCard[] = [];
  @Trace searchPodcastShows: PodcastShow[] = [];
  @Trace searchPodcastEpisodes: TrackItem[] = [];
  @Trace searchError: string | undefined = undefined;

  // 二级详情弹窗（歌单 / 榜单 / 专辑 / 艺人 / B 站多 P / 播客剧集）
  @Trace activeCatalogDetail: CatalogDetail | undefined = undefined;
  @Trace activeArtistProfile: ArtistProfile | undefined = undefined;
  @Trace activeAlbumProfile: AlbumProfile | undefined = undefined;
  @Trace activePodcastShow: PodcastShow | undefined = undefined;
  @Trace activePodcastEpisodes: TrackItem[] = [];
  @Trace activePodcastAscending: boolean = false;
  @Trace activePodcastHasMore: boolean = false;
  @Trace isLoadingMoreEpisodes: boolean = false;
  @Trace isLoadingDetail: boolean = false;
  @Trace detailError: string | undefined = undefined;

  // 配置与策略
  @Trace sourcePolicy: AudioSourcePolicy = AudioSourcePolicy.createDefault();
  @Trace storefront: StorefrontCode = StorefrontCode.CN;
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
  private abilityContext?: common.UIAbilityContext;
  private keepScreenOnHandler?: (keepOn: boolean) => void;
  private lastScreenKeepOn: boolean = false;
  private lastPlaylistProgressPersistAt: number = 0;
  private bannerTimerId: number = -1;
  private playbackSessionId: number = 0;
  private lyricSessionId: number = 0;
  private searchSessionId: number = 0;
  private lastDiscoverFilterKey: string = '';
  private demoTracksCache: TrackItem[] = BuiltInDemoTracks.all();
  private readonly trackLyricPrefs: Map<string, LyricSourcePref> = new Map();
  private readonly trackChineseModes: Map<string, ChineseScriptMode> = new Map();
  private readonly manualGlowByTrack: Map<string, ManualGlowMark[]> = new Map();
  private readonly artistProfileCache: Map<string, CachedProfileEntry<ArtistProfile>> = new Map();
  private readonly albumProfileCache: Map<string, CachedProfileEntry<AlbumProfile>> = new Map();
  private detailSessionId: number = 0;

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

    this.musicHub = new NativeMusicHub(this.credentials);
    this.lyricsService = new NativeLyricsService(storageDir, undefined, storageAdapter);
    this.artworkCache = new ArtworkCacheManager(storageDir, this.cacheConfig);
    ArtworkCacheManager.setSharedInstance(this.artworkCache);
    this.downloads = new DownloadManager(
      storageDir,
      this.musicHub,
      this.artworkCache,
      this.lyricsService,
      this.bgRunning,
      storageAdapter
    );
    this.downloads.setLyricProvidersProvider(() => this.sourcePolicy.allowedLyricPlatformProviders);
    this.downloads.onDownloadCompleted = () => {
      this.refreshCacheUsage();
    };
    this.localAudio = new LocalAudioStore(storageDir, this.artworkCache, storageAdapter);
    this.wifiServer = new WiFiTransferServer(
      storageDir,
      this.localAudio,
      this.playlists,
      this.bgRunning,
      (playlistId: string) => {
        this.syncQueueIfActivePlaylistChanged(playlistId);
      },
      (msg: string) => {
        this.showTransientBanner(msg);
      }
    );
    this.artworkCache.setProtectedUrlsProvider(() => this.collectProtectedArtworkUrls());
    this.mirrorStore = new LibraryMirrorStore(storageDir, undefined, storageAdapter);
    this.favoriteCoordinator = new FavoriteCoordinator(this.library, this.mirrorStore);
    attachLiveSyncProviders(this.musicHub, this.mirrorStore, this.favoriteCoordinator);
    this.favoriteCoordinator.onSyncResultNotice = (msg: string) => {
      this.showTransientBanner(msg);
    };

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
      void this.refreshEnabledAccounts();
      void this.lyricsService.prewarmIndexes();
      void this.precacheOwnedArtworks();
    }

    this.restoreInitialSessionIfNeeded();
  }

  get builtInDemoTracks(): TrackItem[] {
    return this.demoTracksCache;
  }

  attachAbilityContext(context: common.UIAbilityContext): void {
    this.abilityContext = context;
    this.bgRunning.attachContext(context);
    this.downloads.attachContext(context);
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
          this.toggleFavorite(this.currentTrack);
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
      this.downloads.flushPendingWrites();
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

  // MARK: - Unified Favorites (Local + Account Sync)

  isTrackLiked(track: TrackItem): boolean {
    return this.favoriteCoordinator.isTrackLiked(track);
  }

  toggleFavorite(track: TrackItem): void {
    HapticsManager.tap();
    const notice = this.favoriteCoordinator.toggleFavorite(track);
    this.showTransientBanner(notice);
    this.syncAVSessionState();
  }

  // MARK: - Account Verification, QR Login, Cookie Binding & Mirror Sync

  async refreshEnabledAccounts(): Promise<void> {
    const enabled = this.sourcePolicy.enabledSyncPlatforms;
    const tasks: Promise<void>[] = [];
    for (let i = 0; i < enabled.length; i++) {
      tasks.push(this.refreshSingleAccount(enabled[i]));
    }
    await Promise.all(tasks);
  }

  async refreshSingleAccount(platform: SyncPlatform): Promise<void> {
    if (platform === SyncPlatform.NETEASE) {
      const info = await this.musicHub.netease.verifyAccount();
      this.neteaseAccount = info;
      if (info.loggedIn && info.uid > 0) {
        this.mirrorStore.setSignedInAccount(SyncPlatform.NETEASE, `${info.uid}`);
        void this.mirrorStore.refresh(SyncPlatform.NETEASE, false);
      } else {
        this.mirrorStore.clearAccount(SyncPlatform.NETEASE);
      }
      return;
    }
    if (platform === SyncPlatform.BILIBILI) {
      const info = await this.musicHub.bilibili.verifyAccount();
      this.bilibiliAccount = info;
      if (info.loggedIn && info.mid.length > 0) {
        this.mirrorStore.setSignedInAccount(SyncPlatform.BILIBILI, info.mid);
        void this.mirrorStore.refresh(SyncPlatform.BILIBILI, false);
      } else {
        this.mirrorStore.clearAccount(SyncPlatform.BILIBILI);
      }
      return;
    }
    if (platform === SyncPlatform.QQ) {
      const info = await this.musicHub.qq.verifyAccount();
      this.qqAccount = info;
      if (info.loggedIn && info.uin.length > 0) {
        this.mirrorStore.setSignedInAccount(SyncPlatform.QQ, info.uin);
        void this.mirrorStore.refresh(SyncPlatform.QQ, false);
      } else {
        this.mirrorStore.clearAccount(SyncPlatform.QQ);
      }
      return;
    }
    if (platform === SyncPlatform.KUGOU) {
      const info = await this.musicHub.kugou.verifyAccount();
      this.kugouAccount = info;
      if (info.loggedIn && info.userid.length > 0) {
        this.mirrorStore.setSignedInAccount(SyncPlatform.KUGOU, info.userid);
        void this.mirrorStore.refresh(SyncPlatform.KUGOU, false);
      } else {
        this.mirrorStore.clearAccount(SyncPlatform.KUGOU);
      }
    }
  }

  async startQrLogin(platform: SyncPlatform): Promise<QRStartResponse> {
    if (platform === SyncPlatform.NETEASE) {
      return this.musicHub.netease.startQRLogin();
    }
    if (platform === SyncPlatform.BILIBILI) {
      return this.musicHub.bilibili.startQRLogin();
    }
    if (platform === SyncPlatform.KUGOU) {
      return this.musicHub.kugou.startQRLogin();
    }
    return { ok: false, error: '当前平台请使用 Cookie 绑定登录' };
  }

  async pollQrLogin(platform: SyncPlatform, key: string): Promise<QRPollResponse> {
    if (platform === SyncPlatform.NETEASE) {
      const res = await this.musicHub.netease.pollQRLogin(key);
      if (res.poll.loggedIn && res.cookie !== undefined) {
        await this.musicHub.netease.saveCookie(res.cookie);
        this.favoriteCoordinator.cancelPendingTasks(SyncPlatform.NETEASE);
        await this.refreshSingleAccount(SyncPlatform.NETEASE);
      }
      return res.poll;
    }
    if (platform === SyncPlatform.BILIBILI) {
      const res = await this.musicHub.bilibili.pollQRLogin(key);
      if (res.poll.loggedIn && res.cookie !== undefined) {
        await this.musicHub.bilibili.saveCookie(res.cookie);
        this.favoriteCoordinator.cancelPendingTasks(SyncPlatform.BILIBILI);
        await this.refreshSingleAccount(SyncPlatform.BILIBILI);
      }
      return res.poll;
    }
    if (platform === SyncPlatform.KUGOU) {
      const res = await this.musicHub.kugou.pollQRLogin(key);
      if (res.poll.loggedIn && res.session !== undefined) {
        await this.musicHub.kugou.persistSession(res.session);
        this.favoriteCoordinator.cancelPendingTasks(SyncPlatform.KUGOU);
        await this.refreshSingleAccount(SyncPlatform.KUGOU);
      }
      return res.poll;
    }
    return { ok: false, code: -1, message: '不支持扫码登录', loggedIn: false };
  }

  async savePlatformCookie(platform: SyncPlatform, rawCookie: string): Promise<boolean> {
    this.favoriteCoordinator.cancelPendingTasks(platform);
    if (platform === SyncPlatform.NETEASE) {
      const norm = await this.musicHub.netease.saveCookie(rawCookie);
      if (norm.length === 0) {
        this.showTransientBanner('未检测到有效 MUSIC_U Cookie');
        return false;
      }
      await this.refreshSingleAccount(SyncPlatform.NETEASE);
      this.showTransientBanner(this.neteaseAccount.loggedIn ? `网易云已登录：${this.neteaseAccount.nickname}` : this.neteaseAccount.message);
      return this.neteaseAccount.loggedIn;
    }
    if (platform === SyncPlatform.BILIBILI) {
      const norm = await this.musicHub.bilibili.saveCookie(rawCookie);
      if (norm.length === 0) { return false; }
      await this.refreshSingleAccount(SyncPlatform.BILIBILI);
      this.showTransientBanner(this.bilibiliAccount.loggedIn ? `B 站已登录：${this.bilibiliAccount.nickname}` : this.bilibiliAccount.message);
      return this.bilibiliAccount.loggedIn;
    }
    if (platform === SyncPlatform.QQ) {
      const norm = await this.musicHub.qq.saveCookie(rawCookie);
      if (norm.length === 0) { return false; }
      await this.refreshSingleAccount(SyncPlatform.QQ);
      this.showTransientBanner(this.qqAccount.message);
      return this.qqAccount.loggedIn;
    }
    if (platform === SyncPlatform.KUGOU) {
      const sess = await this.musicHub.kugou.saveManualCredentials(rawCookie);
      if (sess === undefined) {
        this.showTransientBanner('请粘贴包含 token 与 userid 的酷狗凭证');
        return false;
      }
      await this.refreshSingleAccount(SyncPlatform.KUGOU);
      this.showTransientBanner(this.kugouAccount.message);
      return this.kugouAccount.loggedIn;
    }
    return false;
  }

  async logoutPlatform(platform: SyncPlatform): Promise<void> {
    this.favoriteCoordinator.cancelPendingTasks(platform);
    this.mirrorStore.clearAccount(platform);
    if (platform === SyncPlatform.NETEASE) {
      await this.musicHub.netease.clearCookie();
      this.neteaseAccount = emptyNetEaseAccount();
    } else if (platform === SyncPlatform.BILIBILI) {
      await this.musicHub.bilibili.clearCookie();
      this.bilibiliAccount = emptyBilibiliAccount();
    } else if (platform === SyncPlatform.QQ) {
      await this.musicHub.qq.clearCookie();
      this.qqAccount = emptyQQAccount();
    } else if (platform === SyncPlatform.KUGOU) {
      await this.musicHub.kugou.clearSession();
      this.kugouAccount = emptyKugouAccount();
    }
    this.showTransientBanner('已退出账号并清理本地同步镜像');
  }

  // MARK: - Live Discover, Search & Detail Loaders

  async loadDiscoverFeed(filterKey: string, force: boolean = false): Promise<void> {
    if (!force && this.lastDiscoverFilterKey === filterKey && (this.discoverShelves.length > 0 || this.discoverPodcastSections.length > 0)) {
      return;
    }
    this.lastDiscoverFilterKey = filterKey;
    this.isLoadingDiscover = true;
    this.discoverError = undefined;
    try {
      if (filterKey === 'podcast') {
        const res = await this.musicHub.fetchPodcastHome();
        this.discoverPodcastSections = res.sections;
      } else {
        const backend = filterKey === 'music' ? 'netease' : filterKey;
        if (!this.sourcePolicy.isBackendEnabled(backend)) {
          this.discoverShelves = [];
          return;
        }
        const shelves = await this.musicHub.fetchHomeForBackend(backend);
        this.discoverShelves = shelves;
      }
    } catch (err) {
      this.discoverError = err instanceof Error ? err.message : '加载发现页失败';
    } finally {
      this.isLoadingDiscover = false;
    }
  }

  async performLiveSearch(query: string, scopeKey: string): Promise<void> {
    const q = query.trim();
    const sid = ++this.searchSessionId;
    if (q.length === 0) {
      this.clearSearchResults();
      return;
    }
    this.recordSearchQuery(q);
    this.isSearching = true;
    this.searchError = undefined;
    this.searchSongs = [];
    this.searchPlaylists = [];
    this.searchArtists = [];
    this.searchPodcastShows = [];
    this.searchPodcastEpisodes = [];

    try {
      if (scopeKey === 'podcast') {
        const pod = await this.musicHub.searchPodcasts(q);
        if (sid !== this.searchSessionId) { return; }
        this.searchPodcastShows = pod.shows;
        this.searchPodcastEpisodes = pod.episodes;
        this.searchError = pod.errorMessage;
      } else {
        let platforms: SearchSourceFilter[];
        if (scopeKey === SearchSourceFilter.ALL) {
          platforms = this.sourcePolicy.enabledSearchFilters;
        } else {
          platforms = [scopeKey as SearchSourceFilter];
        }
        await this.musicHub.searchCatalogProgressive(
          platforms,
          q,
          this.storefront,
          SearchEntityScope.ALL,
          (update: CatalogSearchSourceUpdate) => {
            if (sid !== this.searchSessionId) { return; }
            if (update.bucket.songs.length > 0) {
              this.searchSongs = [...this.searchSongs, ...update.bucket.songs];
            }
            if (update.bucket.playlists.length > 0) {
              this.searchPlaylists = [...this.searchPlaylists, ...update.bucket.playlists];
            }
            if (update.bucket.artists.length > 0) {
              this.searchArtists = [...this.searchArtists, ...update.bucket.artists];
            }
            if (!update.succeeded && update.errorMessage !== undefined && this.searchSongs.length === 0) {
              this.searchError = update.errorMessage;
            }
          }
        );
      }
    } catch (err) {
      if (sid === this.searchSessionId) {
        this.searchError = err instanceof Error ? err.message : '搜索失败';
      }
    } finally {
      if (sid === this.searchSessionId) {
        this.isSearching = false;
      }
    }
  }

  clearSearchResults(): void {
    this.searchSessionId += 1;
    this.isSearching = false;
    this.searchSongs = [];
    this.searchPlaylists = [];
    this.searchArtists = [];
    this.searchPodcastShows = [];
    this.searchPodcastEpisodes = [];
    this.searchError = undefined;
  }

  async openCatalogCard(card: CatalogCard): Promise<void> {
    if (card.kind === 'ne-podcast') {
      const placeholder = new PodcastShow({
        id: card.id,
        name: card.title,
        hostName: card.subtitle,
        hostAvatarUrl: '',
        coverUrl: card.artworkUrl,
        category: card.badge ?? '播客',
        description: card.description ?? '',
        programCount: card.trackCount ?? 0,
        subCount: 0,
        feeScope: 0,
        isSubscribed: false
      });
      await this.openPodcastShow(placeholder);
      return;
    }

    if (card.kind.includes('artist') || card.kind === 'bili-up') {
      await this.openArtistProfile(card.backend, card.id, card.title);
      return;
    }
    if (card.kind.includes('album')) {
      await this.openAlbumProfile(card.backend, card.id, card.title, card.subtitle);
      return;
    }

    const reqId = ++this.detailSessionId;
    this.activePodcastShow = undefined;
    this.activePodcastEpisodes = [];
    this.activeArtistProfile = undefined;
    this.activeAlbumProfile = undefined;
    this.activeCatalogDetail = undefined;
    this.detailError = undefined;
    this.isLoadingDetail = true;
    this.isDetailSheetOpen = true;
    try {
      const detail = await this.musicHub.fetchCatalogDetail(
        card.backend,
        card.kind,
        card.id,
        card.title,
        this.storefront
      );
      if (reqId === this.detailSessionId) {
        this.activeCatalogDetail = detail;
      }
    } catch (err) {
      if (reqId === this.detailSessionId) {
        this.detailError = err instanceof Error ? err.message : '加载详情失败';
      }
    } finally {
      if (reqId === this.detailSessionId) {
        this.isLoadingDetail = false;
      }
    }
  }

  async openArtistProfile(backend: string, artistId: string, nameHint: string): Promise<void> {
    const cleanBackend = backend.trim().length > 0 ? backend.trim().toLowerCase() : 'netease';
    const cleanId = artistId.trim();
    const cleanName = nameHint.trim();
    const cacheKey = `${cleanBackend}::${cleanId.length > 0 ? cleanId : cleanName.toLowerCase()}`;
    const reqId = ++this.detailSessionId;

    this.activeCatalogDetail = undefined;
    this.activePodcastShow = undefined;
    this.activePodcastEpisodes = [];
    this.activeAlbumProfile = undefined;
    this.detailError = undefined;
    this.isDetailSheetOpen = true;

    const cached = this.artistProfileCache.get(cacheKey);
    const now = Date.now();
    if (cached !== undefined && now - cached.fetchedAtMs < 5 * 60 * 1000) {
      this.artistProfileCache.delete(cacheKey);
      this.artistProfileCache.set(cacheKey, cached);
      this.activeArtistProfile = cached.value;
      this.isLoadingDetail = false;
      return;
    }

    this.activeArtistProfile = undefined;
    this.isLoadingDetail = true;
    try {
      const profile = await this.musicHub.fetchArtistProfile(cleanBackend, cleanId, cleanName, this.storefront);
      if (reqId !== this.detailSessionId) { return; }
      this.activeArtistProfile = profile;
      this.putLruProfile(this.artistProfileCache, cacheKey, profile);
    } catch (err) {
      if (reqId === this.detailSessionId) {
        this.detailError = err instanceof Error ? err.message : '加载艺人主页失败';
      }
    } finally {
      if (reqId === this.detailSessionId) {
        this.isLoadingDetail = false;
      }
    }
  }

  async openAlbumProfile(
    backend: string,
    albumId: string,
    titleHint: string,
    artistHint: string = ''
  ): Promise<void> {
    const cleanBackend = backend.trim().length > 0 ? backend.trim().toLowerCase() : 'netease';
    const cleanId = albumId.trim();
    const cleanTitle = titleHint.trim();
    const cacheKey = `${cleanBackend}::${cleanId.length > 0 ? cleanId : cleanTitle.toLowerCase()}`;
    const reqId = ++this.detailSessionId;

    this.activeCatalogDetail = undefined;
    this.activePodcastShow = undefined;
    this.activePodcastEpisodes = [];
    this.activeArtistProfile = undefined;
    this.detailError = undefined;
    this.isDetailSheetOpen = true;

    const cached = this.albumProfileCache.get(cacheKey);
    const now = Date.now();
    if (cached !== undefined && now - cached.fetchedAtMs < 5 * 60 * 1000) {
      this.albumProfileCache.delete(cacheKey);
      this.albumProfileCache.set(cacheKey, cached);
      this.activeAlbumProfile = cached.value;
      this.isLoadingDetail = false;
      return;
    }

    this.activeAlbumProfile = undefined;
    this.isLoadingDetail = true;
    try {
      const profile = await this.musicHub.fetchAlbumProfile(
        cleanBackend,
        cleanId,
        cleanTitle,
        artistHint,
        this.storefront
      );
      if (reqId !== this.detailSessionId) { return; }
      this.activeAlbumProfile = profile;
      this.putLruProfile(this.albumProfileCache, cacheKey, profile);
    } catch (err) {
      if (reqId === this.detailSessionId) {
        this.detailError = err instanceof Error ? err.message : '加载专辑详情失败';
      }
    } finally {
      if (reqId === this.detailSessionId) {
        this.isLoadingDetail = false;
      }
    }
  }

  private putLruProfile<T>(map: Map<string, CachedProfileEntry<T>>, key: string, value: T): void {
    map.delete(key);
    map.set(key, { value, fetchedAtMs: Date.now() });
    if (map.size > 24) {
      const iter = map.keys();
      const first = iter.next();
      if (!first.done) {
        map.delete(first.value);
      }
    }
  }

  async openPodcastShow(show: PodcastShow, ascending: boolean = false): Promise<void> {
    const reqId = ++this.detailSessionId;
    this.activeCatalogDetail = undefined;
    this.activeArtistProfile = undefined;
    this.activeAlbumProfile = undefined;
    this.activePodcastShow = show;
    this.activePodcastEpisodes = [];
    this.activePodcastAscending = ascending;
    this.activePodcastHasMore = false;
    this.isLoadingMoreEpisodes = false;
    this.detailError = undefined;
    this.isLoadingDetail = true;
    this.isDetailSheetOpen = true;
    try {
      const res = await Promise.all([
        this.musicHub.fetchPodcastShowDetail(show.id).catch(() => show),
        this.musicHub.fetchPodcastEpisodes(show.id, 50, 0, ascending)
      ]);
      if (reqId !== this.detailSessionId) { return; }
      this.activePodcastShow = res[0];
      this.activePodcastEpisodes = res[1].episodes;
      this.activePodcastHasMore = res[1].hasMore;
    } catch (err) {
      if (reqId === this.detailSessionId) {
        this.detailError = err instanceof Error ? err.message : '加载播客剧集失败';
      }
    } finally {
      if (reqId === this.detailSessionId) {
        this.isLoadingDetail = false;
      }
    }
  }

  async loadMorePodcastEpisodes(): Promise<void> {
    const show = this.activePodcastShow;
    if (show === undefined || !this.activePodcastHasMore || this.isLoadingMoreEpisodes) {
      return;
    }
    this.isLoadingMoreEpisodes = true;
    try {
      const page = await this.musicHub.fetchPodcastEpisodes(
        show.id,
        50,
        this.activePodcastEpisodes.length,
        this.activePodcastAscending
      );
      if (this.activePodcastShow?.id !== show.id) { return; }
      if (page.episodes.length > 0) {
        const existing = new Set<string>(this.activePodcastEpisodes.map((t: TrackItem) => t.canonicalKey));
        const appended: TrackItem[] = this.activePodcastEpisodes.slice();
        for (let i = 0; i < page.episodes.length; i++) {
          const ep = page.episodes[i];
          if (!existing.has(ep.canonicalKey)) {
            existing.add(ep.canonicalKey);
            appended.push(ep);
          }
        }
        this.activePodcastEpisodes = appended;
      }
      this.activePodcastHasMore = page.hasMore && page.episodes.length > 0;
    } catch {
      this.showTransientBanner('加载更多剧集失败');
    } finally {
      this.isLoadingMoreEpisodes = false;
    }
  }

  async togglePodcastSortOrder(): Promise<void> {
    const show = this.activePodcastShow;
    if (show === undefined) { return; }
    await this.openPodcastShow(show, !this.activePodcastAscending);
  }

  async togglePodcastSubscription(): Promise<void> {
    const show = this.activePodcastShow;
    if (show === undefined) { return; }
    const desired = !show.isSubscribed;
    try {
      await this.musicHub.netease.setPodcastSubscribed(show.id, desired);
      const updated = new PodcastShow({
        id: show.id,
        name: show.name,
        hostName: show.hostName,
        hostAvatarUrl: show.hostAvatarUrl,
        coverUrl: show.coverUrl,
        category: show.category,
        description: show.description,
        programCount: show.programCount,
        subCount: show.subCount,
        feeScope: show.feeScope,
        isSubscribed: desired,
        lastProgramName: show.lastProgramName
      });
      this.activePodcastShow = updated;
      this.showTransientBanner(desired ? '已订阅该播客' : '已取消订阅');
    } catch (err) {
      this.showTransientBanner(err instanceof Error ? err.message : '订阅操作失败');
    }
  }

  // MARK: - Playback Core (Offline-First -> DemoClock -> Live Multi-Source Stream)

  playTrack(track: TrackItem, options?: PlayTrackOptions): void {
    const newPlaylistId = options?.playlistId;
    const isSwitchingPlaylist =
      this.playlists.activePlaylistId !== undefined && this.playlists.activePlaylistId !== newPlaylistId;
    if (isSwitchingPlaylist) {
      this.snapshotActivePlaylistState(true);
    }

    const sessionId = ++this.playbackSessionId;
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
    this.currentQualityBadge = '';
    this.durationSec = Math.max(1, track.durationSec > 0 ? track.durationSec : 36.0);
    this.currentTimeSec = Math.min(this.durationSec, initialPos);
    this.playbackRate = Math.max(0.5, Math.min(2.5, rate));
    this.isPlaying = autoPlay;
    this.inlineLyrics = extractInlineLyricPreview(track);
    this.activePalette = this.resolvePaletteForTrack(track);
    void this.extractAndApplyDynamicPalette(track, sessionId);
    this.chineseScriptMode = this.chineseScriptModeForTrack(track);
    this.loadLyricsForTrack(track, false);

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

    // Priority 0: 本地离线文件（飞行模式零流量秒开）
    const localPath = this.resolveLocalAudioPath(track);
    if (localPath !== undefined) {
      this.currentQualityBadge = track.downloadedQuality ?? '离线';
      void this.audio.loadLocalFile(localPath, this.durationSec, initialPos, autoPlay, this.playbackRate);
    } else if (track.backend === 'local' && (track.previewUrl === undefined || track.previewUrl.length === 0)) {
      // Priority 1: 内置 TTML 演示时钟
      this.currentQualityBadge = '演示';
      void this.audio.loadDemoClock(this.durationSec, initialPos, autoPlay, this.playbackRate);
    } else {
      // Priority 2: 在线多源直连解析（网易云 / 播客 / B 站 DASH / QQ / 酷狗 / Bridge）
      void this.resolveAndPlayOnlineTrack(track, sessionId, initialPos, autoPlay, this.playbackRate);
    }

    if (autoPlay) {
      void this.bgRunning.ensureAudioPlaybackRunning();
    } else {
      this.bgRunning.scheduleReleaseAfterIdle();
    }
    this.syncAVSessionState();
  }

  private async resolveAndPlayOnlineTrack(
    track: TrackItem,
    sessionId: number,
    initialPos: number,
    autoPlay: boolean,
    rate: number
  ): Promise<void> {
    this.playbackStatus = AudioPlaybackState.LOADING;
    try {
      let resolved = await this.musicHub.resolveTrackStream(track, {
        neteaseQuality: this.neteaseQuality,
        qqQuality: this.qqQuality,
        kugouQuality: this.kugouQuality,
        bilibiliQuality: this.bilibiliQuality,
        allowFallback: true,
        enabledBackends: this.sourcePolicy.enabledPlaybackBackends
      });
      if (sessionId !== this.playbackSessionId) { return; }

      // 若原生直连未拿到流且用户配置了电脑桥接服务，则优雅回退至 Bridge
      if (resolved === undefined && this.bridgeHost.length > 0) {
        const bridge = new BridgeAPIClient(this.bridgeHost);
        const bridged = await bridge.resolveTrackStream(track, true);
        if (sessionId !== this.playbackSessionId) { return; }
        if (bridged !== undefined) {
          resolved = {
            url: bridged.url,
            backupUrls: bridged.backupUrls,
            ext: bridged.ext,
            mimeType: bridged.mimeType,
            qualityLabel: bridged.qualityLabel,
            bitrateKbps: bridged.bitrateKbps,
            isTrial: bridged.isTrial,
            headers: bridged.headers,
            fallbackUsed: true,
            fallbackReason: '已通过电脑桥接服务解析音轨'
          };
        }
      }

      if (resolved === undefined) {
        if (track.previewUrl !== undefined && track.previewUrl.length > 0) {
          this.currentQualityBadge = '试听';
          await this.audio.loadStreamUrl({
            url: track.previewUrl,
            expectedDurationSec: this.durationSec,
            initialPositionSec: initialPos,
            autoPlay,
            playbackRate: rate
          });
          return;
        }
        this.isPlaying = false;
        this.playbackStatus = AudioPlaybackState.FAILED;
        this.showTransientBanner('未能获取到有效音频直链（可能需要登录或受版权限制）');
        this.syncAVSessionState();
        return;
      }

      this.currentQualityBadge = resolved.qualityLabel;
      if (resolved.fallbackReason !== undefined && resolved.fallbackReason.length > 0) {
        this.showTransientBanner(resolved.fallbackReason);
      }
      await this.audio.loadStreamUrl({
        url: resolved.url,
        headers: resolved.headers,
        backupUrls: resolved.backupUrls,
        expectedDurationSec: this.durationSec,
        initialPositionSec: initialPos,
        autoPlay,
        playbackRate: rate
      });
    } catch (err) {
      if (sessionId !== this.playbackSessionId) { return; }
      this.isPlaying = false;
      this.playbackStatus = AudioPlaybackState.FAILED;
      const msg = err instanceof Error ? err.message : '网络请求异常';
      this.showTransientBanner(`播放解析失败：${msg}`);
      this.syncAVSessionState();
    }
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
    if (this.currentTrack === undefined) { return; }
    const clamped = Math.max(0, Math.min(Math.max(1, this.durationSec), positionSec));
    this.currentTimeSec = clamped;
    this.audio.seek(clamped);
    this.reconcileProgressAnchor(clamped, this.durationSec, this.audio.isClockAdvancing, true);
    this.snapshotActivePlaylistState(true, this.isPlaying, clamped);
    this.syncAVSessionState();
  }

  skipBy(deltaSec: number): void {
    this.seek(this.livePositionSec() + deltaSec);
  }

  playNext(userInitiated: boolean = true): void {
    if (this.queue.length === 0) { return; }
    if (!userInitiated && this.repeatMode === RepeatMode.ONE && this.currentTrack !== undefined) {
      this.seek(0);
      this.togglePlayPause(true);
      return;
    }
    let nextIdx = this.queueIndex + 1;
    if (this.isShuffled && this.queue.length > 1) {
      let pick = Math.floor(Math.random() * this.queue.length);
      if (pick === this.queueIndex) { pick = (pick + 1) % this.queue.length; }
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
    if (this.queue.length === 0) { return; }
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

  // MARK: - Queue Editing

  removeFromQueueAt(index: number): void {
    if (index < 0 || index >= this.queue.length) { return; }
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
    this.playbackSessionId += 1;
    void this.audio.stop();
    this.queue = [];
    this.queueIndex = 0;
    this.currentTrack = undefined;
    this.currentQualityBadge = '';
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
    if (activeId === undefined) { return; }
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

  restorePlaylist(
    playlistId: string,
    forcePlay?: boolean,
    openFullPlayer: boolean = false
  ): void {
    const target = this.playlists.playlist(playlistId);
    if (target === undefined) { return; }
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
      if (openFullPlayer) { this.setPlayerExpanded(true); }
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
    if (target === undefined) { return; }
    const ordered = target.orderedTracks;
    if (orderedIndex < 0 || orderedIndex >= ordered.length) { return; }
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
    if (target === undefined) { return; }
    const ordered = target.orderedTracks;
    if (ordered.length === 0) { return; }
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
    if (this.playlists.activePlaylistId !== playlistId) { return; }
    const pl = this.playlists.playlist(playlistId);
    if (pl === undefined) { return; }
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
    void this.refreshEnabledAccounts();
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
    if (this.currentTrack !== undefined) {
      this.loadLyricsForTrack(this.currentTrack, true);
    }
  }

  setAutoBackfillTranslation(enabled: boolean): void {
    this.autoBackfillTranslation = enabled;
    this.saveSettings();
  }

  lyricSourcePrefForTrack(track?: TrackItem): LyricSourcePref {
    const key = track?.canonicalKey ?? '';
    if (key.length > 0) {
      const override = this.trackLyricPrefs.get(key);
      if (override !== undefined) { return override; }
    }
    return this.lyricSourcePref;
  }

  setTrackLyricSourcePref(track: TrackItem, pref: LyricSourcePref): void {
    if (pref === this.lyricSourcePref) {
      this.trackLyricPrefs.delete(track.canonicalKey);
    } else {
      this.trackLyricPrefs.set(track.canonicalKey, pref);
    }
    this.saveSettings();
    if (this.currentTrack?.canonicalKey === track.canonicalKey) {
      this.loadLyricsForTrack(track, true);
    }
  }

  chineseScriptModeForTrack(track?: TrackItem): ChineseScriptMode {
    const key = track?.canonicalKey ?? '';
    if (key.length === 0) { return ChineseScriptMode.ORIGINAL; }
    return this.trackChineseModes.get(key) ?? ChineseScriptMode.ORIGINAL;
  }

  setTrackChineseScriptMode(track: TrackItem, mode: ChineseScriptMode): void {
    const key = track.canonicalKey;
    if (key.length === 0) { return; }
    if (mode === ChineseScriptMode.ORIGINAL) {
      this.trackChineseModes.delete(key);
    } else {
      this.trackChineseModes.set(key, mode);
    }
    this.saveSettings();
    if (this.currentTrack?.canonicalKey === key) {
      this.chineseScriptMode = mode;
      this.rebuildParsedLyricsFromCurrent(track);
    }
  }

  chineseScriptToggleAction(track?: TrackItem): ChineseScriptToggleAction | undefined {
    if (track === undefined) { return undefined; }
    const defScript = this.currentTrackDefaultChineseScript;
    const curMode = this.chineseScriptModeForTrack(track);
    if (defScript === DetectedChineseScript.NONE && curMode === ChineseScriptMode.ORIGINAL) {
      return undefined;
    }
    const effDefault = defScript === DetectedChineseScript.TRADITIONAL
      ? DetectedChineseScript.TRADITIONAL
      : DetectedChineseScript.SIMPLIFIED;
    const showingTrad = curMode === ChineseScriptMode.TRADITIONAL ||
      (curMode === ChineseScriptMode.ORIGINAL && effDefault === DetectedChineseScript.TRADITIONAL);
    if (showingTrad) {
      return {
        title: '切为简体',
        targetMode: effDefault === DetectedChineseScript.SIMPLIFIED ? ChineseScriptMode.ORIGINAL : ChineseScriptMode.SIMPLIFIED
      };
    }
    return {
      title: '切为繁体',
      targetMode: effDefault === DetectedChineseScript.TRADITIONAL ? ChineseScriptMode.ORIGINAL : ChineseScriptMode.TRADITIONAL
    };
  }

  currentTrackManualGlows(): ManualGlowMark[] {
    const key = this.currentTrack?.canonicalKey ?? '';
    if (key.length === 0) { return []; }
    return this.manualGlowByTrack.get(key) ?? [];
  }

  addManualGlowMark(lineKey: string, phrase: string): void {
    const key = this.currentTrack?.canonicalKey ?? '';
    if (key.length === 0) { return; }
    const mark = new ManualGlowMark(lineKey, phrase.trim());
    const list = (this.manualGlowByTrack.get(key) ?? []).slice();
    for (let i = 0; i < list.length; i++) {
      if (list[i].id === mark.id) { return; }
    }
    list.push(mark);
    this.manualGlowByTrack.set(key, list);
    this.manualGlowRevision += 1;
    this.saveSettings();
  }

  removeManualGlowMark(markId: string): void {
    const key = this.currentTrack?.canonicalKey ?? '';
    if (key.length === 0) { return; }
    const list = (this.manualGlowByTrack.get(key) ?? []).filter((m: ManualGlowMark) => m.id !== markId);
    if (list.length === 0) {
      this.manualGlowByTrack.delete(key);
    } else {
      this.manualGlowByTrack.set(key, list);
    }
    this.manualGlowRevision += 1;
    this.saveSettings();
  }

  clearManualGlowMarks(): void {
    const key = this.currentTrack?.canonicalKey ?? '';
    if (key.length === 0) { return; }
    this.manualGlowByTrack.delete(key);
    this.manualGlowRevision += 1;
    this.saveSettings();
  }

  updateEngineConfig(updater: (cfg: EngineConfig) => void): void {
    const next = this.engineConfig.clone();
    updater(next);
    this.engineConfig = next;
    this.lyricRevision += 1;
    this.saveSettings();
  }

  resetEngineConfig(): void {
    this.engineConfig = EngineConfig.createDefault();
    this.lyricRevision += 1;
    this.saveSettings();
    this.showTransientBanner('已恢复默认舞台物理参数');
  }

  loadLyricsForTrack(track: TrackItem, force: boolean): void {
    const sid = ++this.lyricSessionId;
    if (track.isPodcastEpisode) {
      this.parsedLyrics = [];
      this.currentLyricContent = '';
      this.currentTranslationLrc = undefined;
      this.lyricSourceLabel = '播客';
      this.lyricStatusText = '播客单集 · 请在节目页查看简介';
      this.lyricRevision += 1;
      return;
    }

    // 优先 0ms 秒出内嵌歌词（内置 TTML 验收曲目 / 本地外挂歌词）
    if (!force && track.inlineLyricContent !== undefined && track.inlineLyricContent.trim().length > 0) {
      this.currentLyricFormat = track.inlineLyricFormat ?? LyricFormat.TTML;
      this.currentLyricContent = track.inlineLyricContent;
      this.currentTranslationLrc = track.inlineTranslationLrc;
      this.lyricSourceLabel = '内嵌 TTML 逐字';
      this.lyricStatusText = '逐字同步 · 内嵌 TTML';
      this.rebuildParsedLyricsFromCurrent(track);
      return;
    }

    this.parsedLyrics = [];
    this.currentLyricContent = '';
    this.currentTranslationLrc = undefined;
    this.lyricSourceLabel = '';
    this.lyricStatusText = '多源逐字歌词竞速中…';
    this.lyricRevision += 1;

    void this.resolveLyricsAsync(track, sid, force);
  }

  private async resolveLyricsAsync(track: TrackItem, sid: number, force: boolean): Promise<void> {
    let queryTrack = track;
    if (track.backend === 'bilibili') {
      const cleaned = BilibiliService.cleanedLyricQuery(track.title, track.artist);
      queryTrack = track.clone();
      queryTrack.title = cleaned.title;
      queryTrack.artist = cleaned.artist;
    }

    const pref = this.lyricSourcePrefForTrack(track);
    const providers = this.sourcePolicy.allowedLyricPlatformProviders;
    const backfill = this.autoBackfillTranslation;

    const res: AutoLyricsResponse = await this.lyricsService.resolveAutoLyricsForTrack(queryTrack, {
      sourcePref: pref,
      storefront: this.storefront,
      autoBackfillTranslation: backfill,
      deferTranslationBackfill: true,
      force,
      lyricProviders: providers
    });

    if (sid !== this.lyricSessionId || this.currentTrack?.canonicalKey !== track.canonicalKey) {
      return;
    }

    if (res.found && res.content !== undefined && res.content.length > 0) {
      this.currentLyricFormat = res.format ?? LyricFormat.TTML;
      this.currentLyricContent = res.content;
      this.currentTranslationLrc = res.translationLrc;
      this.lyricSourceLabel = res.source ?? this.currentLyricFormat.toUpperCase();
      this.lyricStatusText = res.syllableSynced === true
        ? `逐字同步 · ${this.lyricSourceLabel}`
        : `逐行同步 · ${this.lyricSourceLabel}`;
      this.rebuildParsedLyricsFromCurrent(track);
      this.refreshCacheUsage();

      // 两阶段无阻塞补译：外文逐字词已先上屏，后台静默补全网易云中文翻译
      if (backfill && NativeLyricsService.shouldAttemptTranslationBackfill(res, backfill)) {
        const updated = await this.lyricsService.backfillTranslationIfNeeded(
          res,
          queryTrack,
          pref,
          this.storefront,
          backfill
        );
        if (
          updated !== undefined &&
          sid === this.lyricSessionId &&
          this.currentTrack?.canonicalKey === track.canonicalKey &&
          updated.content !== undefined &&
          updated.content.length > 0
        ) {
          this.currentLyricFormat = updated.format ?? this.currentLyricFormat;
          this.currentLyricContent = updated.content;
          this.currentTranslationLrc = updated.translationLrc;
          this.lyricSourceLabel = updated.source ?? this.lyricSourceLabel;
          this.lyricStatusText = updated.syllableSynced === true
            ? `逐字同步 · ${this.lyricSourceLabel}`
            : `逐行同步 · ${this.lyricSourceLabel}`;
          this.rebuildParsedLyricsFromCurrent(track);
        }
      }
    } else if (res.instrumental === true) {
      this.lyricSourceLabel = '纯音乐';
      this.lyricStatusText = '纯音乐，请欣赏';
      this.lyricRevision += 1;
    } else {
      this.lyricSourceLabel = '';
      this.lyricStatusText = '暂未找到匹配歌词';
      this.lyricRevision += 1;
    }
  }

  private rebuildParsedLyricsFromCurrent(track: TrackItem): void {
    const raw = this.currentLyricContent;
    if (raw.trim().length === 0) {
      this.parsedLyrics = [];
      this.lyricRevision += 1;
      return;
    }
    this.currentTrackDefaultChineseScript = detectDefaultChineseScript(
      raw,
      this.currentLyricFormat,
      this.currentTranslationLrc,
      `${track.title} ${track.artist}`
    );
    const lines = LyricParser.parseAuto(raw, this.currentLyricFormat);
    LyricParser.attachTranslationLrc(lines, this.currentTranslationLrc);
    LyricParser.applyChineseScript(lines, this.chineseScriptModeForTrack(track));
    this.parsedLyrics = lines;
    this.lyricRevision += 1;

    // 同步至 HarmonyOS AVSession 系统桌面歌词
    const desktopLrc = LyricParser.toDesktopLrc(lines, this.showTranslation);
    if (desktopLrc.length > 0) {
      void this.avSession.updateMetadata(track, this.durationSec, desktopLrc);
    }
  }

  setCacheLimitOption(option: MediaCacheLimitOption): void {
    this.cacheLimitOption = option;
    this.cacheConfig.setLimitOption(option);
    this.artworkCache.enforceDiskBudget();
    this.refreshCacheUsage();
  }

  refreshCacheUsage(): void {
    this.cacheUsage = this.cacheConfig.measureUsage();
  }

  clearArtworkCache(): void {
    this.cacheConfig.clearArtworkCache();
    this.artworkCache.clearMemoryIndex();
    this.refreshCacheUsage();
    this.showTransientBanner('已清理离线封面缓存');
  }

  downloadTracks(tracks: TrackItem[], groupTitle?: string): number {
    const added = this.downloads.enqueue(tracks, groupTitle);
    if (added > 0) {
      this.showTransientBanner(`已加入 ${added} 项下载队列`);
    } else {
      this.showTransientBanner('所选曲目均已离线下载或已在队列中');
    }
    return added;
  }

  private collectProtectedArtworkUrls(): Set<string> {
    const urls = new Set<string>();
    for (let i = 0; i < this.library.favorites.length; i++) {
      if (this.library.favorites[i].artworkUrl.length > 0) {
        urls.add(this.library.favorites[i].artworkUrl);
      }
    }
    for (let i = 0; i < this.library.recent.length; i++) {
      if (this.library.recent[i].artworkUrl.length > 0) {
        urls.add(this.library.recent[i].artworkUrl);
      }
    }
    for (let p = 0; p < this.playlists.playlists.length; p++) {
      const tracks = this.playlists.playlists[p].tracks;
      for (let t = 0; t < tracks.length; t++) {
        if (tracks[t].artworkUrl.length > 0) { urls.add(tracks[t].artworkUrl); }
      }
    }
    for (let d = 0; d < this.downloads.records.length; d++) {
      if (this.downloads.records[d].track.artworkUrl.length > 0) {
        urls.add(this.downloads.records[d].track.artworkUrl);
      }
    }
    for (let l = 0; l < this.localAudio.tracks.length; l++) {
      if (this.localAudio.tracks[l].artworkUrl.length > 0) {
        urls.add(this.localAudio.tracks[l].artworkUrl);
      }
    }
    return urls;
  }

  setWiFiTransferOpen(open: boolean): void {
    this.isWiFiTransferOpen = open;
    this.updateKeepScreenOnState();
  }

  async importAudioFromSystemPicker(mode: 'audio' | 'documents' | 'folder' = 'documents'): Promise<LocalImportReport | undefined> {
    if (this.abilityContext === undefined) {
      this.showTransientBanner('未获取应用上下文，请重试');
      return undefined;
    }
    try {
      let uris: string[] = [];
      if (mode === 'audio') {
        const audioPicker = new picker.AudioViewPicker(this.abilityContext);
        const opts = new picker.AudioSelectOptions();
        opts.maxSelectNumber = 200;
        uris = await audioPicker.select(opts);
      } else {
        const docPicker = new picker.DocumentViewPicker(this.abilityContext);
        const opts = new picker.DocumentSelectOptions();
        opts.maxSelectNumber = 200;
        opts.selectMode = mode === 'folder' ? picker.DocumentSelectMode.FOLDER : picker.DocumentSelectMode.FILE;
        if (mode !== 'folder') {
          opts.fileSuffixFilters = ['音频文件|.mp3,.flac,.m4a,.wav,.aac,.ogg,.opus,.aiff,.aif,.alac,.mp4'];
        }
        uris = await docPicker.select(opts);
      }
      if (uris.length === 0) { return undefined; }
      const report = await this.localAudio.importSources(uris);
      this.showTransientBanner(report.summaryText);
      this.refreshCacheUsage();
      return report;
    } catch (err) {
      const msg = err instanceof Error ? err.message : '已取消文件选取';
      this.showTransientBanner(msg);
      return undefined;
    }
  }

  async importAndPlayExternalUri(uri: string): Promise<void> {
    const trimmed = uri.trim();
    if (trimmed.length === 0) { return; }
    const report = await this.localAudio.importSources([trimmed]);
    if (report.resolvedTracks.length > 0) {
      const first = report.resolvedTracks[0];
      this.playTrack(first, {
        queue: this.localAudio.tracks.length > 0 ? this.localAudio.tracks : [first],
        index: Math.max(0, this.localAudio.tracks.findIndex((t: TrackItem) => t.canonicalKey === first.canonicalKey)),
        openFullPlayer: true,
        autoPlay: true
      });
      this.showTransientBanner(report.importedTracks.length > 0 ? `已导入并播放「${first.title}」` : `正在播放「${first.title}」`);
      return;
    }
    // 若外部只读 URI 无法拷贝，降级为直接播放临时引用
    const cleanPath = trimmed.startsWith('file://') ? trimmed.substring(7) : trimmed;
    const segments = cleanPath.split('/');
    const fileName = segments.length > 0 ? segments[segments.length - 1] : '本地音频';
    const dotIdx = fileName.lastIndexOf('.');
    const title = dotIdx > 0 ? fileName.substring(0, dotIdx) : fileName;
    const fallbackTrack = new TrackItem({
      id: `local:open:${Date.now()}`,
      rawId: cleanPath,
      backend: 'local',
      title,
      artist: '本地音频',
      album: '',
      durationSec: 0,
      artworkUrl: '',
      localFileRelativePath: cleanPath
    });
    this.playTrack(fallbackTrack, {
      queue: [fallbackTrack],
      index: 0,
      openFullPlayer: true,
      autoPlay: true
    });
  }

  async exportLibraryBackupWithPicker(): Promise<boolean> {
    if (this.abilityContext === undefined) {
      this.showTransientBanner('未获取应用上下文');
      return false;
    }
    try {
      const docPicker = new picker.DocumentViewPicker(this.abilityContext);
      const opts = new picker.DocumentSaveOptions();
      opts.newFileNames = ['lumia-library-backup.json'];
      const uris = await docPicker.save(opts);
      if (uris.length === 0) { return false; }
      const json = this.library.exportBackupJson();
      const encoder = new util.TextEncoder();
      const encoded = encoder.encodeInto(json);
      const copy = new Uint8Array(encoded.byteLength);
      copy.set(encoded);
      const f = fileIo.openSync(uris[0], fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.TRUNC);
      try {
        fileIo.writeSync(f.fd, copy.buffer);
        fileIo.fsyncSync(f.fd);
      } finally {
        fileIo.closeSync(f);
      }
      this.showTransientBanner(`已导出资料库备份（${this.library.favorites.length} 首收藏）`);
      return true;
    } catch {
      this.showTransientBanner('导出备份已取消');
      return false;
    }
  }

  async importLibraryBackupWithPicker(): Promise<boolean> {
    if (this.abilityContext === undefined) {
      this.showTransientBanner('未获取应用上下文');
      return false;
    }
    try {
      const docPicker = new picker.DocumentViewPicker(this.abilityContext);
      const opts = new picker.DocumentSelectOptions();
      opts.maxSelectNumber = 1;
      opts.selectMode = picker.DocumentSelectMode.FILE;
      opts.fileSuffixFilters = ['JSON 备份|.json'];
      const uris = await docPicker.select(opts);
      if (uris.length === 0) { return false; }
      const f = fileIo.openSync(uris[0], fileIo.OpenMode.READ_ONLY);
      let rawText = '';
      try {
        const st = fileIo.statSync(f.fd);
        const cap = Math.min(Math.max(1, st.size), 20 * 1024 * 1024);
        const buf = new ArrayBuffer(cap);
        const n = fileIo.readSync(f.fd, buf);
        const decoder = util.TextDecoder.create('utf-8', { ignoreBOM: true });
        rawText = decoder.decodeToString(new Uint8Array(buf, 0, Math.max(0, n)));
      } finally {
        fileIo.closeSync(f);
      }
      const res = this.library.importBackupJson(rawText, false);
      if (res.ok) {
        this.showTransientBanner(`已合并 ${res.addedFavorites} 首收藏与 ${res.addedRecent} 条记录`);
        return true;
      }
      this.showTransientBanner(res.errorMessage ?? '备份文件格式无效');
      return false;
    } catch {
      this.showTransientBanner('导入备份已取消');
      return false;
    }
  }

  private async precacheOwnedArtworks(): Promise<void> {
    const tracks: TrackItem[] = [
      ...this.library.favorites,
      ...this.library.recent,
      ...this.downloads.completedRecords.map((r) => r.track)
    ];
    for (let p = 0; p < this.playlists.playlists.length; p++) {
      const plTracks = this.playlists.playlists[p].tracks;
      for (let i = 0; i < plTracks.length; i++) { tracks.push(plTracks[i]); }
    }
    const fetched = await this.artworkCache.precacheTracks(tracks, 60);
    if (fetched > 0) {
      this.refreshCacheUsage();
    }
  }

  private async extractAndApplyDynamicPalette(track: TrackItem, sessionId: number): Promise<void> {
    const url = track.artworkUrl.trim();
    if (!url.startsWith('http://') && !url.startsWith('https://') && !url.startsWith('file://')) {
      return;
    }
    const palette = await this.artworkCache.extractPalette(url);
    if (sessionId === this.playbackSessionId && this.currentTrack?.canonicalKey === track.canonicalKey) {
      this.activePalette = palette;
      this.refreshCacheUsage();
    }
  }

  clearLyricCache(): void {
    this.cacheConfig.clearLyricCache();
    this.lyricsService.clearMemoryCache();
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

  async testBridgeConnection(): Promise<string> {
    const client = new BridgeAPIClient(this.bridgeHost);
    const status = await client.checkHealth();
    this.showTransientBanner(status.message);
    return status.message;
  }

  recordSearchQuery(query: string): void {
    const trimmed = query.trim();
    if (trimmed.length === 0) { return; }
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
    this.downloads.flushPendingWrites();
    this.localAudio.flushPendingWrites();
    await this.wifiServer.stop();
    await this.audio.release();
    await this.avSession.destroy();
    await this.bgRunning.stopRunningNow();
  }

  // MARK: - Internal Helpers

  private bindAudioEngineCallbacks(): void {
    this.audio.callbacks = {
      onTimeUpdate: (pos: number, dur: number, playingIntent: boolean) => {
        this.currentTimeSec = pos;
        if (dur > 0) { this.durationSec = dur; }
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
    const isFav = this.currentTrack !== undefined ? this.isTrackLiked(this.currentTrack) : false;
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
      (this.isWiFiTransferOpen || (this.isPlayerExpanded && this.playerLayout === PlayerLayout.LYRICS && this.isPlaying));
    if (shouldKeepOn === this.lastScreenKeepOn) { return; }
    this.lastScreenKeepOn = shouldKeepOn;
    if (this.keepScreenOnHandler !== undefined) {
      this.keepScreenOnHandler(shouldKeepOn);
    }
  }

  private resolveLocalAudioPath(track: TrackItem): string | undefined {
    const fromLocalStore = this.localAudio.filePathForTrack(track);
    if (fromLocalStore !== undefined) { return fromLocalStore; }
    const rel = track.localFileRelativePath;
    if (rel !== undefined && rel.trim().length > 0) {
      const full = rel.startsWith('/') ? rel : `${this.storageDir}/${rel}`;
      try {
        if (fileIo.accessSync(full)) { return full; }
      } catch {
        // fall through to downloaded audio lookup
      }
    }
    return this.downloads.localAudioFilePath(track);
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
    if (res.text === undefined) { return; }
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

      if (parsed.lyricSourcePref === LyricSourcePref.TTML) { this.lyricSourcePref = LyricSourcePref.TTML; }
      else if (parsed.lyricSourcePref === LyricSourcePref.QQ) { this.lyricSourcePref = LyricSourcePref.QQ; }
      else if (parsed.lyricSourcePref === LyricSourcePref.KUGOU) { this.lyricSourcePref = LyricSourcePref.KUGOU; }
      else if (parsed.lyricSourcePref === LyricSourcePref.NETEASE) { this.lyricSourcePref = LyricSourcePref.NETEASE; }
      else if (parsed.lyricSourcePref === LyricSourcePref.SODA) { this.lyricSourcePref = LyricSourcePref.SODA; }
      else if (parsed.lyricSourcePref === LyricSourcePref.LRCLIB) { this.lyricSourcePref = LyricSourcePref.LRCLIB; }

      if (typeof parsed.autoBackfillTranslation === 'boolean') {
        this.autoBackfillTranslation = parsed.autoBackfillTranslation;
      }
      if (parsed.engineConfig !== undefined) {
        this.engineConfig = new EngineConfig(parsed.engineConfig);
      }
      if (parsed.trackLyricPrefs !== undefined) {
        const keys = Object.keys(parsed.trackLyricPrefs);
        for (let i = 0; i < keys.length; i++) {
          this.trackLyricPrefs.set(keys[i], parsed.trackLyricPrefs[keys[i]] as LyricSourcePref);
        }
      }
      if (parsed.trackChineseModes !== undefined) {
        const keys = Object.keys(parsed.trackChineseModes);
        for (let i = 0; i < keys.length; i++) {
          this.trackChineseModes.set(keys[i], parsed.trackChineseModes[keys[i]] as ChineseScriptMode);
        }
      }
      if (parsed.manualGlowByTrack !== undefined) {
        const keys = Object.keys(parsed.manualGlowByTrack);
        for (let i = 0; i < keys.length; i++) {
          const arr = parsed.manualGlowByTrack[keys[i]];
          if (Array.isArray(arr)) {
            this.manualGlowByTrack.set(
              keys[i],
              arr.map((m: ManualGlowMarkData) => new ManualGlowMark(m.lineKey, m.phrase))
            );
          }
        }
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
    const trackLyricObj: Record<string, string> = {};
    this.trackLyricPrefs.forEach((v: LyricSourcePref, k: string) => { trackLyricObj[k] = v; });
    const trackScriptObj: Record<string, string> = {};
    this.trackChineseModes.forEach((v: ChineseScriptMode, k: string) => { trackScriptObj[k] = v; });
    const manualGlowObj: Record<string, ManualGlowMarkData[]> = {};
    this.manualGlowByTrack.forEach((list: ManualGlowMark[], k: string) => {
      manualGlowObj[k] = list.map((m: ManualGlowMark) => m.toJSON());
    });

    const data: SettingsSnapshotData = {
      sourcePolicy: this.sourcePolicy.toJSON(),
      neteaseQuality: this.neteaseQuality,
      qqQuality: this.qqQuality,
      kugouQuality: this.kugouQuality,
      bilibiliQuality: this.bilibiliQuality,
      lyricSourcePref: this.lyricSourcePref,
      autoBackfillTranslation: this.autoBackfillTranslation,
      stageRendererBackend: this.stageRendererBackend,
      stageRenderProfile: this.stageRenderProfile,
      engineConfig: this.engineConfig.toJSON(),
      hapticMode: this.hapticMode,
      searchHistory: this.searchHistory,
      desktopLyricEnabled: this.desktopLyricEnabled,
      bridgeHost: this.bridgeHost,
      trackLyricPrefs: trackLyricObj,
      trackChineseModes: trackScriptObj,
      manualGlowByTrack: manualGlowObj
    };
    this.settingsWriter.writeImmediate(JSON.stringify(data, null, 2));
  }
}
