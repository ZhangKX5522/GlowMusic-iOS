import { common } from '@kit.AbilityKit';
import { request } from '@kit.BasicServicesKit';
import { fileIo } from '@kit.CoreFileKit';
import { BackgroundRunningCoordinator } from '../audio/BackgroundRunningCoordinator';
import { NativeLyricsService } from '../lyrics/NativeLyricsService';
import { ArtworkCacheManager } from '../media/ArtworkCacheManager';
import {
  DownloadedRecord,
  DownloadedRecordData,
  DownloadSettings,
  DownloadSettingsData,
  DownloadsPersistenceBundleData,
  DownloadTaskState,
  isDownloadStateActiveOrPending
} from '../models/DownloadModels';
import {
  BilibiliQuality,
  KugouQuality,
  LyricSourcePref,
  NetEaseQuality,
  QQQuality,
  StorefrontCode,
  TrackItem
} from '../models/TrackModels';
import { BilibiliService } from '../music/BilibiliService';
import { DirectStream, DownloadResolveOutcome, DownloadResolveStatus } from '../music/MusicTypes';
import { NativeMusicHub } from '../music/NativeMusicHub';
import { sha256Hex } from '../network/CryptoUtil';
import { defaultHttpTransport, HttpTransport } from '../network/HttpClient';
import {
  AtomicJsonFileWriter,
  FileSystemJsonStorageAdapter,
  JsonStorageAdapter
} from '../storage/AtomicJsonFileWriter';
import { LiveViewCoordinator } from './LiveViewCoordinator';

export interface DownloadTransferRequest {
  recordId: string;
  url: string;
  destinationPath: string;
  headers: Record<string, string>;
  wifiOnly: boolean;
  title: string;
}

export interface DownloadTransferCallbacks {
  onProgress: (bytesWritten: number, totalBytes: number) => void;
  onCompleted: (filePath: string, totalBytes: number) => void;
  onFailed: (message: string, httpStatus?: number) => void;
}

export interface ActiveTransferHandle {
  pause(): Promise<void>;
  resume(): Promise<void>;
  cancel(): Promise<void>;
}

/**
 * 传输后端抽象（生产环境走 `@kit.BasicServicesKit` `request.agent` 后台流式下载，单测可注入内存替身）。
 */
export interface DownloadTransferBackend {
  startTransfer(req: DownloadTransferRequest, callbacks: DownloadTransferCallbacks): Promise<ActiveTransferHandle>;
  reconcileBackgroundTasks?(): Promise<void>;
}

export interface DownloadStreamResolver {
  resolve(track: TrackItem, quality: NetEaseQuality): Promise<DownloadResolveOutcome>;
}

class RequestAgentTransferHandle implements ActiveTransferHandle {
  private readonly task: request.agent.Task;
  private readonly onCancel: () => void;

  constructor(task: request.agent.Task, onCancel: () => void) {
    this.task = task;
    this.onCancel = onCancel;
  }

  async pause(): Promise<void> {
    try { await this.task.pause(); } catch { /* ignore */ }
  }

  async resume(): Promise<void> {
    try { await this.task.resume(); } catch { /* ignore */ }
  }

  async cancel(): Promise<void> {
    this.onCancel();
    try { await this.task.stop(); } catch { /* ignore */ }
    try { await request.agent.remove(this.task.tid); } catch { /* ignore */ }
  }
}

class RcpFallbackTransferHandle implements ActiveTransferHandle {
  private readonly onStop: () => void;

  constructor(onStop: () => void) {
    this.onStop = onStop;
  }

  async pause(): Promise<void> {
    this.onStop();
  }

  async resume(): Promise<void> {}

  async cancel(): Promise<void> {
    this.onStop();
  }
}

class HarmonyRequestAgentBackend implements DownloadTransferBackend {
  private context?: common.UIAbilityContext;
  private readonly fallbackHttp: HttpTransport;

  constructor(fallbackHttp: HttpTransport = defaultHttpTransport) {
    this.fallbackHttp = fallbackHttp;
  }

  attachContext(context: common.UIAbilityContext): void {
    this.context = context;
  }

  async reconcileBackgroundTasks(): Promise<void> {
    if (this.context === undefined) { return; }
    try {
      await request.agent.search();
    } catch {
      // ignore if system transfer agent unavailable
    }
  }

  async startTransfer(req: DownloadTransferRequest, callbacks: DownloadTransferCallbacks): Promise<ActiveTransferHandle> {
    // 优先使用 HarmonyOS 原生 `request.agent` 后台流式下载（切后台、锁屏照常落盘）
    if (this.context !== undefined) {
      try {
        ensureDirForFile(req.destinationPath);
        const cfg: request.agent.Config = {
          action: request.agent.Action.DOWNLOAD,
          url: req.url,
          title: req.title,
          mode: request.agent.Mode.BACKGROUND,
          overwrite: true,
          network: req.wifiOnly ? request.agent.Network.WIFI : request.agent.Network.ANY,
          headers: req.headers,
          saveas: req.destinationPath,
          retry: true,
          redirect: true
        };
        const task = await request.agent.create(this.context, cfg);
        let settled = false;
        task.on('progress', (prog: request.agent.Progress) => {
          if (settled) { return; }
          const total = prog.sizes.length > 0 && prog.sizes[0] > 0 ? prog.sizes[0] : 0;
          callbacks.onProgress(prog.processed, total);
        });
        task.on('completed', (prog: request.agent.Progress) => {
          if (settled) { return; }
          settled = true;
          const total = prog.sizes.length > 0 && prog.sizes[0] > 0 ? prog.sizes[0] : prog.processed;
          callbacks.onCompleted(req.destinationPath, total);
        });
        task.on('failed', (_prog: request.agent.Progress) => {
          if (settled) { return; }
          settled = true;
          callbacks.onFailed('后台下载任务失败');
        });
        await task.start();

        return new RequestAgentTransferHandle(task, () => {
          settled = true;
        });
      } catch {
        // Fallback to direct RCP HTTP write below
      }
    }

    // 兜底：无 UIAbilityContext 或不支持 agent 时通过 RCP 拉取原子落盘
    let cancelled = false;
    void (async (): Promise<void> => {
      try {
        const resp = await this.fallbackHttp.request({
          url: req.url,
          method: 'GET',
          headers: req.headers,
          timeoutMs: 60000
        });
        if (cancelled) { return; }
        if (resp.statusCode < 200 || resp.statusCode >= 300 || resp.bodyBytes === undefined) {
          callbacks.onFailed(`HTTP ${resp.statusCode}`, resp.statusCode);
          return;
        }
        writeBytesFileAtomic(req.destinationPath, resp.bodyBytes);
        callbacks.onProgress(resp.bodyBytes.byteLength, resp.bodyBytes.byteLength);
        callbacks.onCompleted(req.destinationPath, resp.bodyBytes.byteLength);
      } catch (err) {
        if (!cancelled) {
          callbacks.onFailed(err instanceof Error ? err.message : '网络下载异常');
        }
      }
    })();

    return new RcpFallbackTransferHandle(() => {
      cancelled = true;
    });
  }
}

function ensureDirForFile(filePath: string): void {
  const slash = filePath.lastIndexOf('/');
  if (slash <= 0) { return; }
  const dir = filePath.substring(0, slash);
  const parts = dir.split('/');
  let cur = dir.startsWith('/') ? '' : '.';
  for (let i = 0; i < parts.length; i++) {
    const seg = parts[i];
    if (seg.length === 0) { continue; }
    cur = cur === '' ? `/${seg}` : `${cur}/${seg}`;
    try {
      if (!fileIo.accessSync(cur)) { fileIo.mkdirSync(cur); }
    } catch {
      try { fileIo.mkdirSync(cur); } catch { /* ignore */ }
    }
  }
}

function writeBytesFileAtomic(filePath: string, bytes: Uint8Array): void {
  ensureDirForFile(filePath);
  const tmp = `${filePath}.${Date.now()}.tmp`;
  let f: fileIo.File | undefined = undefined;
  try {
    f = fileIo.openSync(tmp, fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC);
    const copy = new Uint8Array(bytes.byteLength);
    copy.set(bytes);
    fileIo.writeSync(f.fd, copy.buffer);
    fileIo.fsyncSync(f.fd);
    fileIo.closeSync(f);
    f = undefined;
    fileIo.renameSync(tmp, filePath);
  } catch {
    if (f !== undefined) {
      try { fileIo.closeSync(f); } catch { /* ignore */ }
    }
    try { fileIo.unlinkSync(tmp); } catch { /* ignore */ }
  }
}

function safeFileSize(filePath: string): number {
  try {
    const st = fileIo.statSync(filePath);
    return st.size;
  } catch {
    return -1;
  }
}

function removeFileIfExists(filePath: string): void {
  try {
    if (fileIo.accessSync(filePath)) { fileIo.unlinkSync(filePath); }
  } catch {
    // ignore
  }
}

/**
 * 统一后台批量下载与离线内容管理引擎（1:1 移植 iOS `DownloadManager`）：
 * - 基于 `@kit.BasicServicesKit` `request.agent`（`Mode.BACKGROUND`）+ `@kit.BackgroundTasksKit` `DATA_TRANSFER` 保活，切后台/锁屏照常流式落盘；
 * - 严格执行 JIT 启动前取链，彻底规避网易云 CDN `expi=1200` 20 分钟过期问题；遇 403/410/416 自动刷新直链重试一次；
 * - 校验落盘体积，拦截 `< 4KB` 损坏文件与网易云付费播客 26KB 试听提示陷阱；
 * - 落盘后静默预缓存离线封面与逐字歌词（B 站先清洗标题），实现完整飞行模式离线播放；
 * - 实时驱动 `LiveViewCoordinator`（鸿蒙实况窗 + 进度条通知降级）。
 */
@ObservedV2
export class DownloadManager {
  @Trace records: DownloadedRecord[] = [];
  @Trace settings: DownloadSettings = DownloadSettings.createDefault();
  @Trace revision: number = 0;

  readonly rootDir: string;
  readonly audioDir: string;
  private readonly indexWriter: AtomicJsonFileWriter;
  private readonly settingsWriter: AtomicJsonFileWriter;
  private readonly backend: DownloadTransferBackend;
  private readonly defaultAgentBackend?: HarmonyRequestAgentBackend;
  private readonly liveView: LiveViewCoordinator;
  private readonly bgRunning?: BackgroundRunningCoordinator;
  private readonly artworkCache?: ArtworkCacheManager;
  private readonly lyricsService?: NativeLyricsService;
  private readonly musicHub?: NativeMusicHub;
  private readonly customResolver?: DownloadStreamResolver;
  private readonly verifyDiskFiles: boolean;

  private readonly activeHandles: Map<string, ActiveTransferHandle> = new Map();
  private readonly retriedFreshIds: Set<string> = new Set();
  private readonly lastProgressEmitMs: Map<string, number> = new Map();

  private lyricProvidersProvider?: () => string[];

  onDownloadCompleted?: (record: DownloadedRecord) => void;

  setLyricProvidersProvider(provider: () => string[]): void {
    this.lyricProvidersProvider = provider;
  }

  constructor(
    storageDir: string,
    musicHub?: NativeMusicHub,
    artworkCache?: ArtworkCacheManager,
    lyricsService?: NativeLyricsService,
    bgRunning?: BackgroundRunningCoordinator,
    storageAdapter: JsonStorageAdapter = new FileSystemJsonStorageAdapter(),
    customBackend?: DownloadTransferBackend,
    customResolver?: DownloadStreamResolver,
    enableLiveView: boolean = true,
    verifyDiskFiles: boolean = true
  ) {
    this.rootDir = `${storageDir}/Downloads`;
    this.audioDir = `${this.rootDir}/audio`;
    this.musicHub = musicHub;
    this.artworkCache = artworkCache;
    this.lyricsService = lyricsService;
    this.bgRunning = bgRunning;
    this.customResolver = customResolver;
    this.verifyDiskFiles = verifyDiskFiles;

    if (customBackend !== undefined) {
      this.backend = customBackend;
    } else {
      const agent = new HarmonyRequestAgentBackend();
      this.defaultAgentBackend = agent;
      this.backend = agent;
    }
    this.liveView = new LiveViewCoordinator(enableLiveView);

    this.indexWriter = new AtomicJsonFileWriter(
      `${this.rootDir}/downloads-index.json`,
      `${this.rootDir}/downloads-index.backup.json`,
      storageAdapter
    );
    this.settingsWriter = new AtomicJsonFileWriter(
      `${this.rootDir}/download-settings.json`,
      `${this.rootDir}/download-settings.backup.json`,
      storageAdapter
    );

    this.loadSettings();
    this.loadIndex();
  }

  attachContext(context: common.UIAbilityContext): void {
    if (this.defaultAgentBackend !== undefined) {
      this.defaultAgentBackend.attachContext(context);
      void this.defaultAgentBackend.reconcileBackgroundTasks();
    }
    this.pumpQueue();
  }

  // MARK: - Computed Properties & Offline-First Lookup

  get activeRecords(): DownloadedRecord[] {
    return this.records.filter((r: DownloadedRecord) => !r.isCompleted);
  }

  get completedRecords(): DownloadedRecord[] {
    return this.records.filter((r: DownloadedRecord) => r.isCompleted);
  }

  get completedMusicRecords(): DownloadedRecord[] {
    return this.records.filter((r: DownloadedRecord) => r.isCompleted && !r.isPodcast);
  }

  get completedPodcastRecords(): DownloadedRecord[] {
    return this.records.filter((r: DownloadedRecord) => r.isCompleted && r.isPodcast);
  }

  get activeTransferCount(): number {
    let count = 0;
    for (let i = 0; i < this.records.length; i++) {
      if (isDownloadStateActiveOrPending(this.records[i].state)) { count += 1; }
    }
    return count;
  }

  get totalDownloadedBytes(): number {
    let sum = 0;
    for (let i = 0; i < this.records.length; i++) {
      if (this.records[i].isCompleted) {
        sum += Math.max(this.records[i].totalBytes, this.records[i].bytesWritten);
      }
    }
    return sum;
  }

  get musicDownloadedBytes(): number {
    let sum = 0;
    for (let i = 0; i < this.records.length; i++) {
      if (this.records[i].isCompleted && !this.records[i].isPodcast) {
        sum += Math.max(this.records[i].totalBytes, this.records[i].bytesWritten);
      }
    }
    return sum;
  }

  get podcastDownloadedBytes(): number {
    let sum = 0;
    for (let i = 0; i < this.records.length; i++) {
      if (this.records[i].isCompleted && this.records[i].isPodcast) {
        sum += Math.max(this.records[i].totalBytes, this.records[i].bytesWritten);
      }
    }
    return sum;
  }

  recordForKey(key: string): DownloadedRecord | undefined {
    for (let i = 0; i < this.records.length; i++) {
      if (this.records[i].id === key) { return this.records[i]; }
    }
    return undefined;
  }

  recordForTrack(track: TrackItem): DownloadedRecord | undefined {
    return this.recordForKey(track.canonicalKey);
  }

  isDownloaded(track: TrackItem): boolean {
    return this.localAudioFilePath(track) !== undefined;
  }

  localAudioFilePath(track: TrackItem): string | undefined {
    const rec = this.recordForTrack(track);
    if (rec === undefined || !rec.isCompleted || rec.localRelativePath === undefined) {
      return undefined;
    }
    const full = `${this.audioDir}/${rec.localRelativePath}`;
    if (!this.verifyDiskFiles) { return full; }
    try {
      return fileIo.accessSync(full) ? full : undefined;
    } catch {
      return undefined;
    }
  }

  // MARK: - Enqueue & Queue Controls

  enqueue(tracks: TrackItem[], groupTitle?: string): number {
    if (tracks.length === 0) { return 0; }
    const addedIds: string[] = [];
    const nextList = this.records.slice();

    for (let i = 0; i < tracks.length; i++) {
      const t = tracks[i];
      if (t.backend === 'local' && t.localFileRelativePath !== undefined && t.localFileRelativePath.length > 0) {
        continue;
      }
      const key = t.canonicalKey;
      const existingIdx = nextList.findIndex((r: DownloadedRecord) => r.id === key);
      if (existingIdx >= 0) {
        const ex = nextList[existingIdx];
        if (ex.isCompleted) { continue; }
        if (ex.state === DownloadTaskState.FAILED || ex.state === DownloadTaskState.PAUSED || ex.state === DownloadTaskState.RESTRICTED) {
          ex.state = DownloadTaskState.QUEUED;
          ex.errorMessage = undefined;
          addedIds.push(key);
        }
      } else {
        const rec = new DownloadedRecord({
          id: key,
          track: t.toJSON(),
          sourceGroupTitle: groupTitle,
          state: DownloadTaskState.QUEUED,
          progress: 0,
          bytesWritten: 0,
          totalBytes: 0,
          createdAt: Date.now() / 1000
        });
        nextList.unshift(rec);
        addedIds.push(key);
      }
    }

    if (addedIds.length > 0) {
      this.records = nextList;
      this.revision += 1;
      this.liveView.noteBatchEnqueued(addedIds, groupTitle);
      this.persistIndex();
      this.syncLiveView(true);
      this.pumpQueue();
    }
    return addedIds.length;
  }

  async pause(recordId: string): Promise<void> {
    const rec = this.recordForKey(recordId);
    if (rec === undefined || rec.isCompleted) { return; }
    const handle = this.activeHandles.get(recordId);
    if (handle !== undefined) {
      this.activeHandles.delete(recordId);
      await handle.pause();
    }
    rec.state = DownloadTaskState.PAUSED;
    this.notifyChanged(true);
    this.pumpQueue();
  }

  resume(recordId: string): void {
    const rec = this.recordForKey(recordId);
    if (rec === undefined || rec.isCompleted) { return; }
    rec.state = DownloadTaskState.QUEUED;
    rec.errorMessage = undefined;
    this.notifyChanged(true);
    this.pumpQueue();
  }

  retry(recordId: string): void {
    this.retriedFreshIds.delete(recordId);
    this.resume(recordId);
  }

  async remove(recordId: string): Promise<void> {
    const handle = this.activeHandles.get(recordId);
    if (handle !== undefined) {
      this.activeHandles.delete(recordId);
      await handle.cancel();
    }
    const rec = this.recordForKey(recordId);
    if (rec !== undefined && rec.localRelativePath !== undefined && rec.localRelativePath.length > 0) {
      removeFileIfExists(`${this.audioDir}/${rec.localRelativePath}`);
    }
    this.records = this.records.filter((r: DownloadedRecord) => r.id !== recordId);
    this.retriedFreshIds.delete(recordId);
    this.notifyChanged(true);
    this.pumpQueue();
  }

  async pauseAll(): Promise<void> {
    const activeIds = Array.from(this.activeHandles.keys());
    for (let i = 0; i < activeIds.length; i++) {
      const h = this.activeHandles.get(activeIds[i]);
      this.activeHandles.delete(activeIds[i]);
      if (h !== undefined) { await h.pause(); }
    }
    for (let i = 0; i < this.records.length; i++) {
      if (isDownloadStateActiveOrPending(this.records[i].state)) {
        this.records[i].state = DownloadTaskState.PAUSED;
      }
    }
    this.notifyChanged(true);
    if (this.bgRunning !== undefined) {
      this.bgRunning.releaseDataTransferRunning();
    }
  }

  resumeAll(): void {
    for (let i = 0; i < this.records.length; i++) {
      if (this.records[i].state === DownloadTaskState.PAUSED) {
        this.records[i].state = DownloadTaskState.QUEUED;
        this.records[i].errorMessage = undefined;
      }
    }
    this.notifyChanged(true);
    this.pumpQueue();
  }

  retryAllFailed(): void {
    for (let i = 0; i < this.records.length; i++) {
      if (this.records[i].state === DownloadTaskState.FAILED) {
        this.records[i].state = DownloadTaskState.QUEUED;
        this.records[i].errorMessage = undefined;
        this.retriedFreshIds.delete(this.records[i].id);
      }
    }
    this.notifyChanged(true);
    this.pumpQueue();
  }

  clearCompleted(scope: 'all' | 'music' | 'podcast' = 'all'): number {
    let removed = 0;
    const kept: DownloadedRecord[] = [];
    for (let i = 0; i < this.records.length; i++) {
      const r = this.records[i];
      const match = r.isCompleted && (
        scope === 'all' ||
        (scope === 'music' && !r.isPodcast) ||
        (scope === 'podcast' && r.isPodcast)
      );
      if (match) {
        if (r.localRelativePath !== undefined && r.localRelativePath.length > 0) {
          removeFileIfExists(`${this.audioDir}/${r.localRelativePath}`);
        }
        removed += 1;
      } else {
        kept.push(r);
      }
    }
    if (removed > 0) {
      this.records = kept;
      this.notifyChanged(true);
    }
    return removed;
  }

  updateSettings(updater: (s: DownloadSettings) => void): void {
    const next = new DownloadSettings(this.settings.toJSON());
    updater(next);
    this.settings = next;
    this.saveSettings();
    this.pumpQueue();
  }

  // MARK: - Scheduler & JIT Resolution Pipeline

  private pumpQueue(): void {
    let inFlight = 0;
    for (let i = 0; i < this.records.length; i++) {
      const st = this.records[i].state;
      if (st === DownloadTaskState.RESOLVING || st === DownloadTaskState.DOWNLOADING) {
        inFlight += 1;
      }
    }

    if (inFlight === 0 && this.activeTransferCount === 0) {
      if (this.bgRunning !== undefined) {
        this.bgRunning.releaseDataTransferRunning();
      }
      return;
    }

    if (this.bgRunning !== undefined) {
      void this.bgRunning.ensureDataTransferRunning();
    }

    const maxConc = this.settings.maxConcurrentDownloads;
    for (let i = this.records.length - 1; i >= 0 && inFlight < maxConc; i--) {
      const rec = this.records[i];
      if (rec.state === DownloadTaskState.QUEUED) {
        rec.state = DownloadTaskState.RESOLVING;
        rec.errorMessage = undefined;
        inFlight += 1;
        this.revision += 1;
        void this.executeRecord(rec);
      }
    }
    this.syncLiveView(false);
  }

  private async executeRecord(rec: DownloadedRecord): Promise<void> {
    const quality = rec.isPodcast ? this.settings.podcastQuality : this.settings.musicQuality;
    let outcome: DownloadResolveOutcome;
    try {
      if (this.customResolver !== undefined) {
        outcome = await this.customResolver.resolve(rec.track, quality);
      } else if (this.musicHub !== undefined) {
        outcome = await this.resolveViaHub(rec.track, quality);
      } else {
        outcome = { status: DownloadResolveStatus.FAILED, reason: '未初始化音源服务' };
      }
    } catch (err) {
      outcome = { status: DownloadResolveStatus.FAILED, reason: err instanceof Error ? err.message : '链接解析异常' };
    }

    // 检查期间是否被暂停或移除
    if (this.recordForKey(rec.id) === undefined || rec.state !== DownloadTaskState.RESOLVING) {
      this.pumpQueue();
      return;
    }

    if (outcome.status === DownloadResolveStatus.RESTRICTED) {
      rec.state = DownloadTaskState.RESTRICTED;
      rec.errorMessage = outcome.reason ?? '受版权或付费限制，仅支持在线试听';
      this.notifyChanged(true);
      this.pumpQueue();
      return;
    }
    if (outcome.status !== DownloadResolveStatus.READY || outcome.stream === undefined) {
      rec.state = DownloadTaskState.FAILED;
      rec.errorMessage = outcome.reason ?? '未能获取有效下载直链';
      this.notifyChanged(true);
      this.pumpQueue();
      return;
    }

    const stream = outcome.stream;
    const ext = (stream.ext.length > 0 ? stream.ext : 'mp3').replace(/[^a-z0-9]/gi, '').toLowerCase();
    const fileHash = sha256Hex(rec.id).substring(0, 24);
    const relName = `${rec.isPodcast ? 'pod' : 'trk'}-${fileHash}.${ext}`;
    const destPath = `${this.audioDir}/${relName}`;

    rec.state = DownloadTaskState.DOWNLOADING;
    rec.fileExtension = ext;
    rec.qualityLabel = stream.qualityLabel;
    this.notifyChanged(true);

    try {
      const handle = await this.backend.startTransfer(
        {
          recordId: rec.id,
          url: stream.url,
          destinationPath: destPath,
          headers: stream.headers,
          wifiOnly: this.settings.wifiOnly,
          title: rec.track.title
        },
        {
          onProgress: (written: number, total: number) => {
            if (this.recordForKey(rec.id) === undefined || rec.state !== DownloadTaskState.DOWNLOADING) { return; }
            rec.bytesWritten = Math.max(0, written);
            if (total > 0) {
              rec.totalBytes = total;
              rec.progress = Math.max(0, Math.min(0.99, written / total));
            }
            const now = Date.now();
            const prev = this.lastProgressEmitMs.get(rec.id) ?? 0;
            if (now - prev >= 220) {
              this.lastProgressEmitMs.set(rec.id, now);
              this.revision += 1;
              this.syncLiveView(false);
            }
          },
          onCompleted: (filePath: string, totalBytes: number) => {
            this.activeHandles.delete(rec.id);
            this.handleTransferCompleted(rec, relName, filePath, totalBytes, ext, stream.qualityLabel);
          },
          onFailed: (message: string, httpStatus?: number) => {
            this.activeHandles.delete(rec.id);
            this.handleTransferFailed(rec, message, httpStatus);
          }
        }
      );
      if (rec.state === DownloadTaskState.DOWNLOADING) {
        this.activeHandles.set(rec.id, handle);
      } else {
        await handle.cancel();
      }
    } catch (err) {
      this.handleTransferFailed(rec, err instanceof Error ? err.message : '启动下载失败');
    }
  }

  private async resolveViaHub(track: TrackItem, quality: NetEaseQuality): Promise<DownloadResolveOutcome> {
    if (this.musicHub === undefined) {
      return { status: DownloadResolveStatus.FAILED, reason: '音源未就绪' };
    }
    if (track.backend === 'netease') {
      return this.musicHub.netease.resolveDownloadableStream(track, quality);
    }
    // B 站 / QQ / 酷狗通用直连解析（供开启扩展源后批量下载）
    const enabled = new Set<string>(['netease', track.backend]);
    const resolved = await this.musicHub.resolveTrackStream(track, {
      neteaseQuality: quality,
      qqQuality: quality === NetEaseQuality.LOSSLESS || quality === NetEaseQuality.HIRES ? QQQuality.FLAC : QQQuality.MP3_320,
      kugouQuality: quality === NetEaseQuality.LOSSLESS || quality === NetEaseQuality.HIRES ? KugouQuality.FLAC : KugouQuality.MP3_320,
      bilibiliQuality: BilibiliQuality.HIGH_192K,
      allowFallback: false,
      enabledBackends: enabled
    });
    if (resolved === undefined) {
      return { status: DownloadResolveStatus.FAILED, reason: '未能获取到可下载音频流' };
    }
    if (resolved.isTrial) {
      return { status: DownloadResolveStatus.RESTRICTED, reason: '仅支持试听片段，无法下载完整版' };
    }
    const directStream: DirectStream = {
      url: resolved.url,
      backupUrls: resolved.backupUrls,
      ext: resolved.ext,
      mimeType: resolved.mimeType,
      qualityLabel: resolved.qualityLabel,
      bitrateKbps: resolved.bitrateKbps,
      isTrial: resolved.isTrial,
      headers: resolved.headers
    };
    return { status: DownloadResolveStatus.READY, stream: directStream };
  }

  private handleTransferCompleted(
    rec: DownloadedRecord,
    relName: string,
    filePath: string,
    reportedBytes: number,
    ext: string,
    qualityLabel: string
  ): void {
    const diskBytes = this.verifyDiskFiles ? safeFileSize(filePath) : reportedBytes;
    const finalBytes = diskBytes > 0 ? diskBytes : reportedBytes;

    // 拦截 < 4KB 损坏文件与网易云付费播客 26KB 语音提示陷阱
    if (finalBytes < 4096) {
      removeFileIfExists(filePath);
      rec.state = DownloadTaskState.FAILED;
      rec.errorMessage = '下载文件异常偏小，已自动拦截';
      this.notifyChanged(true);
      this.pumpQueue();
      return;
    }
    if (rec.isPodcast && rec.track.durationSec >= 30 && finalBytes <= 36000) {
      removeFileIfExists(filePath);
      rec.state = DownloadTaskState.RESTRICTED;
      rec.errorMessage = '该播客单集为付费内容（拦截 26KB 提示音频）';
      this.notifyChanged(true);
      this.pumpQueue();
      return;
    }

    rec.state = DownloadTaskState.COMPLETED;
    rec.progress = 1.0;
    rec.bytesWritten = finalBytes;
    rec.totalBytes = finalBytes;
    rec.localRelativePath = relName;
    rec.fileExtension = ext;
    rec.qualityLabel = qualityLabel;
    rec.errorMessage = undefined;
    rec.completedAt = Date.now() / 1000;
    rec.track.downloadedQuality = qualityLabel;
    rec.track.fileSizeBytes = finalBytes;

    this.retriedFreshIds.delete(rec.id);
    this.notifyChanged(true);
    if (this.onDownloadCompleted !== undefined) {
      this.onDownloadCompleted(rec);
    }

    // 音频落盘后静默附带缓存离线封面与逐字歌词（真正实现飞行模式离线播放）
    void this.cacheOfflineCompanions(rec.track);
    this.pumpQueue();
  }

  private handleTransferFailed(rec: DownloadedRecord, message: string, httpStatus?: number): void {
    if (rec.state === DownloadTaskState.PAUSED) {
      this.pumpQueue();
      return;
    }
    // 403 / 410 / 416 CDN 过期链接自动刷新直链重试一次
    const isExpiredLink = httpStatus === 403 || httpStatus === 410 || httpStatus === 416 ||
      message.includes('403') || message.includes('410');
    if (isExpiredLink && !this.retriedFreshIds.has(rec.id)) {
      this.retriedFreshIds.add(rec.id);
      rec.state = DownloadTaskState.QUEUED;
      rec.errorMessage = '链接已过期，正在刷新直链重试…';
      this.notifyChanged(false);
      this.pumpQueue();
      return;
    }
    rec.state = DownloadTaskState.FAILED;
    rec.errorMessage = message;
    this.notifyChanged(true);
    this.pumpQueue();
  }

  private async cacheOfflineCompanions(track: TrackItem): Promise<void> {
    if (this.artworkCache !== undefined && track.artworkUrl.length > 0) {
      void this.artworkCache.loadOrFetchBytes(track.artworkUrl);
    }
    if (this.settings.cacheLyricsWithAudio && !track.isPodcastEpisode && this.lyricsService !== undefined) {
      let queryTrack = track;
      if (track.backend === 'bilibili') {
        const cleaned = BilibiliService.cleanedLyricQuery(track.title, track.artist);
        queryTrack = track.clone();
        queryTrack.title = cleaned.title;
        queryTrack.artist = cleaned.artist;
      }
      const providers = this.lyricProvidersProvider !== undefined
        ? this.lyricProvidersProvider()
        : ['netease'];
      void this.lyricsService.resolveAutoLyricsForTrack(queryTrack, {
        sourcePref: LyricSourcePref.AUTO,
        storefront: StorefrontCode.CN,
        autoBackfillTranslation: true,
        deferTranslationBackfill: false,
        lyricProviders: providers
      });
    }
  }

  // MARK: - Persistence & LiveView Sync

  private notifyChanged(persist: boolean): void {
    this.records = this.records.slice();
    this.revision += 1;
    if (persist) {
      this.persistIndex();
    }
    this.syncLiveView(persist);
  }

  private syncLiveView(force: boolean): void {
    this.liveView.sync(this.records, force);
  }

  flushPendingWrites(): void {
    this.persistIndex();
  }

  private persistIndex(): void {
    const bundle: DownloadsPersistenceBundleData = {
      version: 1,
      records: this.records.map((r: DownloadedRecord): DownloadedRecordData => ({
        id: r.id,
        track: r.track.toJSON(),
        sourceGroupTitle: r.sourceGroupTitle,
        state: r.state,
        progress: r.progress,
        bytesWritten: r.bytesWritten,
        totalBytes: r.totalBytes,
        localRelativePath: r.localRelativePath,
        fileExtension: r.fileExtension,
        qualityLabel: r.qualityLabel,
        errorMessage: r.errorMessage,
        createdAt: r.createdAt,
        completedAt: r.completedAt
      })),
      updatedAt: Date.now() / 1000
    };
    this.indexWriter.writeImmediate(JSON.stringify(bundle, null, 2));
  }

  private loadIndex(): void {
    const res = this.indexWriter.readWithBackupFallback();
    if (res.text === undefined) { return; }
    try {
      const parsed = JSON.parse(res.text) as DownloadsPersistenceBundleData;
      const loaded: DownloadedRecord[] = [];
      for (let i = 0; i < (parsed.records ?? []).length; i++) {
        const rec = new DownloadedRecord(parsed.records[i]);
        // 冷启恢复：原先卡在 resolving/downloading 的任务回归 paused 或 queued
        if (rec.state === DownloadTaskState.RESOLVING || rec.state === DownloadTaskState.DOWNLOADING) {
          rec.state = DownloadTaskState.PAUSED;
        }
        if (rec.isCompleted && this.verifyDiskFiles && rec.localRelativePath !== undefined) {
          const full = `${this.audioDir}/${rec.localRelativePath}`;
          if (safeFileSize(full) <= 0) {
            rec.state = DownloadTaskState.FAILED;
            rec.errorMessage = '离线文件已丢失，可重新下载';
            rec.localRelativePath = undefined;
          }
        }
        loaded.push(rec);
      }
      this.records = loaded;
    } catch {
      this.records = [];
    }
  }

  private loadSettings(): void {
    const res = this.settingsWriter.readWithBackupFallback();
    if (res.text === undefined) { return; }
    try {
      const parsed = JSON.parse(res.text) as DownloadSettingsData;
      this.settings = new DownloadSettings(parsed);
    } catch {
      this.settings = DownloadSettings.createDefault();
    }
  }

  private saveSettings(): void {
    this.settingsWriter.writeImmediate(JSON.stringify(this.settings.toJSON(), null, 2));
  }
}
