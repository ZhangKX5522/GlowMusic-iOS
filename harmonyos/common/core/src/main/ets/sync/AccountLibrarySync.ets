import { SyncPlatform, getSyncPlatformLabel } from '../models/SourcePolicy';
import { CatalogCard, TrackItem, TrackItemData, TrackOrigin } from '../models/TrackModels';
import { NativeMusicHub } from '../music/NativeMusicHub';
import {
  AtomicJsonFileWriter,
  FileSystemJsonStorageAdapter,
  JsonStorageAdapter
} from '../storage/AtomicJsonFileWriter';
import { LibraryStore } from '../storage/LibraryStore';

export class AccountScope {
  readonly provider: string;
  readonly accountKey: string;
  readonly generation: number;

  constructor(provider: string, accountKey: string, generation: number) {
    this.provider = provider;
    this.accountKey = accountKey;
    this.generation = generation;
  }

  get storageKey(): string {
    return `${this.provider}:${this.accountKey}`;
  }

  equals(other: AccountScope | undefined): boolean {
    if (other === undefined) {
      return false;
    }
    return (
      this.provider === other.provider &&
      this.accountKey === other.accountKey &&
      this.generation === other.generation
    );
  }
}

export enum RemoteFavoriteState {
  LIKED = 'liked',
  UNLIKED = 'unliked',
  UNKNOWN = 'unknown'
}

export enum FavoriteWriteReceipt {
  CONFIRMED = 'confirmed',
  ACCEPTED = 'accepted'
}

export enum SyncCoverage {
  COMPLETE = 'complete',
  PARTIAL = 'partial',
  CAPPED = 'capped',
  UNKNOWN = 'unknown',
  UNSUPPORTED = 'unsupported'
}

export interface LibraryCapabilities {
  readFavorite: boolean;
  listFavorites: boolean;
  addFavorite: boolean;
  removeFavorite: boolean;
  listPlaylists: boolean;
  listEntries: boolean;
}

export const FULL_LIBRARY_CAPABILITIES: LibraryCapabilities = {
  readFavorite: true,
  listFavorites: true,
  addFavorite: true,
  removeFavorite: true,
  listPlaylists: true,
  listEntries: true
};

export const READ_ONLY_LIBRARY_CAPABILITIES: LibraryCapabilities = {
  readFavorite: false,
  listFavorites: true,
  addFavorite: false,
  removeFavorite: false,
  listPlaylists: true,
  listEntries: true
};

export interface PlatformLibrarySnapshotData {
  provider: string;
  accountKey: string;
  generation: number;
  snapshotVersion: number;
  likedContainerId?: string;
  likedDirId?: number;
  likedListVer?: number;
  likedTracks: TrackItemData[];
  createdPlaylists: CatalogCard[];
  collectedPlaylists: CatalogCard[];
  likedSongKeys: string[];
  coverage: string;
  lastSyncedAt: number;
}

export class PlatformLibrarySnapshot {
  provider: string;
  accountKey: string;
  generation: number;
  snapshotVersion: number;
  likedContainerId?: string;
  likedDirId?: number;
  likedListVer?: number;
  likedTracks: TrackItem[];
  createdPlaylists: CatalogCard[];
  collectedPlaylists: CatalogCard[];
  likedSongKeys: Set<string>;
  coverage: SyncCoverage;
  lastSyncedAt: number;

  constructor(
    provider: string,
    accountKey: string = '',
    generation: number = 0,
    snapshotVersion: number = 0,
    likedTracks: TrackItem[] = [],
    createdPlaylists: CatalogCard[] = [],
    collectedPlaylists: CatalogCard[] = [],
    likedSongKeys: Set<string> = new Set<string>(),
    coverage: SyncCoverage = SyncCoverage.UNKNOWN,
    lastSyncedAt: number = 0,
    likedContainerId?: string,
    likedDirId?: number,
    likedListVer?: number
  ) {
    this.provider = provider;
    this.accountKey = accountKey;
    this.generation = generation;
    this.snapshotVersion = snapshotVersion;
    this.likedContainerId = likedContainerId;
    this.likedDirId = likedDirId;
    this.likedListVer = likedListVer;
    this.likedTracks = likedTracks;
    this.createdPlaylists = createdPlaylists;
    this.collectedPlaylists = collectedPlaylists;
    this.likedSongKeys = likedSongKeys;
    this.coverage = coverage;
    this.lastSyncedAt = lastSyncedAt;
  }

  static empty(provider: string, accountKey: string = '', generation: number = 0): PlatformLibrarySnapshot {
    return new PlatformLibrarySnapshot(provider, accountKey, generation);
  }

  clone(): PlatformLibrarySnapshot {
    return new PlatformLibrarySnapshot(
      this.provider,
      this.accountKey,
      this.generation,
      this.snapshotVersion,
      this.likedTracks.map((t: TrackItem) => t.clone()),
      this.createdPlaylists.slice(),
      this.collectedPlaylists.slice(),
      new Set<string>(this.likedSongKeys),
      this.coverage,
      this.lastSyncedAt,
      this.likedContainerId,
      this.likedDirId,
      this.likedListVer
    );
  }

  toJSON(): PlatformLibrarySnapshotData {
    return {
      provider: this.provider,
      accountKey: this.accountKey,
      generation: this.generation,
      snapshotVersion: this.snapshotVersion,
      likedContainerId: this.likedContainerId,
      likedDirId: this.likedDirId,
      likedListVer: this.likedListVer,
      likedTracks: this.likedTracks.map((t: TrackItem) => t.toJSON()),
      createdPlaylists: this.createdPlaylists,
      collectedPlaylists: this.collectedPlaylists,
      likedSongKeys: Array.from(this.likedSongKeys),
      coverage: this.coverage,
      lastSyncedAt: this.lastSyncedAt
    };
  }

  static fromJSON(data: PlatformLibrarySnapshotData): PlatformLibrarySnapshot {
    let cov = SyncCoverage.UNKNOWN;
    if (data.coverage === SyncCoverage.COMPLETE) { cov = SyncCoverage.COMPLETE; }
    else if (data.coverage === SyncCoverage.PARTIAL) { cov = SyncCoverage.PARTIAL; }
    else if (data.coverage === SyncCoverage.CAPPED) { cov = SyncCoverage.CAPPED; }
    else if (data.coverage === SyncCoverage.UNSUPPORTED) { cov = SyncCoverage.UNSUPPORTED; }
    return new PlatformLibrarySnapshot(
      data.provider,
      data.accountKey,
      data.generation ?? 0,
      data.snapshotVersion ?? 0,
      (data.likedTracks ?? []).map((t: TrackItemData) => TrackItem.fromJSON(t)),
      data.createdPlaylists ?? [],
      data.collectedPlaylists ?? [],
      new Set<string>(data.likedSongKeys ?? []),
      cov,
      data.lastSyncedAt ?? 0,
      data.likedContainerId,
      data.likedDirId,
      data.likedListVer
    );
  }
}

export interface AccountLibraryProvider {
  fetchSnapshot(scope: AccountScope): Promise<PlatformLibrarySnapshot>;
}

export interface FavoriteSyncProvider {
  capabilities(scope: AccountScope): Promise<LibraryCapabilities>;
  status(origin: TrackOrigin, scope: AccountScope): Promise<RemoteFavoriteState>;
  setFavorite(
    desired: boolean,
    track: TrackItem,
    origin: TrackOrigin,
    scope: AccountScope
  ): Promise<FavoriteWriteReceipt>;
}

interface ConfirmedFavoriteDelta {
  liked: boolean;
  track: TrackItem;
  origin: TrackOrigin;
  scope: AccountScope;
  mutationSeq: number;
}

interface InFlightRefreshEntry {
  scope: AccountScope;
  seq: number;
  promise: Promise<void>;
}

/**
 * 按账号代次（`AccountScope`）严格隔离的多平台资料库镜像存储（1:1 移植 iOS `LibraryMirrorStore`）：
 * - 换号/退出登录立刻递增 `generation` 并清理旧账号内存与持久化镜像，彻底阻断旧回包污染 (L04)；
 * - 同账号并发非强制刷新自动合并，按递增 `seq` 防止慢刷新覆盖新快照；
 * - 保留刷新在途期间已确认的本地红心增删，并在刷新结束时重放；
 * - 分页中断/残缺快照绝不降级覆盖已有完整快照 (L01/L02)。
 */
@ObservedV2
export class LibraryMirrorStore {
  @Trace mirrorRevision: number = 0;
  @Trace loadingCount: number = 0;

  private readonly storageDir: string;
  private readonly adapter: JsonStorageAdapter;
  private readonly providers: Map<SyncPlatform, AccountLibraryProvider>;

  private readonly snapshots: Map<SyncPlatform, PlatformLibrarySnapshot> = new Map();
  private readonly activeScopes: Map<SyncPlatform, AccountScope> = new Map();
  private readonly loadingPlatforms: Set<SyncPlatform> = new Set();
  private readonly lastErrors: Map<SyncPlatform, string> = new Map();

  private readonly generations: Map<SyncPlatform, number> = new Map();
  private readonly refreshSeqCounter: Map<SyncPlatform, number> = new Map();
  private readonly lastCommittedSeq: Map<SyncPlatform, number> = new Map();
  private readonly mutationSeqCounter: Map<SyncPlatform, number> = new Map();
  private readonly inFlightRefreshes: Map<SyncPlatform, InFlightRefreshEntry> = new Map();
  private readonly confirmedDeltas: Map<SyncPlatform, Map<string, ConfirmedFavoriteDelta>> = new Map();

  constructor(
    storageDir: string,
    providers?: Map<SyncPlatform, AccountLibraryProvider>,
    adapter: JsonStorageAdapter = new FileSystemJsonStorageAdapter()
  ) {
    this.storageDir = `${storageDir}/mirrors`;
    this.adapter = adapter;
    this.providers = providers ?? new Map<SyncPlatform, AccountLibraryProvider>();
  }

  setProvider(platform: SyncPlatform, provider: AccountLibraryProvider): void {
    this.providers.set(platform, provider);
  }

  activeScope(platform: SyncPlatform): AccountScope | undefined {
    const _rev = this.mirrorRevision;
    if (_rev < 0) { return undefined; }
    return this.activeScopes.get(platform);
  }

  snapshot(platform: SyncPlatform): PlatformLibrarySnapshot | undefined {
    const _rev = this.mirrorRevision;
    if (_rev < 0) { return undefined; }
    return this.snapshots.get(platform);
  }

  isLoading(platform: SyncPlatform): boolean {
    const _c = this.loadingCount;
    if (_c < 0) { return false; }
    return this.loadingPlatforms.has(platform);
  }

  lastError(platform: SyncPlatform): string | undefined {
    const _rev = this.mirrorRevision;
    if (_rev < 0) { return undefined; }
    return this.lastErrors.get(platform);
  }

  /**
   * 绑定已登录账号：若账号变更，立即递增 generation 并切换隔离镜像，绝不残留旧号数据。
   */
  setSignedInAccount(platform: SyncPlatform, accountKey: string): AccountScope {
    const trimmed = accountKey.trim();
    const existing = this.activeScopes.get(platform);
    if (existing !== undefined && existing.accountKey === trimmed) {
      return existing;
    }

    const nextGen = (this.generations.get(platform) ?? 0) + 1;
    this.generations.set(platform, nextGen);
    const scope = new AccountScope(platform, trimmed, nextGen);
    this.activeScopes.set(platform, scope);
    this.inFlightRefreshes.delete(platform);
    this.confirmedDeltas.delete(platform);
    this.lastErrors.delete(platform);

    // 尝试从磁盘恢复该账号隔离镜像
    const restored = this.loadDiskMirror(platform, trimmed);
    if (restored !== undefined && restored.accountKey === trimmed) {
      restored.generation = nextGen;
      this.snapshots.set(platform, restored);
    } else {
      this.snapshots.delete(platform);
    }

    this.mirrorRevision += 1;
    return scope;
  }

  /**
   * 退出账号：递增 generation 并清空该平台内存镜像，阻断一切在途慢回包写回。
   */
  clearAccount(platform: SyncPlatform): void {
    const nextGen = (this.generations.get(platform) ?? 0) + 1;
    this.generations.set(platform, nextGen);
    this.activeScopes.delete(platform);
    this.snapshots.delete(platform);
    this.inFlightRefreshes.delete(platform);
    this.confirmedDeltas.delete(platform);
    this.lastErrors.delete(platform);
    if (this.loadingPlatforms.delete(platform)) {
      this.loadingCount = this.loadingPlatforms.size;
    }
    this.mirrorRevision += 1;
  }

  remoteFavoriteState(origin: TrackOrigin): RemoteFavoriteState {
    const _rev = this.mirrorRevision;
    if (_rev < 0) { return RemoteFavoriteState.UNKNOWN; }
    const platform = parseSyncPlatform(origin.provider);
    if (platform === undefined) {
      return RemoteFavoriteState.UNKNOWN;
    }
    const snap = this.snapshots.get(platform);
    if (snap === undefined) {
      return RemoteFavoriteState.UNKNOWN;
    }
    if (snap.likedSongKeys.has(origin.strictKey)) {
      return RemoteFavoriteState.LIKED;
    }
    if (snap.coverage === SyncCoverage.COMPLETE) {
      return RemoteFavoriteState.UNLIKED;
    }
    return RemoteFavoriteState.UNKNOWN;
  }

  applyConfirmedFavorite(liked: boolean, track: TrackItem, origin: TrackOrigin, scope: AccountScope): void {
    const platform = parseSyncPlatform(scope.provider);
    if (platform === undefined) { return; }
    const active = this.activeScopes.get(platform);
    if (active === undefined || !active.equals(scope)) { return; }

    const snap = (
      this.snapshots.get(platform) ??
      PlatformLibrarySnapshot.empty(scope.provider, scope.accountKey, scope.generation)
    ).clone();

    LibraryMirrorStore.applyFavoriteDelta(liked, track, origin, snap);
    snap.snapshotVersion += 1;
    this.snapshots.set(platform, snap);

    const mSeq = (this.mutationSeqCounter.get(platform) ?? 0) + 1;
    this.mutationSeqCounter.set(platform, mSeq);
    if (this.inFlightRefreshes.has(platform)) {
      let map = this.confirmedDeltas.get(platform);
      if (map === undefined) {
        map = new Map<string, ConfirmedFavoriteDelta>();
        this.confirmedDeltas.set(platform, map);
      }
      map.set(origin.strictKey, { liked, track: track.clone(), origin: origin.clone(), scope, mutationSeq: mSeq });
    }

    this.saveDiskMirror(platform, snap);
    this.mirrorRevision += 1;
  }

  async refresh(platform: SyncPlatform, force: boolean = false): Promise<void> {
    const scope = this.activeScopes.get(platform);
    const provider = this.providers.get(platform);
    if (scope === undefined || provider === undefined) {
      return;
    }

    if (!force) {
      const existingInFlight = this.inFlightRefreshes.get(platform);
      if (existingInFlight !== undefined && existingInFlight.scope.equals(scope)) {
        await existingInFlight.promise;
        return;
      }
      const existingSnap = this.snapshots.get(platform);
      if (
        existingSnap !== undefined &&
        (existingSnap.coverage === SyncCoverage.COMPLETE || existingSnap.coverage === SyncCoverage.CAPPED) &&
        Date.now() / 1000 - existingSnap.lastSyncedAt < 90
      ) {
        return;
      }
    }

    const seq = (this.refreshSeqCounter.get(platform) ?? 0) + 1;
    this.refreshSeqCounter.set(platform, seq);
    const startMutationSeq = this.mutationSeqCounter.get(platform) ?? 0;

    this.loadingPlatforms.add(platform);
    this.loadingCount = this.loadingPlatforms.size;

    const runPromise = (async (): Promise<void> => {
      try {
        const fresh = await provider.fetchSnapshot(scope);
        const curScope = this.activeScopes.get(platform);
        const committedSeq = this.lastCommittedSeq.get(platform) ?? 0;
        if (
          curScope === undefined ||
          !curScope.equals(scope) ||
          fresh.accountKey !== scope.accountKey ||
          fresh.provider !== scope.provider ||
          seq < committedSeq
        ) {
          return;
        }

        // 重放刷新在途期间已确认的本地红心增删，防止较旧服务端快照冲掉刚点的红心
        const deltaMap = this.confirmedDeltas.get(platform);
        if (deltaMap !== undefined) {
          const orderedDeltas = Array.from(deltaMap.values()).sort(
            (a: ConfirmedFavoriteDelta, b: ConfirmedFavoriteDelta) => a.mutationSeq - b.mutationSeq
          );
          for (let i = 0; i < orderedDeltas.length; i++) {
            const d = orderedDeltas[i];
            if (d.scope.equals(scope) && d.mutationSeq > startMutationSeq) {
              LibraryMirrorStore.applyFavoriteDelta(d.liked, d.track, d.origin, fresh);
            }
          }
        }

        // 分页中断保护：已有完整快照时绝不用残缺分页降级覆盖
        const existingSnap = this.snapshots.get(platform);
        if (
          fresh.coverage !== SyncCoverage.COMPLETE &&
          fresh.coverage !== SyncCoverage.CAPPED &&
          existingSnap !== undefined &&
          existingSnap.accountKey === scope.accountKey &&
          (existingSnap.coverage === SyncCoverage.COMPLETE || existingSnap.coverage === SyncCoverage.CAPPED)
        ) {
          this.lastErrors.set(platform, '列表分页未完整拉取，已保留上次完整快照');
          this.mirrorRevision += 1;
          return;
        }

        fresh.generation = scope.generation;
        fresh.snapshotVersion = Math.max(fresh.snapshotVersion, (existingSnap?.snapshotVersion ?? 0) + 1);
        fresh.lastSyncedAt = Date.now() / 1000;
        this.lastCommittedSeq.set(platform, seq);
        this.snapshots.set(platform, fresh);
        this.lastErrors.delete(platform);
        this.saveDiskMirror(platform, fresh);
        this.mirrorRevision += 1;
      } catch (err) {
        const curScope = this.activeScopes.get(platform);
        const curEntry = this.inFlightRefreshes.get(platform);
        if (curScope !== undefined && curScope.equals(scope) && curEntry !== undefined && curEntry.seq === seq) {
          this.lastErrors.set(platform, err instanceof Error ? err.message : String(err));
          this.mirrorRevision += 1;
        }
      } finally {
        const curEntry = this.inFlightRefreshes.get(platform);
        if (curEntry !== undefined && curEntry.seq === seq) {
          this.inFlightRefreshes.delete(platform);
          this.confirmedDeltas.delete(platform);
          this.loadingPlatforms.delete(platform);
          this.loadingCount = this.loadingPlatforms.size;
        }
      }
    })();

    this.inFlightRefreshes.set(platform, { scope, seq, promise: runPromise });
    await runPromise;
  }

  private static applyFavoriteDelta(
    liked: boolean,
    track: TrackItem,
    origin: TrackOrigin,
    snap: PlatformLibrarySnapshot
  ): void {
    if (liked) {
      snap.likedSongKeys.add(origin.strictKey);
      let exists = false;
      for (let i = 0; i < snap.likedTracks.length; i++) {
        if (snap.likedTracks[i].resolvedOrigin.strictKey === origin.strictKey) {
          exists = true;
          break;
        }
      }
      if (!exists) {
        const inserted = track.clone();
        inserted.origin = origin.clone();
        snap.likedTracks.unshift(inserted);
      }
    } else {
      snap.likedSongKeys.delete(origin.strictKey);
      snap.likedTracks = snap.likedTracks.filter(
        (t: TrackItem) => t.resolvedOrigin.strictKey !== origin.strictKey
      );
    }
  }

  private mirrorWriter(platform: SyncPlatform, accountKey: string): AtomicJsonFileWriter {
    const safeKey = accountKey.replace(/[^A-Za-z0-9_-]/g, '_');
    const main = `${this.storageDir}/mirror-${platform}-${safeKey}.json`;
    const backup = `${this.storageDir}/mirror-${platform}-${safeKey}.backup.json`;
    return new AtomicJsonFileWriter(main, backup, this.adapter);
  }

  private saveDiskMirror(platform: SyncPlatform, snap: PlatformLibrarySnapshot): void {
    const writer = this.mirrorWriter(platform, snap.accountKey);
    writer.writeImmediate(JSON.stringify(snap.toJSON()));
  }

  private loadDiskMirror(platform: SyncPlatform, accountKey: string): PlatformLibrarySnapshot | undefined {
    const writer = this.mirrorWriter(platform, accountKey);
    const res = writer.readWithBackupFallback();
    if (res.text === undefined) { return undefined; }
    try {
      const parsed = JSON.parse(res.text) as PlatformLibrarySnapshotData;
      return PlatformLibrarySnapshot.fromJSON(parsed);
    } catch {
      return undefined;
    }
  }
}

interface FavoriteOutboxItem {
  key: string;
  scope: AccountScope;
  origin: TrackOrigin;
  track: TrackItem;
  desired: boolean;
  revision: number;
}

interface InFlightFavoriteTask {
  token: number;
  promise: Promise<void>;
}

/**
 * 统一红心收藏协调器（1:1 移植 iOS `FavoriteCoordinator`）：
 * - 点击瞬间捕获曲目与固定 `TrackOrigin` 快照，不受切歌影响 (F01)；
 * - 同键连点合并为固定 `desired` 目标值，单键在途请求严格 `<= 1` (F02)；
 * - 遵循平台能力表，不支持取消时不伪报远端已取消 (F04)；
 * - 换号/退出/关同步立即取消旧任务，绝不向新账号补发；瞬态失败前先单次回读验证 (F05)。
 */
@ObservedV2
export class FavoriteCoordinator {
  @Trace syncRevision: number = 0;
  @Trace lastSyncNotice: string | undefined = undefined;

  onSyncResultNotice?: (message: string) => void;

  private readonly library: LibraryStore;
  private readonly mirrorStore: LibraryMirrorStore;
  private readonly providers: Map<SyncPlatform, FavoriteSyncProvider>;
  private readonly syncEnabledByPlatform: Map<SyncPlatform, boolean> = new Map([
    [SyncPlatform.NETEASE, true],
    [SyncPlatform.QQ, true],
    [SyncPlatform.KUGOU, true],
    [SyncPlatform.BILIBILI, false]
  ]);

  private readonly outbox: Map<string, FavoriteOutboxItem> = new Map();
  private readonly inFlightTasks: Map<string, InFlightFavoriteTask> = new Map();
  private readonly localOnlyKeys: Set<string> = new Set();
  private readonly confirmedRemoteByOriginKey: Map<string, RemoteFavoriteState> = new Map();
  private readonly lastErrorByOriginKey: Map<string, string> = new Map();
  private revisionCounter: number = 0;
  private tokenCounter: number = 0;
  private readonly maxRetries: number;
  private readonly retryBaseDelayMs: number;

  constructor(
    library: LibraryStore,
    mirrorStore: LibraryMirrorStore,
    providers?: Map<SyncPlatform, FavoriteSyncProvider>,
    maxRetries: number = 2,
    retryBaseDelayMs: number = 350
  ) {
    this.library = library;
    this.mirrorStore = mirrorStore;
    this.providers = providers ?? new Map<SyncPlatform, FavoriteSyncProvider>();
    this.maxRetries = maxRetries;
    this.retryBaseDelayMs = retryBaseDelayMs;
  }

  setProvider(platform: SyncPlatform, provider: FavoriteSyncProvider): void {
    this.providers.set(platform, provider);
  }

  isSyncEnabled(platform: SyncPlatform): boolean {
    const _rev = this.syncRevision;
    if (_rev < 0) { return false; }
    return this.syncEnabledByPlatform.get(platform) ?? true;
  }

  setSyncEnabled(platform: SyncPlatform, enabled: boolean): void {
    this.syncEnabledByPlatform.set(platform, enabled);
    if (!enabled) {
      this.cancelPendingTasks(platform);
    }
    this.syncRevision += 1;
  }

  cancelPendingTasks(platform: SyncPlatform): void {
    const prefix = `${platform}:`;
    const toDeleteLocal: string[] = [];
    this.localOnlyKeys.forEach((k: string) => {
      if (k.startsWith(prefix)) { toDeleteLocal.push(k); }
    });
    for (let i = 0; i < toDeleteLocal.length; i++) {
      this.localOnlyKeys.delete(toDeleteLocal[i]);
    }

    const outboxKeys = Array.from(this.outbox.keys());
    for (let i = 0; i < outboxKeys.length; i++) {
      if (outboxKeys[i].startsWith(prefix)) {
        this.outbox.delete(outboxKeys[i]);
      }
    }
    const flightKeys = Array.from(this.inFlightTasks.keys());
    for (let i = 0; i < flightKeys.length; i++) {
      if (flightKeys[i].startsWith(prefix)) {
        this.inFlightTasks.delete(flightKeys[i]);
      }
    }

    const confKeys = Array.from(this.confirmedRemoteByOriginKey.keys());
    for (let i = 0; i < confKeys.length; i++) {
      if (confKeys[i].startsWith(prefix)) {
        this.confirmedRemoteByOriginKey.delete(confKeys[i]);
      }
    }
    const errKeys = Array.from(this.lastErrorByOriginKey.keys());
    for (let i = 0; i < errKeys.length; i++) {
      if (errKeys[i].startsWith(prefix)) {
        this.lastErrorByOriginKey.delete(errKeys[i]);
      }
    }
    this.syncRevision += 1;
  }

  isTrackLiked(track: TrackItem): boolean {
    const _rev = this.syncRevision;
    const _mRev = this.mirrorStore.mirrorRevision;
    if (_rev < 0 || _mRev < 0) { return false; }

    const origin = track.resolvedOrigin;
    const platform = parseSyncPlatform(origin.provider);
    if (!origin.isStrictRemoteWritable || platform === undefined || !this.isSyncEnabled(platform)) {
      return this.library.isFavorite(track);
    }
    const scope = this.mirrorStore.activeScope(platform);
    if (scope === undefined) {
      return this.library.isFavorite(track);
    }
    const opKey = `${scope.storageKey}|${origin.strictKey}`;
    const pending = this.outbox.get(opKey);
    if (pending !== undefined && pending.scope.equals(scope)) {
      return pending.desired;
    }
    if (this.localOnlyKeys.has(opKey)) {
      return this.library.isFavorite(track);
    }
    const mirrorState = this.mirrorStore.remoteFavoriteState(origin);
    if (mirrorState !== RemoteFavoriteState.UNKNOWN) {
      return mirrorState === RemoteFavoriteState.LIKED;
    }
    const confirmed = this.confirmedRemoteByOriginKey.get(origin.strictKey);
    if (confirmed !== undefined) {
      return confirmed === RemoteFavoriteState.LIKED;
    }
    return this.library.isFavorite(track);
  }

  lastErrorFor(track: TrackItem): string | undefined {
    const _rev = this.syncRevision;
    if (_rev < 0) { return undefined; }
    return this.lastErrorByOriginKey.get(track.resolvedOrigin.strictKey);
  }

  setFavorite(desired: boolean, track: TrackItem): string {
    const origin = track.resolvedOrigin;
    const snapshotTrack = track.clone();
    this.library.setLocalFavorite(desired, snapshotTrack);
    this.lastErrorByOriginKey.delete(origin.strictKey);

    const platform = parseSyncPlatform(origin.provider);
    if (!origin.isStrictRemoteWritable || platform === undefined) {
      const msg = desired ? '已在本机收藏' : '已从本机取消喜欢';
      this.lastSyncNotice = msg;
      this.syncRevision += 1;
      return msg;
    }

    const scope = this.mirrorStore.activeScope(platform);
    if (scope === undefined) {
      const msg = desired
        ? `已在本机收藏（${getSyncPlatformLabel(platform)}未登录）`
        : '已取消本机喜欢';
      this.lastSyncNotice = msg;
      this.syncRevision += 1;
      return msg;
    }

    if (!this.isSyncEnabled(platform)) {
      const msg = desired ? '已在本机收藏（已关闭平台同步）' : '已取消本机喜欢';
      this.lastSyncNotice = msg;
      this.syncRevision += 1;
      return msg;
    }

    this.revisionCounter += 1;
    const rev = this.revisionCounter;
    const opKey = `${scope.storageKey}|${origin.strictKey}`;
    this.outbox.set(opKey, {
      key: opKey,
      scope,
      origin,
      track: snapshotTrack,
      desired,
      revision: rev
    });
    this.syncRevision += 1;

    if (!this.inFlightTasks.has(opKey)) {
      this.startDispatchLoop(opKey, platform);
    }

    const msg = desired
      ? `正在同步喜欢到${getSyncPlatformLabel(platform)}…`
      : `正在同步取消${getSyncPlatformLabel(platform)}喜欢…`;
    this.lastSyncNotice = msg;
    return msg;
  }

  toggleFavorite(track: TrackItem): string {
    return this.setFavorite(!this.isTrackLiked(track), track);
  }

  async waitUntilIdle(): Promise<void> {
    while (this.inFlightTasks.size > 0) {
      const current = Array.from(this.inFlightTasks.values()).map((e: InFlightFavoriteTask) => e.promise);
      await Promise.all(current);
    }
  }

  private startDispatchLoop(opKey: string, platform: SyncPlatform): void {
    this.tokenCounter += 1;
    const token = this.tokenCounter;

    const isCurrent = (item: FavoriteOutboxItem): boolean => {
      const flight = this.inFlightTasks.get(opKey);
      const latest = this.outbox.get(opKey);
      const activeScope = this.mirrorStore.activeScope(platform);
      return (
        flight !== undefined &&
        flight.token === token &&
        latest !== undefined &&
        latest.revision === item.revision &&
        activeScope !== undefined &&
        activeScope.equals(item.scope) &&
        this.isSyncEnabled(platform)
      );
    };

    const run = (async (): Promise<void> => {
      try {
        const provider = this.providers.get(platform);
        if (provider === undefined) {
          this.outbox.delete(opKey);
          return;
        }
        while (true) {
          const item = this.outbox.get(opKey);
          if (item === undefined || !isCurrent(item)) {
            break;
          }
          const caps = await provider.capabilities(item.scope);
          if (!isCurrent(item)) { continue; }

          const originKey = item.origin.strictKey;
          const expected = item.desired ? RemoteFavoriteState.LIKED : RemoteFavoriteState.UNLIKED;
          let notice: string | undefined = undefined;
          let confirmed = false;

          if (item.desired ? !caps.addFavorite : !caps.removeFavorite) {
            this.localOnlyKeys.add(opKey);
            notice = `${getSyncPlatformLabel(platform)}不支持此同步操作，仅更新本机星标`;
          } else {
            this.localOnlyKeys.delete(opKey);
            for (let attempt = 0; attempt <= this.maxRetries; attempt++) {
              if (!isCurrent(item)) { break; }
              try {
                const receipt = await provider.setFavorite(item.desired, item.track, item.origin, item.scope);
                if (receipt === FavoriteWriteReceipt.CONFIRMED) {
                  confirmed = true;
                } else {
                  notice = '请求已提交，待平台确认';
                }
                break;
              } catch (err) {
                if (!isCurrent(item)) { break; }
                const errMsg = err instanceof Error ? err.message : String(err);
                notice = `${getSyncPlatformLabel(platform)}同步失败：${errMsg}`;

                // 首次失败且支持回读时，先核验远端是否实际已落盘
                if (attempt === 0 && caps.readFavorite) {
                  try {
                    const state = await provider.status(item.origin, item.scope);
                    if (!isCurrent(item)) { break; }
                    if (state === expected) {
                      confirmed = true;
                      break;
                    }
                  } catch {
                    // continue to retry
                  }
                }
                if (attempt < this.maxRetries && this.retryBaseDelayMs > 0) {
                  await delayMs(this.retryBaseDelayMs * (1 << attempt));
                }
              }
            }
          }

          if (!isCurrent(item)) { continue; }
          if (confirmed) {
            this.confirmedRemoteByOriginKey.set(originKey, expected);
            this.mirrorStore.applyConfirmedFavorite(item.desired, item.track, item.origin, item.scope);
            this.lastErrorByOriginKey.delete(originKey);
            notice = item.desired
              ? `已同步喜欢到${getSyncPlatformLabel(platform)}`
              : `已从${getSyncPlatformLabel(platform)}取消喜欢`;
          } else if (notice !== undefined) {
            this.lastErrorByOriginKey.set(originKey, notice);
          }

          this.outbox.delete(opKey);
          this.syncRevision += 1;
          if (notice !== undefined) {
            this.lastSyncNotice = notice;
            if (this.onSyncResultNotice !== undefined) {
              this.onSyncResultNotice(notice);
            }
          }
        }
      } finally {
        const flight = this.inFlightTasks.get(opKey);
        if (flight !== undefined && flight.token === token) {
          this.inFlightTasks.delete(opKey);
          this.syncRevision += 1;
        }
      }
    })();

    this.inFlightTasks.set(opKey, { token, promise: run });
  }
}

function delayMs(ms: number): Promise<void> {
  return new Promise<void>((resolve) => {
    setTimeout(() => {
      resolve();
    }, ms);
  });
}

export function parseSyncPlatform(raw: string): SyncPlatform | undefined {
  switch (raw.toLowerCase()) {
    case SyncPlatform.NETEASE:
      return SyncPlatform.NETEASE;
    case SyncPlatform.QQ:
      return SyncPlatform.QQ;
    case SyncPlatform.KUGOU:
      return SyncPlatform.KUGOU;
    case SyncPlatform.BILIBILI:
      return SyncPlatform.BILIBILI;
    default:
      return undefined;
  }
}

// MARK: - Live Platform Provider Implementations

class LiveNeteaseLibraryProvider implements AccountLibraryProvider {
  private readonly hub: NativeMusicHub;
  constructor(hub: NativeMusicHub) { this.hub = hub; }

  async fetchSnapshot(scope: AccountScope): Promise<PlatformLibrarySnapshot> {
    const uid = parseInt(scope.accountKey, 10) || 0;
    if (uid <= 0) { throw new Error('无效的网易云 UID'); }
    const plRes = await this.hub.netease.fetchUserPlaylists(uid);
    const likedRes = await this.hub.netease.fetchUserLikedTracks(uid, plRes.likedPlaylistId, 5000);
    const likedKeys = new Set<string>();
    for (let i = 0; i < likedRes.orderedIds.length; i++) {
      likedKeys.add(new TrackOrigin('netease', 'song_id', likedRes.orderedIds[i]).strictKey);
    }
    const cov = likedRes.isComplete
      ? SyncCoverage.COMPLETE
      : (likedRes.isCapped ? SyncCoverage.CAPPED : SyncCoverage.PARTIAL);
    return new PlatformLibrarySnapshot(
      SyncPlatform.NETEASE,
      scope.accountKey,
      scope.generation,
      1,
      likedRes.tracks,
      plRes.created,
      plRes.collected,
      likedKeys,
      cov,
      Date.now() / 1000,
      plRes.likedPlaylistId
    );
  }
}

class LiveBilibiliLibraryProvider implements AccountLibraryProvider {
  private readonly hub: NativeMusicHub;
  constructor(hub: NativeMusicHub) { this.hub = hub; }

  async fetchSnapshot(scope: AccountScope): Promise<PlatformLibrarySnapshot> {
    const res = await this.hub.bilibili.fetchAccountFavoritesSnapshot(scope.accountKey);
    const likedKeys = new Set<string>();
    for (let i = 0; i < res.likedTracks.length; i++) {
      likedKeys.add(res.likedTracks[i].resolvedOrigin.strictKey);
    }
    return new PlatformLibrarySnapshot(
      SyncPlatform.BILIBILI,
      scope.accountKey,
      scope.generation,
      1,
      res.likedTracks,
      res.created,
      res.collected,
      likedKeys,
      SyncCoverage.COMPLETE,
      Date.now() / 1000,
      res.defaultFolderId
    );
  }
}

class LiveQqLibraryProvider implements AccountLibraryProvider {
  private readonly hub: NativeMusicHub;
  constructor(hub: NativeMusicHub) { this.hub = hub; }

  async fetchSnapshot(scope: AccountScope): Promise<PlatformLibrarySnapshot> {
    const payload = await this.hub.qq.fetchUserLibraryOverview(scope.accountKey);
    const likedKeys = new Set<string>();
    for (let i = 0; i < payload.likedTracks.length; i++) {
      likedKeys.add(payload.likedTracks[i].resolvedOrigin.strictKey);
    }
    return new PlatformLibrarySnapshot(
      SyncPlatform.QQ,
      scope.accountKey,
      scope.generation,
      1,
      payload.likedTracks,
      payload.createdPlaylists,
      payload.collectedPlaylists,
      likedKeys,
      payload.isComplete ? SyncCoverage.COMPLETE : SyncCoverage.PARTIAL,
      Date.now() / 1000,
      payload.likedDisstid.length > 0 ? payload.likedDisstid : undefined,
      payload.likedDirId
    );
  }
}

class LiveKugouLibraryProvider implements AccountLibraryProvider {
  private readonly hub: NativeMusicHub;
  constructor(hub: NativeMusicHub) { this.hub = hub; }

  async fetchSnapshot(scope: AccountScope): Promise<PlatformLibrarySnapshot> {
    const payload = await this.hub.kugou.fetchUserLibraryOverview(scope.accountKey);
    const likedKeys = new Set<string>();
    for (let i = 0; i < payload.likedTracks.length; i++) {
      likedKeys.add(payload.likedTracks[i].resolvedOrigin.strictKey);
    }
    return new PlatformLibrarySnapshot(
      SyncPlatform.KUGOU,
      scope.accountKey,
      scope.generation,
      1,
      payload.likedTracks,
      payload.createdPlaylists,
      payload.collectedPlaylists,
      likedKeys,
      payload.isComplete ? SyncCoverage.COMPLETE : SyncCoverage.PARTIAL,
      Date.now() / 1000,
      payload.likedGlobalCollectionId.length > 0 ? payload.likedGlobalCollectionId : undefined,
      payload.likedListId,
      payload.likedListVer
    );
  }
}

class LiveNeteaseFavoriteProvider implements FavoriteSyncProvider {
  private readonly hub: NativeMusicHub;
  private readonly mirrorStore: LibraryMirrorStore;

  constructor(hub: NativeMusicHub, mirrorStore: LibraryMirrorStore) {
    this.hub = hub;
    this.mirrorStore = mirrorStore;
  }

  async capabilities(_scope: AccountScope): Promise<LibraryCapabilities> {
    return FULL_LIBRARY_CAPABILITIES;
  }

  async status(origin: TrackOrigin, scope: AccountScope): Promise<RemoteFavoriteState> {
    const snap = this.mirrorStore.snapshot(SyncPlatform.NETEASE);
    const pid = snap?.likedContainerId;
    if (pid !== undefined && pid.length > 0) {
      const ids = await this.hub.netease.fetchLikedPlaylistTrackIds(pid);
      return ids.includes(origin.songID) ? RemoteFavoriteState.LIKED : RemoteFavoriteState.UNLIKED;
    }
    const uid = parseInt(scope.accountKey, 10) || 0;
    const ids = await this.hub.netease.fetchUserLikedSongIds(uid);
    return ids.includes(origin.songID) ? RemoteFavoriteState.LIKED : RemoteFavoriteState.UNLIKED;
  }

  async setFavorite(
    desired: boolean,
    _track: TrackItem,
    origin: TrackOrigin,
    scope: AccountScope
  ): Promise<FavoriteWriteReceipt> {
    const uid = parseInt(scope.accountKey, 10) || 0;
    const pid = this.mirrorStore.snapshot(SyncPlatform.NETEASE)?.likedContainerId;
    await this.hub.netease.setSongFavorite(origin.songID, desired, uid, pid);
    return FavoriteWriteReceipt.CONFIRMED;
  }
}

class LiveQqFavoriteProvider implements FavoriteSyncProvider {
  private readonly hub: NativeMusicHub;
  private readonly mirrorStore: LibraryMirrorStore;

  constructor(hub: NativeMusicHub, mirrorStore: LibraryMirrorStore) {
    this.hub = hub;
    this.mirrorStore = mirrorStore;
  }

  async capabilities(_scope: AccountScope): Promise<LibraryCapabilities> {
    return FULL_LIBRARY_CAPABILITIES;
  }

  async status(_origin: TrackOrigin, _scope: AccountScope): Promise<RemoteFavoriteState> {
    return RemoteFavoriteState.UNKNOWN;
  }

  async setFavorite(
    desired: boolean,
    track: TrackItem,
    _origin: TrackOrigin,
    _scope: AccountScope
  ): Promise<FavoriteWriteReceipt> {
    const dirId = this.mirrorStore.snapshot(SyncPlatform.QQ)?.likedDirId ?? 201;
    await this.hub.qq.setSongFavorite(track, desired, dirId);
    return FavoriteWriteReceipt.CONFIRMED;
  }
}

class LiveReadOnlyFavoriteProvider implements FavoriteSyncProvider {
  async capabilities(_scope: AccountScope): Promise<LibraryCapabilities> {
    return READ_ONLY_LIBRARY_CAPABILITIES;
  }

  async status(_origin: TrackOrigin, _scope: AccountScope): Promise<RemoteFavoriteState> {
    return RemoteFavoriteState.UNKNOWN;
  }

  async setFavorite(
    _desired: boolean,
    _track: TrackItem,
    _origin: TrackOrigin,
    _scope: AccountScope
  ): Promise<FavoriteWriteReceipt> {
    return FavoriteWriteReceipt.ACCEPTED;
  }
}

export function attachLiveSyncProviders(
  hub: NativeMusicHub,
  mirrorStore: LibraryMirrorStore,
  favorites: FavoriteCoordinator
): void {
  mirrorStore.setProvider(SyncPlatform.NETEASE, new LiveNeteaseLibraryProvider(hub));
  mirrorStore.setProvider(SyncPlatform.BILIBILI, new LiveBilibiliLibraryProvider(hub));
  mirrorStore.setProvider(SyncPlatform.QQ, new LiveQqLibraryProvider(hub));
  mirrorStore.setProvider(SyncPlatform.KUGOU, new LiveKugouLibraryProvider(hub));

  favorites.setProvider(SyncPlatform.NETEASE, new LiveNeteaseFavoriteProvider(hub, mirrorStore));
  favorites.setProvider(SyncPlatform.QQ, new LiveQqFavoriteProvider(hub, mirrorStore));
  favorites.setProvider(SyncPlatform.KUGOU, new LiveReadOnlyFavoriteProvider());
  favorites.setProvider(SyncPlatform.BILIBILI, new LiveReadOnlyFavoriteProvider());
}
