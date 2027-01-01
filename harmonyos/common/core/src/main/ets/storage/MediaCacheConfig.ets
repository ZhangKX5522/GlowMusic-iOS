import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { fileIo } from '@kit.CoreFileKit';

/**
 * 用户可配置的封面与歌词本地缓存上限（1:1 对齐 iOS MediaCacheLimitOption）
 */
export enum MediaCacheLimitOption {
  MB_100 = 104_857_600,
  MB_256 = 268_435_456,
  MB_512 = 536_870_912,
  GB_1 = 1_073_741_824,
  GB_2 = 2_147_483_648,
  UNLIMITED = 0
}

export const ALL_MEDIA_CACHE_LIMITS: MediaCacheLimitOption[] = [
  MediaCacheLimitOption.MB_100,
  MediaCacheLimitOption.MB_256,
  MediaCacheLimitOption.MB_512,
  MediaCacheLimitOption.GB_1,
  MediaCacheLimitOption.GB_2,
  MediaCacheLimitOption.UNLIMITED
];

export function getMediaCacheLimitLabel(option: MediaCacheLimitOption): string {
  switch (option) {
    case MediaCacheLimitOption.MB_100:
      return '100 MB';
    case MediaCacheLimitOption.MB_256:
      return '256 MB';
    case MediaCacheLimitOption.MB_512:
      return '512 MB';
    case MediaCacheLimitOption.GB_1:
      return '1 GB';
    case MediaCacheLimitOption.GB_2:
      return '2 GB';
    case MediaCacheLimitOption.UNLIMITED:
      return '无限制';
  }
}

export function parseMediaCacheLimit(rawBytes: number): MediaCacheLimitOption {
  switch (rawBytes) {
    case MediaCacheLimitOption.MB_100:
      return MediaCacheLimitOption.MB_100;
    case MediaCacheLimitOption.MB_256:
      return MediaCacheLimitOption.MB_256;
    case MediaCacheLimitOption.MB_512:
      return MediaCacheLimitOption.MB_512;
    case MediaCacheLimitOption.GB_1:
      return MediaCacheLimitOption.GB_1;
    case MediaCacheLimitOption.GB_2:
      return MediaCacheLimitOption.GB_2;
    case MediaCacheLimitOption.UNLIMITED:
      return MediaCacheLimitOption.UNLIMITED;
    default:
      return MediaCacheLimitOption.MB_512;
  }
}

/**
 * 封面缓存预算（总上限 85%，最低保底 32 MB）
 */
export function getArtworkBudgetBytes(option: MediaCacheLimitOption): number {
  if (option === MediaCacheLimitOption.UNLIMITED) {
    return Number.MAX_SAFE_INTEGER;
  }
  return Math.max(32 * 1024 * 1024, Math.floor(option * 0.85));
}

/**
 * 歌词缓存预算（总上限 15%，最低保底 16 MB）
 */
export function getLyricBudgetBytes(option: MediaCacheLimitOption): number {
  if (option === MediaCacheLimitOption.UNLIMITED) {
    return Number.MAX_SAFE_INTEGER;
  }
  return Math.max(16 * 1024 * 1024, Math.floor(option * 0.15));
}

export function formatBytesCompact(bytes: number): string {
  const safe = Math.max(0, Number.isFinite(bytes) ? bytes : 0);
  if (safe < 1024) {
    return `${Math.round(safe)} B`;
  }
  if (safe < 1024 * 1024) {
    return `${(safe / 1024).toFixed(1)} KB`;
  }
  if (safe < 1024 * 1024 * 1024) {
    return `${(safe / (1024 * 1024)).toFixed(1)} MB`;
  }
  return `${(safe / (1024 * 1024 * 1024)).toFixed(2)} GB`;
}

export interface CacheDirectoryUsage {
  artworkBytes: number;
  artworkFiles: number;
  lyricBytes: number;
  lyricFiles: number;
}

/**
 * 封面与歌词持久缓存配置与统计管理器（基于 `@kit.ArkData` `preferences` 与 `fileIo`）
 */
export class MediaCacheConfig {
  private static readonly PREFS_NAME: string = 'lumia_preferences';
  private static readonly LIMIT_KEY: string = 'lumia.mediaCacheLimitBytes.v1';

  private pref?: preferences.Preferences;
  private currentLimit: MediaCacheLimitOption = MediaCacheLimitOption.MB_512;
  private readonly artworkDir: string;
  private readonly lyricDir: string;

  constructor(baseDir: string, context?: common.Context) {
    this.artworkDir = `${baseDir}/artwork-cache`;
    this.lyricDir = `${baseDir}/lyric-cache`;
    if (context !== undefined) {
      try {
        this.pref = preferences.getPreferencesSync(context, { name: MediaCacheConfig.PREFS_NAME });
        const raw = this.pref.getSync(MediaCacheConfig.LIMIT_KEY, MediaCacheLimitOption.MB_512);
        if (typeof raw === 'number') {
          this.currentLimit = parseMediaCacheLimit(raw);
        }
      } catch {
        this.pref = undefined;
      }
    }
  }

  get limitOption(): MediaCacheLimitOption {
    return this.currentLimit;
  }

  get artworkBudgetBytes(): number {
    return getArtworkBudgetBytes(this.currentLimit);
  }

  get lyricBudgetBytes(): number {
    return getLyricBudgetBytes(this.currentLimit);
  }

  setLimitOption(option: MediaCacheLimitOption): void {
    this.currentLimit = option;
    if (this.pref !== undefined) {
      try {
        this.pref.putSync(MediaCacheConfig.LIMIT_KEY, option);
        this.pref.flush();
      } catch {
        // ignore preference flush failure
      }
    }
  }

  measureUsage(): CacheDirectoryUsage {
    const art = this.measureDir(this.artworkDir);
    const lyr = this.measureDir(this.lyricDir);
    return {
      artworkBytes: art[0],
      artworkFiles: art[1],
      lyricBytes: lyr[0],
      lyricFiles: lyr[1]
    };
  }

  clearArtworkCache(): void {
    this.clearDir(this.artworkDir);
  }

  clearLyricCache(): void {
    this.clearDir(this.lyricDir);
  }

  clearAllCaches(): void {
    this.clearArtworkCache();
    this.clearLyricCache();
  }

  private measureDir(dirPath: string): [number, number] {
    try {
      if (!fileIo.accessSync(dirPath)) {
        return [0, 0];
      }
      const names = fileIo.listFileSync(dirPath);
      let totalBytes = 0;
      let count = 0;
      for (let i = 0; i < names.length; i++) {
        const full = `${dirPath}/${names[i]}`;
        try {
          const stat = fileIo.statSync(full);
          if (stat.isFile()) {
            totalBytes += stat.size;
            count += 1;
          }
        } catch {
          // skip unreadable entry
        }
      }
      return [totalBytes, count];
    } catch {
      return [0, 0];
    }
  }

  private clearDir(dirPath: string): void {
    try {
      if (!fileIo.accessSync(dirPath)) {
        return;
      }
      const names = fileIo.listFileSync(dirPath);
      for (let i = 0; i < names.length; i++) {
        const full = `${dirPath}/${names[i]}`;
        try {
          fileIo.unlinkSync(full);
        } catch {
          // ignore
        }
      }
    } catch {
      // ignore
    }
  }
}
