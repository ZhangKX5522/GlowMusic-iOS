import {
  ArtistProfile,
  BilibiliQuality,
  CatalogCard,
  CatalogDetail,
  CatalogShelf,
  getBilibiliDashAudioId,
  SearchEntityScope,
  SearchSourceFilter,
  TrackItem,
  TrackOrigin
} from '../models/TrackModels';
import { md5Hex } from '../network/CryptoUtil';
import {
  asStringArray,
  buildUrlWithQuery,
  decodeHtmlEntities,
  defaultHttpTransport,
  getBool,
  getInt,
  getNum,
  getObj,
  getObjArray,
  getStr,
  hasNonNullField,
  HttpQueryPair,
  HttpTransport,
  JsonObj,
  parseJsonObject,
  rfc3986Encode,
  upgradeHttpsUrl
} from '../network/HttpClient';
import { AssetCredentialStore } from '../storage/AssetCredentialStore';
import {
  BilibiliAccountInfo,
  CatalogSearchBucket,
  CatalogSearchSourceUpdate,
  DirectStream,
  emptyBilibiliAccount,
  emptySearchBucket,
  QRPollResponse,
  QRStartResponse
} from './MusicTypes';

export interface BilibiliQrPollOutcome {
  poll: QRPollResponse;
  cookie?: string;
}

export interface BilibiliAccountFavoritesResult {
  likedTracks: TrackItem[];
  created: CatalogCard[];
  collected: CatalogCard[];
  defaultFolderId?: string;
}

export interface CleanedLyricQuery {
  title: string;
  artist: string;
}

const MIXIN_KEY_ENC_TAB: number[] = [
  46, 47, 18, 2, 53, 8, 23, 32, 15, 50, 10, 31, 58, 3, 45, 35,
  27, 43, 5, 49, 33, 9, 42, 19, 29, 28, 14, 39, 12, 38, 41, 13,
  37, 48, 7, 16, 24, 55, 40, 61, 26, 17, 0, 1, 60, 51, 30, 4,
  22, 25, 54, 21, 56, 59, 6, 63, 57, 62, 11, 36, 20, 34, 44, 52
];

/**
 * 纯 ArkTS 原生哔哩哔哩（Bilibili）音乐服务（1:1 移植 iOS `NativeBilibiliService` / UtopiaMusic 协议）：
 * - SPI 设备指纹（`buvid3/buvid4` + `b_nut/b_lsid`）+ WBI 64 字节混排表 MD5 签名；
 * - 6 大官方音乐榜单、三级回退视频与 UP 主搜索（Web → WBI → App v2 + 高粉认证过滤）；
 * - 多 P 分集（`pages`）与合集（`ugc_season`）展开、UP 主主页、Web 扫码登录与个人收藏夹同步；
 * - DASH 纯音频流提取（30251 Hi-Res / 30250 杜比 / 30280 192K / 30232 132K / 30216 64K + 备用 CDN + Referer）；
 * - 智能视频标题清洗 `cleanedLyricQuery` 提升跨平台逐字歌词匹配率。
 */
export class BilibiliService {
  static readonly REFERER: string = 'https://www.bilibili.com/';
  static readonly DEFAULT_UA: string =
    'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';
  private static readonly CRED_COOKIE_KEY: string = 'bilibili.cookie.v1';
  private static readonly CRED_MID_KEY: string = 'bilibili.mid.v1';

  private readonly transport: HttpTransport;
  private readonly credentials: AssetCredentialStore;

  private cachedCookie: string = '';
  private cachedMid: string = '';
  private cookieLoaded: boolean = false;

  private buvid3: string = '';
  private buvid4: string = '';
  private bNut: string = '';
  private bLsid: string = '';
  private wbiImgKey: string = '';
  private wbiSubKey: string = '';
  private wbiUpdatedAtMs: number = 0;
  private readonly cidByBvid: Map<string, number> = new Map<string, number>();

  constructor(
    credentials: AssetCredentialStore = new AssetCredentialStore(),
    transport: HttpTransport = defaultHttpTransport
  ) {
    this.credentials = credentials;
    this.transport = transport;
  }

  // MARK: - Credentials

  async loadSavedCookie(): Promise<string> {
    if (!this.cookieLoaded) {
      this.cachedCookie = (await this.credentials.getSecret(BilibiliService.CRED_COOKIE_KEY)) ?? '';
      this.cachedMid = (await this.credentials.getSecret(BilibiliService.CRED_MID_KEY)) ?? '';
      this.cookieLoaded = true;
    }
    return this.cachedCookie;
  }

  async saveCookie(raw: string): Promise<string> {
    const norm = BilibiliService.normalizeCookieString(raw);
    this.cachedCookie = norm;
    this.cookieLoaded = true;
    if (norm.length === 0) {
      this.cachedMid = '';
      await this.credentials.removeSecret(BilibiliService.CRED_COOKIE_KEY);
      await this.credentials.removeSecret(BilibiliService.CRED_MID_KEY);
    } else {
      await this.credentials.setSecret(BilibiliService.CRED_COOKIE_KEY, norm);
    }
    return norm;
  }

  async clearCookie(): Promise<void> {
    this.cachedCookie = '';
    this.cachedMid = '';
    this.cookieLoaded = true;
    await this.credentials.removeSecret(BilibiliService.CRED_COOKIE_KEY);
    await this.credentials.removeSecret(BilibiliService.CRED_MID_KEY);
  }

  static normalizeCookieString(raw: string): string {
    const trimmed = raw.trim();
    if (trimmed.length === 0) { return ''; }
    if (!trimmed.includes('=')) {
      return `SESSDATA=${trimmed}`;
    }
    return trimmed;
  }

  // MARK: - WBI Signing (Static & Pure for Unit Testing)

  static signWbiParams(
    params: Record<string, string>,
    imgKey: string,
    subKey: string,
    timestampSec?: number
  ): HttpQueryPair[] {
    const combined = imgKey + subKey;
    let mixinKey = '';
    for (let i = 0; i < MIXIN_KEY_ENC_TAB.length && mixinKey.length < 32; i++) {
      const idx = MIXIN_KEY_ENC_TAB[i];
      if (idx < combined.length) {
        mixinKey += combined.charAt(idx);
      }
    }

    const mergedKeys = Object.keys(params).slice();
    const mergedMap = new Map<string, string>();
    for (let i = 0; i < mergedKeys.length; i++) {
      mergedMap.set(mergedKeys[i], params[mergedKeys[i]]);
    }
    const wts = `${timestampSec ?? Math.floor(Date.now() / 1000)}`;
    mergedMap.set('wts', wts);

    const sortedKeys = Array.from(mergedMap.keys()).sort();
    const queryPairs: HttpQueryPair[] = [];
    const encodedParts: string[] = [];

    for (let i = 0; i < sortedKeys.length; i++) {
      const k = sortedKeys[i];
      const rawVal = mergedMap.get(k) ?? '';
      const filtered = rawVal.replace(/[!'()*]/g, '');
      queryPairs.push({ key: k, value: filtered });
      encodedParts.push(`${rfc3986Encode(k)}=${rfc3986Encode(filtered)}`);
    }

    const queryString = encodedParts.join('&');
    const wRid = md5Hex(queryString + mixinKey);
    queryPairs.push({ key: 'w_rid', value: wRid });
    return queryPairs;
  }

  static extractWbiKey(urlString: string): string {
    const parts = urlString.split('/');
    const last = parts.length > 0 ? parts[parts.length - 1] : '';
    const dot = last.indexOf('.');
    return dot > 0 ? last.substring(0, dot) : last;
  }

  /**
   * 清洗 B 站视频标题中的标签与后缀（如 `【Hi-Res】周杰伦 - 晴天 (官方MV)`），提升逐字歌词匹配率。
   */
  static cleanedLyricQuery(title: string, artist: string): CleanedLyricQuery {
    let cleaned = title;
    cleaned = cleaned.replace(/【[^】]*】/g, ' ');
    cleaned = cleaned.replace(/\[[^\]]*\]/g, ' ');
    cleaned = cleaned.replace(/「[^」]*」/g, ' ');
    cleaned = cleaned.replace(
      /[（(]\s*(?:官方|正式|完整|高清|无损|纯享|现场|MV|Official|Hi-?Res|4K|60fps|FLAC|Cover|翻唱)[^）)]*[）)]/gi,
      ' '
    );
    cleaned = cleaned.replace(/\s+/g, ' ').trim();

    const separators = [' - ', ' — ', ' | ', '／'];
    for (let i = 0; i < separators.length; i++) {
      const sep = separators[i];
      if (!cleaned.includes(sep)) { continue; }
      const parts = cleaned.split(sep).map((s: string) => s.trim()).filter((s: string) => s.length > 0);
      if (parts.length === 2) {
        const first = parts[0];
        const second = parts[1];
        if (first.length <= 10 && second.length >= 2 && !first.includes('《')) {
          return {
            title: second.replace(/[《》]/g, ''),
            artist: first
          };
        }
        return {
          title: first.replace(/[《》]/g, ''),
          artist: second
        };
      }
    }

    const stripped = cleaned.replace(/[《》]/g, '').trim();
    return {
      title: stripped.length > 0 ? stripped : title,
      artist
    };
  }

  // MARK: - Web QR Login & Account Verification

  async startQRLogin(): Promise<QRStartResponse> {
    try {
      const cookie = await this.mergedCookieHeader(false);
      const json = await this.rawGet(
        'https://passport.bilibili.com/x/passport-login/web/qrcode/generate',
        [],
        cookie,
        undefined,
        'https://passport.bilibili.com/login'
      );
      const data = getObj(json, 'data');
      const qrUrl = getStr(data, 'url');
      const qrKey = getStr(data, 'qrcode_key');
      if (getInt(json, 'code', -1) !== 0 || qrUrl.length === 0 || qrKey.length === 0) {
        return { ok: false, error: getStr(json, 'message', '生成哔哩哔哩二维码失败') };
      }
      return {
        ok: true,
        key: qrKey,
        mode: 'bilibili',
        qrUrl,
        message: '请使用哔哩哔哩 App 扫码登录'
      };
    } catch (err) {
      return { ok: false, error: err instanceof Error ? err.message : String(err) };
    }
  }

  async pollQRLogin(key: string): Promise<BilibiliQrPollOutcome> {
    const cookie = await this.mergedCookieHeader(false);
    const url = buildUrlWithQuery(
      'https://passport.bilibili.com/x/passport-login/web/qrcode/poll',
      [{ key: 'qrcode_key', value: key }]
    );
    const headers: Record<string, string> = {
      'User-Agent': BilibiliService.DEFAULT_UA,
      'Referer': 'https://passport.bilibili.com/login'
    };
    if (cookie.length > 0) { headers['Cookie'] = cookie; }

    const resp = await this.transport.request({ url, method: 'GET', headers, timeoutMs: 10000 });
    const json = parseJsonObject(resp.bodyText);
    const body = getObj(json, 'data');
    if (body === undefined) {
      return { poll: { ok: false, code: -1, message: '解析扫码状态失败', loggedIn: false } };
    }

    const code = getInt(body, 'code', -1);
    if (code === 0) {
      const targetKeys = new Set<string>(['SESSDATA', 'DedeUserID', 'DedeUserID__ckMd5', 'bili_jct']);
      const cookiePairs = new Map<string, string>();
      const redirectUrl = getStr(body, 'url');
      const qIdx = redirectUrl.indexOf('?');
      if (qIdx >= 0) {
        const qPairs = redirectUrl.substring(qIdx + 1).split('&');
        for (let i = 0; i < qPairs.length; i++) {
          const eq = qPairs[i].indexOf('=');
          if (eq > 0) {
            const k = decodeURIComponent(qPairs[i].substring(0, eq));
            const v = decodeURIComponent(qPairs[i].substring(eq + 1));
            if (targetKeys.has(k) && v.length > 0) {
              cookiePairs.set(k, v);
            }
          }
        }
      }
      for (let i = 0; i < resp.setCookieLines.length; i++) {
        const firstPart = resp.setCookieLines[i].split(';')[0].trim();
        const eq = firstPart.indexOf('=');
        if (eq > 0) {
          const k = firstPart.substring(0, eq).trim();
          const v = firstPart.substring(eq + 1).trim();
          if (targetKeys.has(k) && v.length > 0) {
            cookiePairs.set(k, v);
          }
        }
      }
      if (cookiePairs.size > 0) {
        const joined: string[] = [];
        cookiePairs.forEach((v: string, k: string) => {
          joined.push(`${k}=${v}`);
        });
        return {
          poll: { ok: true, code: 0, message: '登录成功', loggedIn: true },
          cookie: joined.join('; ')
        };
      }
      return { poll: { ok: false, code: -1, message: '登录凭证提取失败', loggedIn: false } };
    }
    if (code === 86038) {
      return { poll: { ok: true, code: 800, message: '二维码已过期，请重新生成', loggedIn: false } };
    }
    if (code === 86090) {
      return { poll: { ok: true, code: 86090, message: '已扫码，请在哔哩哔哩 App 内确认', loggedIn: false } };
    }
    return { poll: { ok: true, code: 86101, message: '等待扫码…', loggedIn: false } };
  }

  async verifyAccount(): Promise<BilibiliAccountInfo> {
    const userCookie = await this.loadSavedCookie();
    if (userCookie.length === 0) {
      return emptyBilibiliAccount();
    }
    try {
      const cookie = await this.mergedCookieHeader(true);
      const json = await this.rawGet('https://api.bilibili.com/x/web-interface/nav', [], cookie);
      const data = getObj(json, 'data');
      if (getInt(json, 'code', -1) !== 0 || !getBool(data, 'isLogin', false)) {
        return {
          loggedIn: false,
          mid: '',
          nickname: '',
          avatarUrl: '',
          isVip: false,
          vipLabel: '',
          message: '登录凭证已过期'
        };
      }
      const midStr = getStr(data, 'mid');
      const uname = getStr(data, 'uname', 'B站用户');
      const face = upgradeHttpsUrl(getStr(data, 'face'));
      const vipStatus = getInt(data, 'vipStatus', 0);
      const vipText = getStr(getObj(getObj(data, 'vip'), 'label'), 'text', vipStatus > 0 ? '大会员' : '普通账号');
      if (midStr.length > 0) {
        this.cachedMid = midStr;
        await this.credentials.setSecret(BilibiliService.CRED_MID_KEY, midStr);
      }
      return {
        loggedIn: true,
        mid: midStr,
        nickname: uname,
        avatarUrl: face,
        isVip: vipStatus > 0,
        vipLabel: vipText.length > 0 ? vipText : (vipStatus > 0 ? '大会员' : '普通账号'),
        message: vipStatus > 0 ? `${uname} · ${vipText}` : uname
      };
    } catch {
      return {
        loggedIn: false,
        mid: '',
        nickname: '',
        avatarUrl: '',
        isVip: false,
        vipLabel: '',
        message: '网络验证失败'
      };
    }
  }

  // MARK: - Official Charts & Home Discovery

  fetchOfficialCharts(): CatalogCard[] {
    return [
      { id: 'music-comprehensive', kind: 'bili-chart', backend: 'bilibili', title: 'B 站音乐综合榜', subtitle: '哔哩哔哩官方 · 热度综合', badge: '哔哩哔哩', artworkUrl: '' },
      { id: 'new-music', kind: 'bili-chart', backend: 'bilibili', title: 'B 站新歌热推', subtitle: '哔哩哔哩官方 · 新曲速递', badge: '哔哩哔哩', artworkUrl: '' },
      { id: 'music-rank', kind: 'bili-chart', backend: 'bilibili', title: '音乐区全站热榜', subtitle: '哔哩哔哩 · 音乐分区 TOP', badge: '哔哩哔哩', artworkUrl: '' },
      { id: 'music-region', kind: 'bili-chart', backend: 'bilibili', title: '音乐区近期热门', subtitle: '哔哩哔哩 · 三日精选', badge: '哔哩哔哩', artworkUrl: '' },
      { id: 'popular', kind: 'bili-chart', backend: 'bilibili', title: '全站热门影音', subtitle: '哔哩哔哩 · 实时热播', badge: '哔哩哔哩', artworkUrl: '' },
      { id: 'kichiku-rank', kind: 'bili-chart', backend: 'bilibili', title: '鬼畜区热门榜', subtitle: '哔哩哔哩 · 创意混音', badge: '哔哩哔哩', artworkUrl: '' }
    ];
  }

  async fetchHome(): Promise<CatalogShelf[]> {
    const res = await Promise.all([
      this.fetchMusicComprehensiveRank(16),
      this.fetchMusicZoneRanking(3, 16),
      this.fetchNewMusicList(16)
    ]);
    const comp = res[0];
    const zone = res[1];
    const fresh = res[2];

    const charts = this.fetchOfficialCharts();
    if (comp.length > 0 && comp[0].artworkUrl.length > 0) { charts[0].artworkUrl = comp[0].artworkUrl; }
    if (fresh.length > 0 && fresh[0].artworkUrl.length > 0) { charts[1].artworkUrl = fresh[0].artworkUrl; }
    if (zone.length > 0 && zone[0].artworkUrl.length > 0) { charts[2].artworkUrl = zone[0].artworkUrl; }

    const shelves: CatalogShelf[] = [
      { id: 'bili-toplists', title: '哔哩哔哩官方榜', cards: charts, tracks: [] }
    ];
    if (comp.length > 0) {
      shelves.push({ id: 'bili-comp-tracks', title: 'B 站音乐综合热歌', subtitle: '纯音频直出', cards: [], tracks: comp });
    }
    if (fresh.length > 0) {
      shelves.push({ id: 'bili-new-tracks', title: 'B 站新歌热推', cards: [], tracks: fresh });
    }
    if (zone.length > 0) {
      shelves.push({ id: 'bili-zone-tracks', title: '音乐区热门投稿', cards: [], tracks: zone });
    }
    return shelves;
  }

  async fetchMusicComprehensiveRank(limit: number = 40): Promise<TrackItem[]> {
    const cookie = await this.mergedCookieHeader();
    const json = await this.rawGetOptional(
      'https://api.bilibili.com/x/centralization/interface/music/comprehensive/web/rank',
      [{ key: 'ps', value: `${Math.min(50, limit)}` }, { key: 'pn', value: '1' }],
      cookie
    );
    if (getInt(json, 'code', -1) !== 0) { return []; }
    const list = getObjArray(getObj(json, 'data'), 'list');
    const out: TrackItem[] = [];
    for (let i = 0; i < list.length; i++) {
      const parsed = this.parseCentralMusicItem(list[i]);
      if (parsed !== undefined) { out.push(parsed); }
    }
    return out;
  }

  async fetchNewMusicList(limit: number = 40): Promise<TrackItem[]> {
    const cookie = await this.mergedCookieHeader();
    const json = await this.rawGetOptional(
      'https://api.bilibili.com/x/centralization/interface/new/music',
      [{ key: 'ps', value: `${Math.min(50, limit)}` }, { key: 'pn', value: '1' }],
      cookie
    );
    if (getInt(json, 'code', -1) !== 0) { return []; }
    const list = getObjArray(getObj(json, 'data'), 'list');
    const out: TrackItem[] = [];
    for (let i = 0; i < list.length; i++) {
      const parsed = this.parseCentralMusicItem(list[i]);
      if (parsed !== undefined) { out.push(parsed); }
    }
    return out;
  }

  async fetchMusicZoneRanking(rid: number = 3, limit: number = 50): Promise<TrackItem[]> {
    const cookie = await this.mergedCookieHeader();
    const json = await this.rawGetOptional(
      'https://api.bilibili.com/x/web-interface/ranking/v2',
      [{ key: 'rid', value: `${rid}` }, { key: 'type', value: 'all' }],
      cookie
    );
    if (getInt(json, 'code', -1) !== 0) { return []; }
    const list = getObjArray(getObj(json, 'data'), 'list').slice(0, limit);
    const out: TrackItem[] = [];
    for (let i = 0; i < list.length; i++) {
      const parsed = this.parseArchiveVideoItem(list[i]);
      if (parsed !== undefined) { out.push(parsed); }
    }
    return out;
  }

  async fetchRegionHotVideos(rid: number = 3, limit: number = 30): Promise<TrackItem[]> {
    const cookie = await this.mergedCookieHeader();
    const json = await this.rawGetOptional(
      'https://api.bilibili.com/x/web-interface/ranking/region',
      [{ key: 'rid', value: `${rid}` }, { key: 'day', value: '3' }],
      cookie
    );
    if (getInt(json, 'code', -1) !== 0) { return []; }
    const list = getObjArray(json, 'data').slice(0, limit);
    const out: TrackItem[] = [];
    for (let i = 0; i < list.length; i++) {
      const parsed = this.parseArchiveVideoItem(list[i]);
      if (parsed !== undefined) { out.push(parsed); }
    }
    return out;
  }

  async fetchPopularVideos(limit: number = 30): Promise<TrackItem[]> {
    const cookie = await this.mergedCookieHeader();
    const json = await this.rawGetOptional(
      'https://api.bilibili.com/x/web-interface/popular',
      [{ key: 'ps', value: `${Math.min(50, limit)}` }, { key: 'pn', value: '1' }],
      cookie
    );
    if (getInt(json, 'code', -1) !== 0) { return []; }
    const list = getObjArray(getObj(json, 'data'), 'list');
    const out: TrackItem[] = [];
    for (let i = 0; i < list.length; i++) {
      const parsed = this.parseArchiveVideoItem(list[i]);
      if (parsed !== undefined) { out.push(parsed); }
    }
    return out;
  }

  // MARK: - Search (Web -> WBI -> App v2 Fallback + High-Fan UP Filter)

  async searchCatalog(query: string, scope: SearchEntityScope = SearchEntityScope.ALL): Promise<CatalogSearchBucket> {
    const trimmed = query.trim();
    if (trimmed.length === 0) { return emptySearchBucket(); }
    const includeArtists = scope === SearchEntityScope.ALL || scope === SearchEntityScope.SONGS_AND_ARTISTS;
    const res = await Promise.all([
      this.searchVideos(trimmed, 1),
      includeArtists ? this.searchUpUsers(trimmed) : Promise.resolve([] as CatalogCard[])
    ]);
    return {
      songs: res[0],
      playlists: [],
      albums: [],
      artists: res[1]
    };
  }

  async searchCatalogWithStatus(
    query: string,
    scope: SearchEntityScope = SearchEntityScope.ALL
  ): Promise<CatalogSearchSourceUpdate> {
    const bucket = await this.searchCatalog(query, scope);
    const ok = bucket.songs.length > 0 || bucket.artists.length > 0;
    return {
      platform: SearchSourceFilter.BILIBILI,
      bucket,
      succeeded: ok,
      errorMessage: ok ? undefined : '哔哩哔哩暂未返回搜索结果'
    };
  }

  private async searchVideos(keyword: string, page: number = 1): Promise<TrackItem[]> {
    const cookie = await this.mergedCookieHeader();
    const encodedKw = encodeURIComponent(keyword);
    const origin = 'https://search.bilibili.com';
    const referer = `https://search.bilibili.com/video?keyword=${encodedKw}`;
    const pairs: HttpQueryPair[] = [
      { key: 'search_type', value: 'video' },
      { key: 'keyword', value: keyword },
      { key: 'page', value: `${page}` },
      { key: 'platform', value: 'pc' },
      { key: 'web_location', value: '1430654' }
    ];

    // 1) Web 搜索接口
    const webJson = await this.rawGetOptional(
      'https://api.bilibili.com/x/web-interface/search/type',
      pairs,
      cookie,
      origin,
      referer
    );
    const webData = getObj(webJson, 'data');
    if (getInt(webJson, 'code', -1) === 0 && !hasNonNullField(webData, 'v_voucher')) {
      const parsed = this.parseSearchVideoList(getObjArray(webData, 'result'));
      if (parsed.length > 0) { return parsed; }
    }

    // 2) WBI 搜索接口（刷新 buvid 后重试）
    await this.ensureBuvidCookies(true);
    const wbiJson = await this.wbiGetOptional(
      'https://api.bilibili.com/x/web-interface/wbi/search/type',
      {
        'search_type': 'video',
        'keyword': keyword,
        'page': `${page}`,
        'platform': 'pc',
        'web_location': '1430654'
      },
      origin,
      referer
    );
    const wbiData = getObj(wbiJson, 'data');
    if (getInt(wbiJson, 'code', -1) === 0 && !hasNonNullField(wbiData, 'v_voucher')) {
      const parsed = this.parseSearchVideoList(getObjArray(wbiData, 'result'));
      if (parsed.length > 0) { return parsed; }
    }

    // 3) 移动端 App v2 搜索接口兜底
    const appJson = await this.rawGetOptional(
      'https://app.bilibili.com/x/v2/search',
      [
        { key: 'keyword', value: keyword },
        { key: 'pn', value: `${page}` },
        { key: 'ps', value: '20' },
        { key: 'build', value: '74400100' },
        { key: 'mobi_app', value: 'iphone' },
        { key: 'platform', value: 'ios' }
      ],
      cookie
    );
    if (getInt(appJson, 'code', -1) === 0) {
      const items = getObjArray(getObj(appJson, 'data'), 'item');
      const out: TrackItem[] = [];
      for (let i = 0; i < items.length; i++) {
        const parsed = this.parseAppSearchItem(items[i]);
        if (parsed !== undefined) { out.push(parsed); }
      }
      return out;
    }
    return [];
  }

  private async searchUpUsers(keyword: string): Promise<CatalogCard[]> {
    const cookie = await this.mergedCookieHeader();
    const encodedKw = encodeURIComponent(keyword);
    const json = await this.rawGetOptional(
      'https://api.bilibili.com/x/web-interface/search/type',
      [
        { key: 'search_type', value: 'bili_user' },
        { key: 'keyword', value: keyword },
        { key: 'order', value: 'fans' },
        { key: 'page', value: '1' },
        { key: 'platform', value: 'pc' }
      ],
      cookie,
      'https://search.bilibili.com',
      `https://search.bilibili.com/upuser?keyword=${encodedKw}`
    );
    if (getInt(json, 'code', -1) !== 0) { return []; }
    const result = getObjArray(getObj(json, 'data'), 'result').slice(0, 10);
    const out: CatalogCard[] = [];
    for (let i = 0; i < result.length; i++) {
      const item = result[i];
      const mid = getStr(item, 'mid');
      const uname = decodeHtmlEntities(getStr(item, 'uname'));
      if (mid.length === 0 || uname.length === 0) { continue; }
      const fans = getInt(item, 'fans', 0);
      const videos = getInt(item, 'videos', 0);
      const verifyType = getInt(getObj(item, 'official_verify'), 'type', -1);
      const isVerified = verifyType === 0 || verifyType === 1;
      if (!(isVerified || fans >= 500 || (videos >= 3 && fans >= 100))) {
        continue;
      }
      const sub = fans >= 10000 ? `${(fans / 10000).toFixed(1)} 万粉丝` : `${fans} 粉丝`;
      out.push({
        id: mid,
        kind: 'bili-artist',
        backend: 'bilibili',
        title: uname,
        subtitle: sub,
        badge: 'B站 UP主',
        artworkUrl: upgradeHttpsUrl(getStr(item, 'upic'))
      });
    }
    return out;
  }

  // MARK: - Detail Pages (Charts / Multi-P / Seasons / Favorites / UP Profile)

  async fetchCatalogDetail(kind: string, id: string, title: string = ''): Promise<CatalogDetail> {
    if (kind === 'bili-chart') {
      let tracks: TrackItem[] = [];
      let subtitle = '哔哩哔哩音乐榜单';
      switch (id) {
        case 'music-comprehensive':
          tracks = await this.fetchMusicComprehensiveRank(50);
          subtitle = '哔哩哔哩官方 · 音乐综合热度榜';
          break;
        case 'new-music':
          tracks = await this.fetchNewMusicList(50);
          subtitle = '哔哩哔哩官方 · 最新发行与热推';
          break;
        case 'music-rank':
          tracks = await this.fetchMusicZoneRanking(3, 60);
          subtitle = '哔哩哔哩 · 音乐分区全站热榜';
          break;
        case 'music-region':
          tracks = await this.fetchRegionHotVideos(3, 40);
          subtitle = '哔哩哔哩 · 音乐区三日热门';
          break;
        case 'popular':
          tracks = await this.fetchPopularVideos(40);
          subtitle = '哔哩哔哩 · 全站实时热门';
          break;
        case 'kichiku-rank':
          tracks = await this.fetchMusicZoneRanking(119, 40);
          subtitle = '哔哩哔哩 · 鬼畜创意榜';
          break;
        default:
          tracks = await this.fetchMusicComprehensiveRank(50);
          break;
      }
      return {
        id,
        kind,
        backend: 'bilibili',
        title: title.length > 0 ? title : '哔哩哔哩榜单',
        subtitle,
        description: '',
        artworkUrl: tracks.length > 0 ? tracks[0].artworkUrl : '',
        tracks
      };
    }
    if (kind === 'bili-fav') {
      return this.fetchFavoriteFolderDetail(id, title);
    }
    if (kind === 'bili-season') {
      return this.fetchSeasonCollectionDetail(id, title);
    }
    if (kind === 'bili-multipart') {
      return this.fetchVideoPartsOrSeasonDetail(id, title);
    }
    const fallbackTracks = await this.fetchMusicComprehensiveRank(30);
    return {
      id,
      kind,
      backend: 'bilibili',
      title: title.length > 0 ? title : '哔哩哔哩精选',
      subtitle: '哔哩哔哩',
      description: '',
      artworkUrl: fallbackTracks.length > 0 ? fallbackTracks[0].artworkUrl : '',
      tracks: fallbackTracks
    };
  }

  async fetchVideoDetailJson(bvid: string): Promise<JsonObj | undefined> {
    const cookie = await this.mergedCookieHeader();
    const json1 = await this.rawGetOptional('https://api.bilibili.com/x/web-interface/view', [{ key: 'bvid', value: bvid }], cookie);
    if (getInt(json1, 'code', -1) === 0) {
      const data = getObj(json1, 'data');
      const cid = getInt(data, 'cid', 0);
      if (cid > 0) { this.cidByBvid.set(bvid, cid); }
      return data;
    }
    const json2 = await this.wbiGetOptional('https://api.bilibili.com/x/web-interface/wbi/view', { 'bvid': bvid });
    if (getInt(json2, 'code', -1) === 0) {
      const data = getObj(json2, 'data');
      const cid = getInt(data, 'cid', 0);
      if (cid > 0) { this.cidByBvid.set(bvid, cid); }
      return data;
    }
    return undefined;
  }

  async fetchVideoPartsOrSeasonDetail(bvid: string, titleHint: string = ''): Promise<CatalogDetail> {
    const data = await this.fetchVideoDetailJson(bvid);
    if (data === undefined) {
      throw new Error('加载 B 站视频详情失败');
    }
    const mainTitle = decodeHtmlEntities(getStr(data, 'title', titleHint));
    const cover = upgradeHttpsUrl(getStr(data, 'pic'));
    const owner = getObj(data, 'owner');
    const upName = decodeHtmlEntities(getStr(owner, 'name', 'UP主'));
    const upMid = getStr(owner, 'mid');
    const desc = getStr(data, 'desc').trim();

    // 1) 多 P 分集
    const pages = getObjArray(data, 'pages');
    if (pages.length > 1) {
      const tracks: TrackItem[] = [];
      for (let i = 0; i < pages.length; i++) {
        const p = pages[i];
        const cid = getInt(p, 'cid', 0);
        if (cid <= 0) { continue; }
        const pageNum = getInt(p, 'page', i + 1);
        const part = decodeHtmlEntities(getStr(p, 'part', `P${pageNum}`));
        tracks.push(new TrackItem({
          id: `bili:${bvid}:${cid}`,
          rawId: bvid,
          backend: 'bilibili',
          title: `P${pageNum} ${part}`,
          artist: upName,
          album: mainTitle,
          durationSec: getInt(p, 'duration', 0),
          artworkUrl: cover,
          key: `bilibili:${bvid}:${cid}`,
          artistId: upMid.length > 0 ? upMid : undefined,
          albumId: bvid,
          trackNumber: pageNum,
          origin: new TrackOrigin('bilibili', 'bvid_cid', `${bvid}:${cid}`).toJSON(),
          bilibiliCid: cid
        }));
      }
      return {
        id: bvid,
        kind: 'bili-multipart',
        backend: 'bilibili',
        title: mainTitle,
        subtitle: `${upName} · 共 ${tracks.length} P 分集`,
        description: desc,
        artworkUrl: cover,
        tracks
      };
    }

    // 2) ugc_season 合集
    const season = getObj(data, 'ugc_season');
    const sections = getObjArray(season, 'sections');
    if (sections.length > 0) {
      const seasonTitle = decodeHtmlEntities(getStr(season, 'title', mainTitle));
      const tracks: TrackItem[] = [];
      for (let s = 0; s < sections.length; s++) {
        const eps = getObjArray(sections[s], 'episodes');
        for (let e = 0; e < eps.length; e++) {
          const ep = eps[e];
          const epBvid = getStr(ep, 'bvid');
          const epCid = getInt(ep, 'cid', 0);
          const epTitle = decodeHtmlEntities(getStr(ep, 'title'));
          if (epBvid.length === 0 || epTitle.length === 0) { continue; }
          const arc = getObj(ep, 'arc');
          const epPic = upgradeHttpsUrl(getStr(arc, 'pic', cover));
          const dur = getInt(arc, 'duration', getInt(getObj(ep, 'page'), 'duration', 0));
          tracks.push(new TrackItem({
            id: epCid > 0 ? `bili:${epBvid}:${epCid}` : `bili:${epBvid}`,
            rawId: epBvid,
            backend: 'bilibili',
            title: epTitle,
            artist: upName,
            album: seasonTitle,
            durationSec: dur,
            artworkUrl: epPic,
            key: epCid > 0 ? `bilibili:${epBvid}:${epCid}` : `bilibili:${epBvid}`,
            artistId: upMid.length > 0 ? upMid : undefined,
            albumId: epBvid,
            origin: new TrackOrigin('bilibili', 'bvid', epBvid).toJSON(),
            bilibiliCid: epCid > 0 ? epCid : undefined
          }));
        }
      }
      if (tracks.length > 0) {
        return {
          id: bvid,
          kind: 'bili-multipart',
          backend: 'bilibili',
          title: seasonTitle,
          subtitle: `${upName} · 合集共 ${tracks.length} 首`,
          description: desc,
          artworkUrl: upgradeHttpsUrl(getStr(season, 'cover', cover)),
          tracks
        };
      }
    }

    // 3) 单集 + 相关推荐
    const tracks: TrackItem[] = [];
    const mainTrack = this.parseArchiveVideoItem(data);
    if (mainTrack !== undefined) { tracks.push(mainTrack); }
    const related = await this.fetchRelatedVideos(bvid);
    for (let i = 0; i < related.length && i < 15; i++) {
      tracks.push(related[i]);
    }
    return {
      id: bvid,
      kind: 'bili-multipart',
      backend: 'bilibili',
      title: mainTitle,
      subtitle: upName,
      description: desc,
      artworkUrl: cover,
      tracks
    };
  }

  async fetchRelatedVideos(bvid: string): Promise<TrackItem[]> {
    const cookie = await this.mergedCookieHeader();
    const json = await this.rawGetOptional(
      'https://api.bilibili.com/x/web-interface/archive/related',
      [{ key: 'bvid', value: bvid }],
      cookie
    );
    if (getInt(json, 'code', -1) !== 0) { return []; }
    const list = getObjArray(json, 'data');
    const out: TrackItem[] = [];
    for (let i = 0; i < list.length; i++) {
      const parsed = this.parseArchiveVideoItem(list[i]);
      if (parsed !== undefined) { out.push(parsed); }
    }
    return out;
  }

  async fetchArtistProfile(mid: string, nameHint: string): Promise<ArtistProfile> {
    const cleanMid = mid.trim();
    let artistName = nameHint;
    let avatar = '';
    let bio = '';

    const cookie = await this.mergedCookieHeader();
    if (/^\d+$/.test(cleanMid)) {
      const cardJson = await this.rawGetOptional(
        'https://api.bilibili.com/x/web-interface/card',
        [{ key: 'mid', value: cleanMid }, { key: 'photo', value: 'false' }],
        cookie
      );
      if (getInt(cardJson, 'code', -1) === 0) {
        const card = getObj(getObj(cardJson, 'data'), 'card');
        const n = decodeHtmlEntities(getStr(card, 'name'));
        if (n.length > 0) { artistName = n; }
        avatar = upgradeHttpsUrl(getStr(card, 'face'));
        bio = getStr(card, 'sign');
      }
    }

    let topTracks: TrackItem[] = [];
    if (/^\d+$/.test(cleanMid)) {
      const arcJson = await this.wbiGetOptional(
        'https://api.bilibili.com/x/space/wbi/arc/search',
        { 'mid': cleanMid, 'ps': '30', 'pn': '1', 'order': 'click' }
      );
      if (getInt(arcJson, 'code', -1) === 0) {
        const vlist = getObjArray(getObj(getObj(arcJson, 'data'), 'list'), 'vlist');
        for (let i = 0; i < vlist.length; i++) {
          const parsed = this.parseSpaceVideoItem(vlist[i], artistName, cleanMid);
          if (parsed !== undefined) { topTracks.push(parsed); }
        }
      }
    }
    if (topTracks.length === 0 && artistName.length > 0) {
      topTracks = await this.searchVideos(artistName, 1);
    }
    if (avatar.length === 0 && topTracks.length > 0) {
      avatar = topTracks[0].artworkUrl;
    }

    return {
      id: cleanMid.length > 0 ? cleanMid : artistName,
      backend: 'bilibili',
      name: artistName.length > 0 ? artistName : 'B站 UP主',
      avatarUrl: avatar,
      bio,
      topTracks,
      albums: []
    };
  }

  async fetchAccountFavoritesSnapshot(rawMid: string = ''): Promise<BilibiliAccountFavoritesResult> {
    await this.loadSavedCookie();
    const mid = rawMid.length > 0 ? rawMid : this.cachedMid;
    if (mid.length === 0) {
      return { likedTracks: [], created: [], collected: [] };
    }
    const cookie = await this.mergedCookieHeader(true);
    const res = await Promise.all([
      this.rawGetOptional(
        'https://api.bilibili.com/x/v3/fav/folder/created/list-all',
        [{ key: 'up_mid', value: mid }, { key: 'platform', value: 'web' }],
        cookie
      ),
      this.rawGetOptional(
        'https://api.bilibili.com/x/v3/fav/folder/collected/list',
        [{ key: 'up_mid', value: mid }, { key: 'pn', value: '1' }, { key: 'ps', value: '40' }, { key: 'platform', value: 'web' }],
        cookie
      )
    ]);

    const cJson = res[0];
    const colJson = res[1];
    const created: CatalogCard[] = [];
    let defaultFolderId: string | undefined = undefined;

    if (getInt(cJson, 'code', -1) === 0) {
      const list = getObjArray(getObj(cJson, 'data'), 'list');
      for (let i = 0; i < list.length; i++) {
        const f = list[i];
        const fid = getStr(f, 'id');
        if (fid.length === 0) { continue; }
        if (i === 0) { defaultFolderId = fid; }
        created.push({
          id: fid,
          kind: 'bili-fav',
          backend: 'bilibili',
          title: decodeHtmlEntities(getStr(f, 'title', '收藏夹')),
          subtitle: `${getInt(f, 'media_count', 0)} 个视频`,
          badge: 'B站收藏夹',
          artworkUrl: upgradeHttpsUrl(getStr(f, 'cover'))
        });
      }
    }

    const collected: CatalogCard[] = [];
    if (getInt(colJson, 'code', -1) === 0) {
      const list = getObjArray(getObj(colJson, 'data'), 'list');
      for (let i = 0; i < list.length; i++) {
        const f = list[i];
        const fid = getStr(f, 'id');
        if (fid.length === 0) { continue; }
        const typeVal = getInt(f, 'type', 21);
        collected.push({
          id: fid,
          kind: typeVal === 21 ? 'bili-season' : 'bili-fav',
          backend: 'bilibili',
          title: decodeHtmlEntities(getStr(f, 'title', '合集')),
          subtitle: `${getInt(f, 'media_count', 0)} 个视频`,
          badge: typeVal === 21 ? 'B站合集' : '收藏夹',
          artworkUrl: upgradeHttpsUrl(getStr(f, 'cover'))
        });
      }
    }

    let likedTracks: TrackItem[] = [];
    if (defaultFolderId !== undefined) {
      try {
        const detail = await this.fetchFavoriteFolderDetail(
          defaultFolderId,
          created.length > 0 ? created[0].title : '默认收藏夹'
        );
        likedTracks = detail.tracks;
        if (created.length > 0 && created[0].artworkUrl.length === 0 && likedTracks.length > 0) {
          created[0].artworkUrl = likedTracks[0].artworkUrl;
        }
      } catch {
        // leave empty
      }
    }
    return { likedTracks, created, collected, defaultFolderId };
  }

  async fetchFavoriteFolderDetail(mediaId: string, titleHint: string = ''): Promise<CatalogDetail> {
    const cookie = await this.mergedCookieHeader(true);
    let folderTitle = titleHint.length > 0 ? titleHint : '哔哩哔哩收藏夹';
    let folderCover = '';
    const tracks: TrackItem[] = [];

    for (let page = 1; page <= 3; page++) {
      const json = await this.rawGet(
        'https://api.bilibili.com/x/v3/fav/resource/list',
        [
          { key: 'media_id', value: mediaId },
          { key: 'pn', value: `${page}` },
          { key: 'ps', value: '40' },
          { key: 'platform', value: 'web' }
        ],
        cookie
      );
      if (getInt(json, 'code', -1) !== 0) { break; }
      const data = getObj(json, 'data');
      if (page === 1) {
        const info = getObj(data, 'info');
        const t = decodeHtmlEntities(getStr(info, 'title'));
        if (t.length > 0) { folderTitle = t; }
        folderCover = upgradeHttpsUrl(getStr(info, 'cover'));
      }
      const medias = getObjArray(data, 'medias');
      for (let i = 0; i < medias.length; i++) {
        const item = this.parseFavoriteMediaItem(medias[i]);
        if (item !== undefined) { tracks.push(item); }
      }
      if (!getBool(data, 'has_more', false) || medias.length === 0) { break; }
    }
    if (folderCover.length === 0 && tracks.length > 0) {
      folderCover = tracks[0].artworkUrl;
    }
    return {
      id: mediaId,
      kind: 'bili-fav',
      backend: 'bilibili',
      title: folderTitle,
      subtitle: `哔哩哔哩收藏夹 · ${tracks.length} 首`,
      description: '',
      artworkUrl: folderCover,
      tracks
    };
  }

  async fetchSeasonCollectionDetail(seasonId: string, titleHint: string = ''): Promise<CatalogDetail> {
    const cookie = await this.mergedCookieHeader(true);
    const json = await this.rawGet(
      'https://api.bilibili.com/x/space/fav/season/list',
      [{ key: 'season_id', value: seasonId }, { key: 'pn', value: '1' }, { key: 'ps', value: '60' }],
      cookie
    );
    if (getInt(json, 'code', -1) !== 0) {
      throw new Error('加载 B 站合集失败');
    }
    const data = getObj(json, 'data');
    const info = getObj(data, 'info');
    const title = decodeHtmlEntities(getStr(info, 'title', titleHint));
    const cover = upgradeHttpsUrl(getStr(info, 'cover'));
    const medias = getObjArray(data, 'medias');
    const tracks: TrackItem[] = [];
    for (let i = 0; i < medias.length; i++) {
      const item = this.parseFavoriteMediaItem(medias[i]);
      if (item !== undefined) { tracks.push(item); }
    }
    return {
      id: seasonId,
      kind: 'bili-season',
      backend: 'bilibili',
      title: title.length > 0 ? title : '哔哩哔哩合集',
      subtitle: `哔哩哔哩合集 · ${tracks.length} 首`,
      description: '',
      artworkUrl: cover.length > 0 ? cover : (tracks.length > 0 ? tracks[0].artworkUrl : ''),
      tracks
    };
  }

  // MARK: - DASH Pure Audio Stream Resolution

  async resolveStream(
    rawBvid: string,
    explicitCid?: number,
    quality: BilibiliQuality = BilibiliQuality.HIGH_192K
  ): Promise<DirectStream | undefined> {
    const cleaned = rawBvid.replace(/^(?:bili:|bilibili:)/i, '').split(':')[0].trim();
    if (cleaned.length === 0) { return undefined; }

    let cid = explicitCid ?? this.cidByBvid.get(cleaned) ?? 0;
    if (cid <= 0) {
      const detail = await this.fetchVideoDetailJson(cleaned);
      cid = getInt(detail, 'cid', 0);
    }
    if (cid <= 0) { return undefined; }

    const params: Record<string, string> = {
      'bvid': cleaned,
      'cid': `${cid}`,
      'qn': '16',
      'fnval': '4048',
      'fnver': '0',
      'fourk': '0'
    };

    let payload: JsonObj | undefined = undefined;
    const wbiJson = await this.wbiGetOptional('https://api.bilibili.com/x/player/wbi/playurl', params);
    if (getInt(wbiJson, 'code', -1) === 0) {
      payload = getObj(wbiJson, 'data');
    }
    if (payload === undefined) {
      const cookie = await this.mergedCookieHeader();
      const rawJson = await this.rawGetOptional(
        'https://api.bilibili.com/x/player/playurl',
        Object.keys(params).map((k: string): HttpQueryPair => ({ key: k, value: params[k] })),
        cookie
      );
      if (getInt(rawJson, 'code', -1) === 0) {
        payload = getObj(rawJson, 'data');
      }
    }

    const dash = getObj(payload, 'dash');
    if (dash === undefined) { return undefined; }

    const candidates: JsonObj[] = [];
    const baseAudios = getObjArray(dash, 'audio');
    for (let i = 0; i < baseAudios.length; i++) { candidates.push(baseAudios[i]); }
    const dolbyAudios = getObjArray(getObj(dash, 'dolby'), 'audio');
    for (let i = 0; i < dolbyAudios.length; i++) { candidates.push(dolbyAudios[i]); }
    const flacObj = getObj(dash, 'flac');
    if (flacObj !== undefined) {
      const singleFlac = getObj(flacObj, 'audio');
      if (singleFlac !== undefined) {
        candidates.push(singleFlac);
      } else {
        const flacArr = getObjArray(flacObj, 'audio');
        for (let i = 0; i < flacArr.length; i++) { candidates.push(flacArr[i]); }
      }
    }
    if (candidates.length === 0) { return undefined; }

    const preferredScore = BilibiliService.qualityScore(getBilibiliDashAudioId(quality));
    const eligible = candidates.filter((item: JsonObj) => {
      return BilibiliService.qualityScore(getInt(item, 'id', 30216)) <= preferredScore;
    });
    let chosen: JsonObj;
    if (eligible.length > 0) {
      eligible.sort((a: JsonObj, b: JsonObj) => {
        return BilibiliService.qualityScore(getInt(b, 'id', 0)) - BilibiliService.qualityScore(getInt(a, 'id', 0));
      });
      chosen = eligible[0];
    } else {
      candidates.sort((a: JsonObj, b: JsonObj) => {
        return BilibiliService.qualityScore(getInt(a, 'id', 0)) - BilibiliService.qualityScore(getInt(b, 'id', 0));
      });
      chosen = candidates[0];
    }

    const primaryUrl = upgradeHttpsUrl(getStr(chosen, 'baseUrl', getStr(chosen, 'base_url')));
    if (!primaryUrl.startsWith('http')) { return undefined; }

    const backups: string[] = [];
    const seen = new Set<string>([primaryUrl]);
    const rawBackups = [...asStringArray(chosen['backupUrl']), ...asStringArray(chosen['backup_url'])];
    for (let i = 0; i < rawBackups.length; i++) {
      const u = upgradeHttpsUrl(rawBackups[i]);
      if (u.startsWith('http') && !seen.has(u)) {
        seen.add(u);
        backups.push(u);
      }
    }

    const audioId = getInt(chosen, 'id', 30232);
    const bandwidth = getInt(chosen, 'bandwidth', 132000);
    const isFlac = audioId === 30251;
    let label = 'B站 64k';
    if (audioId === 30251) { label = 'B站 Hi-Res'; }
    else if (audioId === 30250) { label = 'B站 杜比'; }
    else if (audioId === 30280) { label = 'B站 192k'; }
    else if (audioId === 30232) { label = 'B站 132k'; }

    const cookieHeader = await this.mergedCookieHeader();
    const headers: Record<string, string> = {
      'User-Agent': BilibiliService.DEFAULT_UA,
      'Referer': BilibiliService.REFERER
    };
    if (cookieHeader.length > 0) {
      headers['Cookie'] = cookieHeader;
    }

    return {
      url: primaryUrl,
      backupUrls: backups,
      ext: isFlac ? 'flac' : 'm4a',
      mimeType: isFlac ? 'audio/flac' : 'audio/mp4',
      qualityLabel: label,
      bitrateKbps: Math.max(64, Math.round(bandwidth / 1000)),
      isTrial: false,
      headers
    };
  }

  private static qualityScore(dashId: number): number {
    switch (dashId) {
      case 30251: return 5;
      case 30250: return 4;
      case 30280: return 3;
      case 30232: return 2;
      case 30216: return 1;
      default: return 2;
    }
  }

  // MARK: - Device Fingerprint, WBI Keys & HTTP Core

  private async ensureBuvidCookies(forceRefresh: boolean = false): Promise<void> {
    if (!forceRefresh && this.buvid3.length > 0 && this.bNut.length > 0) {
      return;
    }
    const nowSec = Math.floor(Date.now() / 1000);
    this.bNut = `${nowSec}`;
    const randHex = Math.floor(Math.random() * 0xffffffff).toString(16).toUpperCase().padStart(8, '0');
    const tsHex = Date.now().toString(16).toUpperCase();
    this.bLsid = `${randHex}_${tsHex}`;

    const json = await this.rawGetOptional('https://api.bilibili.com/x/frontend/finger/spi', [], undefined);
    const data = getObj(json, 'data');
    const b3 = getStr(data, 'b_3');
    const b4 = getStr(data, 'b_4');
    if (b3.length > 0) { this.buvid3 = b3; }
    if (b4.length > 0) { this.buvid4 = b4; }
    if (this.buvid3.length === 0) {
      this.buvid3 = `${randHex}-${tsHex}infoc`;
    }
  }

  private async ensureWbiKeys(force: boolean = false): Promise<void> {
    if (!force && this.wbiImgKey.length > 0 && this.wbiSubKey.length > 0 && Date.now() - this.wbiUpdatedAtMs < 1800000) {
      return;
    }
    const cookie = await this.mergedCookieHeader();
    const json = await this.rawGetOptional('https://api.bilibili.com/x/web-interface/nav', [], cookie);
    const wbi = getObj(getObj(json, 'data'), 'wbi_img');
    const img = BilibiliService.extractWbiKey(getStr(wbi, 'img_url'));
    const sub = BilibiliService.extractWbiKey(getStr(wbi, 'sub_url'));
    if (img.length > 0 && sub.length > 0) {
      this.wbiImgKey = img;
      this.wbiSubKey = sub;
      this.wbiUpdatedAtMs = Date.now();
    }
  }

  private async mergedCookieHeader(includeUserCookie: boolean = true): Promise<string> {
    await this.ensureBuvidCookies();
    const parts: string[] = [];
    if (this.buvid3.length > 0) { parts.push(`buvid3=${this.buvid3}`); }
    if (this.buvid4.length > 0) { parts.push(`buvid4=${this.buvid4}`); }
    if (this.bNut.length > 0) { parts.push(`b_nut=${this.bNut}`); }
    if (this.bLsid.length > 0) { parts.push(`b_lsid=${this.bLsid}`); }
    if (includeUserCookie) {
      const user = await this.loadSavedCookie();
      if (user.length > 0) { parts.push(user); }
    }
    return parts.join('; ');
  }

  private async rawGetOptional(
    urlString: string,
    query: HttpQueryPair[],
    cookieHeader: string | undefined,
    origin?: string,
    referer?: string
  ): Promise<JsonObj | undefined> {
    try {
      return await this.rawGet(urlString, query, cookieHeader, origin, referer);
    } catch {
      return undefined;
    }
  }

  private async rawGet(
    urlString: string,
    query: HttpQueryPair[],
    cookieHeader: string | undefined,
    origin?: string,
    referer?: string,
    timeoutMs: number = 10000
  ): Promise<JsonObj> {
    const url = buildUrlWithQuery(urlString, query);
    const headers: Record<string, string> = {
      'User-Agent': BilibiliService.DEFAULT_UA,
      'Referer': referer ?? BilibiliService.REFERER
    };
    if (origin !== undefined && origin.length > 0) { headers['Origin'] = origin; }
    if (cookieHeader !== undefined && cookieHeader.length > 0) { headers['Cookie'] = cookieHeader; }

    const resp = await this.transport.request({ url, method: 'GET', headers, timeoutMs });
    const obj = parseJsonObject(resp.bodyText);
    if (obj === undefined) {
      throw new Error(`解析响应失败 (HTTP ${resp.statusCode})`);
    }
    return obj;
  }

  private async wbiGetOptional(
    urlString: string,
    params: Record<string, string>,
    origin?: string,
    referer?: string
  ): Promise<JsonObj | undefined> {
    try {
      await this.ensureWbiKeys();
      const cookie = await this.mergedCookieHeader();
      let query: HttpQueryPair[];
      if (this.wbiImgKey.length > 0 && this.wbiSubKey.length > 0) {
        query = BilibiliService.signWbiParams(params, this.wbiImgKey, this.wbiSubKey);
      } else {
        query = Object.keys(params).sort().map((k: string): HttpQueryPair => ({ key: k, value: params[k] }));
      }
      return await this.rawGet(urlString, query, cookie, origin, referer);
    } catch {
      return undefined;
    }
  }

  // MARK: - Parsers

  private parseCentralMusicItem(item: JsonObj): TrackItem | undefined {
    const related = getObj(item, 'related_archive');
    const bvid = getStr(item, 'bvid', getStr(related, 'bvid')).trim();
    if (bvid.length === 0) { return undefined; }
    const cid = getInt(item, 'cid', getInt(related, 'cid', 0));
    if (cid > 0) { this.cidByBvid.set(bvid, cid); }
    const title = decodeHtmlEntities(getStr(item, 'music_title', getStr(related, 'title')));
    if (title.length === 0) { return undefined; }
    const author = decodeHtmlEntities(getStr(item, 'author', getStr(related, 'username', '哔哩哔哩')));
    const cover = upgradeHttpsUrl(getStr(item, 'cover', getStr(related, 'cover')));
    const uid = getStr(related, 'uid');
    return new TrackItem({
      id: `bili:${bvid}`,
      rawId: bvid,
      backend: 'bilibili',
      title,
      artist: author,
      album: decodeHtmlEntities(getStr(item, 'album')),
      durationSec: getInt(related, 'duration', 0),
      artworkUrl: cover,
      key: `bilibili:${bvid}`,
      artistId: uid.length > 0 ? uid : undefined,
      albumId: bvid,
      origin: new TrackOrigin('bilibili', 'bvid', bvid).toJSON(),
      bilibiliCid: cid > 0 ? cid : undefined
    });
  }

  private parseArchiveVideoItem(item: JsonObj): TrackItem | undefined {
    const bvid = getStr(item, 'bvid').trim();
    if (bvid.length === 0) { return undefined; }
    const cid = getInt(item, 'cid', 0);
    if (cid > 0) { this.cidByBvid.set(bvid, cid); }
    const title = decodeHtmlEntities(getStr(item, 'title'));
    if (title.length === 0) { return undefined; }
    const owner = getObj(item, 'owner');
    const author = decodeHtmlEntities(getStr(owner, 'name', getStr(item, 'author', 'UP主')));
    const mid = getStr(owner, 'mid', getStr(item, 'mid'));
    return new TrackItem({
      id: `bili:${bvid}`,
      rawId: bvid,
      backend: 'bilibili',
      title,
      artist: author,
      album: getStr(item, 'tname', '哔哩哔哩'),
      durationSec: BilibiliService.parseDuration(item['duration']),
      artworkUrl: upgradeHttpsUrl(getStr(item, 'pic')),
      key: `bilibili:${bvid}`,
      artistId: mid.length > 0 ? mid : undefined,
      albumId: bvid,
      origin: new TrackOrigin('bilibili', 'bvid', bvid).toJSON(),
      bilibiliCid: cid > 0 ? cid : undefined
    });
  }

  private parseSearchVideoList(list: JsonObj[]): TrackItem[] {
    const out: TrackItem[] = [];
    for (let i = 0; i < list.length; i++) {
      const item = list[i];
      const bvid = getStr(item, 'bvid').trim();
      const title = decodeHtmlEntities(getStr(item, 'title'));
      if (bvid.length === 0 || title.length === 0) { continue; }
      const mid = getStr(item, 'mid');
      out.push(new TrackItem({
        id: `bili:${bvid}`,
        rawId: bvid,
        backend: 'bilibili',
        title,
        artist: decodeHtmlEntities(getStr(item, 'author', 'UP主')),
        album: getStr(item, 'typename', '哔哩哔哩'),
        durationSec: BilibiliService.parseDuration(item['duration']),
        artworkUrl: upgradeHttpsUrl(getStr(item, 'pic')),
        key: `bilibili:${bvid}`,
        artistId: mid.length > 0 ? mid : undefined,
        albumId: bvid,
        origin: new TrackOrigin('bilibili', 'bvid', bvid).toJSON()
      }));
    }
    return out;
  }

  private parseAppSearchItem(item: JsonObj): TrackItem | undefined {
    if (getStr(item, 'goto') !== 'av') { return undefined; }
    let bvid = getStr(item, 'bvid').trim();
    if (bvid.length === 0) {
      const m = getStr(item, 'uri').match(/BV[0-9A-Za-z]{10}/);
      if (m) { bvid = m[0]; }
    }
    const title = decodeHtmlEntities(getStr(item, 'title'));
    if (bvid.length === 0 || title.length === 0) { return undefined; }
    return new TrackItem({
      id: `bili:${bvid}`,
      rawId: bvid,
      backend: 'bilibili',
      title,
      artist: decodeHtmlEntities(getStr(item, 'author', 'UP主')),
      album: '哔哩哔哩',
      durationSec: BilibiliService.parseDuration(item['duration']),
      artworkUrl: upgradeHttpsUrl(getStr(item, 'cover')),
      key: `bilibili:${bvid}`,
      albumId: bvid,
      origin: new TrackOrigin('bilibili', 'bvid', bvid).toJSON()
    });
  }

  private parseSpaceVideoItem(item: JsonObj, fallbackAuthor: string, mid: string): TrackItem | undefined {
    const bvid = getStr(item, 'bvid').trim();
    const title = decodeHtmlEntities(getStr(item, 'title'));
    if (bvid.length === 0 || title.length === 0) { return undefined; }
    return new TrackItem({
      id: `bili:${bvid}`,
      rawId: bvid,
      backend: 'bilibili',
      title,
      artist: decodeHtmlEntities(getStr(item, 'author', fallbackAuthor)),
      album: '哔哩哔哩',
      durationSec: BilibiliService.parseDuration(item['length']),
      artworkUrl: upgradeHttpsUrl(getStr(item, 'pic')),
      key: `bilibili:${bvid}`,
      artistId: mid.length > 0 ? mid : undefined,
      albumId: bvid,
      origin: new TrackOrigin('bilibili', 'bvid', bvid).toJSON()
    });
  }

  private parseFavoriteMediaItem(item: JsonObj): TrackItem | undefined {
    const bvid = getStr(item, 'bvid').trim();
    const title = decodeHtmlEntities(getStr(item, 'title'));
    if (bvid.length === 0 || title.length === 0 || title === '已失效视频') { return undefined; }
    const upper = getObj(item, 'upper');
    const mid = getStr(upper, 'mid');
    const pageCount = getInt(item, 'page', 1);
    return new TrackItem({
      id: `bili:${bvid}`,
      rawId: bvid,
      backend: 'bilibili',
      title,
      artist: decodeHtmlEntities(getStr(upper, 'name', 'UP主')),
      album: pageCount > 1 ? `多 P 合集 (${pageCount}P)` : '哔哩哔哩收藏',
      durationSec: BilibiliService.parseDuration(item['duration']),
      artworkUrl: upgradeHttpsUrl(getStr(item, 'cover')),
      key: `bilibili:${bvid}`,
      artistId: mid.length > 0 ? mid : undefined,
      albumId: bvid,
      origin: new TrackOrigin('bilibili', 'bvid', bvid).toJSON()
    });
  }

  private static parseDuration(raw: Object | null | undefined): number {
    if (typeof raw === 'number' && Number.isFinite(raw)) {
      return Math.max(0, raw);
    }
    if (typeof raw === 'string') {
      const trimmed = raw.trim();
      const num = Number(trimmed);
      if (Number.isFinite(num)) { return Math.max(0, num); }
      const parts = trimmed.split(':').map((s: string) => Number(s));
      if (parts.length === 2 && Number.isFinite(parts[0]) && Number.isFinite(parts[1])) {
        return parts[0] * 60 + parts[1];
      }
      if (parts.length === 3 && Number.isFinite(parts[0]) && Number.isFinite(parts[1]) && Number.isFinite(parts[2])) {
        return parts[0] * 3600 + parts[1] * 60 + parts[2];
      }
    }
    return 0;
  }
}
