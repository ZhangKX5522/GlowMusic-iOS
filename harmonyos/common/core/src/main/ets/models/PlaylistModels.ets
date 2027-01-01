import { parseRepeatMode, RepeatMode, TrackItem, TrackItemData } from './TrackModels';

export enum UserPlaylistKind {
  MUSIC = 'music',
  PODCAST = 'podcast',
  LOCAL = 'local',
  MIXED = 'mixed'
}

export const ALL_PLAYLIST_KINDS: UserPlaylistKind[] = [
  UserPlaylistKind.MUSIC,
  UserPlaylistKind.PODCAST,
  UserPlaylistKind.LOCAL,
  UserPlaylistKind.MIXED
];

export function getPlaylistKindLabel(kind: UserPlaylistKind): string {
  switch (kind) {
    case UserPlaylistKind.MUSIC:
      return '音乐';
    case UserPlaylistKind.PODCAST:
      return '播客';
    case UserPlaylistKind.LOCAL:
      return '本地';
    case UserPlaylistKind.MIXED:
      return '综合';
  }
}

export function parsePlaylistKind(raw: string | undefined): UserPlaylistKind {
  if (raw === UserPlaylistKind.PODCAST) { return UserPlaylistKind.PODCAST; }
  if (raw === UserPlaylistKind.LOCAL) { return UserPlaylistKind.LOCAL; }
  if (raw === UserPlaylistKind.MIXED) { return UserPlaylistKind.MIXED; }
  return UserPlaylistKind.MUSIC;
}

export enum TrackSortOrder {
  MANUAL = 'manual',
  ADDED_NEWEST = 'addedNewest',
  TITLE_ASC = 'titleAscending',
  ARTIST_ASC = 'artistAscending',
  DURATION_ASC = 'durationAscending',
  DURATION_DESC = 'durationDescending'
}

export const ALL_TRACK_SORT_ORDERS: TrackSortOrder[] = [
  TrackSortOrder.MANUAL,
  TrackSortOrder.ADDED_NEWEST,
  TrackSortOrder.TITLE_ASC,
  TrackSortOrder.ARTIST_ASC,
  TrackSortOrder.DURATION_ASC,
  TrackSortOrder.DURATION_DESC
];

export function getTrackSortOrderLabel(order: TrackSortOrder): string {
  switch (order) {
    case TrackSortOrder.MANUAL:
      return '手动顺序';
    case TrackSortOrder.ADDED_NEWEST:
      return '最近添加';
    case TrackSortOrder.TITLE_ASC:
      return '按标题';
    case TrackSortOrder.ARTIST_ASC:
      return '按艺人 / 主播';
    case TrackSortOrder.DURATION_ASC:
      return '时长从短到长';
    case TrackSortOrder.DURATION_DESC:
      return '时长从长到短';
  }
}

export function parseTrackSortOrder(raw: string | undefined): TrackSortOrder {
  switch (raw) {
    case TrackSortOrder.ADDED_NEWEST:
      return TrackSortOrder.ADDED_NEWEST;
    case TrackSortOrder.TITLE_ASC:
      return TrackSortOrder.TITLE_ASC;
    case TrackSortOrder.ARTIST_ASC:
      return TrackSortOrder.ARTIST_ASC;
    case TrackSortOrder.DURATION_ASC:
      return TrackSortOrder.DURATION_ASC;
    case TrackSortOrder.DURATION_DESC:
      return TrackSortOrder.DURATION_DESC;
    default:
      return TrackSortOrder.MANUAL;
  }
}

export interface PlaylistPlaybackSnapshotData {
  currentTrackKey?: string;
  currentTrackIndex?: number;
  positionSec?: number;
  wasPlaying?: boolean;
  isShuffled?: boolean;
  repeatMode?: string;
  playbackRate?: number;
  updatedAt?: number;
}

/**
 * 单个播放列表独立持久化的播放断点与播控状态。
 */
export class PlaylistPlaybackSnapshot {
  currentTrackKey?: string;
  currentTrackIndex: number;
  positionSec: number;
  wasPlaying: boolean;
  isShuffled: boolean;
  repeatMode: RepeatMode;
  playbackRate: number;
  updatedAt: number;

  constructor(data?: PlaylistPlaybackSnapshotData) {
    this.currentTrackKey = data?.currentTrackKey;
    const idx = data?.currentTrackIndex ?? 0;
    this.currentTrackIndex = Math.max(0, Math.floor(Number.isFinite(idx) ? idx : 0));
    const rawPos = data?.positionSec ?? 0;
    this.positionSec = Math.max(0, Number.isFinite(rawPos) ? rawPos : 0);
    this.wasPlaying = data?.wasPlaying ?? false;
    this.isShuffled = data?.isShuffled ?? false;
    this.repeatMode = parseRepeatMode(data?.repeatMode);
    const rawRate = data?.playbackRate ?? 1.0;
    this.playbackRate = Math.max(0.5, Math.min(2.5, Number.isFinite(rawRate) ? rawRate : 1.0));
    this.updatedAt = data?.updatedAt ?? 0;
  }

  static empty(): PlaylistPlaybackSnapshot {
    return new PlaylistPlaybackSnapshot();
  }

  get hasSavedBreakpoint(): boolean {
    if (this.currentTrackKey !== undefined && this.currentTrackKey.length > 0) {
      return true;
    }
    return this.positionSec > 0.5;
  }

  clone(): PlaylistPlaybackSnapshot {
    return new PlaylistPlaybackSnapshot(this.toJSON());
  }

  toJSON(): PlaylistPlaybackSnapshotData {
    const out: PlaylistPlaybackSnapshotData = {
      currentTrackIndex: this.currentTrackIndex,
      positionSec: this.positionSec,
      wasPlaying: this.wasPlaying,
      isShuffled: this.isShuffled,
      repeatMode: this.repeatMode,
      playbackRate: this.playbackRate,
      updatedAt: this.updatedAt
    };
    if (this.currentTrackKey !== undefined) {
      out.currentTrackKey = this.currentTrackKey;
    }
    return out;
  }

  static fromJSON(data: PlaylistPlaybackSnapshotData | undefined): PlaylistPlaybackSnapshot {
    return new PlaylistPlaybackSnapshot(data);
  }
}

export interface ResolvedSavedTrack {
  index: number;
  track: TrackItem;
}

export interface UserPlaylistData {
  id: string;
  name: string;
  note?: string;
  kind?: string;
  tracks?: TrackItemData[];
  sortOrder?: string;
  playbackState?: PlaylistPlaybackSnapshotData;
  createdAt?: number;
  updatedAt?: number;
}

export class UserPlaylist {
  id: string;
  name: string;
  note: string;
  kind: UserPlaylistKind;
  tracks: TrackItem[];
  sortOrder: TrackSortOrder;
  playbackState: PlaylistPlaybackSnapshot;
  createdAt: number;
  updatedAt: number;

  constructor(data: UserPlaylistData) {
    const nowSec = Date.now() / 1000;
    this.id = data.id;
    this.name = data.name;
    this.note = data.note ?? '';
    this.kind = parsePlaylistKind(data.kind);
    this.tracks = (data.tracks ?? []).map((item: TrackItemData) => TrackItem.fromJSON(item));
    this.sortOrder = parseTrackSortOrder(data.sortOrder);
    this.playbackState = PlaylistPlaybackSnapshot.fromJSON(data.playbackState);
    this.createdAt = data.createdAt ?? nowSec;
    this.updatedAt = data.updatedAt ?? nowSec;
  }

  get orderedTracks(): TrackItem[] {
    const copy = this.tracks.slice();
    switch (this.sortOrder) {
      case TrackSortOrder.MANUAL:
        return copy;
      case TrackSortOrder.ADDED_NEWEST:
        return copy.sort((a: TrackItem, b: TrackItem) => (b.addedAt ?? 0) - (a.addedAt ?? 0));
      case TrackSortOrder.TITLE_ASC:
        return copy.sort((a: TrackItem, b: TrackItem) => a.title.localeCompare(b.title));
      case TrackSortOrder.ARTIST_ASC:
        return copy.sort((a: TrackItem, b: TrackItem) => {
          const cmp = a.artist.localeCompare(b.artist);
          return cmp !== 0 ? cmp : a.title.localeCompare(b.title);
        });
      case TrackSortOrder.DURATION_ASC:
        return copy.sort((a: TrackItem, b: TrackItem) => a.durationSec - b.durationSec);
      case TrackSortOrder.DURATION_DESC:
        return copy.sort((a: TrackItem, b: TrackItem) => b.durationSec - a.durationSec);
    }
  }

  resolvedSavedTrack(): ResolvedSavedTrack | undefined {
    const list = this.orderedTracks;
    if (list.length === 0) {
      return undefined;
    }
    const idx = this.playbackState.currentTrackIndex;
    const savedKey = this.playbackState.currentTrackKey;
    if (savedKey !== undefined && savedKey.length > 0) {
      if (idx >= 0 && idx < list.length && list[idx].canonicalKey === savedKey) {
        return { index: idx, track: list[idx] };
      }
      for (let i = 0; i < list.length; i++) {
        if (list[i].canonicalKey === savedKey) {
          return { index: i, track: list[i] };
        }
      }
    }
    if (idx >= 0 && idx < list.length) {
      return { index: idx, track: list[idx] };
    }
    return { index: 0, track: list[0] };
  }

  get coverArtworkUrls(): string[] {
    const urls: string[] = [];
    const seen = new Set<string>();
    for (let i = 0; i < this.tracks.length; i++) {
      const u = this.tracks[i].artworkUrl.trim();
      if (u.length > 0 && !seen.has(u)) {
        seen.add(u);
        urls.push(u);
        if (urls.length >= 4) {
          break;
        }
      }
    }
    return urls;
  }

  get totalDurationSec(): number {
    let total = 0;
    for (let i = 0; i < this.tracks.length; i++) {
      total += Math.max(0, this.tracks[i].durationSec);
    }
    return total;
  }

  clone(): UserPlaylist {
    return UserPlaylist.fromJSON(this.toJSON());
  }

  toJSON(): UserPlaylistData {
    return {
      id: this.id,
      name: this.name,
      note: this.note,
      kind: this.kind,
      tracks: this.tracks.map((item: TrackItem) => item.toJSON()),
      sortOrder: this.sortOrder,
      playbackState: this.playbackState.toJSON(),
      createdAt: this.createdAt,
      updatedAt: this.updatedAt
    };
  }

  static fromJSON(data: UserPlaylistData): UserPlaylist {
    return new UserPlaylist(data);
  }
}

export interface PlaylistsPersistenceBundleData {
  version: number;
  activePlaylistId?: string;
  playlists: UserPlaylistData[];
  updatedAt: number;
}

export class PlaylistsPersistenceBundle {
  version: number;
  activePlaylistId?: string;
  playlists: UserPlaylist[];
  updatedAt: number;

  constructor(
    playlists: UserPlaylist[] = [],
    activePlaylistId?: string,
    version: number = 1,
    updatedAt: number = Date.now() / 1000
  ) {
    this.version = version;
    this.activePlaylistId = activePlaylistId;
    this.playlists = playlists;
    this.updatedAt = updatedAt;
  }

  toJSON(): PlaylistsPersistenceBundleData {
    const out: PlaylistsPersistenceBundleData = {
      version: this.version,
      playlists: this.playlists.map((item: UserPlaylist) => item.toJSON()),
      updatedAt: this.updatedAt
    };
    if (this.activePlaylistId !== undefined) {
      out.activePlaylistId = this.activePlaylistId;
    }
    return out;
  }

  static fromJSON(data: PlaylistsPersistenceBundleData): PlaylistsPersistenceBundle {
    const playlists = Array.isArray(data.playlists)
      ? data.playlists.map((item: UserPlaylistData) => UserPlaylist.fromJSON(item))
      : [];
    return new PlaylistsPersistenceBundle(
      playlists,
      data.activePlaylistId,
      data.version ?? 1,
      data.updatedAt ?? Date.now() / 1000
    );
  }
}
