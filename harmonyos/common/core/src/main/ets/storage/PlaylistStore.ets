import {
  PlaylistPlaybackSnapshot,
  PlaylistsPersistenceBundle,
  PlaylistsPersistenceBundleData,
  TrackSortOrder,
  UserPlaylist,
  UserPlaylistKind
} from '../models/PlaylistModels';
import { RepeatMode, TrackItem } from '../models/TrackModels';
import {
  AtomicJsonFileWriter,
  AtomicWriteResult,
  FileSystemJsonStorageAdapter,
  JsonStorageAdapter
} from './AtomicJsonFileWriter';

function isValidPlaylistsBundleJson(raw: string): boolean {
  try {
    const parsed = JSON.parse(raw) as PlaylistsPersistenceBundleData;
    return parsed !== null && typeof parsed === 'object' && Array.isArray(parsed.playlists);
  } catch {
    return false;
  }
}

function generateUuid(): string {
  const hex = '0123456789abcdef';
  let out = '';
  for (let i = 0; i < 32; i++) {
    if (i === 8 || i === 12 || i === 16 || i === 20) {
      out += '-';
    }
    const r = Math.floor(Math.random() * 16);
    out += hex.charAt(r);
  }
  return out;
}

/**
 * 多播放列表独立断点存储（1:1 复刻 iOS `PlaylistStore`）：
 * - 每个播放列表独立持久化 `PlaylistPlaybackSnapshot`（曲目、精确秒数、播放/暂停态、随机、循环与倍速）
 * - 切换或打开其他播放列表绝不清空旧列表进度
 * - 拖拽重排或排序切换时自动重新锚定 `currentTrackIndex`，确保断点紧跟同一首歌
 */
@ObservedV2
export class PlaylistStore {
  @Trace playlists: UserPlaylist[] = [];
  @Trace activePlaylistId: string | undefined = undefined;
  @Trace lastPersistenceError: string | undefined = undefined;

  private readonly writer: AtomicJsonFileWriter;

  constructor(storageDir: string, adapter: JsonStorageAdapter = new FileSystemJsonStorageAdapter()) {
    const mainPath = `${storageDir}/playlists-state.json`;
    const backupPath = `${storageDir}/playlists-state.backup.json`;
    this.writer = new AtomicJsonFileWriter(mainPath, backupPath, adapter, isValidPlaylistsBundleJson);
    this.loadFromDisk();
  }

  playlist(id: string | undefined): UserPlaylist | undefined {
    if (id === undefined || id.length === 0) {
      return undefined;
    }
    for (let i = 0; i < this.playlists.length; i++) {
      if (this.playlists[i].id === id) {
        return this.playlists[i];
      }
    }
    return undefined;
  }

  indexOf(id: string | undefined): number {
    if (id === undefined || id.length === 0) {
      return -1;
    }
    for (let i = 0; i < this.playlists.length; i++) {
      if (this.playlists[i].id === id) {
        return i;
      }
    }
    return -1;
  }

  get activePlaylist(): UserPlaylist | undefined {
    return this.playlist(this.activePlaylistId);
  }

  createPlaylist(
    name: string,
    note: string = '',
    kind: UserPlaylistKind = UserPlaylistKind.MUSIC,
    initialTracks: TrackItem[] = [],
    initialSnapshot?: PlaylistPlaybackSnapshot
  ): UserPlaylist {
    const trimmed = name.trim();
    const finalName = trimmed.length === 0 ? `新建播放列表 ${this.playlists.length + 1}` : trimmed;
    const nowSec = Date.now() / 1000;
    const stampedTracks: TrackItem[] = [];
    for (let i = 0; i < initialTracks.length; i++) {
      const copy = initialTracks[i].clone();
      copy.key = initialTracks[i].canonicalKey;
      if (copy.addedAt === undefined) {
        copy.addedAt = (nowSec - i * 0.001) * 1000;
      }
      stampedTracks.push(copy);
    }

    const playlist = new UserPlaylist({
      id: generateUuid(),
      name: finalName,
      note: note.trim(),
      kind,
      tracks: stampedTracks.map((t: TrackItem) => t.toJSON()),
      sortOrder: TrackSortOrder.MANUAL,
      playbackState: (initialSnapshot ?? PlaylistPlaybackSnapshot.empty()).toJSON(),
      createdAt: nowSec,
      updatedAt: nowSec
    });
    this.playlists = [playlist, ...this.playlists];
    this.saveNow();
    return playlist;
  }

  updatePlaylistMeta(id: string, name: string, note: string, kind?: UserPlaylistKind): void {
    const idx = this.indexOf(id);
    if (idx < 0) {
      return;
    }
    const next = this.playlists.slice();
    const updated = next[idx].clone();
    const trimmed = name.trim();
    if (trimmed.length > 0) {
      updated.name = trimmed;
    }
    updated.note = note.trim();
    if (kind !== undefined) {
      updated.kind = kind;
    }
    updated.updatedAt = Date.now() / 1000;
    next[idx] = updated;
    this.playlists = next;
    this.saveNow();
  }

  deletePlaylist(id: string): void {
    this.playlists = this.playlists.filter((p: UserPlaylist) => p.id !== id);
    if (this.activePlaylistId === id) {
      this.activePlaylistId = undefined;
    }
    this.saveNow();
  }

  movePlaylist(fromIndex: number, toIndex: number): void {
    if (
      fromIndex < 0 ||
      fromIndex >= this.playlists.length ||
      toIndex < 0 ||
      toIndex >= this.playlists.length ||
      fromIndex === toIndex
    ) {
      return;
    }
    const next = this.playlists.slice();
    const moved = next.splice(fromIndex, 1)[0];
    next.splice(toIndex, 0, moved);
    this.playlists = next;
    this.saveNow();
  }

  addTracks(tracks: TrackItem[], playlistId: string, allowDuplicates: boolean = false): number {
    const idx = this.indexOf(playlistId);
    if (idx < 0 || tracks.length === 0) {
      return 0;
    }
    const next = this.playlists.slice();
    const updated = next[idx].clone();
    const existingKeys = new Set<string>();
    for (let i = 0; i < updated.tracks.length; i++) {
      existingKeys.add(updated.tracks[i].canonicalKey);
    }

    const nowMs = Date.now();
    let added = 0;
    for (let i = 0; i < tracks.length; i++) {
      const key = tracks[i].canonicalKey;
      if (!allowDuplicates && existingKeys.has(key)) {
        continue;
      }
      existingKeys.add(key);
      const copy = tracks[i].clone();
      copy.key = key;
      copy.addedAt = nowMs + i;
      updated.tracks.push(copy);
      added += 1;
    }

    if (added > 0) {
      updated.updatedAt = Date.now() / 1000;
      this.reconcileSavedTrackIndex(updated);
      next[idx] = updated;
      this.playlists = next;
      this.saveNow();
    }
    return added;
  }

  removeTrackAt(orderedIndex: number, playlistId: string): void {
    const idx = this.indexOf(playlistId);
    if (idx < 0) {
      return;
    }
    const next = this.playlists.slice();
    const updated = next[idx].clone();
    const ordered = updated.orderedTracks;
    if (orderedIndex < 0 || orderedIndex >= ordered.length) {
      return;
    }
    const removedKey = ordered[orderedIndex].canonicalKey;
    if (updated.sortOrder === TrackSortOrder.MANUAL) {
      updated.tracks.splice(orderedIndex, 1);
    } else {
      updated.tracks = updated.tracks.filter((t: TrackItem) => t.canonicalKey !== removedKey);
    }
    updated.updatedAt = Date.now() / 1000;
    const removedSet = new Set<string>([removedKey]);
    this.reconcileSavedTrackIndex(updated, removedSet);
    next[idx] = updated;
    this.playlists = next;
    this.saveNow();
  }

  removeTracksByKeys(keys: Set<string>, playlistId: string): void {
    const idx = this.indexOf(playlistId);
    if (idx < 0 || keys.size === 0) {
      return;
    }
    const next = this.playlists.slice();
    const updated = next[idx].clone();
    updated.tracks = updated.tracks.filter((t: TrackItem) => !keys.has(t.canonicalKey));
    updated.updatedAt = Date.now() / 1000;
    this.reconcileSavedTrackIndex(updated, keys);
    next[idx] = updated;
    this.playlists = next;
    this.saveNow();
  }

  moveTrack(fromIndex: number, toIndex: number, playlistId: string): void {
    const idx = this.indexOf(playlistId);
    if (idx < 0) {
      return;
    }
    const next = this.playlists.slice();
    const updated = next[idx].clone();
    if (updated.sortOrder !== TrackSortOrder.MANUAL) {
      updated.tracks = updated.orderedTracks;
      updated.sortOrder = TrackSortOrder.MANUAL;
    }
    if (
      fromIndex < 0 ||
      fromIndex >= updated.tracks.length ||
      toIndex < 0 ||
      toIndex >= updated.tracks.length ||
      fromIndex === toIndex
    ) {
      return;
    }
    const moved = updated.tracks.splice(fromIndex, 1)[0];
    updated.tracks.splice(toIndex, 0, moved);
    updated.updatedAt = Date.now() / 1000;
    this.reconcileSavedTrackIndex(updated);
    next[idx] = updated;
    this.playlists = next;
    this.saveNow();
  }

  setSortOrder(sortOrder: TrackSortOrder, playlistId: string): void {
    const idx = this.indexOf(playlistId);
    if (idx < 0) {
      return;
    }
    if (this.playlists[idx].sortOrder === sortOrder) {
      return;
    }
    const next = this.playlists.slice();
    const updated = next[idx].clone();
    updated.sortOrder = sortOrder;
    updated.updatedAt = Date.now() / 1000;
    this.reconcileSavedTrackIndex(updated);
    next[idx] = updated;
    this.playlists = next;
    this.saveNow();
  }

  setActivePlaylistId(id: string | undefined, immediatePersist: boolean = true): void {
    const validId = (id !== undefined && this.indexOf(id) >= 0) ? id : undefined;
    if (this.activePlaylistId === validId) {
      return;
    }
    this.activePlaylistId = validId;
    if (immediatePersist) {
      this.saveNow();
    } else {
      this.scheduleDebouncedSave();
    }
  }

  savePlaybackSnapshot(
    playlistId: string,
    trackKey: string | undefined,
    trackIndex: number,
    positionSec: number,
    wasPlaying: boolean,
    isShuffled: boolean,
    repeatMode: RepeatMode,
    playbackRate: number,
    immediate: boolean
  ): void {
    const idx = this.indexOf(playlistId);
    if (idx < 0) {
      return;
    }
    const next = this.playlists.slice();
    const updated = next[idx].clone();
    updated.playbackState = new PlaylistPlaybackSnapshot({
      currentTrackKey: trackKey,
      currentTrackIndex: Math.max(0, Math.floor(trackIndex)),
      positionSec: Math.max(0, Number.isFinite(positionSec) ? positionSec : 0),
      wasPlaying,
      isShuffled,
      repeatMode,
      playbackRate: Math.max(0.5, Math.min(2.5, Number.isFinite(playbackRate) ? playbackRate : 1.0)),
      updatedAt: Date.now() / 1000
    });
    next[idx] = updated;
    this.playlists = next;
    if (immediate) {
      this.saveNow();
    } else {
      this.scheduleDebouncedSave();
    }
  }

  updatePlaybackPreferences(
    playlistId: string,
    isShuffled?: boolean,
    repeatMode?: RepeatMode,
    playbackRate?: number
  ): void {
    const idx = this.indexOf(playlistId);
    if (idx < 0) {
      return;
    }
    const next = this.playlists.slice();
    const updated = next[idx].clone();
    if (isShuffled !== undefined) {
      updated.playbackState.isShuffled = isShuffled;
    }
    if (repeatMode !== undefined) {
      updated.playbackState.repeatMode = repeatMode;
    }
    if (playbackRate !== undefined) {
      updated.playbackState.playbackRate = Math.max(0.5, Math.min(2.5, playbackRate));
    }
    updated.playbackState.updatedAt = Date.now() / 1000;
    next[idx] = updated;
    this.playlists = next;
    this.saveNow();
  }

  flushPendingWrites(): void {
    const res = this.writer.flushPending();
    if (res && !res.ok) {
      this.lastPersistenceError = res.errorMessage;
    }
  }

  private reconcileSavedTrackIndex(playlist: UserPlaylist, removedKeys?: Set<string>): void {
    const ordered = playlist.orderedTracks;
    if (ordered.length === 0) {
      playlist.playbackState = PlaylistPlaybackSnapshot.empty();
      return;
    }
    const savedKey = playlist.playbackState.currentTrackKey;
    if (savedKey !== undefined && savedKey.length > 0) {
      for (let i = 0; i < ordered.length; i++) {
        if (ordered[i].canonicalKey === savedKey) {
          playlist.playbackState.currentTrackIndex = i;
          return;
        }
      }
      if (removedKeys !== undefined && removedKeys.has(savedKey)) {
        const clampedIdx = Math.min(playlist.playbackState.currentTrackIndex, ordered.length - 1);
        playlist.playbackState.currentTrackIndex = Math.max(0, clampedIdx);
        playlist.playbackState.currentTrackKey = ordered[playlist.playbackState.currentTrackIndex].canonicalKey;
        playlist.playbackState.positionSec = 0;
        playlist.playbackState.wasPlaying = false;
        return;
      }
    }
    if (playlist.playbackState.currentTrackIndex >= ordered.length) {
      playlist.playbackState.currentTrackIndex = ordered.length - 1;
    }
  }

  private serialize(): string {
    const bundle = new PlaylistsPersistenceBundle(
      this.playlists,
      this.activePlaylistId,
      1,
      Date.now() / 1000
    );
    return JSON.stringify(bundle.toJSON(), null, 2);
  }

  private saveNow(): void {
    const res = this.writer.writeImmediate(this.serialize());
    this.lastPersistenceError = res.ok ? undefined : res.errorMessage;
  }

  private scheduleDebouncedSave(): void {
    this.writer.scheduleDebouncedWrite(this.serialize(), 900, (res: AtomicWriteResult) => {
      if (!res.ok) {
        this.lastPersistenceError = res.errorMessage;
      }
    });
  }

  private loadFromDisk(): void {
    const readRes = this.writer.readWithBackupFallback();
    this.lastPersistenceError = readRes.errorMessage;
    if (readRes.text === undefined) {
      return;
    }
    try {
      const parsed = JSON.parse(readRes.text) as PlaylistsPersistenceBundleData;
      const bundle = PlaylistsPersistenceBundle.fromJSON(parsed);
      this.playlists = bundle.playlists;
      if (bundle.activePlaylistId !== undefined && this.indexOf(bundle.activePlaylistId) >= 0) {
        this.activePlaylistId = bundle.activePlaylistId;
      } else {
        this.activePlaylistId = undefined;
      }
    } catch (err) {
      this.lastPersistenceError = err instanceof Error ? err.message : String(err);
    }
  }
}
