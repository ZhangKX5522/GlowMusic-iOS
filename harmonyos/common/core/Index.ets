export const LUMIA_CORE_VERSION: string = '4.5.0';

// Models
export {
  AlbumPalette,
  AlbumProfile,
  ALL_APP_TABS,
  ALL_NETEASE_QUALITIES,
  AppTab,
  appTabFromIndex,
  ArtistProfile,
  BilibiliQuality,
  CatalogCard,
  CatalogDetail,
  CatalogShelf,
  ChineseScriptMode,
  CONCRETE_SEARCH_PLATFORMS,
  DetectedChineseScript,
  formatTimeMMSS,
  getAppTabIndex,
  getAppTabTitle,
  getBilibiliDashAudioId,
  getBilibiliQualityLabel,
  getChineseScriptLabel,
  getChineseScriptShortLabel,
  getKugouQualityLabel,
  getLyricEngineModeLabel,
  getLyricSourceLabel,
  getLyricSourceShortLabel,
  getNetEaseQualityLabel,
  getNextRepeatMode,
  getQQQualityLabel,
  getSearchSourceLabel,
  getStageRendererLabel,
  getStageRenderMetrics,
  getStorefrontLabel,
  KugouQuality,
  LyricEngineMode,
  LyricFormat,
  LyricSourcePref,
  NetEaseQuality,
  parseRepeatMode,
  PlayerLayout,
  QQQuality,
  RepeatMode,
  SearchEntityScope,
  SearchSourceFilter,
  StageRendererBackend,
  StageRenderMetrics,
  StageRenderProfile,
  StorefrontCode,
  TrackItem,
  TrackItemData,
  TrackMediaKind,
  TrackOrigin,
  TrackOriginData
} from './src/main/ets/models/TrackModels';

export {
  AudioSourcePolicy,
  AudioSourcePolicyData,
  getSyncPlatformAccentHex,
  getSyncPlatformLabel,
  SyncPlatform
} from './src/main/ets/models/SourcePolicy';

export {
  ALL_PLAYLIST_KINDS,
  ALL_TRACK_SORT_ORDERS,
  getPlaylistKindLabel,
  getTrackSortOrderLabel,
  parsePlaylistKind,
  parseTrackSortOrder,
  PlaylistPlaybackSnapshot,
  PlaylistPlaybackSnapshotData,
  PlaylistsPersistenceBundle,
  PlaylistsPersistenceBundleData,
  ResolvedSavedTrack,
  TrackSortOrder,
  UserPlaylist,
  UserPlaylistData,
  UserPlaylistKind
} from './src/main/ets/models/PlaylistModels';

export {
  PodcastEpisodePage,
  PodcastHomeSection,
  PodcastSearchResult,
  PodcastShow,
  PodcastShowData
} from './src/main/ets/models/PodcastModels';

export {
  DownloadedRecord,
  DownloadedRecordData,
  DownloadSettings,
  DownloadSettingsData,
  DownloadsPersistenceBundleData,
  DownloadTaskState,
  getDownloadStateLabel,
  isDownloadStateActiveOrPending
} from './src/main/ets/models/DownloadModels';

export {
  BILINGUAL_SHOWCASE_TTML,
  BILINGUAL_TRANSLATION,
  BuiltInDemoTracks,
  EngineConfig,
  EngineConfigData,
  FLUID_VELVET_PRESETS,
  FluidVelvetPreset,
  getZhTriggerModeLabel,
  HANDOFF_TRANSLATION,
  HANDOFF_TTML,
  ManualGlowMark,
  ManualGlowMarkData,
  ZhTriggerMode
} from './src/main/ets/models/EngineConfigModel';

export {
  LibraryBackupBundle,
  LibraryBackupBundleData
} from './src/main/ets/models/LibraryBackupModel';

// Network & Crypto
export {
  buildUrlWithQuery,
  decodeHtmlEntities,
  defaultHttpTransport,
  encodeFormPairs,
  HttpQueryPair,
  HttpRequestParams,
  HttpResponseResult,
  HttpTransport,
  JsonObj,
  parseJsonObject,
  RcpHttpTransport,
  rfc3986Encode,
  upgradeHttpsUrl
} from './src/main/ets/network/HttpClient';

export {
  base64DecodeBytes,
  base64EncodeBytes,
  base64EncodeString,
  calcQqGtk,
  calcQqPtqrToken,
  md5Hex,
  sha256Hex
} from './src/main/ets/network/CryptoUtil';

// Music & Podcast Protocols
export {
  BilibiliAccountInfo,
  CatalogSearchBucket,
  CatalogSearchPlatformBuckets,
  CatalogSearchResult,
  CatalogSearchSourceUpdate,
  DirectStream,
  DownloadResolveOutcome,
  DownloadResolveStatus,
  emptyBilibiliAccount,
  emptyCatalogSearchResult,
  emptyKugouAccount,
  emptyNetEaseAccount,
  emptyQQAccount,
  emptySearchBucket,
  KugouAccountInfo,
  mimeTypeForAudioExt,
  NetEaseAccountInfo,
  normalizeTrackToken,
  QQAccountInfo,
  QRPollResponse,
  QRStartResponse,
  rankBestTrackMatches,
  ResolvedDirectPlayback
} from './src/main/ets/music/MusicTypes';

export {
  NetEasePodcastHomeResult,
  NetEaseQrPollOutcome,
  NeteaseService,
  NetEaseUserLikedTracksResult,
  NetEaseUserPlaylistsResult
} from './src/main/ets/music/NeteaseService';

export {
  BilibiliAccountFavoritesResult,
  BilibiliQrPollOutcome,
  BilibiliService,
  CleanedLyricQuery
} from './src/main/ets/music/BilibiliService';

export {
  QqCookieFields,
  QqService,
  QqUserLibraryPayload
} from './src/main/ets/music/QqService';

export {
  KugouQrPollOutcome,
  KugouService,
  KugouStoredSession,
  KugouUserLibraryPayload
} from './src/main/ets/music/KugouService';

export { AppleCatalogService } from './src/main/ets/music/AppleCatalogService';

export {
  NativeMusicHub,
  StreamResolutionOptions
} from './src/main/ets/music/NativeMusicHub';

export {
  BridgeAPIClient,
  BridgeHealthStatus
} from './src/main/ets/music/BridgeAPIClient';

// Account Mirror & Favorite Sync
export {
  AccountLibraryProvider,
  AccountScope,
  attachLiveSyncProviders,
  FavoriteCoordinator,
  FavoriteSyncProvider,
  FavoriteWriteReceipt,
  FULL_LIBRARY_CAPABILITIES,
  LibraryCapabilities,
  LibraryMirrorStore,
  parseSyncPlatform,
  PlatformLibrarySnapshot,
  PlatformLibrarySnapshotData,
  READ_ONLY_LIBRARY_CAPABILITIES,
  RemoteFavoriteState,
  SyncCoverage
} from './src/main/ets/sync/AccountLibrarySync';

// Storage
export {
  AtomicJsonFileWriter,
  AtomicReadResult,
  AtomicWriteResult,
  FileSystemJsonStorageAdapter,
  InMemoryJsonStorageAdapter,
  JsonStorageAdapter
} from './src/main/ets/storage/AtomicJsonFileWriter';

export {
  AssetCredentialStore,
  CredentialBackend,
  HarmonyAssetBackend,
  InMemoryCredentialBackend
} from './src/main/ets/storage/AssetCredentialStore';

export {
  ALL_MEDIA_CACHE_LIMITS,
  CacheDirectoryUsage,
  formatBytesCompact,
  getArtworkBudgetBytes,
  getLyricBudgetBytes,
  getMediaCacheLimitLabel,
  MediaCacheConfig,
  MediaCacheLimitOption,
  parseMediaCacheLimit
} from './src/main/ets/storage/MediaCacheConfig';

export {
  ArtworkUpdatePair,
  BackupImportSummary,
  LibraryStore
} from './src/main/ets/storage/LibraryStore';

export { PlaylistStore } from './src/main/ets/storage/PlaylistStore';

// Audio & System Control
export {
  DisplayTimeComponents,
  monotonicTimeSec,
  PlaybackProgressAnchor
} from './src/main/ets/audio/PlaybackProgressAnchor';

export {
  ALL_HAPTIC_MODES,
  getHapticModeLabel,
  HapticFeedbackMode,
  HapticsManager
} from './src/main/ets/audio/HapticsManager';

export { BackgroundRunningCoordinator } from './src/main/ets/audio/BackgroundRunningCoordinator';

export {
  AVSessionCommandCallbacks,
  AVSessionCoordinator
} from './src/main/ets/audio/AVSessionCoordinator';

export {
  AudioEngine,
  AudioEngineCallbacks,
  AudioPlaybackState,
  PlaybackSourceMode,
  StreamLoadRequest
} from './src/main/ets/audio/AudioEngine';

// Player Coordinator
export {
  ChineseScriptToggleAction,
  extractInlineLyricPreview,
  PlayerStore,
  PlayTrackOptions,
  SimpleLyricPreviewLine
} from './src/main/ets/player/PlayerStore';

// Phase 4: Multi-Source Lyrics Crypto, Models, Parser, Matcher, Racing & 120Hz Physics
export {
  buildNeteaseEapiParams,
  cleanSongText,
  containsCjkHan,
  containsJapaneseKana,
  convertChineseScript,
  decodeKrcBase64,
  decodeQqQrcHex,
  decodeTextUtf8OrGbk,
  decodeXmlEntities,
  detectDefaultChineseScript,
  encodeQqQrcBlocksForTest,
  escapeXml,
  inflateZlib,
  neteaseEapiEncryptHex,
  toSimplifiedChinese,
  toTraditionalChinese
} from './src/main/ets/lyrics/LyricCrypto';

export {
  AutoLyricsResponse,
  LangTag,
  LongNoteConstants,
  LyricLine,
  LyricRole,
  LyricSearchCandidate,
  LyricSearchPlan,
  LyricSongQuery,
  LyricSyllable,
  LyricUnicode,
  ParsedLyricLine,
  ParsedLyricsResult,
  ParsedLyricWord,
  RawLyricPayload
} from './src/main/ets/lyrics/LyricModels';

export {
  LyricParser,
  ManualGlowLineChoice,
  ManualGlowMarkState,
  ManualGlowOccurrence,
  ManualGlowResolver
} from './src/main/ets/lyrics/LyricParser';

export {
  BackfillTtmlResult,
  LyricMatcher,
  NormalizedTrackQuery
} from './src/main/ets/lyrics/LyricMatcher';

export {
  NativeLyricsService,
  ResolveLyricsOptions
} from './src/main/ets/lyrics/NativeLyricsService';

export {
  AppleLineChangeSpring,
  CascadeSpringScrollEngine,
  InterludeDotsState,
  LineSpringState,
  LongNoteEngine,
  LongNoteEval,
  LongNoteGroup,
  LyricSweep,
  OrdinaryLiftSpring,
  paletteHexToRgb12,
  resolveManualGlowsForLines,
  SweepAnchor,
  SweepRun,
  SweepSpan
} from './src/main/ets/stage/LyricStagePhysics';

// Phase 5: Persistent Offline Artwork Cache, 6-Color Palette, Background Downloads & LiveView
export {
  ArtworkCacheManager,
  ArtworkDiskFileEntry,
  BinaryCacheAdapter,
  DecodedArtworkRgba,
  FileSystemBinaryCacheAdapter,
  InMemoryBinaryCacheAdapter,
  RgbTriplet
} from './src/main/ets/media/ArtworkCacheManager';

export {
  BatchDownloadLiveSnapshot,
  LiveViewCoordinator
} from './src/main/ets/download/LiveViewCoordinator';

export {
  ActiveTransferHandle,
  DownloadManager,
  DownloadStreamResolver,
  DownloadTransferBackend,
  DownloadTransferCallbacks,
  DownloadTransferRequest
} from './src/main/ets/download/DownloadManager';

// Phase 6: Local Audio Library Core & Zero-Dependency LAN Wi-Fi Transfer Server
export {
  ALL_LOCAL_TRACK_SORT_ORDERS,
  extractBaseFileName,
  extractFileExtension,
  getLocalTrackSortOrderLabel,
  HarmonyLocalAudioIoAdapter,
  InMemoryLocalAudioIoAdapter,
  LocalAudioIoAdapter,
  LocalAudioMetadata,
  LocalAudioStore,
  LocalImportReport,
  LocalTrackSortOrder,
  parseFallbackFilenameMeta,
  SUPPORTED_LOCAL_AUDIO_EXTS
} from './src/main/ets/local/LocalAudioStore';

export {
  buildRawHttpResponseBytes,
  HttpResponsePayload,
  ParsedHttpRequestHead,
  WiFiFinalizeResponse,
  WiFiHttpConnectionHooks,
  WiFiHttpRequestStream,
  WiFiTransferEvent,
  WiFiTransferServer
} from './src/main/ets/local/WiFiTransferServer';
