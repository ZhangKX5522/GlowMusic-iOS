/**
 * Lumia HarmonyOS 核心曲目与目录模型
 * 字段命名 1:1 对齐 iOS Lumia v4.5.0 JSON CodingKeys，确保备份与数据完全互通。
 */

export enum AppTab {
  LIBRARY = 'library',
  PLAYLISTS = 'playlists',
  HOME = 'home',
  SEARCH = 'search'
}

export const ALL_APP_TABS: AppTab[] = [
  AppTab.LIBRARY,
  AppTab.PLAYLISTS,
  AppTab.HOME,
  AppTab.SEARCH
];

export function getAppTabTitle(tab: AppTab): string {
  switch (tab) {
    case AppTab.LIBRARY:
      return '资料库';
    case AppTab.PLAYLISTS:
      return '播放列表';
    case AppTab.HOME:
      return '发现';
    case AppTab.SEARCH:
      return '搜索';
  }
}

export function getAppTabIndex(tab: AppTab): number {
  switch (tab) {
    case AppTab.LIBRARY:
      return 0;
    case AppTab.PLAYLISTS:
      return 1;
    case AppTab.HOME:
      return 2;
    case AppTab.SEARCH:
      return 3;
  }
}

export function appTabFromIndex(index: number): AppTab {
  switch (index) {
    case 0:
      return AppTab.LIBRARY;
    case 1:
      return AppTab.PLAYLISTS;
    case 2:
      return AppTab.HOME;
    case 3:
      return AppTab.SEARCH;
    default:
      return AppTab.LIBRARY;
  }
}

export enum SearchSourceFilter {
  ALL = 'all',
  NETEASE = 'netease',
  QQ = 'qq',
  KUGOU = 'kugou',
  BILIBILI = 'bilibili',
  ITUNES = 'itunes'
}

export const CONCRETE_SEARCH_PLATFORMS: SearchSourceFilter[] = [
  SearchSourceFilter.NETEASE,
  SearchSourceFilter.QQ,
  SearchSourceFilter.KUGOU,
  SearchSourceFilter.BILIBILI,
  SearchSourceFilter.ITUNES
];

export function getSearchSourceLabel(filter: SearchSourceFilter): string {
  switch (filter) {
    case SearchSourceFilter.ALL:
      return '全平台';
    case SearchSourceFilter.NETEASE:
      return '网易云';
    case SearchSourceFilter.QQ:
      return 'QQ 音乐';
    case SearchSourceFilter.KUGOU:
      return '酷狗概念版';
    case SearchSourceFilter.BILIBILI:
      return '哔哩哔哩';
    case SearchSourceFilter.ITUNES:
      return 'Apple Music';
  }
}

export enum SearchEntityScope {
  ALL = 'all',
  SONGS_AND_ARTISTS = 'songsAndArtists',
  SONGS_ONLY = 'songsOnly'
}

export enum StorefrontCode {
  US = 'us',
  CN = 'cn',
  HK = 'hk',
  TW = 'tw',
  JP = 'jp',
  KR = 'kr',
  GB = 'gb',
  SG = 'sg'
}

export function getStorefrontLabel(code: StorefrontCode): string {
  switch (code) {
    case StorefrontCode.US:
      return 'US 美区';
    case StorefrontCode.CN:
      return 'CN 国区';
    case StorefrontCode.HK:
      return 'HK 港区';
    case StorefrontCode.TW:
      return 'TW 台区';
    case StorefrontCode.JP:
      return 'JP 日区';
    case StorefrontCode.KR:
      return 'KR 韩区';
    case StorefrontCode.GB:
      return 'GB 英区';
    case StorefrontCode.SG:
      return 'SG 新加坡';
  }
}

export enum LyricSourcePref {
  AUTO = 'auto',
  TTML = 'ttml',
  QQ = 'qq',
  KUGOU = 'kugou',
  NETEASE = 'netease',
  SODA = 'soda',
  LRCLIB = 'lrclib'
}

export function getLyricSourceLabel(pref: LyricSourcePref): string {
  switch (pref) {
    case LyricSourcePref.AUTO:
      return '自动最优';
    case LyricSourcePref.TTML:
      return 'TTML 精校逐字';
    case LyricSourcePref.QQ:
      return 'QQ 音乐 QRC';
    case LyricSourcePref.KUGOU:
      return '酷狗 KRC';
    case LyricSourcePref.NETEASE:
      return '网易云 YRC';
    case LyricSourcePref.SODA:
      return '汽水音乐';
    case LyricSourcePref.LRCLIB:
      return 'LRCLIB';
  }
}

export function getLyricSourceShortLabel(pref: LyricSourcePref): string {
  switch (pref) {
    case LyricSourcePref.AUTO:
      return '自动';
    case LyricSourcePref.TTML:
      return 'TTML';
    case LyricSourcePref.QQ:
      return 'QQ';
    case LyricSourcePref.KUGOU:
      return '酷狗';
    case LyricSourcePref.NETEASE:
      return '网易云';
    case LyricSourcePref.SODA:
      return '汽水';
    case LyricSourcePref.LRCLIB:
      return 'LRC';
  }
}

export enum LyricEngineMode {
  AUTO = 'auto',
  NATIVE_FIRST = 'nativeFirst',
  BRIDGE_ONLY = 'bridgeOnly'
}

export function getLyricEngineModeLabel(mode: LyricEngineMode): string {
  switch (mode) {
    case LyricEngineMode.AUTO:
      return '智能路由';
    case LyricEngineMode.NATIVE_FIRST:
      return '原生直连优先';
    case LyricEngineMode.BRIDGE_ONLY:
      return '仅使用 Bridge';
  }
}

export enum ChineseScriptMode {
  ORIGINAL = 'original',
  SIMPLIFIED = 'simplified',
  TRADITIONAL = 'traditional'
}

export function getChineseScriptLabel(mode: ChineseScriptMode): string {
  switch (mode) {
    case ChineseScriptMode.ORIGINAL:
      return '保持原样';
    case ChineseScriptMode.SIMPLIFIED:
      return '转为简体中文';
    case ChineseScriptMode.TRADITIONAL:
      return '转为繁体中文';
  }
}

export function getChineseScriptShortLabel(mode: ChineseScriptMode): string {
  switch (mode) {
    case ChineseScriptMode.ORIGINAL:
      return '原样';
    case ChineseScriptMode.SIMPLIFIED:
      return '简体';
    case ChineseScriptMode.TRADITIONAL:
      return '繁体';
  }
}

export enum DetectedChineseScript {
  SIMPLIFIED = 'simplified',
  TRADITIONAL = 'traditional',
  NONE = 'none'
}

export enum StageRendererBackend {
  NATIVE_GLES = 'gles3',
  ARKWEB = 'webgl2'
}

export function getStageRendererLabel(backend: StageRendererBackend): string {
  switch (backend) {
    case StageRendererBackend.NATIVE_GLES:
      return 'OpenGL ES 120Hz';
    case StageRendererBackend.ARKWEB:
      return 'ArkWeb 60Hz';
  }
}

export enum StageRenderProfile {
  BALANCED = 'balanced',
  COOL = 'cool',
  ULTRA = 'ultra'
}

export interface StageRenderMetrics {
  label: string;
  dprCap: number;
  activeFps: number;
  idleFps: number;
}

export function getStageRenderMetrics(profile: StageRenderProfile): StageRenderMetrics {
  switch (profile) {
    case StageRenderProfile.BALANCED:
      return { label: '均衡流畅', dprCap: 1.75, activeFps: 120, idleFps: 10 };
    case StageRenderProfile.COOL:
      return { label: '超凉续航', dprCap: 1.35, activeFps: 60, idleFps: 8 };
    case StageRenderProfile.ULTRA:
      return { label: '原画极清', dprCap: 2.50, activeFps: 120, idleFps: 15 };
  }
}

export enum NetEaseQuality {
  STANDARD = 'standard',
  EXHIGH = 'exhigh',
  LOSSLESS = 'lossless',
  HIRES = 'hires'
}

export const ALL_NETEASE_QUALITIES: NetEaseQuality[] = [
  NetEaseQuality.STANDARD,
  NetEaseQuality.EXHIGH,
  NetEaseQuality.LOSSLESS,
  NetEaseQuality.HIRES
];

export function getNetEaseQualityLabel(q: NetEaseQuality): string {
  switch (q) {
    case NetEaseQuality.STANDARD:
      return '标准 128k';
    case NetEaseQuality.EXHIGH:
      return '极高 320k';
    case NetEaseQuality.LOSSLESS:
      return '无损 FLAC';
    case NetEaseQuality.HIRES:
      return 'Hi-Res';
  }
}

export enum QQQuality {
  M4A = 'm4a',
  MP3_128 = 'mp3_128',
  MP3_320 = 'mp3_320',
  FLAC = 'flac'
}

export function getQQQualityLabel(q: QQQuality): string {
  switch (q) {
    case QQQuality.M4A:
      return '标准 M4A';
    case QQQuality.MP3_128:
      return '标准 128k';
    case QQQuality.MP3_320:
      return 'HQ 320k';
    case QQQuality.FLAC:
      return 'SQ 无损 FLAC';
  }
}

export enum KugouQuality {
  MP3_128 = 'mp3_128',
  MP3_320 = 'mp3_320',
  FLAC = 'flac'
}

export function getKugouQualityLabel(q: KugouQuality): string {
  switch (q) {
    case KugouQuality.MP3_128:
      return '标准 128k';
    case KugouQuality.MP3_320:
      return 'HQ 320k';
    case KugouQuality.FLAC:
      return 'SQ 无损 FLAC';
  }
}

export enum BilibiliQuality {
  STANDARD_64K = 'standard64k',
  HIGH_132K = 'high132k',
  HIGH_192K = 'high192k',
  HIRES = 'hires'
}

export function getBilibiliQualityLabel(q: BilibiliQuality): string {
  switch (q) {
    case BilibiliQuality.STANDARD_64K:
      return '流畅 64k';
    case BilibiliQuality.HIGH_132K:
      return '标准 132k';
    case BilibiliQuality.HIGH_192K:
      return '高品 192k';
    case BilibiliQuality.HIRES:
      return 'Hi-Res 无损';
  }
}

export function getBilibiliDashAudioId(q: BilibiliQuality): number {
  switch (q) {
    case BilibiliQuality.STANDARD_64K:
      return 30216;
    case BilibiliQuality.HIGH_132K:
      return 30232;
    case BilibiliQuality.HIGH_192K:
      return 30280;
    case BilibiliQuality.HIRES:
      return 30251;
  }
}

export enum RepeatMode {
  OFF = 'off',
  ALL = 'all',
  ONE = 'one'
}

export function getNextRepeatMode(mode: RepeatMode): RepeatMode {
  switch (mode) {
    case RepeatMode.OFF:
      return RepeatMode.ALL;
    case RepeatMode.ALL:
      return RepeatMode.ONE;
    case RepeatMode.ONE:
      return RepeatMode.OFF;
  }
}

export function parseRepeatMode(raw: string | undefined): RepeatMode {
  if (raw === RepeatMode.ALL) {
    return RepeatMode.ALL;
  }
  if (raw === RepeatMode.ONE) {
    return RepeatMode.ONE;
  }
  return RepeatMode.OFF;
}

export enum LyricFormat {
  TTML = 'ttml',
  YRC = 'yrc',
  LRC = 'lrc'
}

export enum TrackMediaKind {
  SONG = 'song',
  PODCAST_EPISODE = 'podcastEpisode',
  LOCAL_AUDIO = 'localAudio'
}

export enum PlayerLayout {
  COVER = 'cover',
  LYRICS = 'lyrics'
}

export interface TrackOriginData {
  provider: string;
  namespace: string;
  songID: string;
  storefront?: string;
}

/**
 * 固定来源曲目身份：无论播放时如何跨平台容灾换源、换词或补全资料，远端收藏写入永远绑定此原始身份。
 */
export class TrackOrigin {
  provider: string;
  namespace: string;
  songID: string;
  storefront?: string;

  constructor(provider: string, namespace: string, songID: string, storefront?: string) {
    this.provider = provider;
    this.namespace = namespace;
    this.songID = songID;
    this.storefront = storefront;
  }

  get strictKey(): string {
    const sf = (this.storefront ?? '').toLowerCase();
    return `${this.provider.toLowerCase()}:${this.namespace.toLowerCase()}:${sf}:${this.songID}`;
  }

  get isStrictRemoteWritable(): boolean {
    const sid = this.songID.trim();
    if (sid.length === 0) {
      return false;
    }
    const lowerSid = sid.toLowerCase();
    if (
      lowerSid.startsWith('itunes:') ||
      lowerSid.startsWith('smtc:') ||
      lowerSid.startsWith('demo:') ||
      lowerSid.startsWith('local:')
    ) {
      return false;
    }
    switch (this.provider.toLowerCase()) {
      case 'netease':
        return this.namespace === 'song_id' && /^\d+$/.test(sid);
      case 'qq':
        return (
          (this.namespace === 'song_mid' || this.namespace === 'song_id') &&
          !sid.includes('|') &&
          !sid.includes(':')
        );
      case 'kugou':
        return this.namespace === 'hash' && sid.length >= 16 && !sid.includes('|') && !sid.includes(':');
      default:
        return false;
    }
  }

  equals(other: TrackOrigin | undefined): boolean {
    if (!other) {
      return false;
    }
    return this.strictKey === other.strictKey;
  }

  clone(): TrackOrigin {
    return new TrackOrigin(this.provider, this.namespace, this.songID, this.storefront);
  }

  toJSON(): TrackOriginData {
    const out: TrackOriginData = {
      provider: this.provider,
      namespace: this.namespace,
      songID: this.songID
    };
    if (this.storefront !== undefined) {
      out.storefront = this.storefront;
    }
    return out;
  }

  static fromJSON(data: TrackOriginData | undefined): TrackOrigin | undefined {
    if (!data) {
      return undefined;
    }
    const provider = typeof data.provider === 'string' ? data.provider : '';
    const namespace = typeof data.namespace === 'string' ? data.namespace : '';
    const songID = typeof data.songID === 'string' ? data.songID : '';
    const storefront = typeof data.storefront === 'string' ? data.storefront : undefined;
    return new TrackOrigin(provider, namespace, songID, storefront);
  }
}

export interface TrackItemData {
  id: string;
  rawId?: string;
  mediaMid?: string;
  qqSongId?: string;
  backend?: string;
  title: string;
  artist?: string;
  album?: string;
  durationSec?: number;
  artworkUrl?: string;
  previewUrl?: string;
  appleMusicUrl?: string;
  trackViewUrl?: string;
  traits?: string[];
  key?: string;
  addedAt?: number;
  playedAt?: number;
  artistId?: string;
  albumId?: string;
  discNumber?: number;
  trackNumber?: number;
  isrc?: string;
  origin?: TrackOriginData;
  kugouFileId?: string;
  isPlayable?: boolean;
  kugouHqHash?: string;
  kugouSqHash?: string;
  kugouAlbumId?: string;
  kugouAlbumAudioId?: string;
  bilibiliCid?: number;
  inlineLyricFormat?: string;
  inlineLyricContent?: string;
  inlineTranslationLrc?: string;
  manualGlowTrackKey?: string;
  mediaKind?: string;
  podcastRadioId?: string;
  podcastProgramId?: string;
  podcastShowName?: string;
  episodeDescription?: string;
  publishTimeMs?: number;
  serialNumber?: number;
  programFeeType?: number;
  isPurchased?: boolean;
  localFileRelativePath?: string;
  fileSizeBytes?: number;
  downloadedQuality?: string;
}

/**
 * 统一曲目模型，1:1 兼容 iOS / Desktop `TrackItem` 字段与持久化 JSON。
 */
export class TrackItem {
  id: string;
  rawId: string;
  mediaMid?: string;
  qqSongId?: string;
  backend: string;
  title: string;
  artist: string;
  album: string;
  durationSec: number;
  artworkUrl: string;
  previewUrl?: string;
  appleMusicUrl?: string;
  trackViewUrl?: string;
  traits?: string[];
  key?: string;
  addedAt?: number;
  playedAt?: number;

  artistId?: string;
  albumId?: string;
  discNumber?: number;
  trackNumber?: number;
  isrc?: string;
  origin?: TrackOrigin;
  kugouFileId?: string;
  isPlayable?: boolean;

  kugouHqHash?: string;
  kugouSqHash?: string;
  kugouAlbumId?: string;
  kugouAlbumAudioId?: string;
  bilibiliCid?: number;

  inlineLyricFormat?: LyricFormat;
  inlineLyricContent?: string;
  inlineTranslationLrc?: string;
  manualGlowTrackKey?: string;

  mediaKind?: TrackMediaKind;
  podcastRadioId?: string;
  podcastProgramId?: string;
  podcastShowName?: string;
  episodeDescription?: string;
  publishTimeMs?: number;
  serialNumber?: number;
  programFeeType?: number;
  isPurchased?: boolean;
  localFileRelativePath?: string;
  fileSizeBytes?: number;
  downloadedQuality?: string;

  constructor(data: TrackItemData) {
    this.id = data.id;
    this.rawId = (data.rawId && data.rawId.length > 0) ? data.rawId : data.id;
    this.mediaMid = data.mediaMid;
    this.qqSongId = data.qqSongId;
    this.backend = (data.backend && data.backend.length > 0) ? data.backend : 'local';
    this.title = data.title;
    this.artist = data.artist ?? '';
    this.album = data.album ?? '';
    const dur = data.durationSec ?? 0;
    this.durationSec = Number.isFinite(dur) && dur >= 0 ? dur : 0;
    this.artworkUrl = data.artworkUrl ?? '';
    this.previewUrl = data.previewUrl;
    this.appleMusicUrl = data.appleMusicUrl;
    this.trackViewUrl = data.trackViewUrl;
    this.traits = data.traits ? data.traits.slice() : undefined;
    this.key = data.key;
    this.addedAt = data.addedAt;
    this.playedAt = data.playedAt;
    this.artistId = data.artistId;
    this.albumId = data.albumId;
    this.discNumber = data.discNumber;
    this.trackNumber = data.trackNumber;
    this.isrc = data.isrc;
    this.origin = TrackOrigin.fromJSON(data.origin);
    this.kugouFileId = data.kugouFileId;
    this.isPlayable = data.isPlayable;
    this.kugouHqHash = data.kugouHqHash;
    this.kugouSqHash = data.kugouSqHash;
    this.kugouAlbumId = data.kugouAlbumId;
    this.kugouAlbumAudioId = data.kugouAlbumAudioId;
    this.bilibiliCid = data.bilibiliCid;
    this.inlineLyricFormat = parseLyricFormat(data.inlineLyricFormat);
    this.inlineLyricContent = data.inlineLyricContent;
    this.inlineTranslationLrc = data.inlineTranslationLrc;
    this.manualGlowTrackKey = data.manualGlowTrackKey;
    this.mediaKind = parseTrackMediaKind(data.mediaKind);
    this.podcastRadioId = data.podcastRadioId;
    this.podcastProgramId = data.podcastProgramId;
    this.podcastShowName = data.podcastShowName;
    this.episodeDescription = data.episodeDescription;
    this.publishTimeMs = data.publishTimeMs;
    this.serialNumber = data.serialNumber;
    this.programFeeType = data.programFeeType;
    this.isPurchased = data.isPurchased;
    this.localFileRelativePath = data.localFileRelativePath;
    this.fileSizeBytes = data.fileSizeBytes;
    this.downloadedQuality = data.downloadedQuality;
  }

  get resolvedMediaKind(): TrackMediaKind {
    if (this.mediaKind !== undefined) {
      return this.mediaKind;
    }
    if (this.id.startsWith('ne-ep:') || (this.podcastProgramId !== undefined && this.podcastProgramId.length > 0)) {
      return TrackMediaKind.PODCAST_EPISODE;
    }
    if (
      this.localFileRelativePath !== undefined &&
      this.localFileRelativePath.length > 0 &&
      this.backend === 'local'
    ) {
      return TrackMediaKind.LOCAL_AUDIO;
    }
    return TrackMediaKind.SONG;
  }

  get isPodcastEpisode(): boolean {
    return this.resolvedMediaKind === TrackMediaKind.PODCAST_EPISODE;
  }

  get isLocalAudioFile(): boolean {
    return this.resolvedMediaKind === TrackMediaKind.LOCAL_AUDIO;
  }

  get isLikelyPaidRestrictedPodcast(): boolean {
    return this.isPodcastEpisode && (this.programFeeType ?? 0) > 0 && this.isPurchased !== true;
  }

  get canonicalKey(): string {
    if (this.key !== undefined && this.key.length > 0) {
      return this.key;
    }
    if (this.id.length > 0) {
      return this.id;
    }
    return `${this.backend}:${this.title.toLowerCase()}|${this.artist.toLowerCase()}`;
  }

  get normalizedMatchKey(): string {
    return `${this.title.trim().toLowerCase()}|${this.artist.trim().toLowerCase()}`;
  }

  get resolvedOrigin(): TrackOrigin {
    if (this.origin !== undefined && this.origin.songID.length > 0) {
      return this.origin;
    }
    if (this.isPodcastEpisode) {
      const pid = (this.podcastProgramId && this.podcastProgramId.length > 0) ? this.podcastProgramId : this.rawId;
      return new TrackOrigin('netease', 'program_id', pid);
    }
    const b = this.backend.toLowerCase();
    const cleanedRaw = this.rawId.trim();
    switch (b) {
      case 'netease': {
        const sid = cleanedRaw.replace(/^(?:ne-song:|ne:|netease:)/i, '');
        return new TrackOrigin('netease', 'song_id', sid);
      }
      case 'qq': {
        const mid = cleanedRaw.replace(/^(?:qq-song:|qq:)/i, '');
        return new TrackOrigin('qq', 'song_mid', mid);
      }
      case 'kugou': {
        const hash = cleanedRaw.replace(/^kugou:/i, '').toLowerCase();
        return new TrackOrigin('kugou', 'hash', hash);
      }
      case 'bilibili': {
        const bvid = cleanedRaw.replace(/^(?:bili:|bilibili:)/i, '');
        return new TrackOrigin('bilibili', 'bvid', bvid);
      }
      case 'itunes':
      case 'apple_music': {
        const cid = cleanedRaw.replace(/^(?:itunes:|apple:|am:)/i, '');
        const ns = (/^\d+$/.test(cid) && cid.length > 0) ? 'catalog_id' : 'local';
        return new TrackOrigin(b, ns, cid);
      }
      default:
        return new TrackOrigin(b, 'local', this.canonicalKey);
    }
  }

  get backendBadge(): string {
    if (this.isPodcastEpisode) {
      return '播客';
    }
    if (this.isLocalAudioFile) {
      return '本地音频';
    }
    switch (this.backend) {
      case 'netease':
        return '网易云';
      case 'qq':
        return 'QQ';
      case 'kugou':
        return '酷狗概念版';
      case 'bilibili':
        return '哔哩哔哩';
      case 'itunes':
      case 'smtc':
      case 'apple_music':
        return 'Apple Music';
      case 'local':
        return '演示';
      default:
        return this.backend.toUpperCase();
    }
  }

  clone(): TrackItem {
    return TrackItem.fromJSON(this.toJSON());
  }

  toJSON(): TrackItemData {
    const out: TrackItemData = {
      id: this.id,
      rawId: this.rawId,
      backend: this.backend,
      title: this.title,
      artist: this.artist,
      album: this.album,
      durationSec: this.durationSec,
      artworkUrl: this.artworkUrl
    };
    if (this.mediaMid !== undefined) { out.mediaMid = this.mediaMid; }
    if (this.qqSongId !== undefined) { out.qqSongId = this.qqSongId; }
    if (this.previewUrl !== undefined) { out.previewUrl = this.previewUrl; }
    if (this.appleMusicUrl !== undefined) { out.appleMusicUrl = this.appleMusicUrl; }
    if (this.trackViewUrl !== undefined) { out.trackViewUrl = this.trackViewUrl; }
    if (this.traits !== undefined) { out.traits = this.traits.slice(); }
    if (this.key !== undefined) { out.key = this.key; }
    if (this.addedAt !== undefined) { out.addedAt = this.addedAt; }
    if (this.playedAt !== undefined) { out.playedAt = this.playedAt; }
    if (this.artistId !== undefined) { out.artistId = this.artistId; }
    if (this.albumId !== undefined) { out.albumId = this.albumId; }
    if (this.discNumber !== undefined) { out.discNumber = this.discNumber; }
    if (this.trackNumber !== undefined) { out.trackNumber = this.trackNumber; }
    if (this.isrc !== undefined) { out.isrc = this.isrc; }
    if (this.origin !== undefined) { out.origin = this.origin.toJSON(); }
    if (this.kugouFileId !== undefined) { out.kugouFileId = this.kugouFileId; }
    if (this.isPlayable !== undefined) { out.isPlayable = this.isPlayable; }
    if (this.kugouHqHash !== undefined) { out.kugouHqHash = this.kugouHqHash; }
    if (this.kugouSqHash !== undefined) { out.kugouSqHash = this.kugouSqHash; }
    if (this.kugouAlbumId !== undefined) { out.kugouAlbumId = this.kugouAlbumId; }
    if (this.kugouAlbumAudioId !== undefined) { out.kugouAlbumAudioId = this.kugouAlbumAudioId; }
    if (this.bilibiliCid !== undefined) { out.bilibiliCid = this.bilibiliCid; }
    if (this.inlineLyricFormat !== undefined) { out.inlineLyricFormat = this.inlineLyricFormat; }
    if (this.inlineLyricContent !== undefined) { out.inlineLyricContent = this.inlineLyricContent; }
    if (this.inlineTranslationLrc !== undefined) { out.inlineTranslationLrc = this.inlineTranslationLrc; }
    if (this.manualGlowTrackKey !== undefined) { out.manualGlowTrackKey = this.manualGlowTrackKey; }
    if (this.mediaKind !== undefined) { out.mediaKind = this.mediaKind; }
    if (this.podcastRadioId !== undefined) { out.podcastRadioId = this.podcastRadioId; }
    if (this.podcastProgramId !== undefined) { out.podcastProgramId = this.podcastProgramId; }
    if (this.podcastShowName !== undefined) { out.podcastShowName = this.podcastShowName; }
    if (this.episodeDescription !== undefined) { out.episodeDescription = this.episodeDescription; }
    if (this.publishTimeMs !== undefined) { out.publishTimeMs = this.publishTimeMs; }
    if (this.serialNumber !== undefined) { out.serialNumber = this.serialNumber; }
    if (this.programFeeType !== undefined) { out.programFeeType = this.programFeeType; }
    if (this.isPurchased !== undefined) { out.isPurchased = this.isPurchased; }
    if (this.localFileRelativePath !== undefined) { out.localFileRelativePath = this.localFileRelativePath; }
    if (this.fileSizeBytes !== undefined) { out.fileSizeBytes = this.fileSizeBytes; }
    if (this.downloadedQuality !== undefined) { out.downloadedQuality = this.downloadedQuality; }
    return out;
  }

  static fromJSON(data: TrackItemData): TrackItem {
    return new TrackItem(data);
  }
}

function parseLyricFormat(raw: string | undefined): LyricFormat | undefined {
  if (raw === LyricFormat.TTML) { return LyricFormat.TTML; }
  if (raw === LyricFormat.YRC) { return LyricFormat.YRC; }
  if (raw === LyricFormat.LRC) { return LyricFormat.LRC; }
  return undefined;
}

function parseTrackMediaKind(raw: string | undefined): TrackMediaKind | undefined {
  if (raw === TrackMediaKind.SONG) { return TrackMediaKind.SONG; }
  if (raw === TrackMediaKind.PODCAST_EPISODE) { return TrackMediaKind.PODCAST_EPISODE; }
  if (raw === TrackMediaKind.LOCAL_AUDIO) { return TrackMediaKind.LOCAL_AUDIO; }
  return undefined;
}

export interface CatalogCard {
  id: string;
  kind: string;
  backend: string;
  title: string;
  subtitle: string;
  description?: string;
  badge?: string;
  artworkUrl: string;
  trackCount?: number;
  appleMusicUrl?: string;
}

export interface CatalogShelf {
  id: string;
  title: string;
  subtitle?: string;
  cards: CatalogCard[];
  tracks: TrackItem[];
}

export interface CatalogDetail {
  id: string;
  kind: string;
  backend: string;
  title: string;
  subtitle: string;
  description: string;
  artworkUrl: string;
  tracks: TrackItem[];
}

export interface ArtistProfile {
  id: string;
  backend: string;
  name: string;
  avatarUrl: string;
  bio: string;
  topTracks: TrackItem[];
  albums: CatalogCard[];
}

export interface AlbumProfile {
  id: string;
  backend: string;
  title: string;
  artist: string;
  artistId?: string;
  releaseDate: string;
  artworkUrl: string;
  description: string;
  tracks: TrackItem[];
}

/**
 * 6 色暗丝绒流光调色板（对齐 iOS AlbumPalette）
 */
export class AlbumPalette {
  colors: string[];
  accentHex: string;

  constructor(colors: string[], accentHex: string) {
    this.colors = colors.slice();
    this.accentHex = accentHex;
  }

  static defaultVelvet(): AlbumPalette {
    return new AlbumPalette(
      ['#1C1B33', '#30234A', '#192B44', '#3D223C', '#141D2E', '#2B3252'],
      '#FF5A78'
    );
  }
}

export function formatTimeMMSS(seconds: number): string {
  const safe = Math.max(0, Number.isFinite(seconds) ? Math.floor(seconds) : 0);
  const hours = Math.floor(safe / 3600);
  const mins = Math.floor((safe % 3600) / 60);
  const secs = safe % 60;
  const sStr = secs < 10 ? `0${secs}` : `${secs}`;
  if (hours > 0) {
    const mStr = mins < 10 ? `0${mins}` : `${mins}`;
    return `${hours}:${mStr}:${sStr}`;
  }
  return `${mins}:${sStr}`;
}
