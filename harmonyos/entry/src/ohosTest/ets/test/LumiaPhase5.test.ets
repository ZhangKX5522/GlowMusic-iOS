import { describe, expect, it } from '@ohos/hypium';
import {
  ActiveTransferHandle,
  ArtworkCacheManager,
  DirectStream,
  DownloadedRecord,
  DownloadManager,
  DownloadResolveOutcome,
  DownloadResolveStatus,
  DownloadStreamResolver,
  DownloadTaskState,
  DownloadTransferBackend,
  DownloadTransferCallbacks,
  DownloadTransferRequest,
  HttpRequestParams,
  HttpResponseResult,
  HttpTransport,
  InMemoryBinaryCacheAdapter,
  InMemoryJsonStorageAdapter,
  LiveViewCoordinator,
  MediaCacheConfig,
  MediaCacheLimitOption,
  NetEaseQuality,
  RgbTriplet,
  TrackItem,
  TrackMediaKind
} from 'lumia_core';

function makeFakePngBytes(size: number): Uint8Array {
  const out = new Uint8Array(Math.max(64, size));
  out[0] = 0x89;
  out[1] = 0x50;
  out[2] = 0x4e;
  out[3] = 0x47;
  out[4] = 0x0d;
  out[5] = 0x0a;
  out[6] = 0x1a;
  out[7] = 0x0a;
  for (let i = 8; i < out.byteLength; i++) {
    out[i] = i % 251;
  }
  return out;
}

class MockArtworkTransport implements HttpTransport {
  callCount: number = 0;
  lastHeaders: Record<string, string> = {};
  payloads: Map<string, Uint8Array> = new Map();

  async request(params: HttpRequestParams): Promise<HttpResponseResult> {
    this.callCount += 1;
    this.lastHeaders = params.headers ?? {};
    const body = this.payloads.get(params.url);
    if (body === undefined) {
      return { statusCode: 404, bodyText: '', headers: {}, setCookieLines: [] };
    }
    return { statusCode: 200, bodyText: '', bodyBytes: body, headers: {}, setCookieLines: [] };
  }
}

interface MockTransferBehavior {
  mode: 'complete' | 'fail403OnceThenComplete' | 'completeSmallCorrupt' | 'completePaidNotice';
  bytes: number;
}

class MockTransferHandle implements ActiveTransferHandle {
  private readonly recordId: string;
  private readonly pausedIds: string[];

  constructor(recordId: string, pausedIds: string[]) {
    this.recordId = recordId;
    this.pausedIds = pausedIds;
  }

  async pause(): Promise<void> {
    this.pausedIds.push(this.recordId);
  }

  async resume(): Promise<void> {}

  async cancel(): Promise<void> {}
}

class MockStreamResolver implements DownloadStreamResolver {
  resolvedQualities: NetEaseQuality[] = [];

  async resolve(track: TrackItem, quality: NetEaseQuality): Promise<DownloadResolveOutcome> {
    this.resolvedQualities.push(quality);
    const stream: DirectStream = {
      url: `https://cdn.lumia.test/${track.id}.mp3`,
      backupUrls: [],
      ext: 'mp3',
      mimeType: 'audio/mpeg',
      qualityLabel: quality === NetEaseQuality.STANDARD ? '128k' : '320k',
      bitrateKbps: quality === NetEaseQuality.STANDARD ? 128 : 320,
      isTrial: false,
      headers: {}
    };
    return { status: DownloadResolveStatus.READY, stream };
  }
}

class MockTransferBackend implements DownloadTransferBackend {
  behaviors: Map<string, MockTransferBehavior> = new Map();
  attemptsByRecord: Map<string, number> = new Map();
  pausedIds: string[] = [];

  async startTransfer(req: DownloadTransferRequest, callbacks: DownloadTransferCallbacks): Promise<ActiveTransferHandle> {
    const attempt = (this.attemptsByRecord.get(req.recordId) ?? 0) + 1;
    this.attemptsByRecord.set(req.recordId, attempt);
    const behavior = this.behaviors.get(req.recordId) ?? { mode: 'complete', bytes: 120000 };

    const handle: ActiveTransferHandle = new MockTransferHandle(req.recordId, this.pausedIds);

    if (behavior.mode === 'fail403OnceThenComplete' && attempt === 1) {
      callbacks.onFailed('HTTP 403 Forbidden', 403);
      return handle;
    }
    if (behavior.mode === 'completeSmallCorrupt') {
      callbacks.onCompleted(req.destinationPath, 1024);
      return handle;
    }
    if (behavior.mode === 'completePaidNotice') {
      callbacks.onCompleted(req.destinationPath, 26400);
      return handle;
    }

    callbacks.onProgress(Math.floor(behavior.bytes / 2), behavior.bytes);
    callbacks.onCompleted(req.destinationPath, behavior.bytes);
    return handle;
  }
}

function makeTrack(id: string, title: string, isPodcast: boolean = false, durationSec: number = 210): TrackItem {
  return new TrackItem({
    id,
    backend: 'netease',
    title,
    artist: isPodcast ? '播客主播' : 'Lumia Artist',
    album: isPodcast ? '科学播客' : 'Glow Album',
    artworkUrl: `https://p1.music.126.net/${id}.jpg`,
    durationSec,
    mediaKind: isPodcast ? TrackMediaKind.PODCAST_EPISODE : TrackMediaKind.SONG
  });
}

async function flushMicrotasks(): Promise<void> {
  await Promise.resolve();
  await Promise.resolve();
  await Promise.resolve();
  await Promise.resolve();
  await Promise.resolve();
}

export default function lumiaPhase5Tests(): void {
  describe('LumiaPhase5Tests', () => {
    it('artwork_cache_offline_hit_bilibili_referer_magic_guard_and_lru_protection', 0, async () => {
      const transport = new MockArtworkTransport();
      const adapter = new InMemoryBinaryCacheAdapter();
      const cacheCfg = new MediaCacheConfig('/mem/lumia');
      cacheCfg.setLimitOption(MediaCacheLimitOption.MB_100);
      const cache = new ArtworkCacheManager('/mem/lumia', cacheCfg, transport, adapter);

      const biliUrl = 'https://i0.hdslb.com/bfs/archive/bili_cover.png';
      const unprotUrl = 'https://p1.music.126.net/unprotected_cover.png';
      const badHtmlUrl = 'https://p1.music.126.net/error_page.png';

      transport.payloads.set(biliUrl, makeFakePngBytes(220));
      transport.payloads.set(unprotUrl, makeFakePngBytes(220));
      const htmlBytes = new Uint8Array(120);
      htmlBytes[0] = 0x3c; // '<'
      htmlBytes[1] = 0x68; // 'h'
      transport.payloads.set(badHtmlUrl, htmlBytes);

      // 1. Rejects non-image HTML payload via magic-byte guard
      const badRes = await cache.loadOrFetchBytes(badHtmlUrl);
      expect(badRes === undefined).assertTrue();
      expect(cache.resolveLocalCachedUri(badHtmlUrl) === undefined).assertTrue();

      // 2. Fetches Bilibili artwork with anti-hotlink Referer header and persists to disk
      const biliBytes = await cache.loadOrFetchBytes(biliUrl);
      expect(biliBytes !== undefined).assertTrue();
      expect(transport.lastHeaders['Referer']).assertEqual('https://www.bilibili.com/');
      const localUri = cache.resolveLocalCachedUri(biliUrl);
      expect(localUri !== undefined && localUri.startsWith('file://')).assertTrue();

      // 3. Second read hits offline disk cache with ZERO additional HTTP requests
      const callsBefore = transport.callCount;
      const hitAgain = await cache.loadOrFetchBytes(biliUrl);
      expect(hitAgain !== undefined).assertTrue();
      expect(transport.callCount).assertEqual(callsBefore);

      // 4. LRU eviction protects referenced library covers and evicts unprotected covers first
      const unprotBytes = await cache.loadOrFetchBytes(unprotUrl);
      expect(unprotBytes !== undefined).assertTrue();
      const protectedSet = new Set<string>([biliUrl]);
      const evicted = cache.enforceDiskBudget(protectedSet, 260);
      expect(evicted).assertEqual(1);
      expect(cache.resolveLocalCachedUri(biliUrl) !== undefined).assertTrue();
      expect(cache.resolveLocalCachedUri(unprotUrl) === undefined).assertTrue();
    });

    it('velvet_palette_builder_produces_six_dark_velvet_colors_and_vivid_accent', 0, () => {
      const seeds: RgbTriplet[] = [
        { r: 235, g: 52, b: 96 },
        { r: 42, g: 130, b: 245 }
      ];
      const pal = ArtworkCacheManager.buildVelvetPaletteFromRgbSeeds(seeds);
      expect(pal.colors.length).assertEqual(6);
      for (let i = 0; i < pal.colors.length; i++) {
        expect(/^#[0-9A-F]{6}$/.test(pal.colors[i])).assertTrue();
      }
      expect(/^#[0-9A-F]{6}$/.test(pal.accentHex)).assertTrue();
    });

    it('download_manager_jit_queue_guards_403_retry_and_atomic_cold_restart', 0, async () => {
      const storage = new InMemoryJsonStorageAdapter();
      const backend = new MockTransferBackend();
      const resolver = new MockStreamResolver();

      const dm = new DownloadManager(
        '/mem/lumia',
        undefined,
        undefined,
        undefined,
        undefined,
        storage,
        backend,
        resolver,
        false,
        false
      );

      const tGood = makeTrack('1001', '夜航星', false, 240);
      const tCorrupt = makeTrack('1002', '损坏单曲', false, 180);
      const tPaidPod = makeTrack('2001', '付费播客单集', true, 1800);
      const tRetry403 = makeTrack('1003', '过期链接重试', false, 200);

      backend.behaviors.set(tGood.canonicalKey, { mode: 'complete', bytes: 128000 });
      backend.behaviors.set(tCorrupt.canonicalKey, { mode: 'completeSmallCorrupt', bytes: 1024 });
      backend.behaviors.set(tPaidPod.canonicalKey, { mode: 'completePaidNotice', bytes: 26400 });
      backend.behaviors.set(tRetry403.canonicalKey, { mode: 'fail403OnceThenComplete', bytes: 96000 });

      const added = dm.enqueue([tGood, tCorrupt, tPaidPod, tRetry403], '测试批量下载');
      expect(added).assertEqual(4);
      await flushMicrotasks();
      await flushMicrotasks();

      // 1. Good song completed + Priority 0 localAudioFilePath available
      const recGood = dm.recordForTrack(tGood);
      expect(recGood !== undefined).assertTrue();
      expect(recGood!.state).assertEqual(DownloadTaskState.COMPLETED);
      const localPath = dm.localAudioFilePath(tGood);
      expect(localPath !== undefined && localPath.includes('/Downloads/audio/trk-')).assertTrue();

      // 2. < 4KB corrupt file rejected -> FAILED
      const recCorrupt = dm.recordForTrack(tCorrupt);
      expect(recCorrupt !== undefined).assertTrue();
      expect(recCorrupt!.state).assertEqual(DownloadTaskState.FAILED);

      // 3. 26KB paid-podcast fake-success audio intercepted -> RESTRICTED, and podcast used default 128k quality
      const recPaid = dm.recordForTrack(tPaidPod);
      expect(recPaid !== undefined).assertTrue();
      expect(recPaid!.state).assertEqual(DownloadTaskState.RESTRICTED);
      expect(resolver.resolvedQualities.includes(NetEaseQuality.STANDARD)).assertTrue();

      // 4. HTTP 403 expired CDN link auto-refreshed and succeeded on attempt #2
      const recRetry = dm.recordForTrack(tRetry403);
      expect(recRetry !== undefined).assertTrue();
      expect(recRetry!.state).assertEqual(DownloadTaskState.COMPLETED);
      expect(backend.attemptsByRecord.get(tRetry403.canonicalKey)).assertEqual(2);

      // 5. Cold restart reloads atomic downloads-index.json with completed records intact
      dm.flushPendingWrites();
      const dmReloaded = new DownloadManager(
        '/mem/lumia',
        undefined,
        undefined,
        undefined,
        undefined,
        storage,
        backend,
        resolver,
        false,
        false
      );
      expect(dmReloaded.completedMusicRecords.length).assertEqual(2);
      expect(dmReloaded.localAudioFilePath(tGood) !== undefined).assertTrue();
      expect(dmReloaded.musicDownloadedBytes).assertEqual(128000 + 96000);

      // 6. Clear completed removes completed items cleanly
      const cleared = dmReloaded.clearCompleted('music');
      expect(cleared).assertEqual(2);
      expect(dmReloaded.completedMusicRecords.length).assertEqual(0);
    });

    it('live_view_coordinator_weighted_progress_paused_and_done_snapshots', 0, () => {
      const lv = new LiveViewCoordinator(false);
      const t1 = makeTrack('3001', '第一首');
      const t2 = makeTrack('3002', '第二首');
      const t3 = makeTrack('3003', '第三首');

      const r1 = new DownloadedRecord({
        id: t1.canonicalKey,
        track: t1.toJSON(),
        state: DownloadTaskState.COMPLETED,
        progress: 1.0,
        localRelativePath: 'trk-1.mp3'
      });
      const r2 = new DownloadedRecord({
        id: t2.canonicalKey,
        track: t2.toJSON(),
        state: DownloadTaskState.DOWNLOADING,
        progress: 0.5
      });
      const r3 = new DownloadedRecord({
        id: t3.canonicalKey,
        track: t3.toJSON(),
        state: DownloadTaskState.QUEUED,
        progress: 0.0
      });

      lv.noteBatchEnqueued([r1.id, r2.id, r3.id], '深夜歌单');
      const snapActive = lv.computeSnapshot([r1, r2, r3]);
      expect(snapActive !== undefined).assertTrue();
      expect(snapActive!.batchTitle).assertEqual('深夜歌单');
      expect(snapActive!.currentTitle).assertEqual('第二首');
      expect(snapActive!.completedCount).assertEqual(1);
      expect(snapActive!.totalCount).assertEqual(3);
      expect(snapActive!.activeCount).assertEqual(2);
      expect(snapActive!.percent).assertEqual(50);
      expect(snapActive!.isPaused).assertFalse();
      expect(snapActive!.isAllDone).assertFalse();

      // All active paused -> isPaused true
      r2.state = DownloadTaskState.PAUSED;
      r3.state = DownloadTaskState.PAUSED;
      const snapPaused = lv.computeSnapshot([r1, r2, r3]);
      expect(snapPaused !== undefined).assertTrue();
      expect(snapPaused!.isPaused).assertTrue();
      expect(snapPaused!.isAllDone).assertFalse();

      // Finish with 1 failure -> isAllDone true, failedCount = 1
      r2.state = DownloadTaskState.COMPLETED;
      r2.localRelativePath = 'trk-2.mp3';
      r3.state = DownloadTaskState.FAILED;
      const snapDone = lv.computeSnapshot([r1, r2, r3]);
      expect(snapDone !== undefined).assertTrue();
      expect(snapDone!.isAllDone).assertTrue();
      expect(snapDone!.completedCount).assertEqual(2);
      expect(snapDone!.failedCount).assertEqual(1);
      expect(snapDone!.statusSubtitle.includes('未下载')).assertTrue();
    });
  });
}
