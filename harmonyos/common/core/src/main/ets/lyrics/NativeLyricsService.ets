import { LyricFormat, LyricSourcePref, StorefrontCode, TrackItem } from '../models/TrackModels';
import { base64DecodeBytes, sha256Hex } from '../network/CryptoUtil';
import {
  buildUrlWithQuery,
  defaultHttpTransport,
  encodeFormPairs,
  getInt,
  getNum,
  getObj,
  getObjArray,
  getStr,
  HttpQueryPair,
  HttpTransport,
  JsonObj,
  parseJsonObject
} from '../network/HttpClient';
import { FileSystemJsonStorageAdapter, JsonStorageAdapter } from '../storage/AtomicJsonFileWriter';
import {
  buildNeteaseEapiParams,
  cleanSongText,
  decodeQqQrcHex,
  decodeTextUtf8OrGbk,
  decodeXmlEntities,
  toSimplifiedChinese
} from './LyricCrypto';
import { LyricMatcher } from './LyricMatcher';
import {
  AutoLyricsResponse,
  LyricSearchCandidate,
  LyricSearchPlan,
  LyricSongQuery,
  ParsedLyricsResult,
  RawLyricPayload
} from './LyricModels';

interface PlatformHit {
  provider: string;
  candidate: LyricSearchCandidate;
  parsed: ParsedLyricsResult;
  precision: number;
  quality: number;
  directHit: boolean;
}

interface PlatformFetchOutcome {
  hit?: PlatformHit;
  sawInstrumental: boolean;
  rawTranslationLrc: string;
}

interface PlatformEvalState {
  best?: PlatformHit;
  sawInstrumental: boolean;
  bestRawTrans: string;
}

interface ParallelPlatformBatch {
  bestHit?: PlatformHit;
  neteaseTranslation: string;
  sawInstrumental: boolean;
}

interface ItunesIdentity {
  appleMusicIds: string[];
  title?: string;
  artist?: string;
  album?: string;
  storefront?: string;
  duration: number;
  localizedTitle?: string;
  localizedArtist?: string;
  localizedAlbum?: string;
}

interface LocalizedQueryBundle {
  localizedQuery?: LyricSongQuery;
  primaryQuery: LyricSongQuery;
  secondaryQuery?: LyricSongQuery;
}

interface TtmlBranchResult {
  ttmlResult?: AutoLyricsResponse;
  localizedQuery?: LyricSongQuery;
  resolvedDuration: number;
}

interface LunaBeatSourceIds {
  appleMusicId?: string[];
}

interface LunaBeatSong {
  title?: string;
  artists?: string[];
  album?: string;
  albums?: string[];
  path?: string;
  sourceIds?: LunaBeatSourceIds;
}

interface LunaBeatManifest {
  index?: string;
}

interface LunaBeatIndexFile {
  songs?: LunaBeatSong[];
}

interface AmLyricsEntry {
  appleMusicId?: string;
  alternateIds?: string[];
  title?: string;
  artist?: string;
  album?: string;
  path?: string;
  enabled?: boolean;
}

interface AmLyricsIndexFile {
  entries?: AmLyricsEntry[];
}

interface TranslationFetchStatus {
  lrc: string;
  hadTransportError: boolean;
}

export interface ResolveLyricsOptions {
  sourcePref?: LyricSourcePref;
  storefront?: StorefrontCode;
  autoBackfillTranslation?: boolean;
  deferTranslationBackfill?: boolean;
  force?: boolean;
  lyricProviders?: string[];
}

const DEFAULT_UA: string =
  'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';
const CACHE_VERSION: string = 'v1';
const SEARCH_LIMIT: number = 20;
const LUNABEAT_BASE: string = 'https://2755337087.github.io/ttml-hub/';
const AM_LYRICS_INDEX_URLS: string[] = [
  'https://cdn.jsdelivr.net/gh/Zennmn/am-lyrics@main/index.json',
  'https://fastly.jsdelivr.net/gh/Zennmn/am-lyrics@main/index.json',
  'https://raw.githubusercontent.com/Zennmn/am-lyrics/main/index.json'
];
const AM_LYRICS_RAW_BASES: string[] = [
  'https://cdn.jsdelivr.net/gh/Zennmn/am-lyrics@main/',
  'https://fastly.jsdelivr.net/gh/Zennmn/am-lyrics@main/',
  'https://raw.githubusercontent.com/Zennmn/am-lyrics/main/'
];
const AMLL_DB_BASES: string[] = [
  'https://fastly.jsdelivr.net/gh/Steve-xmh/amll-ttml-db@main/am-lyrics/',
  'https://cdn.jsdelivr.net/gh/Steve-xmh/amll-ttml-db@main/am-lyrics/'
];

const PLATFORM_LABELS: Map<string, string> = new Map([
  ['qq', 'QQ 音乐'],
  ['kugou', '酷狗音乐'],
  ['netease', '网易云音乐'],
  ['soda', '汽水音乐'],
  ['lrclib', 'LRCLIB']
]);

const STOREFRONT_LANGS: Map<string, string> = new Map([
  ['cn', 'zh_cn'], ['hk', 'zh_hk'], ['tw', 'zh_tw'],
  ['jp', 'ja_jp'], ['kr', 'ko_kr'], ['us', 'en_us'],
  ['gb', 'en_gb'], ['sg', 'en_sg']
]);

/**
 * 纯 ArkTS 多源直连逐字歌词竞速引擎（1:1 移植 iOS `NativeLyricsService`）：
 * 0. 直接曲目 ID 快速通道（`ne:<id>` / `qq:<mid>`）
 * 1–3. 精校逐字 TTML 梯队（LunaBeat Hub / Zennmn am-lyrics / AMLL TTML DB）+ iTunes 跨区汉化
 * 4–6. 国内高命中并发竞速（QQ QRC 3DES / 酷狗 KRC XOR+zlib / 网易云直连+EAPI YRC），严格遵守 `lyricProviders`
 * 7–8. 汽水音乐 + LRCLIB 兜底
 * + 两阶段无阻塞中文翻译补全、主机冷却保护与持久化歌词磁盘缓存。
 */
export class NativeLyricsService {
  private readonly cacheDir: string;
  private readonly transport: HttpTransport;
  private readonly adapter: JsonStorageAdapter;

  private lunaBeatSongs?: LunaBeatSong[];
  private lunaBeatByAppleId: Map<string, LunaBeatSong> = new Map();
  private lunaBeatByNormTitle: Map<string, number[]> = new Map();
  private lunaBeatLoading?: Promise<LunaBeatSong[]>;

  private amLyricsEntries?: AmLyricsEntry[];
  private amLyricsByAppleId: Map<string, AmLyricsEntry> = new Map();
  private amLyricsByNormTitle: Map<string, number[]> = new Map();
  private amLyricsLoading?: Promise<AmLyricsEntry[]>;

  private readonly itunesCache: Map<string, ItunesIdentity> = new Map();
  private readonly failedHostUntil: Map<string, number> = new Map();
  private readonly memoryCache: Map<string, AutoLyricsResponse> = new Map();

  constructor(
    storageDir: string,
    transport: HttpTransport = defaultHttpTransport,
    adapter: JsonStorageAdapter = new FileSystemJsonStorageAdapter()
  ) {
    this.cacheDir = `${storageDir}/lyric-cache`;
    this.transport = transport;
    this.adapter = adapter;
  }

  async prewarmIndexes(): Promise<void> {
    await Promise.all([
      this.ensureLunaBeatIndex(),
      this.ensureAmLyricsIndex()
    ]);
  }

  // MARK: - Public Entrypoints

  async resolveAutoLyricsForTrack(track: TrackItem, opts?: ResolveLyricsOptions): Promise<AutoLyricsResponse> {
    let trackIdParam = '';
    if (track.backend === 'netease') {
      trackIdParam = track.rawId.startsWith('ne:') ? track.rawId : `ne:${track.rawId}`;
    } else if (track.backend === 'qq') {
      trackIdParam = track.rawId.startsWith('qq:') ? track.rawId : `qq:${track.rawId}`;
    }
    return this.resolveAutoLyrics(
      track.title,
      track.artist,
      track.album,
      track.durationSec,
      trackIdParam,
      track.qqSongId ?? '',
      opts
    );
  }

  async resolveAutoLyrics(
    title: string,
    artist: string,
    album: string = '',
    durationSec: number = 0,
    trackId: string = '',
    qqSongId: string = '',
    opts?: ResolveLyricsOptions
  ): Promise<AutoLyricsResponse> {
    const norm = LyricMatcher.normalizeTrackQuery(title, artist, album);
    if (norm.title.length === 0) {
      return { found: false, reason: 'EMPTY_TITLE' };
    }

    const pref = opts?.sourcePref ?? LyricSourcePref.AUTO;
    const sf = (opts?.storefront ?? StorefrontCode.CN).toLowerCase();
    const autoBackfill = opts?.autoBackfillTranslation ?? true;
    const deferBackfill = opts?.deferTranslationBackfill ?? false;
    const force = opts?.force ?? false;
    const activeProviders = (opts?.lyricProviders !== undefined && opts.lyricProviders.length > 0)
      ? opts.lyricProviders
      : ['netease'];

    const cacheKey = this.buildCacheKey(
      norm.title,
      norm.artist,
      norm.album,
      durationSec,
      pref,
      sf,
      trackId,
      autoBackfill
    );

    if (!force) {
      const cached = this.readCache(cacheKey);
      if (cached !== undefined && cached.found && (cached.content ?? '').length > 0) {
        const copy = this.cloneResponse(cached);
        copy.fromCache = true;
        return copy;
      }
    }

    const songQuery: LyricSongQuery = {
      title: norm.title,
      artist: norm.artist,
      album: norm.album,
      duration: Math.max(0, durationSec)
    };
    let sawInstrumental = false;
    let directLineFallback: PlatformHit | undefined = undefined;

    // 0. 直接曲目 ID 快速通道（ne:<id> / qq:<mid>）
    if (trackId.length > 0) {
      const directHit = await this.fetchDirectByTrackId(trackId, qqSongId, songQuery, pref, activeProviders);
      if (directHit !== undefined) {
        if (directHit.precision === 3 || pref !== LyricSourcePref.AUTO) {
          let backfilled = false;
          if (
            autoBackfill &&
            !deferBackfill &&
            directHit.provider !== 'netease' &&
            !this.parsedHasTranslation(directHit.parsed) &&
            LyricMatcher.lyricsNeedChineseTranslation(directHit.parsed.data.map((l) => l.text).join('\n'))
          ) {
            const tr = await this.fetchNetEaseTranslationLrc([songQuery]);
            if (tr.length > 0 && LyricMatcher.backfillParsedTranslationsFromLrc(directHit.parsed, tr) > 0) {
              backfilled = true;
            }
          }
          const resp = this.buildPlatformResponse(directHit, pref);
          if (backfilled) {
            resp.source = `${resp.source ?? ''} + 网易云译`;
            resp.translationBackfilled = true;
          }
          if (!deferBackfill || !NativeLyricsService.responseNeedsTranslationBackfill(resp, autoBackfill)) {
            this.writeCache(cacheKey, resp);
          }
          return resp;
        }
        directLineFallback = directHit;
      }
    }

    let result: AutoLyricsResponse | undefined = undefined;
    let bestHit: PlatformHit | undefined = directLineFallback;
    let harvestedNeTrans = '';
    let localizedQuery: LyricSongQuery | undefined = undefined;

    if (pref === LyricSourcePref.AUTO) {
      // 并发双分支：分支 A（iTunes 归一化 + 3 大精校 TTML）与分支 B（已启用国内平台零延迟直连）同时起飞
      const ttmlPromise = this.runItunesAndTtmlBranch(songQuery, sf, pref);
      const platformPromise = this.fetchPlatformsInParallel(activeProviders, songQuery);

      const fastBatch = await platformPromise;
      if (fastBatch.sawInstrumental) { sawInstrumental = true; }
      if (fastBatch.neteaseTranslation.length > 0) {
        harvestedNeTrans = fastBatch.neteaseTranslation;
      }
      if (fastBatch.bestHit !== undefined && (bestHit === undefined || fastBatch.bestHit.quality > bestHit.quality)) {
        bestHit = fastBatch.bestHit;
      }

      const hasRichFast = bestHit !== undefined && LyricMatcher.isRichWordHit(bestHit.parsed);
      const ttmlOutcome: TtmlBranchResult | undefined = hasRichFast
        ? await this.awaitWithTimeout<TtmlBranchResult>(650, ttmlPromise)
        : await ttmlPromise;

      if (ttmlOutcome !== undefined) {
        if (ttmlOutcome.ttmlResult !== undefined) {
          result = ttmlOutcome.ttmlResult;
        }
        if (ttmlOutcome.resolvedDuration > 0 && songQuery.duration <= 0) {
          songQuery.duration = ttmlOutcome.resolvedDuration;
        }
        localizedQuery = ttmlOutcome.localizedQuery;
      }

      const bestIsRichNow = bestHit !== undefined && LyricMatcher.isRichWordHit(bestHit.parsed);
      if (result === undefined && !bestIsRichNow && localizedQuery !== undefined) {
        const locBatch = await this.fetchPlatformsInParallel(activeProviders, localizedQuery);
        if (locBatch.sawInstrumental) { sawInstrumental = true; }
        if (harvestedNeTrans.length === 0 && locBatch.neteaseTranslation.length > 0) {
          harvestedNeTrans = locBatch.neteaseTranslation;
        }
        if (locBatch.bestHit !== undefined && (bestHit === undefined || locBatch.bestHit.quality > bestHit.quality)) {
          bestHit = locBatch.bestHit;
        }
      }

      const finalIsRich = bestHit !== undefined && LyricMatcher.isRichWordHit(bestHit.parsed);
      if (result === undefined && !finalIsRich) {
        const sodaQuery = localizedQuery ?? songQuery;
        const pair = await Promise.all([
          this.fetchFromPlatform('soda', sodaQuery),
          this.fetchFromLrclibBest(songQuery, localizedQuery)
        ]);
        const sodaOut = pair[0];
        const lrcHit = pair[1];
        if (sodaOut.sawInstrumental) { sawInstrumental = true; }
        if (sodaOut.hit !== undefined && (bestHit === undefined || sodaOut.hit.quality > bestHit.quality)) {
          bestHit = sodaOut.hit;
        }
        if (bestHit === undefined && lrcHit !== undefined) {
          bestHit = lrcHit;
        }
      }

      if (result === undefined && bestHit !== undefined) {
        let backfilled = false;
        if (
          autoBackfill &&
          bestHit.provider !== 'netease' &&
          !this.parsedHasTranslation(bestHit.parsed) &&
          LyricMatcher.lyricsNeedChineseTranslation(bestHit.parsed.data.map((l) => l.text).join('\n'))
        ) {
          if (harvestedNeTrans.length > 0 && LyricMatcher.backfillParsedTranslationsFromLrc(bestHit.parsed, harvestedNeTrans) > 0) {
            backfilled = true;
          } else if (!deferBackfill) {
            const qs: LyricSongQuery[] = localizedQuery !== undefined ? [songQuery, localizedQuery] : [songQuery];
            const tLrc = await this.fetchNetEaseTranslationLrc(qs);
            if (tLrc.length > 0 && LyricMatcher.backfillParsedTranslationsFromLrc(bestHit.parsed, tLrc) > 0) {
              backfilled = true;
            }
          }
        }
        const built = this.buildPlatformResponse(bestHit, pref);
        if (backfilled) {
          built.source = `${built.source ?? ''} + 网易云译`;
          built.translationBackfilled = true;
        }
        result = built;
      }
    } else {
      // 指定单一词源模式
      const needItunes = pref === LyricSourcePref.TTML || !LyricMatcher.containsHan(`${songQuery.title} ${songQuery.artist}`);
      const itunes = needItunes ? await this.lookupItunesTrack(songQuery, sf) : undefined;
      const appleIds = itunes?.appleMusicIds ?? [];
      if (songQuery.duration <= 0 && itunes !== undefined && itunes.duration > 0) {
        songQuery.duration = itunes.duration;
      }
      const loc = this.buildLocalizedQuery(songQuery, itunes);
      localizedQuery = loc.localizedQuery;
      const altQueries: LyricSongQuery[] = localizedQuery !== undefined ? [localizedQuery] : [];

      if (pref === LyricSourcePref.TTML) {
        result = await this.fetchTtmlTierInParallel(songQuery, appleIds, altQueries, pref);
      } else if (pref === LyricSourcePref.LRCLIB) {
        const lrcHit = await this.fetchFromLrclibBest(songQuery, localizedQuery);
        if (lrcHit !== undefined) {
          let backfilled = false;
          if (
            autoBackfill &&
            !deferBackfill &&
            LyricMatcher.lyricsNeedChineseTranslation(lrcHit.parsed.data.map((l) => l.text).join('\n'))
          ) {
            const qs: LyricSongQuery[] = localizedQuery !== undefined ? [songQuery, localizedQuery] : [songQuery];
            const tLrc = await this.fetchNetEaseTranslationLrc(qs);
            if (tLrc.length > 0 && LyricMatcher.backfillParsedTranslationsFromLrc(lrcHit.parsed, tLrc) > 0) {
              backfilled = true;
            }
          }
          const built = this.buildPlatformResponse(lrcHit, pref);
          if (backfilled) {
            built.source = `${built.source ?? ''} + 网易云译`;
            built.translationBackfilled = true;
          }
          result = built;
        }
      } else {
        const out1 = await this.fetchFromPlatform(pref, loc.primaryQuery);
        if (out1.sawInstrumental) { sawInstrumental = true; }
        if (out1.hit !== undefined && (bestHit === undefined || out1.hit.quality > bestHit.quality)) {
          bestHit = out1.hit;
        }
        const richNow = bestHit !== undefined && LyricMatcher.isRichWordHit(bestHit.parsed);
        if (!richNow && loc.secondaryQuery !== undefined) {
          const out2 = await this.fetchFromPlatform(pref, loc.secondaryQuery);
          if (out2.sawInstrumental) { sawInstrumental = true; }
          if (out2.hit !== undefined && (bestHit === undefined || out2.hit.quality > bestHit.quality)) {
            bestHit = out2.hit;
          }
        }
        if (bestHit !== undefined) {
          let backfilled = false;
          if (
            autoBackfill &&
            !deferBackfill &&
            bestHit.provider !== 'netease' &&
            !this.parsedHasTranslation(bestHit.parsed) &&
            LyricMatcher.lyricsNeedChineseTranslation(bestHit.parsed.data.map((l) => l.text).join('\n'))
          ) {
            const qs: LyricSongQuery[] = localizedQuery !== undefined ? [songQuery, localizedQuery] : [songQuery];
            const tLrc = await this.fetchNetEaseTranslationLrc(qs);
            if (tLrc.length > 0 && LyricMatcher.backfillParsedTranslationsFromLrc(bestHit.parsed, tLrc) > 0) {
              backfilled = true;
            }
          }
          const built = this.buildPlatformResponse(bestHit, pref);
          if (backfilled) {
            built.source = `${built.source ?? ''} + 网易云译`;
            built.translationBackfilled = true;
          }
          result = built;
        }
      }
    }

    // TTML 命中项的外文翻译补全
    if (
      result !== undefined &&
      result.format === LyricFormat.TTML &&
      result.sourceId === 'ttml' &&
      autoBackfill &&
      result.content !== undefined &&
      !LyricMatcher.ttmlHasTranslations(result.content) &&
      LyricMatcher.lyricsNeedChineseTranslation(LyricMatcher.ttmlPlainLines(result.content).join('\n'))
    ) {
      let tLrc = '';
      if (harvestedNeTrans.length > 0) {
        tLrc = harvestedNeTrans;
      } else if (!deferBackfill) {
        const qs: LyricSongQuery[] = localizedQuery !== undefined ? [songQuery, localizedQuery] : [songQuery];
        tLrc = await this.fetchNetEaseTranslationLrc(qs);
      }
      if (tLrc.length > 0) {
        const filled = LyricMatcher.backfillTtmlTranslationsFromLrc(result.content, tLrc);
        if (filled.attachedCount > 0) {
          result.content = filled.xml;
          result.source = `${result.source ?? ''} + 网易云译`;
          result.translationBackfilled = true;
        }
      }
    }

    if (result === undefined) {
      return {
        found: false,
        sourcePref: pref,
        instrumental: sawInstrumental,
        reason: sawInstrumental ? 'INSTRUMENTAL' : 'NOT_FOUND'
      };
    }

    if (!deferBackfill || !NativeLyricsService.responseNeedsTranslationBackfill(result, autoBackfill)) {
      this.writeCache(cacheKey, result);
    }
    return result;
  }

  /**
   * 两阶段无阻塞中文翻译补全（外文逐字词已先上屏，后台静默拉网易云译文并落盘更新缓存）。
   */
  async backfillTranslationIfNeeded(
    response: AutoLyricsResponse,
    track: TrackItem,
    sourcePref: LyricSourcePref,
    storefront: StorefrontCode,
    autoBackfill: boolean
  ): Promise<AutoLyricsResponse | undefined> {
    const nowSec = Date.now() / 1000;
    if (!NativeLyricsService.shouldAttemptTranslationBackfill(response, autoBackfill, nowSec)) {
      return undefined;
    }
    const xml = response.content ?? '';
    if (xml.length === 0) { return undefined; }

    const norm = LyricMatcher.normalizeTrackQuery(track.title, track.artist, track.album);
    if (norm.title.length === 0) { return undefined; }

    const songQuery: LyricSongQuery = {
      title: norm.title,
      artist: norm.artist,
      album: norm.album,
      duration: Math.max(0, track.durationSec)
    };
    const fetched = await this.fetchNetEaseTranslationLrcWithStatus([songQuery]);

    let trackIdParam = '';
    if (track.backend === 'netease') {
      trackIdParam = track.rawId.startsWith('ne:') ? track.rawId : `ne:${track.rawId}`;
    } else if (track.backend === 'qq') {
      trackIdParam = track.rawId.startsWith('qq:') ? track.rawId : `qq:${track.rawId}`;
    }
    const cacheKey = this.buildCacheKey(
      norm.title,
      norm.artist,
      norm.album,
      track.durationSec,
      sourcePref,
      storefront.toLowerCase(),
      trackIdParam,
      autoBackfill
    );

    const attemptedAt = Date.now() / 1000;
    if (fetched.lrc.length > 0) {
      const filled = LyricMatcher.backfillTtmlTranslationsFromLrc(xml, fetched.lrc);
      if (filled.attachedCount > 0) {
        const updated = this.cloneResponse(response);
        updated.content = filled.xml;
        if (!(updated.source ?? '').includes('网易云译')) {
          updated.source = `${updated.source ?? ''} + 网易云译`;
        }
        updated.translationBackfilled = true;
        updated.translationStatus = 'available';
        updated.translationAttemptedAt = attemptedAt;
        updated.translationRetryAfter = undefined;
        this.writeCache(cacheKey, updated);
        return updated;
      }
    }

    const original = this.cloneResponse(response);
    original.translationAttemptedAt = attemptedAt;
    if (fetched.hadTransportError) {
      original.translationStatus = 'failed';
      original.translationRetryAfter = attemptedAt + 600;
    } else {
      original.translationStatus = 'unavailable';
      original.translationRetryAfter = attemptedAt + 86400;
    }
    this.writeCache(cacheKey, original);
    return undefined;
  }

  static shouldAttemptTranslationBackfill(
    res: AutoLyricsResponse,
    autoBackfill: boolean,
    nowSec: number = Date.now() / 1000
  ): boolean {
    if (!NativeLyricsService.responseNeedsTranslationBackfill(res, autoBackfill)) {
      return false;
    }
    if (res.fromCache === true) {
      if (res.translationStatus === 'available') { return false; }
      if (res.translationRetryAfter !== undefined) {
        return nowSec >= res.translationRetryAfter;
      }
      return true;
    }
    if (res.translationRetryAfter !== undefined) {
      return nowSec >= res.translationRetryAfter;
    }
    return true;
  }

  static responseNeedsTranslationBackfill(res: AutoLyricsResponse, autoBackfill: boolean): boolean {
    if (
      !autoBackfill ||
      !res.found ||
      res.translationBackfilled === true ||
      res.sourceId === 'netease' ||
      res.format !== LyricFormat.TTML
    ) {
      return false;
    }
    const xml = res.content ?? '';
    if (xml.length === 0 || LyricMatcher.ttmlHasTranslations(xml)) {
      return false;
    }
    return LyricMatcher.lyricsNeedChineseTranslation(LyricMatcher.ttmlPlainLines(xml).join('\n'));
  }

  clearMemoryCache(): void {
    this.memoryCache.clear();
    this.itunesCache.clear();
    this.failedHostUntil.clear();
  }

  // MARK: - Direct Track ID Fast Path

  private async fetchDirectByTrackId(
    trackId: string,
    qqSongId: string,
    songQuery: LyricSongQuery,
    pref: LyricSourcePref,
    activeProviders: string[]
  ): Promise<PlatformHit | undefined> {
    if (trackId.startsWith('ne:') && (pref === LyricSourcePref.AUTO || pref === LyricSourcePref.NETEASE)) {
      if (pref === LyricSourcePref.AUTO && !activeProviders.includes('netease')) { return undefined; }
      const rawId = trackId.substring(3).trim();
      if (!/^\d+$/.test(rawId)) { return undefined; }
      const payload = await this.fetchNeteaseLyrics(rawId, songQuery.duration);
      if (payload === undefined) { return undefined; }
      const parsed = LyricMatcher.parseFallbackLyrics(payload, songQuery.duration);
      if (parsed === undefined) { return undefined; }
      const prec = LyricMatcher.lyricsPrecision(parsed);
      if (prec < 2 || LyricMatcher.isEffectivelyInstrumentalOrEmpty(parsed.data)) { return undefined; }
      const cand: LyricSearchCandidate = {
        id: rawId,
        title: songQuery.title,
        artist: songQuery.artist,
        album: songQuery.album,
        duration: songQuery.duration,
        searchIndex: 0,
        matchScore: 100
      };
      return {
        provider: 'netease',
        candidate: cand,
        parsed,
        precision: prec,
        quality: LyricMatcher.candidateQuality(parsed, 100),
        directHit: true
      };
    }

    if (trackId.startsWith('qq:') && (pref === LyricSourcePref.AUTO || pref === LyricSourcePref.QQ)) {
      if (pref === LyricSourcePref.AUTO && !activeProviders.includes('qq')) { return undefined; }
      const mid = trackId.substring(3).trim();
      if (mid.length === 0) { return undefined; }
      const cand: LyricSearchCandidate = {
        id: mid,
        title: songQuery.title,
        artist: songQuery.artist,
        album: songQuery.album,
        duration: songQuery.duration,
        searchIndex: 0,
        qqSongId: /^\d+$/.test(qqSongId) ? qqSongId : undefined,
        matchScore: 100
      };
      const payload = await this.fetchQqLyrics(cand);
      if (payload === undefined) { return undefined; }
      const parsed = LyricMatcher.parseFallbackLyrics(payload, songQuery.duration);
      if (parsed === undefined) { return undefined; }
      const prec = LyricMatcher.lyricsPrecision(parsed);
      if (prec < 2 || LyricMatcher.isEffectivelyInstrumentalOrEmpty(parsed.data)) { return undefined; }
      return {
        provider: 'qq',
        candidate: cand,
        parsed,
        precision: prec,
        quality: LyricMatcher.candidateQuality(parsed, 100),
        directHit: true
      };
    }
    return undefined;
  }

  // MARK: - Parallel Orchestration

  private async runItunesAndTtmlBranch(
    songQuery: LyricSongQuery,
    sf: string,
    pref: LyricSourcePref
  ): Promise<TtmlBranchResult> {
    const itunes = await this.lookupItunesTrack(songQuery, sf);
    const effQuery: LyricSongQuery = {
      title: songQuery.title,
      artist: songQuery.artist,
      album: songQuery.album,
      duration: songQuery.duration > 0 ? songQuery.duration : (itunes?.duration ?? 0)
    };
    const loc = this.buildLocalizedQuery(effQuery, itunes);
    const appleIds = itunes?.appleMusicIds ?? [];
    const altQueries: LyricSongQuery[] = loc.localizedQuery !== undefined ? [loc.localizedQuery] : [];
    const ttml = await this.fetchTtmlTierInParallel(effQuery, appleIds, altQueries, pref);
    return {
      ttmlResult: ttml,
      localizedQuery: loc.localizedQuery,
      resolvedDuration: effQuery.duration
    };
  }

  private async fetchTtmlTierInParallel(
    query: LyricSongQuery,
    appleIds: string[],
    altQueries: LyricSongQuery[],
    pref: LyricSourcePref
  ): Promise<AutoLyricsResponse | undefined> {
    return new Promise<AutoLyricsResponse | undefined>((resolve) => {
      let settled = false;
      let remaining = 3;
      const done = (hit?: AutoLyricsResponse): void => {
        if (settled) { return; }
        if (hit !== undefined) {
          settled = true;
          resolve(hit);
          return;
        }
        remaining -= 1;
        if (remaining <= 0) {
          settled = true;
          resolve(undefined);
        }
      };

      void this.fetchFromLunaBeat(query, appleIds, altQueries, pref).then(done).catch(() => done(undefined));
      void this.fetchFromAmLyrics(query, appleIds, altQueries, pref).then(done).catch(() => done(undefined));
      void this.fetchFromAmllDb(query, appleIds, pref).then(done).catch(() => done(undefined));
    });
  }

  private async fetchPlatformsInParallel(providers: string[], song: LyricSongQuery): Promise<ParallelPlatformBatch> {
    if (providers.length === 0) {
      return { neteaseTranslation: '', sawInstrumental: false };
    }
    return new Promise<ParallelPlatformBatch>((resolve) => {
      let best: PlatformHit | undefined = undefined;
      let neTrans = '';
      let sawInst = false;
      let remaining = providers.length;
      let settled = false;
      let graceTimer = -1;

      const finish = (): void => {
        if (settled) { return; }
        settled = true;
        if (graceTimer !== -1) {
          clearTimeout(graceTimer);
          graceTimer = -1;
        }
        resolve({ bestHit: best, neteaseTranslation: neTrans, sawInstrumental: sawInst });
      };

      for (let i = 0; i < providers.length; i++) {
        const provider = providers[i];
        void this.fetchFromPlatform(provider, song).then((outcome) => {
          if (settled) { return; }
          remaining -= 1;
          if (outcome.sawInstrumental) { sawInst = true; }
          if (provider === 'netease' && outcome.rawTranslationLrc.length > 0) {
            neTrans = outcome.rawTranslationLrc;
          }
          if (outcome.hit !== undefined && (best === undefined || outcome.hit.quality > best.quality)) {
            best = outcome.hit;
          }
          if (remaining <= 0) {
            finish();
            return;
          }
          if (graceTimer === -1 && best !== undefined && LyricMatcher.isRichWordHit(best.parsed)) {
            graceTimer = setTimeout(() => finish(), 350);
          }
        }).catch(() => {
          if (settled) { return; }
          remaining -= 1;
          if (remaining <= 0) { finish(); }
        });
      }
    });
  }

  private async fetchFromPlatform(provider: string, song: LyricSongQuery): Promise<PlatformFetchOutcome> {
    const attempted = new Set<string>();
    const state: PlatformEvalState = {
      best: undefined,
      sawInstrumental: false,
      bestRawTrans: ''
    };

    let plans: LyricSearchPlan[];
    if (provider === 'qq' || provider === 'kugou' || provider === 'netease') {
      plans = LyricMatcher.tcrrrySearchPlans(song);
    } else {
      const fullQ = `${song.artist} ${song.title}`.trim();
      plans = [];
      if (fullQ.length > 0) {
        plans.push({ query: fullQ, title: song.title, includesArtist: song.artist.length > 0 });
      }
      if (song.title.length > 0 && song.title !== fullQ) {
        plans.push({ query: song.title, title: song.title, includesArtist: false });
      }
    }

    const evaluate = (cand: LyricSearchCandidate, payload?: RawLyricPayload): void => {
      if (payload === undefined) { return; }
      if (state.bestRawTrans.length === 0 && payload.translation.trim().length > 0) {
        state.bestRawTrans = payload.translation;
      }
      const parsed = LyricMatcher.parseFallbackLyrics(payload, song.duration > 0 ? song.duration : cand.duration);
      if (parsed === undefined) { return; }
      const prec = LyricMatcher.lyricsPrecision(parsed);
      if (prec < 2) { return; }
      if (
        LyricMatcher.tcrrryLyricBody(parsed.data.map((l) => l.text)).length === 0 ||
        LyricMatcher.isEffectivelyInstrumentalOrEmpty(parsed.data)
      ) {
        state.sawInstrumental = true;
        return;
      }
      const q = LyricMatcher.candidateQuality(parsed, cand.matchScore);
      if (state.best === undefined || q > state.best.quality) {
        state.best = { provider, candidate: cand, parsed, precision: prec, quality: q, directHit: false };
      }
    };

    for (let p = 0; p < plans.length; p++) {
      const plan = plans[p];
      const rawResults = await this.searchPlatform(provider, plan.query);
      if (rawResults.length === 0) { continue; }
      const limit = provider === 'soda' ? 2 : 3;
      const candidates = LyricMatcher.rankTcrrryCandidates(song, rawResults, plan.title, plan.includesArtist)
        .filter((c: LyricSearchCandidate) => !attempted.has(c.id))
        .slice(0, limit);
      if (candidates.length === 0) { continue; }

      const first = candidates[0];
      attempted.add(first.id);
      const firstPayload = await this.fetchPlatformLyrics(provider, first, song.duration);
      evaluate(first, firstPayload);

      const firstDone = state.best !== undefined &&
        LyricMatcher.isRichWordHit(state.best.parsed) &&
        this.parsedHasTranslation(state.best.parsed);
      if (!firstDone && candidates.length > 1) {
        const rest: LyricSearchCandidate[] = [];
        for (let r = 1; r < candidates.length; r++) {
          const c = candidates[r];
          if (state.best !== undefined && state.best.precision === 3 && !LyricMatcher.sameTcrrryRecording(state.best.candidate, c)) {
            continue;
          }
          attempted.add(c.id);
          rest.push(c);
        }
        if (rest.length > 0) {
          const payloads = await Promise.all(
            rest.map((c: LyricSearchCandidate) => this.fetchPlatformLyrics(provider, c, song.duration))
          );
          for (let r = 0; r < rest.length; r++) {
            evaluate(rest[r], payloads[r]);
          }
        }
      }

      if (state.best !== undefined && LyricMatcher.isRichWordHit(state.best.parsed)) { break; }
    }

    return { hit: state.best, sawInstrumental: state.sawInstrumental, rawTranslationLrc: state.bestRawTrans };
  }

  private async searchPlatform(provider: string, keyword: string): Promise<LyricSearchCandidate[]> {
    if (provider === 'qq') { return this.searchQqSongs(keyword); }
    if (provider === 'kugou') { return this.searchKugouSongs(keyword); }
    if (provider === 'netease') { return this.searchNeteaseSongs(keyword); }
    if (provider === 'soda') { return this.searchSodaSongs(keyword); }
    return [];
  }

  private async fetchPlatformLyrics(
    provider: string,
    cand: LyricSearchCandidate,
    songDuration: number
  ): Promise<RawLyricPayload | undefined> {
    if (provider === 'qq') { return this.fetchQqLyrics(cand); }
    if (provider === 'kugou') { return this.fetchKugouLyrics(cand, songDuration); }
    if (provider === 'netease') { return this.fetchNeteaseLyrics(cand.id, songDuration); }
    if (provider === 'soda') { return this.fetchSodaLyrics(cand.id); }
    return undefined;
  }

  // MARK: - iTunes Cross-Storefront Identity & Localization

  private buildLocalizedQuery(songQuery: LyricSongQuery, itunes?: ItunesIdentity): LocalizedQueryBundle {
    const locTitle = toSimplifiedChinese(itunes?.localizedTitle ?? itunes?.title ?? '');
    const locArtist = toSimplifiedChinese(itunes?.localizedArtist ?? itunes?.artist ?? '');
    const locAlbum = toSimplifiedChinese(itunes?.localizedAlbum ?? itunes?.album ?? '');
    const hasVariant = locTitle.length > 0 && (
      LyricMatcher.normalize(locTitle) !== LyricMatcher.normalize(songQuery.title) ||
      (locArtist.length > 0 && LyricMatcher.normalize(locArtist) !== LyricMatcher.normalize(songQuery.artist))
    );
    const localizedQuery: LyricSongQuery | undefined = hasVariant
      ? {
          title: locTitle,
          artist: locArtist.length > 0 ? locArtist : songQuery.artist,
          album: locAlbum.length > 0 ? locAlbum : songQuery.album,
          duration: songQuery.duration
        }
      : undefined;

    let preferLoc = false;
    if (localizedQuery !== undefined) {
      preferLoc = (LyricMatcher.containsCjk(localizedQuery.title) || LyricMatcher.containsCjk(localizedQuery.artist)) &&
        (!LyricMatcher.containsCjk(songQuery.title) || (songQuery.artist.length > 0 && !LyricMatcher.containsCjk(songQuery.artist)));
    }
    return {
      localizedQuery,
      primaryQuery: preferLoc && localizedQuery !== undefined ? localizedQuery : songQuery,
      secondaryQuery: preferLoc ? songQuery : localizedQuery
    };
  }

  private async lookupItunesTrack(song: LyricSongQuery, preferredStorefront: string): Promise<ItunesIdentity | undefined> {
    const key = `${preferredStorefront}|${LyricMatcher.normalize(song.title)}|${LyricMatcher.normalize(song.artist)}`;
    const cached = this.itunesCache.get(key);
    if (cached !== undefined) { return cached; }

    const core = LyricMatcher.coreTitle(song.title);
    const q = `${core.length > 0 ? core : song.title} ${song.artist}`.trim();
    if (q.length === 0) { return undefined; }

    const sfList: string[] = [];
    const addSf = (code: string): void => {
      if (STOREFRONT_LANGS.has(code) && !sfList.includes(code)) { sfList.push(code); }
    };
    const engFirst = !LyricMatcher.containsCjk(song.title) || (song.artist.length > 0 && !LyricMatcher.containsCjk(song.artist));
    if (engFirst) { addSf('us'); addSf('cn'); } else { addSf(preferredStorefront); addSf('cn'); addSf('us'); }

    const inputVersions = LyricMatcher.versionTags(song.title);
    const expectedMs = song.duration > 0 ? song.duration * 1000 : 0;
    const scoredIds = new Map<string, number>();
    let bestScore = 0;
    let bestTitle: string | undefined = undefined;
    let bestArtist: string | undefined = undefined;
    let bestAlbum: string | undefined = undefined;
    let bestSf: string | undefined = undefined;
    let bestDur = song.duration;

    const batch = sfList.slice(0, 2);
    const resList = await Promise.all(batch.map((sfCode: string) => this.fetchItunesSearchJson(q, sfCode)));
    for (let b = 0; b < resList.length; b++) {
      const root = resList[b];
      if (root === undefined) { continue; }
      const sfCode = batch[b];
      const results = getObjArray(root, 'results');
      for (let idx = 0; idx < results.length; idx++) {
        const cand = results[idx];
        if (getStr(cand, 'kind') !== 'song') { continue; }
        const tid = getStr(cand, 'trackId');
        if (tid.length === 0) { continue; }
        const cTitle = getStr(cand, 'trackName');
        const cArtist = getStr(cand, 'artistName');
        const cAlbum = getStr(cand, 'collectionName');
        const cMs = getNum(cand, 'trackTimeMillis', 0);

        if (!LyricMatcher.setsEqual(LyricMatcher.versionTags(cTitle), inputVersions)) { continue; }
        if (expectedMs > 10000 && cMs > 10000 && Math.abs(expectedMs - cMs) > 12000) { continue; }

        const tSim = LyricMatcher.textSimilarity(core.length > 0 ? core : song.title, LyricMatcher.coreTitle(cTitle) || cTitle);
        if (tSim < 0.65) { continue; }
        const aSim = song.artist.length === 0 ? 0.7 : LyricMatcher.textSimilarity(song.artist, cArtist);
        if (song.artist.length > 0 && aSim < 0.45 &&
          !LyricMatcher.artistsCompatible(LyricMatcher.normalize(song.artist), LyricMatcher.normalize(cArtist), song.artist, cArtist)) {
          continue;
        }
        const albSim = (song.album.length > 0 && cAlbum.length > 0) ? LyricMatcher.textSimilarity(song.album, cAlbum) : 0;
        const durBonus = (expectedMs > 0 && cMs > 0) ? LyricMatcher.durationScore(expectedMs, cMs) : 0;
        const score = tSim * 50 + aSim * 25 + albSim * 15 + durBonus + Math.max(0, 8 - idx);
        if (score >= 58) {
          if (score > (scoredIds.get(tid) ?? -1)) { scoredIds.set(tid, score); }
          if (score > bestScore) {
            bestScore = score;
            bestTitle = cTitle;
            bestArtist = cArtist;
            bestAlbum = cAlbum;
            bestSf = sfCode;
            bestDur = cMs > 0 ? cMs / 1000.0 : song.duration;
          }
        }
      }
    }

    const orderedIds = Array.from(scoredIds.entries())
      .sort((a: [string, number], b: [string, number]) => b[1] - a[1])
      .map((e: [string, number]) => e[0]);

    if (orderedIds.length === 0 && bestTitle === undefined) { return undefined; }

    let locTitle: string | undefined = undefined;
    let locArtist: string | undefined = undefined;
    let locAlbum: string | undefined = undefined;
    const needsCn = orderedIds.length > 0 && (
      bestSf !== 'cn' || !LyricMatcher.containsCjk(bestTitle ?? '') ||
      (song.artist.length > 0 && !LyricMatcher.containsCjk(bestArtist ?? ''))
    );
    if (needsCn) {
      const cnJson = await this.requestJson(
        buildUrlWithQuery('https://itunes.apple.com/lookup', [
          { key: 'id', value: orderedIds.slice(0, 6).join(',') },
          { key: 'country', value: 'cn' },
          { key: 'lang', value: 'zh_cn' }
        ]),
        'GET',
        undefined,
        undefined,
        2400
      );
      const items = getObjArray(cnJson, 'results').filter((o: JsonObj) => getStr(o, 'kind') === 'song');
      if (items.length > 0) {
        const lt = toSimplifiedChinese(getStr(items[0], 'trackName'));
        const la = toSimplifiedChinese(getStr(items[0], 'artistName'));
        const lAlb = toSimplifiedChinese(getStr(items[0], 'collectionName'));
        if (LyricMatcher.containsCjk(lt) || LyricMatcher.containsCjk(la)) {
          locTitle = lt;
          locArtist = la;
          locAlbum = lAlb;
        }
      }
    }

    const identity: ItunesIdentity = {
      appleMusicIds: orderedIds,
      title: bestTitle,
      artist: bestArtist,
      album: bestAlbum,
      storefront: bestSf,
      duration: bestDur,
      localizedTitle: locTitle,
      localizedArtist: locArtist,
      localizedAlbum: locAlbum
    };
    if (this.itunesCache.size >= 200) { this.itunesCache.clear(); }
    this.itunesCache.set(key, identity);
    return identity;
  }

  private async fetchItunesSearchJson(term: string, sfCode: string): Promise<JsonObj | undefined> {
    const lang = STOREFRONT_LANGS.get(sfCode) ?? 'en_us';
    const url = buildUrlWithQuery('https://itunes.apple.com/search', [
      { key: 'term', value: term },
      { key: 'media', value: 'music' },
      { key: 'entity', value: 'song' },
      { key: 'limit', value: '12' },
      { key: 'country', value: sfCode },
      { key: 'lang', value: lang }
    ]);
    return this.requestJson(url, 'GET', undefined, undefined, 2400);
  }

  // MARK: - Sources 1-3: Curated TTML Tier

  private rebuildLunaBeatMaps(songs: LunaBeatSong[]): void {
    this.lunaBeatByAppleId.clear();
    this.lunaBeatByNormTitle.clear();
    for (let idx = 0; idx < songs.length; idx++) {
      const s = songs[idx];
      const ids = s.sourceIds?.appleMusicId ?? [];
      for (let i = 0; i < ids.length; i++) {
        if (ids[i].length > 0) { this.lunaBeatByAppleId.set(ids[i], s); }
      }
      const rawT = s.title ?? '';
      if (rawT.length > 0) {
        const n1 = LyricMatcher.normalize(rawT);
        if (n1.length > 0) {
          const arr = this.lunaBeatByNormTitle.get(n1) ?? [];
          arr.push(idx);
          this.lunaBeatByNormTitle.set(n1, arr);
        }
        const n2 = LyricMatcher.normalize(LyricMatcher.coreTitle(rawT));
        if (n2.length > 0 && n2 !== n1) {
          const arr = this.lunaBeatByNormTitle.get(n2) ?? [];
          arr.push(idx);
          this.lunaBeatByNormTitle.set(n2, arr);
        }
      }
    }
  }

  private async ensureLunaBeatIndex(): Promise<LunaBeatSong[]> {
    if (this.lunaBeatSongs !== undefined && this.lunaBeatSongs.length > 0) {
      return this.lunaBeatSongs;
    }
    if (this.lunaBeatLoading !== undefined) {
      return this.lunaBeatLoading;
    }

    const filePath = `${this.cacheDir}/lunabeat-songs.json`;
    const run = (async (): Promise<LunaBeatSong[]> => {
      const cachedTxt = this.adapter.readText(filePath);
      if (cachedTxt !== undefined && cachedTxt.length > 1000) {
        try {
          const dec = JSON.parse(cachedTxt) as LunaBeatIndexFile;
          if (dec.songs !== undefined && dec.songs.length > 0) {
            return dec.songs;
          }
        } catch {
          // fall through to network
        }
      }
      const manifestUrl = `${LUNABEAT_BASE}api/v1/manifest.json`;
      if (this.isHostCoolingDown(manifestUrl)) { return []; }
      const manifestTxt = await this.requestText(manifestUrl, 3500);
      if (manifestTxt === undefined) { return []; }
      try {
        const manifest = JSON.parse(manifestTxt) as LunaBeatManifest;
        const idxPath = manifest.index ?? '';
        if (idxPath.length === 0) { return []; }
        const songsUrl = idxPath.startsWith('http') ? idxPath : `${LUNABEAT_BASE}api/v1/${idxPath.replace(/^\.?\//, '')}`;
        const songsTxt = await this.requestText(songsUrl, 6500);
        if (songsTxt === undefined) { return []; }
        const dec = JSON.parse(songsTxt) as LunaBeatIndexFile;
        if (dec.songs !== undefined && dec.songs.length > 0) {
          this.adapter.writeAtomic(filePath, `${filePath}.bak`, songsTxt);
          return dec.songs;
        }
      } catch {
        // ignore parse error
      }
      return [];
    })();

    this.lunaBeatLoading = run;
    const songs = await run;
    this.lunaBeatLoading = undefined;
    if (songs.length > 0) {
      this.lunaBeatSongs = songs;
      this.rebuildLunaBeatMaps(songs);
    }
    return songs;
  }

  private async fetchFromLunaBeat(
    query: LyricSongQuery,
    appleIds: string[],
    altQueries: LyricSongQuery[],
    pref: LyricSourcePref
  ): Promise<AutoLyricsResponse | undefined> {
    const songs = await this.ensureLunaBeatIndex();
    if (songs.length === 0) { return undefined; }

    let matched: LunaBeatSong | undefined = undefined;
    for (let i = 0; i < appleIds.length; i++) {
      const hit = this.lunaBeatByAppleId.get(appleIds[i]);
      if (hit !== undefined) { matched = hit; break; }
    }
    if (matched === undefined) {
      const variants: LyricSongQuery[] = [query, ...altQueries];
      const candIdx = new Set<number>();
      for (let v = 0; v < variants.length; v++) {
        const n1 = LyricMatcher.normalize(variants[v].title);
        const b1 = this.lunaBeatByNormTitle.get(n1);
        if (b1 !== undefined) { for (let k = 0; k < b1.length; k++) { candIdx.add(b1[k]); } }
        const n2 = LyricMatcher.normalize(LyricMatcher.coreTitle(variants[v].title));
        if (n2.length > 0 && n2 !== n1) {
          const b2 = this.lunaBeatByNormTitle.get(n2);
          if (b2 !== undefined) { for (let k = 0; k < b2.length; k++) { candIdx.add(b2[k]); } }
        }
      }
      let bestScore = 0;
      candIdx.forEach((idx: number) => {
        const song = songs[idx];
        const albums: string[] = [];
        if (song.album !== undefined && song.album.length > 0) { albums.push(song.album); }
        if (song.albums !== undefined) {
          for (let a = 0; a < song.albums.length; a++) {
            if (song.albums[a].length > 0) { albums.push(song.albums[a]); }
          }
        }
        for (let v = 0; v < variants.length; v++) {
          const s = LyricMatcher.scoreCatalogEntry(variants[v], song.title ?? '', song.artists ?? [], albums);
          if (s > bestScore && s >= 92) {
            bestScore = s;
            matched = song;
          }
        }
      });
    }

    if (matched === undefined || matched.path === undefined || matched.path.length === 0) {
      return undefined;
    }
    const url = matched.path.startsWith('http') ? matched.path : `${LUNABEAT_BASE}${matched.path.replace(/^\//, '')}`;
    const ttml = await this.fetchTextWithMirrors([url], 3500);
    if (!NativeLyricsService.validateTtmlCandidate(ttml)) { return undefined; }
    return {
      found: true,
      fromCache: false,
      source: 'LunaBeat TTML (直连精校逐字)',
      sourceId: 'ttml',
      sourcePref: pref,
      format: LyricFormat.TTML,
      syllableSynced: LyricMatcher.ttmlIsSyllableSynced(ttml),
      translationBackfilled: false,
      instrumental: false,
      content: ttml,
      matchedTitle: matched.title ?? query.title,
      matchedArtist: matched.artists !== undefined ? matched.artists.join(' / ') : query.artist
    };
  }

  private rebuildAmLyricsMaps(entries: AmLyricsEntry[]): void {
    this.amLyricsByAppleId.clear();
    this.amLyricsByNormTitle.clear();
    for (let idx = 0; idx < entries.length; idx++) {
      const e = entries[idx];
      if (e.appleMusicId !== undefined && e.appleMusicId.length > 0) {
        this.amLyricsByAppleId.set(e.appleMusicId, e);
      }
      if (e.alternateIds !== undefined) {
        for (let i = 0; i < e.alternateIds.length; i++) {
          if (e.alternateIds[i].length > 0) { this.amLyricsByAppleId.set(e.alternateIds[i], e); }
        }
      }
      const rawT = e.title ?? '';
      if (rawT.length > 0) {
        const n1 = LyricMatcher.normalize(rawT);
        if (n1.length > 0) {
          const arr = this.amLyricsByNormTitle.get(n1) ?? [];
          arr.push(idx);
          this.amLyricsByNormTitle.set(n1, arr);
        }
        const n2 = LyricMatcher.normalize(LyricMatcher.coreTitle(rawT));
        if (n2.length > 0 && n2 !== n1) {
          const arr = this.amLyricsByNormTitle.get(n2) ?? [];
          arr.push(idx);
          this.amLyricsByNormTitle.set(n2, arr);
        }
      }
    }
  }

  private async ensureAmLyricsIndex(): Promise<AmLyricsEntry[]> {
    if (this.amLyricsEntries !== undefined && this.amLyricsEntries.length > 0) {
      return this.amLyricsEntries;
    }
    if (this.amLyricsLoading !== undefined) {
      return this.amLyricsLoading;
    }
    const filePath = `${this.cacheDir}/zennmn-am-lyrics-index.json`;
    const run = (async (): Promise<AmLyricsEntry[]> => {
      const cachedTxt = this.adapter.readText(filePath);
      if (cachedTxt !== undefined && cachedTxt.length > 500) {
        try {
          const dec = JSON.parse(cachedTxt) as AmLyricsIndexFile;
          if (dec.entries !== undefined && dec.entries.length > 0) {
            return dec.entries.filter((e: AmLyricsEntry) => e.enabled !== false);
          }
        } catch {
          // fall through
        }
      }
      const downloaded = await this.fetchTextWithMirrors(AM_LYRICS_INDEX_URLS, 4500);
      if (downloaded.length > 500) {
        try {
          const dec = JSON.parse(downloaded) as AmLyricsIndexFile;
          if (dec.entries !== undefined && dec.entries.length > 0) {
            this.adapter.writeAtomic(filePath, `${filePath}.bak`, downloaded);
            return dec.entries.filter((e: AmLyricsEntry) => e.enabled !== false);
          }
        } catch {
          // ignore
        }
      }
      return [];
    })();

    this.amLyricsLoading = run;
    const entries = await run;
    this.amLyricsLoading = undefined;
    if (entries.length > 0) {
      this.amLyricsEntries = entries;
      this.rebuildAmLyricsMaps(entries);
    }
    return entries;
  }

  private async fetchFromAmLyrics(
    query: LyricSongQuery,
    appleIds: string[],
    altQueries: LyricSongQuery[],
    pref: LyricSourcePref
  ): Promise<AutoLyricsResponse | undefined> {
    const entries = await this.ensureAmLyricsIndex();
    if (entries.length === 0) { return undefined; }

    let matched: AmLyricsEntry | undefined = undefined;
    for (let i = 0; i < appleIds.length; i++) {
      const hit = this.amLyricsByAppleId.get(appleIds[i]);
      if (hit !== undefined) { matched = hit; break; }
    }
    if (matched === undefined) {
      const variants: LyricSongQuery[] = [query, ...altQueries];
      const candIdx = new Set<number>();
      for (let v = 0; v < variants.length; v++) {
        const n1 = LyricMatcher.normalize(variants[v].title);
        const b1 = this.amLyricsByNormTitle.get(n1);
        if (b1 !== undefined) { for (let k = 0; k < b1.length; k++) { candIdx.add(b1[k]); } }
        const n2 = LyricMatcher.normalize(LyricMatcher.coreTitle(variants[v].title));
        if (n2.length > 0 && n2 !== n1) {
          const b2 = this.amLyricsByNormTitle.get(n2);
          if (b2 !== undefined) { for (let k = 0; k < b2.length; k++) { candIdx.add(b2[k]); } }
        }
      }
      let bestScore = 0;
      candIdx.forEach((idx: number) => {
        const e = entries[idx];
        const artists: string[] = (e.artist !== undefined && e.artist.length > 0) ? [e.artist] : [];
        const albums: string[] = (e.album !== undefined && e.album.length > 0) ? [e.album] : [];
        for (let v = 0; v < variants.length; v++) {
          const s = LyricMatcher.scoreCatalogEntry(variants[v], e.title ?? '', artists, albums);
          if (s > bestScore && s >= 92) {
            bestScore = s;
            matched = e;
          }
        }
      });
    }

    if (matched === undefined || matched.path === undefined || matched.path.length === 0) {
      return undefined;
    }
    const encPath = matched.path.split('/').map((seg: string) => encodeURIComponent(seg)).join('/');
    const urls = AM_LYRICS_RAW_BASES.map((b: string) => `${b}${encPath}`);
    const ttml = await this.fetchTextWithMirrors(urls, 3500);
    if (!NativeLyricsService.validateTtmlCandidate(ttml)) { return undefined; }
    return {
      found: true,
      fromCache: false,
      source: 'am-lyrics TTML (直连精校逐字)',
      sourceId: 'ttml',
      sourcePref: pref,
      format: LyricFormat.TTML,
      syllableSynced: LyricMatcher.ttmlIsSyllableSynced(ttml),
      translationBackfilled: false,
      instrumental: false,
      content: ttml,
      matchedTitle: matched.title ?? query.title,
      matchedArtist: matched.artist ?? query.artist
    };
  }

  private async fetchFromAmllDb(
    query: LyricSongQuery,
    appleIds: string[],
    pref: LyricSourcePref
  ): Promise<AutoLyricsResponse | undefined> {
    const validIds = appleIds.filter((id: string) => /^\d+$/.test(id)).slice(0, 2);
    if (validIds.length === 0) { return undefined; }
    const urls: string[] = [];
    for (let i = 0; i < validIds.length; i++) {
      for (let b = 0; b < AMLL_DB_BASES.length; b++) {
        urls.push(`${AMLL_DB_BASES[b]}${validIds[i]}.ttml`);
      }
    }
    const ttml = await this.fetchTextWithMirrors(urls, 2200);
    if (!NativeLyricsService.validateTtmlCandidate(ttml)) { return undefined; }
    const syl = LyricMatcher.ttmlIsSyllableSynced(ttml);
    return {
      found: true,
      fromCache: false,
      source: syl ? 'AMLL TTML (直连精校逐字)' : 'AMLL 同步歌词 (直连)',
      sourceId: 'ttml',
      sourcePref: pref,
      format: LyricFormat.TTML,
      syllableSynced: syl,
      translationBackfilled: false,
      instrumental: false,
      content: ttml,
      matchedTitle: query.title,
      matchedArtist: query.artist
    };
  }

  // MARK: - Provider 4: QQ Music (QRC 3DES + LRC)

  private async searchQqSongs(keyword: string): Promise<LyricSearchCandidate[]> {
    const trimmed = keyword.trim();
    if (trimmed.length === 0) { return []; }
    const endpoints: [string, boolean][] = [
      ['https://shc6.y.qq.com/soso/fcgi-bin/client_search_cp', true],
      ['https://shc.y.qq.com/soso/fcgi-bin/client_search_cp', true],
      ['https://shc6.y.qq.com/soso/fcgi-bin/search_for_qq_cp', false]
    ];
    for (let e = 0; e < endpoints.length; e++) {
      const pairs: HttpQueryPair[] = [
        { key: 'format', value: 'json' },
        { key: 'inCharset', value: 'utf8' },
        { key: 'outCharset', value: 'utf-8' },
        { key: 'p', value: '1' },
        { key: 'n', value: `${SEARCH_LIMIT}` },
        { key: 'w', value: trimmed }
      ];
      if (endpoints[e][1]) { pairs.unshift({ key: 'new_json', value: '1' }); }
      const url = buildUrlWithQuery(endpoints[e][0], pairs);
      const root = await this.requestJson(url, 'GET', { 'Referer': 'https://y.qq.com/' }, undefined, 4000);
      if (root === undefined) { continue; }
      const list = getObjArray(getObj(getObj(root, 'data'), 'song'), 'list');
      const seen = new Set<string>();
      const out: LyricSearchCandidate[] = [];
      for (let idx = 0; idx < list.length; idx++) {
        const item = list[idx];
        const mid = getStr(item, 'mid', getStr(item, 'songmid')).trim();
        if (mid.length === 0 || mid === '0' || seen.has(mid)) { continue; }
        seen.add(mid);
        const title = cleanSongText(getStr(item, 'name', getStr(item, 'title', getStr(item, 'songname'))));
        const singers = getObjArray(item, 'singer');
        let artist = singers
          .map((s: JsonObj) => cleanSongText(getStr(s, 'name', getStr(s, 'title'))))
          .filter((s: string) => s.length > 0)
          .join(', ');
        if (artist.length === 0) { artist = cleanSongText(getStr(item, 'singername')); }
        if (title.length === 0 || artist.length === 0) { continue; }
        const albObj = getObj(item, 'album');
        const album = cleanSongText(getStr(albObj, 'name', getStr(albObj, 'title', getStr(item, 'albumname'))));
        const dur = getNum(item, 'interval', 0);
        const idNum = getStr(item, 'id', getStr(item, 'songid')).trim();
        out.push({
          id: mid,
          title,
          artist,
          album,
          duration: Math.max(0, dur),
          searchIndex: idx,
          qqSongId: /^\d+$/.test(idNum) && idNum !== '0' ? idNum : undefined,
          matchScore: 0
        });
      }
      if (out.length > 0) { return out; }
    }
    return [];
  }

  private async fetchQqLyrics(cand: LyricSearchCandidate): Promise<RawLyricPayload | undefined> {
    if (cand.qqSongId !== undefined && cand.qqSongId.length > 0) {
      const body = encodeFormPairs([
        { key: 'version', value: '15' },
        { key: 'miniversion', value: '82' },
        { key: 'lrctype', value: '4' },
        { key: 'roma', value: '1' },
        { key: 'musicid', value: cand.qqSongId }
      ]);
      try {
        const resp = await this.transport.request({
          url: 'https://c.y.qq.com/qqmusic/fcgi-bin/lyric_download.fcg',
          method: 'POST',
          headers: {
            'User-Agent': DEFAULT_UA,
            'Referer': 'https://c.y.qq.com/',
            'Accept': 'text/plain, application/xml;q=0.9, */*;q=0.1',
            'Content-Type': 'application/x-www-form-urlencoded; charset=UTF-8'
          },
          body,
          timeoutMs: 4000
        });
        const xml = resp.bodyBytes !== undefined
          ? (decodeTextUtf8OrGbk(resp.bodyBytes) ?? resp.bodyText)
          : resp.bodyText;
        if (/<result>\s*0\s*<\/result>/.test(xml)) {
          const encMain = NativeLyricsService.extractQqCdata(xml, 'content');
          if (encMain !== undefined && encMain.length > 0) {
            const decodedMain = NativeLyricsService.decodeQqTrack(encMain);
            const original = NativeLyricsService.extractQqLyricContent(decodedMain);
            const lineLrc = NativeLyricsService.qrcToLineLrc(original);
            if (NativeLyricsService.isUsableQqLyrics(lineLrc, cand.title)) {
              let trans = '';
              const encTs = NativeLyricsService.extractQqCdata(xml, 'contentts');
              if (encTs !== undefined && encTs.length > 0) {
                trans = NativeLyricsService.qrcToLineLrc(
                  NativeLyricsService.extractQqLyricContent(NativeLyricsService.decodeQqTrack(encTs))
                );
              }
              const wordYrc = NativeLyricsService.hasQrcWordTiming(original)
                ? NativeLyricsService.qrcToWordYrc(original)
                : '';
              const hasWords = wordYrc.trim().length > 0;
              return {
                format: hasWords ? 'yrc' : 'lrc',
                content: hasWords ? wordYrc : lineLrc,
                translation: NativeLyricsService.cleanQqTranslation(trans),
                translationFormat: 'lrc',
                lineContent: hasWords ? lineLrc : '',
                romanization: '',
                language: 'zh'
              };
            }
          }
        }
      } catch {
        // fall back to plaintext LRC API
      }
    }

    if (cand.id.length === 0) { return undefined; }
    const url = buildUrlWithQuery('https://c.y.qq.com/lyric/fcgi-bin/fcg_query_lyric_new.fcg', [
      { key: 'songmid', value: cand.id },
      { key: 'format', value: 'json' },
      { key: 'nobase64', value: '1' },
      { key: 'trans', value: '1' }
    ]);
    const root = await this.requestJson(url, 'GET', { 'Referer': 'https://c.y.qq.com/' }, undefined, 4000);
    if (root === undefined) { return undefined; }
    const lineContent = decodeXmlEntities(getStr(root, 'lyric'));
    if (!NativeLyricsService.isUsableQqLyrics(lineContent, cand.title)) { return undefined; }
    const trans = NativeLyricsService.cleanQqTranslation(decodeXmlEntities(getStr(root, 'trans')));
    return {
      format: 'lrc',
      content: lineContent,
      translation: trans,
      translationFormat: 'lrc',
      lineContent: '',
      romanization: '',
      language: 'zh'
    };
  }

  static extractQqCdata(xml: string, tag: string): string | undefined {
    const re = new RegExp(`<${tag}(?:\\s[^>]*)?><!\\[CDATA\\[([\\s\\S]*?)\\]\\]></${tag}>`, 'i');
    const m = re.exec(xml);
    return m !== null ? m[1].trim() : undefined;
  }

  static decodeQqTrack(payload: string): string {
    const trimmed = payload.trim();
    if (trimmed.length >= 16 && trimmed.length % 2 === 0 && /^[0-9a-fA-F]+$/.test(trimmed)) {
      const dec = decodeQqQrcHex(trimmed);
      if (dec !== undefined) { return dec; }
    }
    return trimmed;
  }

  static extractQqLyricContent(payload: string): string {
    const m = /LyricContent="([\s\S]*?)"/i.exec(payload);
    const body = m !== null ? m[1] : payload;
    return decodeXmlEntities(body).replace(/&#10;/g, '\n').replace(/&#13;/g, '');
  }

  static hasQrcWordTiming(payload: string): boolean {
    return /^\[\d+,\d+\]/m.test(payload) && /\(\d+,\d+(?:,\d+)?\)/.test(payload);
  }

  static qrcToLineLrc(payload: string): string {
    if (payload.trim().length === 0) { return ''; }
    const lines = payload.replace(/\r/g, '').split('\n');
    const out: string[] = [];
    for (let i = 0; i < lines.length; i++) {
      const line = lines[i].trim();
      const lm = /^\[(\d+),(\d+)\](.*)$/.exec(line);
      if (lm !== null) {
        const start = parseFloat(lm[1]) || 0;
        const body = lm[3].replace(/\(\d+,\d+(?:,\d+)?\)/g, '').trim();
        if (body.length > 0) {
          out.push(`${NativeLyricsService.formatLrcTime(start)}${body}`);
        }
      } else if (/^\[\d{1,3}:\d{2}(?:[.:]\d+)?\]/.test(line)) {
        out.push(line);
      }
    }
    return out.join('\n');
  }

  static qrcToWordYrc(payload: string): string {
    if (payload.trim().length === 0) { return ''; }
    const lines = payload.replace(/\r/g, '').split('\n');
    const out: string[] = [];
    for (let i = 0; i < lines.length; i++) {
      const line = lines[i].trim();
      const lm = /^\[(\d+),(\d+)\](.*)$/.exec(line);
      if (lm === null) { continue; }
      const st = lm[1];
      const dur = lm[2];
      const body = lm[3];
      const markerRe = /\((\d+),(\d+)(?:,\d+)?\)/g;
      const markers: RegExpExecArray[] = [];
      let mm: RegExpExecArray | null = markerRe.exec(body);
      while (mm !== null) {
        markers.push(mm);
        mm = markerRe.exec(body);
      }
      if (markers.length === 0) { continue; }
      let cursor = 0;
      let words = '';
      for (let k = 0; k < markers.length; k++) {
        const mk = markers[k];
        const chunk = body.substring(cursor, mk.index);
        words += `(${mk[1]},${mk[2]})${chunk}`;
        cursor = mk.index + mk[0].length;
      }
      if (cursor < body.length) { words += body.substring(cursor); }
      out.push(`[${st},${dur}]${words}`);
    }
    return out.join('\n');
  }

  private static formatLrcTime(ms: number): string {
    const safe = Math.max(0, Math.floor(ms));
    const m = Math.floor(safe / 60000);
    const s = Math.floor((safe / 1000) % 60);
    const r = safe % 1000;
    const msStr = r < 10 ? `00${r}` : (r < 100 ? `0${r}` : `${r}`);
    return `[${m < 10 ? '0' : ''}${m}:${s < 10 ? '0' : ''}${s}.${msStr}]`;
  }

  private static cleanQqTranslation(lyrics: string): string {
    return lyrics
      .split('\n')
      .filter((line: string) => {
        const body = line.replace(/^(\[[^\]]+\])+/, '').trim();
        return body !== '//' &&
          !body.includes('QQ音乐享有本翻译作品的著作权') &&
          !body.includes('TME享有本翻译作品的著作权');
      })
      .join('\n');
  }

  private static isUsableQqLyrics(lyrics: string, title: string): boolean {
    const body = LyricMatcher.tcrrryLyricBody(lyrics.replace(/\r/g, '').split('\n'));
    if (body.length === 0) { return false; }
    if (body.length !== 1) { return true; }
    const firstPart = body[0].split(' - ')[0];
    return LyricMatcher.normalize(firstPart) !== LyricMatcher.normalize(title);
  }

  // MARK: - Provider 5: Kugou Music (KRC XOR+zlib)

  private async searchKugouSongs(keyword: string): Promise<LyricSearchCandidate[]> {
    const url = buildUrlWithQuery('https://songsearch.kugou.com/song_search_v2', [
      { key: 'keyword', value: keyword },
      { key: 'platform', value: 'WebFilter' },
      { key: 'format', value: 'json' },
      { key: 'page', value: '1' },
      { key: 'pagesize', value: `${SEARCH_LIMIT}` },
      { key: 'userid', value: '-1' },
      { key: 'clientver', value: '' },
      { key: 'tag', value: 'em' },
      { key: 'filter', value: '2' },
      { key: 'iscorrection', value: '1' },
      { key: 'privilege_filter', value: '0' }
    ]);
    const root = await this.requestJson(url, 'GET', undefined, undefined, 4000);
    const lists = getObjArray(getObj(root, 'data'), 'lists');
    const seen = new Set<string>();
    const out: LyricSearchCandidate[] = [];
    for (let idx = 0; idx < lists.length; idx++) {
      const song = lists[idx];
      const hashes = [getStr(song, 'FileHash'), getStr(song, 'SQFileHash'), getStr(song, 'HQFileHash')]
        .map((h: string) => h.trim().toLowerCase());
      let hash = '';
      for (let h = 0; h < hashes.length; h++) {
        if (/^[a-f0-9]{32}$/.test(hashes[h])) { hash = hashes[h]; break; }
      }
      if (hash.length !== 32 || seen.has(hash)) { continue; }
      seen.add(hash);
      const title = cleanSongText(getStr(song, 'SongName'));
      let artist = cleanSongText(getStr(song, 'SingerName'));
      if (artist.length === 0) {
        artist = getObjArray(song, 'Singers')
          .map((s: JsonObj) => getStr(s, 'name').trim())
          .filter((s: string) => s.length > 0)
          .join(', ');
      }
      if (title.length === 0 || artist.length === 0) { continue; }
      const album = cleanSongText(getStr(song, 'AlbumName'));
      const dur = getNum(song, 'Duration', 0);
      const aaid = getStr(song, 'AlbumAudioId', getStr(song, 'album_audio_id'));
      out.push({
        id: hash,
        title,
        artist,
        album,
        duration: Math.max(0, dur),
        searchIndex: idx,
        albumAudioId: aaid.length > 0 ? aaid : undefined,
        matchScore: 0
      });
    }
    return out;
  }

  private async fetchKugouLyrics(cand: LyricSearchCandidate, songDuration: number): Promise<RawLyricPayload | undefined> {
    if (cand.id.length !== 32) { return undefined; }
    const durMs = Math.round(Math.max(cand.duration, songDuration) * 1000);
    const searchUrl = buildUrlWithQuery('https://krcs.kugou.com/search', [
      { key: 'ver', value: '1' },
      { key: 'client', value: 'mobi' },
      { key: 'hash', value: cand.id },
      { key: 'duration', value: `${durMs}` },
      { key: 'album_audio_id', value: cand.albumAudioId ?? '' }
    ]);
    const root = await this.requestJson(searchUrl, 'GET', undefined, undefined, 4000);
    const candidates = getObjArray(root, 'candidates');
    if (candidates.length === 0) { return undefined; }

    let bestPayload: RawLyricPayload | undefined = undefined;
    let bestPrec = 0;
    const limit = Math.min(3, candidates.length);
    for (let i = 0; i < limit; i++) {
      const item = candidates[i];
      const idStr = getStr(item, 'id');
      const ak = getStr(item, 'accesskey');
      if (!/^\d+$/.test(idStr) || ak.length === 0) { continue; }

      const dlUrl = buildUrlWithQuery('https://lyrics.kugou.com/download', [
        { key: 'ver', value: '1' },
        { key: 'client', value: 'pc' },
        { key: 'id', value: idStr },
        { key: 'accesskey', value: ak },
        { key: 'fmt', value: 'krc' },
        { key: 'charset', value: 'utf8' }
      ]);
      const dl = await this.requestJson(dlUrl, 'GET', undefined, undefined, 4000);
      const rawContent = getStr(dl, 'content');
      if (rawContent.length === 0) { continue; }

      const fmtStr = getStr(dl, 'fmt').toLowerCase();
      const contentType = getInt(dl, 'contenttype', 0);
      const isLrc = fmtStr === 'lrc' || contentType === 2;
      let payload: RawLyricPayload;
      if (isLrc) {
        try {
          const decoded = decodeTextUtf8OrGbk(base64DecodeBytes(rawContent)) ?? '';
          if (decoded.length === 0) { continue; }
          payload = {
            format: NativeLyricsService.detectLyricFormat(decoded),
            content: decoded,
            translation: '',
            translationFormat: 'lrc',
            lineContent: '',
            romanization: '',
            language: 'zh'
          };
        } catch {
          continue;
        }
      } else {
        payload = {
          format: 'krc-base64',
          content: rawContent,
          translation: '',
          translationFormat: 'lrc',
          lineContent: '',
          romanization: '',
          language: 'zh'
        };
      }
      const prec = LyricMatcher.lyricsPrecision(
        LyricMatcher.parseFallbackLyrics(payload, Math.max(cand.duration, songDuration))
      );
      if (prec > bestPrec) {
        bestPrec = prec;
        bestPayload = payload;
      }
      if (prec === 3) { break; }
    }
    return bestPayload;
  }

  // MARK: - Provider 6: NetEase Cloud Music (Direct + EAPI YRC)

  private async neteaseEapi(endpointPath: string, params: Record<string, Object>): Promise<JsonObj | undefined> {
    const encrypted = buildNeteaseEapiParams(endpointPath, params);
    const body = encodeFormPairs([{ key: 'params', value: encrypted }]);
    const root = await this.requestJson(
      `https://interface.music.163.com${endpointPath}`,
      'POST',
      {
        'Referer': 'https://music.163.com/',
        'Content-Type': 'application/x-www-form-urlencoded'
      },
      body,
      4000
    );
    if (root === undefined || getInt(root, 'code', 200) !== 200) { return undefined; }
    return root;
  }

  private async searchNeteaseSongs(keyword: string): Promise<LyricSearchCandidate[]> {
    const body = encodeFormPairs([
      { key: 's', value: keyword },
      { key: 'type', value: '1' },
      { key: 'limit', value: `${SEARCH_LIMIT}` },
      { key: 'offset', value: '0' }
    ]);
    let root = await this.requestJson(
      'https://music.163.com/api/cloudsearch/pc',
      'POST',
      {
        'Referer': 'https://music.163.com/',
        'Content-Type': 'application/x-www-form-urlencoded; charset=UTF-8'
      },
      body,
      4000
    );
    if (root === undefined || getInt(root, 'code', 0) !== 200) {
      const eapiParams: Record<string, Object> = {
        's': keyword,
        'type': 1,
        'limit': SEARCH_LIMIT,
        'offset': 0
      };
      root = await this.neteaseEapi('/eapi/cloudsearch/pc', eapiParams);
    }
    const songs = getObjArray(getObj(root, 'result'), 'songs');
    const seen = new Set<string>();
    const out: LyricSearchCandidate[] = [];
    for (let idx = 0; idx < songs.length; idx++) {
      const song = songs[idx];
      const id = getStr(song, 'id');
      if (!/^\d+$/.test(id) || seen.has(id)) { continue; }
      seen.add(id);
      const title = getStr(song, 'name');
      if (title.length === 0) { continue; }
      const arArr = getObjArray(song, 'ar').length > 0 ? getObjArray(song, 'ar') : getObjArray(song, 'artists');
      const artist = arArr.map((a: JsonObj) => getStr(a, 'name').trim()).filter((s: string) => s.length > 0).join(', ');
      const alObj = getObj(song, 'al') ?? getObj(song, 'album');
      const album = getStr(alObj, 'name');
      const dt = getNum(song, 'dt', getNum(song, 'duration', 0));
      out.push({
        id,
        title,
        artist,
        album,
        duration: Math.max(0, dt / 1000.0),
        searchIndex: idx,
        matchScore: 0
      });
    }
    return out;
  }

  private extractNeteasePayload(data: JsonObj): RawLyricPayload | undefined {
    const extractText = (key: string): string => {
      const direct = getStr(data, key);
      if (direct.length > 0) { return direct; }
      const obj = getObj(data, key);
      return getStr(obj, 'lyric', getStr(obj, 'content'));
    };
    const lrc = extractText('lrc');
    const yrc = extractText('yrc');
    const klyric = extractText('klyric');
    const word = yrc.trim().length > 0 ? yrc : (klyric.trim().length > 0 ? klyric : '');
    const content = word.length > 0 ? word : lrc;
    if (content.trim().length === 0) { return undefined; }

    const ytlrc = extractText('ytlrc');
    const ytlyric = extractText('ytlyric');
    const tlyric = extractText('tlyric');
    const trans = ytlrc.trim().length > 0 ? ytlrc : (ytlyric.trim().length > 0 ? ytlyric : tlyric);
    const transFmt = /^\s*\[\d+,\d+\]/m.test(trans) ? 'yrc' : NativeLyricsService.detectLyricFormat(trans);
    return {
      format: word.length > 0 ? 'yrc' : NativeLyricsService.detectLyricFormat(lrc),
      content,
      translation: trans,
      translationFormat: transFmt,
      lineContent: word.length > 0 ? lrc : '',
      romanization: '',
      language: 'zh'
    };
  }

  private mergeNeteasePayloads(primary: RawLyricPayload, other?: RawLyricPayload): RawLyricPayload {
    if (other === undefined) { return primary; }
    const out: RawLyricPayload = {
      format: primary.format,
      content: primary.content,
      translation: primary.translation,
      translationFormat: primary.translationFormat,
      lineContent: primary.lineContent,
      romanization: primary.romanization,
      language: primary.language
    };
    if (out.translation.trim().length === 0) {
      out.translation = other.translation;
      out.translationFormat = other.translationFormat;
    }
    if (out.lineContent.trim().length === 0) {
      if (other.lineContent.length > 0) {
        out.lineContent = other.lineContent;
      } else if (out.format === 'yrc' && other.format !== 'yrc') {
        out.lineContent = other.content;
      }
    }
    return out;
  }

  private async fetchNeteaseLyrics(id: string, songDuration: number): Promise<RawLyricPayload | undefined> {
    if (!/^\d+$/.test(id)) { return undefined; }
    const directUrl = buildUrlWithQuery('https://music.163.com/api/song/lyric', [
      { key: 'os', value: 'pc' },
      { key: 'id', value: id },
      { key: 'lv', value: '-1' },
      { key: 'kv', value: '-1' },
      { key: 'tv', value: '-1' },
      { key: 'yv', value: '-1' },
      { key: 'rv', value: '-1' }
    ]);
    const eapiParams: Record<string, Object> = {
      'id': id, 'lv': -1, 'tv': -1, 'rv': -1, 'yv': -1, 'ytv': -1, 'yrv': -1
    };

    const pair = await Promise.all([
      this.requestJson(directUrl, 'GET', { 'Referer': 'https://music.163.com/' }, undefined, 4000),
      this.neteaseEapi('/eapi/song/lyric/v1', eapiParams)
    ]);
    const direct = pair[0] !== undefined && getInt(pair[0], 'code', 200) === 200 ? this.extractNeteasePayload(pair[0]) : undefined;
    const fallback = pair[1] !== undefined ? this.extractNeteasePayload(pair[1]) : undefined;

    const dPrec = direct !== undefined ? LyricMatcher.lyricsPrecision(LyricMatcher.parseFallbackLyrics(direct, songDuration)) : 0;
    const fPrec = fallback !== undefined ? LyricMatcher.lyricsPrecision(LyricMatcher.parseFallbackLyrics(fallback, songDuration)) : 0;

    let chosen: RawLyricPayload | undefined = undefined;
    if (fallback !== undefined && fPrec > dPrec) {
      chosen = this.mergeNeteasePayloads(fallback, direct);
    } else if (direct !== undefined && dPrec > 0) {
      chosen = this.mergeNeteasePayloads(direct, fallback);
    } else {
      chosen = fallback ?? direct;
    }

    if (chosen === undefined) { return undefined; }
    if (
      chosen.format === 'yrc' &&
      chosen.lineContent.trim().length > 0 &&
      LyricMatcher.lyricsPrecision(LyricMatcher.parseFallbackLyrics(chosen, songDuration)) === 0
    ) {
      return {
        format: NativeLyricsService.detectLyricFormat(chosen.lineContent),
        content: chosen.lineContent,
        translation: chosen.translation,
        translationFormat: chosen.translationFormat,
        lineContent: '',
        romanization: '',
        language: 'zh'
      };
    }
    return chosen;
  }

  // MARK: - Provider 7: Soda (汽水音乐) & Provider 8: LRCLIB

  private async searchSodaSongs(keyword: string): Promise<LyricSearchCandidate[]> {
    const url = buildUrlWithQuery('https://api.qishui.com/luna/search/track', [
      { key: 'q', value: keyword },
      { key: 'cursor', value: '0' },
      { key: 'count', value: `${SEARCH_LIMIT}` },
      { key: 'aid', value: '386088' },
      { key: 'device_platform', value: 'android' },
      { key: 'os', value: 'android' },
      { key: 'app_name', value: 'luna' },
      { key: 'language', value: 'zh' },
      { key: '_rticket', value: `${Date.now()}` }
    ]);
    const root = await this.requestJson(url, 'GET', undefined, undefined, 4000);
    const dataObj = getObj(root, 'data');
    const groups = getObjArray(dataObj, 'result_groups').length > 0
      ? getObjArray(dataObj, 'result_groups')
      : getObjArray(root, 'result_groups');
    const seen = new Set<string>();
    const out: LyricSearchCandidate[] = [];
    let idx = 0;
    for (let g = 0; g < groups.length; g++) {
      const items = getObjArray(groups[g], 'data');
      for (let i = 0; i < items.length; i++) {
        const song = getObj(getObj(items[i], 'entity'), 'track');
        const id = getStr(song, 'id');
        if (!/^\d+$/.test(id) || seen.has(id)) { continue; }
        seen.add(id);
        const title = getStr(song, 'name');
        if (title.length === 0) { continue; }
        const artist = getObjArray(song, 'artists')
          .map((a: JsonObj) => getStr(a, 'name').trim())
          .filter((s: string) => s.length > 0)
          .join(', ');
        const album = getStr(getObj(song, 'album'), 'name');
        const durMs = getNum(song, 'duration', 0);
        out.push({ id, title, artist, album, duration: Math.max(0, durMs / 1000.0), searchIndex: idx++, matchScore: 0 });
      }
    }
    return out;
  }

  private async fetchSodaLyrics(id: string): Promise<RawLyricPayload | undefined> {
    if (!/^\d+$/.test(id)) { return undefined; }
    const url = buildUrlWithQuery('https://beta-luna.douyin.com/luna/h5/seo_track', [
      { key: 'track_id', value: id },
      { key: 'device_platform', value: 'web' }
    ]);
    const root = await this.requestJson(url, 'GET', undefined, undefined, 4000);
    if (root === undefined) { return undefined; }
    const dataObj = getObj(root, 'data');
    const seoTrack = getObj(root, 'seo_track') ?? getObj(dataObj, 'seo_track');
    const lyricObj = getObj(seoTrack, 'lyric') ?? getObj(root, 'lyric') ?? getObj(dataObj, 'lyric');
    const content = lyricObj !== undefined
      ? getStr(lyricObj, 'content', getStr(lyricObj, 'lyric'))
      : getStr(seoTrack, 'lyric', getStr(root, 'lyric'));
    if (content.trim().length === 0) { return undefined; }
    let trans = '';
    const transObj = getObj(lyricObj, 'translations');
    if (transObj !== undefined) {
      trans = getStr(transObj, 'cn', getStr(transObj, 'zh'));
      if (trans.length === 0) {
        const cnObj = getObj(transObj, 'cn');
        trans = getStr(cnObj, 'content', getStr(cnObj, 'lyric'));
      }
    }
    return {
      format: NativeLyricsService.detectLyricFormat(content),
      content,
      translation: trans,
      translationFormat: 'lrc',
      lineContent: '',
      romanization: '',
      language: 'zh'
    };
  }

  private async fetchFromLrclibBest(
    primary: LyricSongQuery,
    secondary?: LyricSongQuery
  ): Promise<PlatformHit | undefined> {
    const h1 = await this.fetchFromLrclib(primary);
    if (h1 !== undefined) { return h1; }
    if (secondary !== undefined) {
      return this.fetchFromLrclib(secondary);
    }
    return undefined;
  }

  private async fetchFromLrclib(song: LyricSongQuery): Promise<PlatformHit | undefined> {
    if (song.title.length === 0) { return undefined; }
    const params: HttpQueryPair[] = [{ key: 'track_name', value: song.title }];
    if (song.artist.length > 0) { params.push({ key: 'artist_name', value: song.artist }); }
    if (song.album.length > 0) { params.push({ key: 'album_name', value: song.album }); }
    const url = buildUrlWithQuery('https://lrclib.net/api/search', params);
    const txt = await this.requestText(url, 4500);
    if (txt === undefined || !txt.trim().startsWith('[')) { return undefined; }
    let items: JsonObj[] = [];
    try {
      const parsed = JSON.parse(txt) as Object;
      if (Array.isArray(parsed)) {
        for (let i = 0; i < parsed.length; i++) {
          const item = parsed[i] as Object;
          if (item !== null && typeof item === 'object') {
            items.push(item as JsonObj);
          }
        }
      }
    } catch {
      return undefined;
    }
    const candidates: LyricSearchCandidate[] = [];
    for (let idx = 0; idx < items.length; idx++) {
      const item = items[idx];
      const synced = getStr(item, 'syncedLyrics');
      if (synced.trim().length === 0) { continue; }
      candidates.push({
        id: getStr(item, 'id', `${idx}`),
        title: getStr(item, 'trackName'),
        artist: getStr(item, 'artistName'),
        album: getStr(item, 'albumName'),
        duration: getNum(item, 'duration', 0),
        searchIndex: idx,
        syncedLyrics: synced,
        matchScore: 0
      });
    }
    const ranked = LyricMatcher.rankTcrrryCandidates(song, candidates, undefined, false).slice(0, 2);
    for (let i = 0; i < ranked.length; i++) {
      const cand = ranked[i];
      if (cand.syncedLyrics === undefined) { continue; }
      const payload: RawLyricPayload = {
        format: 'lrc',
        content: cand.syncedLyrics,
        translation: '',
        translationFormat: 'lrc',
        lineContent: '',
        romanization: '',
        language: 'und'
      };
      const parsed = LyricMatcher.parseFallbackLyrics(payload, Math.max(song.duration, cand.duration));
      if (
        parsed !== undefined &&
        LyricMatcher.lyricsPrecision(parsed) >= 2 &&
        !LyricMatcher.isEffectivelyInstrumentalOrEmpty(parsed.data)
      ) {
        return {
          provider: 'lrclib',
          candidate: cand,
          parsed,
          precision: 2,
          quality: LyricMatcher.candidateQuality(parsed, cand.matchScore),
          directHit: false
        };
      }
    }
    return undefined;
  }

  // MARK: - Cross-Source NetEase Chinese Translation Backfill

  private async fetchNetEaseTranslationLrc(queries: LyricSongQuery[]): Promise<string> {
    return (await this.fetchNetEaseTranslationLrcWithStatus(queries)).lrc;
  }

  private async fetchNetEaseTranslationLrcWithStatus(queries: LyricSongQuery[]): Promise<TranslationFetchStatus> {
    const beforeFail = this.failedHostUntil.get('music.163.com') ?? 0;
    for (let q = 0; q < queries.length; q++) {
      const song = queries[q];
      const plans = LyricMatcher.tcrrrySearchPlans(song);
      if (plans.length === 0) { continue; }
      const raw = await this.searchNeteaseSongs(plans[0].query);
      const candidates = LyricMatcher.rankTcrrryCandidates(song, raw, plans[0].title, plans[0].includesArtist).slice(0, 2);
      for (let i = 0; i < candidates.length; i++) {
        const payload = await this.fetchNeteaseLyrics(candidates[i].id, song.duration);
        if (payload !== undefined && payload.translation.trim().length > 0) {
          return { lrc: payload.translation, hadTransportError: false };
        }
      }
    }
    const afterFail = this.failedHostUntil.get('music.163.com') ?? 0;
    return { lrc: '', hadTransportError: afterFail > beforeFail };
  }

  // MARK: - Helpers, Mirror Fetch & Cache

  private parsedHasTranslation(parsed: ParsedLyricsResult): boolean {
    for (let i = 0; i < parsed.data.length; i++) {
      if ((parsed.data[i].translationText ?? '').length > 0) { return true; }
    }
    return false;
  }

  private buildPlatformResponse(hit: PlatformHit, sourcePref: LyricSourcePref): AutoLyricsResponse {
    const label = PLATFORM_LABELS.get(hit.provider) ?? hit.provider.toUpperCase();
    const isWord = hit.precision === 3;
    const ttml = LyricMatcher.structuredLyricsToTtml(hit.parsed);
    return {
      found: true,
      fromCache: false,
      source: isWord ? `${label} (直连逐字)` : `${label} (直连同步)`,
      sourceId: hit.provider,
      sourcePref,
      format: LyricFormat.TTML,
      syllableSynced: isWord,
      translationBackfilled: false,
      instrumental: false,
      content: ttml,
      matchedTitle: hit.candidate.title,
      matchedArtist: hit.candidate.artist
    };
  }

  private static validateTtmlCandidate(ttml: string): boolean {
    const trimmed = ttml.trim();
    return trimmed.length >= 60 && trimmed.includes('<tt') && trimmed.includes('<p');
  }

  private static detectLyricFormat(content: string): string {
    if (/(?:^|\n)\s*\[\d+,\d+\].*?<\d+,\d+,\d+>/.test(content)) { return 'krc'; }
    if (/\[\d+:\d{2}(?:[.:]\d+)?\]/.test(content)) { return 'lrc'; }
    return 'text';
  }

  private extractHost(url: string): string {
    const m = /^https?:\/\/([^/:]+)/i.exec(url);
    return m !== null ? m[1].toLowerCase() : '';
  }

  private isHostCoolingDown(url: string): boolean {
    const host = this.extractHost(url);
    const until = this.failedHostUntil.get(host) ?? 0;
    return until > Date.now();
  }

  private recordHostFailure(url: string): void {
    const host = this.extractHost(url);
    if (host.length > 0) {
      this.failedHostUntil.set(host, Date.now() + 90_000);
    }
  }

  private async requestText(url: string, timeoutMs: number): Promise<string | undefined> {
    if (this.isHostCoolingDown(url)) { return undefined; }
    try {
      const resp = await this.transport.request({
        url,
        method: 'GET',
        headers: { 'User-Agent': DEFAULT_UA },
        timeoutMs
      });
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        return resp.bodyText;
      }
      return undefined;
    } catch {
      this.recordHostFailure(url);
      return undefined;
    }
  }

  private async requestJson(
    url: string,
    method: 'GET' | 'POST',
    extraHeaders: Record<string, string> | undefined,
    body: string | undefined,
    timeoutMs: number
  ): Promise<JsonObj | undefined> {
    if (this.isHostCoolingDown(url)) { return undefined; }
    const headers: Record<string, string> = { 'User-Agent': DEFAULT_UA };
    if (extraHeaders !== undefined) {
      const keys = Object.keys(extraHeaders);
      for (let i = 0; i < keys.length; i++) {
        headers[keys[i]] = extraHeaders[keys[i]];
      }
    }
    try {
      const resp = await this.transport.request({ url, method, headers, body, timeoutMs });
      if (resp.statusCode < 200 || resp.statusCode >= 300) { return undefined; }
      return parseJsonObject(resp.bodyText);
    } catch {
      this.recordHostFailure(url);
      return undefined;
    }
  }

  private async fetchTextWithMirrors(urls: string[], timeoutMs: number): Promise<string> {
    if (urls.length === 0) { return ''; }
    return new Promise<string>((resolve) => {
      let settled = false;
      let remaining = urls.length;
      for (let i = 0; i < urls.length; i++) {
        void this.requestText(urls[i], timeoutMs).then((txt) => {
          if (settled) { return; }
          if (txt !== undefined && txt.trim().length > 0) {
            settled = true;
            resolve(txt);
            return;
          }
          remaining -= 1;
          if (remaining <= 0) {
            settled = true;
            resolve('');
          }
        }).catch(() => {
          if (settled) { return; }
          remaining -= 1;
          if (remaining <= 0) {
            settled = true;
            resolve('');
          }
        });
      }
    });
  }

  private async awaitWithTimeout<T>(timeoutMs: number, promise: Promise<T>): Promise<T | undefined> {
    return new Promise<T | undefined>((resolve) => {
      let done = false;
      const tid = setTimeout(() => {
        if (!done) {
          done = true;
          resolve(undefined);
        }
      }, timeoutMs);
      void promise.then((val: T) => {
        if (!done) {
          done = true;
          clearTimeout(tid);
          resolve(val);
        }
      }).catch(() => {
        if (!done) {
          done = true;
          clearTimeout(tid);
          resolve(undefined);
        }
      });
    });
  }

  private buildCacheKey(
    normTitle: string,
    normArtist: string,
    normAlbum: string,
    durationSec: number,
    pref: LyricSourcePref,
    sf: string,
    trackId: string,
    autoBackfill: boolean
  ): string {
    const durBucket = durationSec > 10 ? Math.round(durationSec / 4.0) : 0;
    const albumHint = trackId.length === 0 ? LyricMatcher.normalize(normAlbum) : '';
    const raw = `${CACHE_VERSION}|${pref}|${sf}|${trackId}|${autoBackfill ? '1' : '0'}|${LyricMatcher.normalize(normTitle)}|${LyricMatcher.normalize(normArtist)}|${albumHint}|${durBucket}`;
    return `${CACHE_VERSION}-${sha256Hex(raw).substring(0, 24)}`;
  }

  private readCache(cacheKey: string): AutoLyricsResponse | undefined {
    const mem = this.memoryCache.get(cacheKey);
    if (mem !== undefined) { return mem; }
    const path = `${this.cacheDir}/${cacheKey}.json`;
    const raw = this.adapter.readText(path);
    if (raw === undefined) { return undefined; }
    try {
      const parsed = JSON.parse(raw) as AutoLyricsResponse;
      this.memoryCache.set(cacheKey, parsed);
      return parsed;
    } catch {
      return undefined;
    }
  }

  private writeCache(cacheKey: string, res: AutoLyricsResponse): void {
    if (this.memoryCache.size >= 160) { this.memoryCache.clear(); }
    this.memoryCache.set(cacheKey, this.cloneResponse(res));
    const path = `${this.cacheDir}/${cacheKey}.json`;
    this.adapter.writeAtomic(path, `${path}.bak`, JSON.stringify(res));
  }

  private cloneResponse(src: AutoLyricsResponse): AutoLyricsResponse {
    return {
      found: src.found,
      fromCache: src.fromCache,
      source: src.source,
      sourceId: src.sourceId,
      sourcePref: src.sourcePref,
      format: src.format,
      syllableSynced: src.syllableSynced,
      translationBackfilled: src.translationBackfilled,
      translationStatus: src.translationStatus,
      translationAttemptedAt: src.translationAttemptedAt,
      translationRetryAfter: src.translationRetryAfter,
      instrumental: src.instrumental,
      content: src.content,
      translationLrc: src.translationLrc,
      matchedTitle: src.matchedTitle,
      matchedArtist: src.matchedArtist,
      reason: src.reason
    };
  }
}
