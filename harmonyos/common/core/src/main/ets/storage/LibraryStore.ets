import { LibraryBackupBundle, LibraryBackupBundleData } from '../models/LibraryBackupModel';
import { TrackItem } from '../models/TrackModels';
import {
  AtomicJsonFileWriter,
  FileSystemJsonStorageAdapter,
  JsonStorageAdapter
} from './AtomicJsonFileWriter';

export interface ArtworkUpdatePair {
  track: TrackItem;
  artworkUrl: string;
}

export interface BackupImportSummary {
  ok: boolean;
  addedFavorites: number;
  addedRecent: number;
  errorMessage?: string;
}

function isValidLibraryBackupJson(raw: string): boolean {
  try {
    const parsed = JSON.parse(raw) as LibraryBackupBundleData;
    return parsed !== null && typeof parsed === 'object' && Array.isArray(parsed.favorites);
  } catch {
    return false;
  }
}

/**
 * Lumia 独立本地资料库（1:1 复刻 iOS `LibraryStore`）：
 * - 默认空白，与三方账号严格隔离，支持 iOS/Desktop `lumia-library-backup.json` 无损互导
 * - 收藏列表（favorites）与星标集合（starredKeys）分离存储
 * - 最近播放最多保留 120 条，支持单条删除与清空
 */
@ObservedV2
export class LibraryStore {
  @Trace favorites: TrackItem[] = [];
  @Trace recent: TrackItem[] = [];
  @Trace starredVersion: number = 0;
  @Trace lastPersistenceError: string | undefined = undefined;
  @Trace quarantinedCorruptedPath: string | undefined = undefined;

  private starredKeys: Set<string> = new Set<string>();
  private favoriteKeysCache: Set<string> = new Set<string>();
  private favoriteKeysDirty: boolean = true;
  private readonly writer: AtomicJsonFileWriter;

  constructor(storageDir: string, adapter: JsonStorageAdapter = new FileSystemJsonStorageAdapter()) {
    const mainPath = `${storageDir}/library-state.json`;
    const backupPath = `${storageDir}/library-state.backup.json`;
    this.writer = new AtomicJsonFileWriter(mainPath, backupPath, adapter, isValidLibraryBackupJson);
    this.loadFromDisk();
  }

  get starredCount(): number {
    return this.starredKeys.size;
  }

  isFavorite(track: TrackItem): boolean {
    const _v = this.starredVersion;
    if (_v < 0) {
      return false;
    }
    return this.starredKeys.has(track.resolvedOrigin.strictKey);
  }

  containsTrack(track: TrackItem): boolean {
    const _len = this.favorites.length;
    if (_len === 0) {
      return false;
    }
    this.ensureFavoriteKeysCache();
    const origin = track.resolvedOrigin;
    if (this.favoriteKeysCache.has(origin.strictKey)) {
      return true;
    }
    if (!origin.isStrictRemoteWritable && this.favoriteKeysCache.has(track.canonicalKey)) {
      return true;
    }
    if (!origin.isStrictRemoteWritable) {
      return this.favoriteKeysCache.has(`${track.title.toLowerCase()}::${track.artist.toLowerCase()}`);
    }
    return false;
  }

  setLocalFavorite(desired: boolean, track: TrackItem): boolean {
    const key = track.resolvedOrigin.strictKey;
    const existed = this.starredKeys.has(key);
    let changed = false;
    if (desired && !existed) {
      this.starredKeys.add(key);
      this.starredVersion += 1;
      changed = true;
    } else if (!desired && existed) {
      this.starredKeys.delete(key);
      this.starredVersion += 1;
      changed = true;
    }
    if (desired && !this.containsTrack(track)) {
      if (this.setMembership(true, track)) {
        return true;
      }
    }
    if (changed) {
      this.saveNow();
    }
    return changed;
  }

  setMembership(desired: boolean, track: TrackItem): boolean {
    const existingIdx = this.findStrictIndex(this.favorites, track);
    if (desired) {
      if (existingIdx >= 0) {
        return false;
      }
      const item = track.clone();
      item.key = track.canonicalKey;
      item.origin = track.resolvedOrigin;
      item.addedAt = Date.now();
      if (item.artworkUrl.trim().length === 0) {
        for (let i = 0; i < this.recent.length; i++) {
          if (this.looseMatches(this.recent[i], item) && this.recent[i].artworkUrl.trim().length > 0) {
            item.artworkUrl = this.recent[i].artworkUrl;
            break;
          }
        }
      }
      this.favorites = [item, ...this.favorites];
      this.favoriteKeysDirty = true;
      this.saveNow();
      return true;
    } else {
      if (existingIdx < 0) {
        return false;
      }
      const next = this.favorites.slice();
      next.splice(existingIdx, 1);
      this.favorites = next;
      this.favoriteKeysDirty = true;
      this.saveNow();
      return true;
    }
  }

  toggleFavorite(track: TrackItem): boolean {
    const desired = !this.isFavorite(track);
    this.setLocalFavorite(desired, track);
    return desired;
  }

  removeFavorite(track: TrackItem): void {
    this.starredKeys.delete(track.resolvedOrigin.strictKey);
    this.starredVersion += 1;
    this.favorites = this.favorites.filter((item: TrackItem) => !this.strictMatches(item, track));
    this.favoriteKeysDirty = true;
    this.saveNow();
  }

  recordRecent(track: TrackItem): void {
    const filtered = this.recent.filter((item: TrackItem) => !this.looseMatches(item, track));
    const item = track.clone();
    item.key = track.canonicalKey;
    item.playedAt = Date.now();
    const next = [item, ...filtered];
    this.recent = next.length > 120 ? next.slice(0, 120) : next;
    this.saveNow();
  }

  removeRecentAt(index: number): void {
    if (index < 0 || index >= this.recent.length) {
      return;
    }
    const next = this.recent.slice();
    next.splice(index, 1);
    this.recent = next;
    this.saveNow();
  }

  removeRecent(track: TrackItem): void {
    const next = this.recent.filter((item: TrackItem) => !this.looseMatches(item, track));
    if (next.length !== this.recent.length) {
      this.recent = next;
      this.saveNow();
    }
  }

  clearRecent(): void {
    if (this.recent.length === 0) {
      return;
    }
    this.recent = [];
    this.saveNow();
  }

  updateArtwork(track: TrackItem, artworkUrl: string): void {
    this.updateArtworksBatch([{ track, artworkUrl }]);
  }

  updateArtworksBatch(updates: ArtworkUpdatePair[]): void {
    let changedFav = false;
    let changedRec = false;
    const nextFav = this.favorites.slice();
    const nextRec = this.recent.slice();
    for (let u = 0; u < updates.length; u++) {
      const trimmed = updates[u].artworkUrl.trim();
      if (trimmed.length === 0) {
        continue;
      }
      const target = updates[u].track;
      for (let i = 0; i < nextRec.length; i++) {
        if (this.looseMatches(nextRec[i], target) && nextRec[i].artworkUrl !== trimmed) {
          const cloned = nextRec[i].clone();
          cloned.artworkUrl = trimmed;
          nextRec[i] = cloned;
          changedRec = true;
        }
      }
      for (let i = 0; i < nextFav.length; i++) {
        if (this.looseMatches(nextFav[i], target) && nextFav[i].artworkUrl !== trimmed) {
          const cloned = nextFav[i].clone();
          cloned.artworkUrl = trimmed;
          nextFav[i] = cloned;
          changedFav = true;
        }
      }
    }
    if (changedFav) {
      this.favorites = nextFav;
      this.favoriteKeysDirty = true;
    }
    if (changedRec) {
      this.recent = nextRec;
    }
    if (changedFav || changedRec) {
      this.saveNow();
    }
  }

  exportBackupJson(): string {
    const bundle = new LibraryBackupBundle(
      this.favorites,
      this.recent,
      Array.from(this.starredKeys),
      1,
      'lumia-harmonyos',
      new Date().toISOString()
    );
    return JSON.stringify(bundle.toJSON(), null, 2);
  }

  importBackupJson(rawJson: string, replaceExisting: boolean = false): BackupImportSummary {
    try {
      const parsed = JSON.parse(rawJson) as LibraryBackupBundleData;
      if (parsed === null || typeof parsed !== 'object') {
        return { ok: false, addedFavorites: 0, addedRecent: 0, errorMessage: '备份文件格式无效' };
      }
      const bundle = LibraryBackupBundle.fromJSON(parsed);
      const restoredStars = bundle.restoredStars();

      if (replaceExisting) {
        this.favorites = bundle.favorites;
        this.recent = bundle.recent.slice(0, 120);
        this.starredKeys = restoredStars;
        this.starredVersion += 1;
        this.favoriteKeysDirty = true;
        this.saveNow();
        return {
          ok: true,
          addedFavorites: this.favorites.length,
          addedRecent: this.recent.length
        };
      }

      const mergedFav = this.favorites.slice();
      let addedFavorites = 0;
      for (let i = 0; i < bundle.favorites.length; i++) {
        const candidate = bundle.favorites[i];
        if (this.findStrictIndex(mergedFav, candidate) < 0) {
          mergedFav.push(candidate);
          addedFavorites += 1;
        }
      }

      const mergedRec = this.recent.slice();
      let addedRecent = 0;
      for (let i = 0; i < bundle.recent.length; i++) {
        const candidate = bundle.recent[i];
        let exists = false;
        for (let j = 0; j < mergedRec.length; j++) {
          if (this.looseMatches(mergedRec[j], candidate)) {
            exists = true;
            break;
          }
        }
        if (!exists) {
          mergedRec.push(candidate);
          addedRecent += 1;
        }
      }

      restoredStars.forEach((key: string) => {
        this.starredKeys.add(key);
      });
      this.starredVersion += 1;
      this.favorites = mergedFav;
      this.recent = mergedRec.length > 120 ? mergedRec.slice(0, 120) : mergedRec;
      this.favoriteKeysDirty = true;
      this.saveNow();

      return { ok: true, addedFavorites, addedRecent };
    } catch (err) {
      const msg = err instanceof Error ? err.message : String(err);
      return { ok: false, addedFavorites: 0, addedRecent: 0, errorMessage: msg };
    }
  }

  flushPendingWrites(): void {
    const res = this.writer.flushPending();
    if (res && !res.ok) {
      this.lastPersistenceError = res.errorMessage;
    }
  }

  private loadFromDisk(): void {
    const readRes = this.writer.readWithBackupFallback();
    this.quarantinedCorruptedPath = readRes.quarantinedCorruptedPath;
    this.lastPersistenceError = readRes.errorMessage;
    if (readRes.text === undefined) {
      return;
    }
    try {
      const parsed = JSON.parse(readRes.text) as LibraryBackupBundleData;
      const bundle = LibraryBackupBundle.fromJSON(parsed);
      this.favorites = bundle.favorites;
      this.recent = bundle.recent.slice(0, 120);
      this.starredKeys = bundle.restoredStars();
      this.starredVersion += 1;
      this.favoriteKeysDirty = true;
    } catch (err) {
      this.lastPersistenceError = err instanceof Error ? err.message : String(err);
    }
  }

  private saveNow(): void {
    const json = this.exportBackupJson();
    const res = this.writer.writeImmediate(json);
    this.lastPersistenceError = res.ok ? undefined : res.errorMessage;
  }

  private ensureFavoriteKeysCache(): void {
    if (!this.favoriteKeysDirty) {
      return;
    }
    const keys = new Set<string>();
    for (let i = 0; i < this.favorites.length; i++) {
      const item = this.favorites[i];
      keys.add(item.canonicalKey);
      const origin = item.resolvedOrigin;
      keys.add(origin.strictKey);
      if (!origin.isStrictRemoteWritable) {
        keys.add(`${item.title.toLowerCase()}::${item.artist.toLowerCase()}`);
      }
    }
    this.favoriteKeysCache = keys;
    this.favoriteKeysDirty = false;
  }

  private findStrictIndex(list: TrackItem[], target: TrackItem): number {
    for (let i = 0; i < list.length; i++) {
      if (this.strictMatches(list[i], target)) {
        return i;
      }
    }
    return -1;
  }

  private strictMatches(a: TrackItem, b: TrackItem): boolean {
    const oa = a.resolvedOrigin;
    const ob = b.resolvedOrigin;
    if (oa.strictKey === ob.strictKey) {
      return true;
    }
    if (!oa.isStrictRemoteWritable && !ob.isStrictRemoteWritable) {
      return a.canonicalKey === b.canonicalKey;
    }
    return false;
  }

  private looseMatches(a: TrackItem, b: TrackItem): boolean {
    if (this.strictMatches(a, b)) {
      return true;
    }
    if (a.canonicalKey === b.canonicalKey) {
      return true;
    }
    return a.normalizedMatchKey === b.normalizedMatchKey && a.backend === b.backend;
  }
}
