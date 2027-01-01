import { TrackItem, TrackItemData } from './TrackModels';

export interface LibraryBackupBundleData {
  version?: number;
  app?: string;
  exportedAt?: string;
  favorites?: TrackItemData[];
  recent?: TrackItemData[];
  starredKeys?: string[];
}

/**
 * 与 iOS / Desktop `lumia-library-backup.json` & `am-lyric-library-backup-*.json` 1:1 互通的备份模型。
 */
export class LibraryBackupBundle {
  version: number;
  app: string;
  exportedAt: string;
  favorites: TrackItem[];
  recent: TrackItem[];
  starredKeys?: string[];

  constructor(
    favorites: TrackItem[],
    recent: TrackItem[],
    starredKeys?: string[],
    version: number = 1,
    app: string = 'lumia-harmonyos',
    exportedAt: string = new Date().toISOString()
  ) {
    this.version = version;
    this.app = app;
    this.exportedAt = exportedAt;
    this.favorites = favorites;
    this.recent = recent;
    this.starredKeys = starredKeys;
  }

  restoredStars(): Set<string> {
    if (this.starredKeys !== undefined) {
      return new Set<string>(this.starredKeys);
    }
    const stars = new Set<string>();
    for (let i = 0; i < this.favorites.length; i++) {
      stars.add(this.favorites[i].resolvedOrigin.strictKey);
    }
    return stars;
  }

  toJSON(): LibraryBackupBundleData {
    const out: LibraryBackupBundleData = {
      version: this.version,
      app: this.app,
      exportedAt: this.exportedAt,
      favorites: this.favorites.map((t: TrackItem) => t.toJSON()),
      recent: this.recent.map((t: TrackItem) => t.toJSON())
    };
    if (this.starredKeys !== undefined) {
      out.starredKeys = this.starredKeys.slice();
    }
    return out;
  }

  static fromJSON(data: LibraryBackupBundleData): LibraryBackupBundle {
    const favs = Array.isArray(data.favorites)
      ? data.favorites.map((item: TrackItemData) => TrackItem.fromJSON(item))
      : [];
    const rec = Array.isArray(data.recent)
      ? data.recent.map((item: TrackItemData) => TrackItem.fromJSON(item))
      : [];
    const stars = Array.isArray(data.starredKeys) ? data.starredKeys.slice() : undefined;
    return new LibraryBackupBundle(
      favs,
      rec,
      stars,
      data.version ?? 1,
      data.app ?? 'lumia-harmonyos',
      data.exportedAt ?? ''
    );
  }
}
