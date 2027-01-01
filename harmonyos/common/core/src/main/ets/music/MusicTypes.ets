import { CatalogCard, SearchSourceFilter, TrackItem } from '../models/TrackModels';

export interface DirectStream {
  url: string;
  backupUrls: string[];
  ext: string;
  mimeType: string;
  qualityLabel: string;
  bitrateKbps: number;
  isTrial: boolean;
  headers: Record<string, string>;
  expectedSizeBytes?: number;
  fee?: number;
}

export interface ResolvedDirectPlayback {
  url: string;
  backupUrls: string[];
  ext: string;
  mimeType: string;
  qualityLabel: string;
  bitrateKbps: number;
  isTrial: boolean;
  headers: Record<string, string>;
  fallbackUsed: boolean;
  fallbackReason?: string;
}

export enum DownloadResolveStatus {
  READY = 'ready',
  RESTRICTED = 'restricted',
  FAILED = 'failed'
}

export interface DownloadResolveOutcome {
  status: DownloadResolveStatus;
  stream?: DirectStream;
  reason?: string;
}

export interface CatalogSearchBucket {
  songs: TrackItem[];
  playlists: CatalogCard[];
  albums: CatalogCard[];
  artists: CatalogCard[];
}

export function emptySearchBucket(): CatalogSearchBucket {
  return { songs: [], playlists: [], albums: [], artists: [] };
}

export interface CatalogSearchSourceUpdate {
  platform: SearchSourceFilter;
  bucket: CatalogSearchBucket;
  succeeded: boolean;
  errorMessage?: string;
}

export interface CatalogSearchPlatformBuckets {
  netease?: CatalogSearchBucket;
  qq?: CatalogSearchBucket;
  kugou?: CatalogSearchBucket;
  bilibili?: CatalogSearchBucket;
  itunes?: CatalogSearchBucket;
}

export interface CatalogSearchResult {
  backend: string;
  songs: TrackItem[];
  playlists: CatalogCard[];
  albums: CatalogCard[];
  artists: CatalogCard[];
  byPlatform: CatalogSearchPlatformBuckets;
}

export function emptyCatalogSearchResult(backend: string = 'netease'): CatalogSearchResult {
  return {
    backend,
    songs: [],
    playlists: [],
    albums: [],
    artists: [],
    byPlatform: {}
  };
}

export interface QRStartResponse {
  ok: boolean;
  key?: string;
  mode?: string;
  qrUrl?: string;
  qrImageBase64?: string;
  message?: string;
  error?: string;
}

export interface QRPollResponse {
  ok: boolean;
  code: number;
  message: string;
  loggedIn: boolean;
  error?: string;
}

export interface NetEaseAccountInfo {
  loggedIn: boolean;
  uid: number;
  nickname: string;
  avatarUrl: string;
  isVip: boolean;
  vipLabel: string;
  message: string;
}

export function emptyNetEaseAccount(): NetEaseAccountInfo {
  return {
    loggedIn: false,
    uid: 0,
    nickname: '',
    avatarUrl: '',
    isVip: false,
    vipLabel: '',
    message: '未登录'
  };
}

export interface QQAccountInfo {
  loggedIn: boolean;
  uin: string;
  nickname: string;
  avatarUrl: string;
  hasKey: boolean;
  message: string;
}

export function emptyQQAccount(): QQAccountInfo {
  return {
    loggedIn: false,
    uin: '',
    nickname: '',
    avatarUrl: '',
    hasKey: false,
    message: '未登录'
  };
}

export interface KugouAccountInfo {
  loggedIn: boolean;
  userid: string;
  nickname: string;
  avatarUrl: string;
  isVip: boolean;
  vipLabel: string;
  message: string;
}

export function emptyKugouAccount(): KugouAccountInfo {
  return {
    loggedIn: false,
    userid: '',
    nickname: '',
    avatarUrl: '',
    isVip: false,
    vipLabel: '',
    message: '未登录'
  };
}

export interface BilibiliAccountInfo {
  loggedIn: boolean;
  mid: string;
  nickname: string;
  avatarUrl: string;
  isVip: boolean;
  vipLabel: string;
  message: string;
}

export function emptyBilibiliAccount(): BilibiliAccountInfo {
  return {
    loggedIn: false,
    mid: '',
    nickname: '',
    avatarUrl: '',
    isVip: false,
    vipLabel: '',
    message: '未登录'
  };
}

export function mimeTypeForAudioExt(ext: string): string {
  switch (ext.toLowerCase()) {
    case 'flac':
      return 'audio/flac';
    case 'mp3':
      return 'audio/mpeg';
    case 'm4a':
    case 'mp4':
    case 'aac':
      return 'audio/mp4';
    case 'ogg':
      return 'audio/ogg';
    case 'wav':
      return 'audio/wav';
    default:
      return 'audio/mpeg';
  }
}

export function normalizeTrackToken(raw: string): string {
  return raw
    .toLowerCase()
    .replace(/[（(][^）)]*[）)]/g, ' ')
    .replace(/[【\[][^】\]]*[】\]]/g, ' ')
    .replace(/[^\p{L}\p{N}]+/gu, '')
    .trim();
}

/**
 * 跨平台曲目匹配打分器（用于流媒体跨源容灾与 iTunes 封面/元数据匹配）。
 */
export function rankBestTrackMatches(target: TrackItem, candidates: TrackItem[]): TrackItem[] {
  const targetTitle = normalizeTrackToken(target.title);
  const targetArtist = normalizeTrackToken(target.artist);
  const scored: [TrackItem, number][] = [];

  for (let i = 0; i < candidates.length; i++) {
    const c = candidates[i];
    const ct = normalizeTrackToken(c.title);
    const ca = normalizeTrackToken(c.artist);
    let score = 0;

    if (ct === targetTitle && targetTitle.length > 0) {
      score += 60;
    } else if (targetTitle.length > 0 && (ct.includes(targetTitle) || targetTitle.includes(ct))) {
      score += 36;
    }

    if (targetArtist.length > 0 && ca.length > 0) {
      if (ca === targetArtist || ca.includes(targetArtist) || targetArtist.includes(ca)) {
        score += 30;
      }
    }

    if (target.durationSec > 10 && c.durationSec > 10) {
      const diff = Math.abs(target.durationSec - c.durationSec);
      if (diff <= 3) {
        score += 18;
      } else if (diff <= 8) {
        score += 10;
      } else if (diff > 45) {
        score -= 20;
      }
    }

    score -= Math.min(8, i * 0.5);
    scored.push([c, score]);
  }

  scored.sort((a: [TrackItem, number], b: [TrackItem, number]) => b[1] - a[1]);
  return scored.filter((pair: [TrackItem, number]) => pair[1] >= 28).map((pair: [TrackItem, number]) => pair[0]);
}
