import { PodcastEpisodePage, PodcastHomeSection, PodcastSearchResult, PodcastShow } from '../models/PodcastModels';
import {
  AlbumProfile,
  ArtistProfile,
  CatalogCard,
  CatalogDetail,
  CatalogShelf,
  NetEaseQuality,
  SearchEntityScope,
  SearchSourceFilter,
  TrackItem,
  TrackMediaKind,
  TrackOrigin
} from '../models/TrackModels';
import {
  asRawArray,
  defaultHttpTransport,
  encodeFormPairs,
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
  upgradeHttpsUrl
} from '../network/HttpClient';
import { AssetCredentialStore } from '../storage/AssetCredentialStore';
import {
  CatalogSearchBucket,
  CatalogSearchSourceUpdate,
  DirectStream,
  DownloadResolveOutcome,
  DownloadResolveStatus,
  emptyNetEaseAccount,
  emptySearchBucket,
  mimeTypeForAudioExt,
  NetEaseAccountInfo,
  QRPollResponse,
  QRStartResponse
} from './MusicTypes';

export interface NetEaseQrPollOutcome {
  poll: QRPollResponse;
  cookie?: string;
}

export interface NetEaseUserPlaylistsResult {
  likedPlaylistId?: string;
  created: CatalogCard[];
  collected: CatalogCard[];
}

export interface NetEaseUserLikedTracksResult {
  orderedIds: string[];
  tracks: TrackItem[];
  isComplete: boolean;
  isCapped: boolean;
}

export interface NetEasePodcastHomeResult {
  sections: PodcastHomeSection[];
  subscribed: PodcastShow[];
}

interface SongDetailBatchResult {
  tracks: TrackItem[];
  failedChunks: number;
}

/**
 * 纯 ArkTS 原生网易云音乐 + 播客直连服务（1:1 移植 iOS `NativeNeteaseService` + `NativeNeteaseService+Podcast`）：
 * - 支持二维码扫码登录、Cookie 规范化存储与 VIP 状态核验；
 * - 支持音乐发现书架、官方榜单、歌单/专辑/艺人/每日推荐详情与分实体搜索；
 * - 完整支持网易云播客推荐、热榜、节目与单集搜索、分页剧集、订阅与 26KB 付费试听拦截；
 * - 支持 Hi-Res / FLAC / 320k / 128k 音频流直链解析与个人「我喜欢」/歌单同步。
 */
export class NeteaseService {
  static readonly REFERER: string = 'https://music.163.com/';
  static readonly BASE_COOKIE: string = 'os=pc; appver=3.0.18.203152; channel=netease';
  static readonly DEFAULT_UA: string =
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';
  private static readonly PLACEHOLDER_PIC_ID: string = '5639395138885805';
  private static readonly CRED_COOKIE_KEY: string = 'netease.cookie.v1';

  private readonly transport: HttpTransport;
  private readonly credentials: AssetCredentialStore;
  private cachedCookie: string = '';
  private cookieLoaded: boolean = false;
  private verifiedAccountCache?: NetEaseAccountInfo;

  constructor(
    credentials: AssetCredentialStore = new AssetCredentialStore(),
    transport: HttpTransport = defaultHttpTransport
  ) {
    this.credentials = credentials;
    this.transport = transport;
  }

  // MARK: - Cookie Persistence & Normalization

  async loadSavedCookie(): Promise<string> {
    if (!this.cookieLoaded) {
      this.cachedCookie = (await this.credentials.getSecret(NeteaseService.CRED_COOKIE_KEY)) ?? '';
      this.cookieLoaded = true;
    }
    return this.cachedCookie;
  }

  async saveCookie(raw: string): Promise<string> {
    const norm = NeteaseService.normalizeCookie(raw);
    if (norm !== this.cachedCookie) {
      this.verifiedAccountCache = undefined;
    }
    this.cachedCookie = norm;
    this.cookieLoaded = true;
    if (norm.length === 0) {
      await this.credentials.removeSecret(NeteaseService.CRED_COOKIE_KEY);
    } else {
      await this.credentials.setSecret(NeteaseService.CRED_COOKIE_KEY, norm);
    }
    return norm;
  }

  async clearCookie(): Promise<void> {
    this.cachedCookie = '';
    this.cookieLoaded = true;
    this.verifiedAccountCache = undefined;
    await this.credentials.removeSecret(NeteaseService.CRED_COOKIE_KEY);
  }

  static hasMusicU(cookie: string): boolean {
    const parts = cookie.split(';');
    for (let i = 0; i < parts.length; i++) {
      const s = parts[i].trim();
      if (s.startsWith('MUSIC_U=') && s.length > 'MUSIC_U='.length) {
        return true;
      }
    }
    return false;
  }

  static extractCsrfToken(cookie: string): string {
    const parts = cookie.split(';');
    for (let i = 0; i < parts.length; i++) {
      const trimmed = parts[i].trim();
      if (trimmed.toLowerCase().startsWith('__csrf=')) {
        const eq = trimmed.indexOf('=');
        if (eq >= 0) {
          return trimmed.substring(eq + 1).trim();
        }
      }
    }
    return '';
  }

  static normalizeCookie(raw: string): string {
    let trimmed = raw.trim().replace(/^["'`]+|["'`]+$/g, '').trim();
    if (trimmed.length === 0) {
      return '';
    }
    let musicU = '';
    let csrf = '';
    const lines = trimmed.split(/\r?\n/);
    for (let i = 0; i < lines.length; i++) {
      let line = lines[i].trim();
      if (line.length === 0) {
        continue;
      }
      const low = line.toLowerCase();
      if (low.startsWith('set-cookie:')) {
        line = line.substring(11).trim();
      } else if (low.startsWith('cookie:')) {
        line = line.substring(7).trim();
      }

      if (line.includes('\t')) {
        const cols = line.split('\t').map((c: string) => c.trim()).filter((c: string) => c.length > 0);
        if (cols.length >= 2) {
          const ck = cols[0].toLowerCase();
          const cv = cols[1].replace(/^"+|"+$/g, '');
          if (ck === 'music_u' && cv.length > 0) {
            musicU = cv;
            continue;
          }
          if (ck === '__csrf' && cv.length > 0) {
            csrf = cv;
            continue;
          }
        }
      }

      const segs = line.split(';');
      for (let j = 0; j < segs.length; j++) {
        let seg = segs[j].trim();
        const slow = seg.toLowerCase();
        if (slow.startsWith('set-cookie:')) {
          seg = seg.substring(11).trim();
        } else if (slow.startsWith('cookie:')) {
          seg = seg.substring(7).trim();
        }
        const eq = seg.indexOf('=');
        if (eq > 0) {
          const k = seg.substring(0, eq).trim().toLowerCase();
          const v = seg.substring(eq + 1).trim().replace(/^"+|"+$/g, '');
          if (k === 'music_u' && v.length > 0) {
            musicU = v;
          } else if (k === '__csrf' && v.length > 0) {
            csrf = v;
          }
        }
      }
    }

    if (musicU.length > 0) {
      return csrf.length > 0 ? `MUSIC_U=${musicU}; __csrf=${csrf}` : `MUSIC_U=${musicU}`;
    }
    if (trimmed.length >= 40 && /^[A-Za-z0-9_.\-+~]+$/.test(trimmed)) {
      return `MUSIC_U=${trimmed}`;
    }
    return '';
  }

  // MARK: - QR Login & Account Verification

  async startQRLogin(): Promise<QRStartResponse> {
    try {
      const ts = Date.now();
      const json = await this.fetchJson(`https://music.163.com/api/login/qrcode/unikey?type=1&timestamp=${ts}`);
      const unikey = getStr(json, 'unikey').trim();
      if (unikey.length === 0) {
        return { ok: false, error: '获取网易云登录二维码 Key 失败' };
      }
      const qrUrl = `https://music.163.com/login?codekey=${unikey}`;
      return {
        ok: true,
        key: unikey,
        mode: 'netease',
        qrUrl,
        message: '请使用网易云音乐 App 扫码登录'
      };
    } catch (err) {
      return { ok: false, error: err instanceof Error ? err.message : String(err) };
    }
  }

  async pollQRLogin(key: string): Promise<NetEaseQrPollOutcome> {
    const ts = Date.now();
    const encoded = encodeURIComponent(key);
    const resp = await this.transport.request({
      url: `https://music.163.com/api/login/qrcode/client/login?key=${encoded}&type=1&timestamp=${ts}`,
      method: 'GET',
      headers: {
        'User-Agent': NeteaseService.DEFAULT_UA,
        'Referer': NeteaseService.REFERER,
        'Cookie': NeteaseService.BASE_COOKIE
      },
      timeoutMs: 8000
    });
    const json = parseJsonObject(resp.bodyText);
    const rawLines = resp.setCookieLines.slice();
    const bodyCookie = getStr(json, 'cookie');
    if (bodyCookie.length > 0) {
      rawLines.push(bodyCookie);
    }

    const code = getInt(json, 'code', 0);
    let fallbackMsg = '等待扫码响应…';
    if (code === 800) { fallbackMsg = '二维码已过期，请重新生成'; }
    else if (code === 801) { fallbackMsg = '等待网易云音乐 App 扫码…'; }
    else if (code === 802) { fallbackMsg = '已扫码，请在网易云 App 确认登录'; }
    else if (code === 803) { fallbackMsg = '登录成功，正在同步网易云账号…'; }

    const serverMsg = getStr(json, 'message');
    const message = serverMsg.length > 0 ? serverMsg : fallbackMsg;
    const norm = NeteaseService.normalizeCookie(rawLines.join('\n'));
    if (code === 803 && NeteaseService.hasMusicU(norm)) {
      return {
        poll: { ok: true, code, message, loggedIn: true },
        cookie: norm
      };
    }
    return {
      poll: { ok: true, code, message, loggedIn: false }
    };
  }

  async verifyAccount(rawCookie?: string): Promise<NetEaseAccountInfo> {
    const sourceCookie = rawCookie !== undefined ? rawCookie : await this.loadSavedCookie();
    const norm = NeteaseService.normalizeCookie(sourceCookie);
    if (!NeteaseService.hasMusicU(norm)) {
      return emptyNetEaseAccount();
    }

    let acctJson: JsonObj | undefined = undefined;
    let vipJson: JsonObj | undefined = undefined;
    const results = await Promise.all([
      this.fetchJsonOptional('https://music.163.com/api/nuser/account/get', 'GET', undefined, norm, 8000),
      this.fetchJsonOptional(
        'https://music.163.com/api/music-vip-membership/front/vip/info',
        'GET',
        undefined,
        norm,
        8000
      )
    ]);
    acctJson = results[0];
    vipJson = results[1];

    const code = getInt(acctJson, 'code', 200);
    if (acctJson === undefined || code >= 500) {
      if (this.verifiedAccountCache !== undefined) {
        return this.verifiedAccountCache;
      }
      return {
        loggedIn: false,
        uid: 0,
        nickname: '',
        avatarUrl: '',
        isVip: false,
        vipLabel: '',
        message: '网络异常，网易云账号校验失败'
      };
    }

    const profile = getObj(acctJson, 'profile');
    const account = getObj(acctJson, 'account');
    const isAnon = getBool(account, 'anonimousUser', false);
    const uid = getInt(profile, 'userId', !isAnon ? getInt(account, 'id', 0) : 0);
    if (uid <= 0 || code === 301 || code === 401) {
      this.verifiedAccountCache = undefined;
      return {
        loggedIn: false,
        uid: 0,
        nickname: '',
        avatarUrl: '',
        isVip: false,
        vipLabel: '',
        message: 'Cookie 已过期或无效，请重新扫码登录'
      };
    }

    const nickname = getStr(profile, 'nickname', getStr(account, 'userName', '网易云用户'));
    const avatarUrl = NeteaseService.upgradeCover(getStr(profile, 'avatarUrl'), 160);
    const vipType = getInt(profile, 'vipType', getInt(account, 'vipType', 0));
    const vipParsed = NeteaseService.parseVipInfo(vipJson, vipType);

    const info: NetEaseAccountInfo = {
      loggedIn: true,
      uid,
      nickname,
      avatarUrl,
      isVip: vipParsed[0],
      vipLabel: vipParsed[1],
      message: `${nickname} · ${vipParsed[1]}`
    };
    this.verifiedAccountCache = info;
    return info;
  }

  // MARK: - Home / Detail / Search

  async fetchHome(): Promise<CatalogShelf[]> {
    const cookie = await this.loadSavedCookie();
    const hasLogin = NeteaseService.hasMusicU(cookie);

    const res = await Promise.all([
      this.fetchJsonOptional('https://music.163.com/api/personalized/playlist?limit=12', 'POST', [], cookie),
      this.fetchJsonOptional('https://music.163.com/api/toplist', 'GET', undefined, cookie),
      this.fetchJsonOptional('https://music.163.com/api/personalized/newsong?limit=12', 'POST', [], cookie),
      this.fetchJsonOptional('https://music.163.com/api/album/new?limit=12&offset=0', 'GET', undefined, cookie),
      this.fetchJsonOptional(
        'https://music.163.com/api/playlist/list?cat=%E5%85%A8%E9%83%A8&order=hot&limit=12&offset=0',
        'GET',
        undefined,
        cookie
      )
    ]);

    const pers = res[0];
    const top = res[1];
    const newSong = res[2];
    const newAlb = res[3];
    const hotPl = res[4];

    const shelves: CatalogShelf[] = [];

    const topItems: CatalogCard[] = [];
    if (hasLogin) {
      topItems.push({
        id: 'daily',
        kind: 'ne-daily',
        backend: 'netease',
        title: '每日歌曲推荐',
        subtitle: '根据你的听歌口味定制',
        badge: '每日推荐',
        artworkUrl: 'https://p1.music.126.net/6y-UleORITEDbvrOLV0Q8A==/5639395138885805.jpg?param=480y480'
      });
    }
    const persList = getObjArray(pers, 'result').slice(0, 12);
    for (let i = 0; i < persList.length; i++) {
      const item = persList[i];
      const id = getStr(item, 'id');
      if (id.length === 0) { continue; }
      const copy = getStr(item, 'copywriter');
      topItems.push({
        id,
        kind: 'ne-playlist',
        backend: 'netease',
        title: getStr(item, 'name'),
        subtitle: copy.length > 0 ? copy : NeteaseService.formatPlayCount(getNum(item, 'playCount')),
        badge: '推荐歌单',
        artworkUrl: NeteaseService.upgradeCover(getStr(item, 'picUrl'), 480)
      });
    }
    if (topItems.length > 0) {
      shelves.push({
        id: 'ne-top-picks',
        title: '精选歌单',
        subtitle: '个性化推荐与热门精选',
        cards: topItems,
        tracks: []
      });
    }

    const newSongRaw = getObjArray(newSong, 'result').slice(0, 12);
    const newTracks: TrackItem[] = [];
    for (let i = 0; i < newSongRaw.length; i++) {
      const songObj = getObj(newSongRaw[i], 'song');
      if (songObj !== undefined) {
        const parsed = NeteaseService.parseSong(songObj, getStr(newSongRaw[i], 'picUrl'));
        if (parsed !== undefined) {
          newTracks.push(parsed);
        }
      }
    }
    if (newTracks.length > 0) {
      shelves.push({
        id: 'ne-new-songs',
        title: '推荐新音乐',
        subtitle: '直连播放',
        cards: [],
        tracks: newTracks
      });
    }

    const topRaw = getObjArray(top, 'list').slice(0, 12);
    const chartCards: CatalogCard[] = [];
    for (let i = 0; i < topRaw.length; i++) {
      const item = topRaw[i];
      const id = getStr(item, 'id');
      if (id.length === 0) { continue; }
      chartCards.push({
        id,
        kind: 'ne-playlist',
        backend: 'netease',
        title: getStr(item, 'name'),
        subtitle: getStr(item, 'updateFrequency', '官方榜单'),
        badge: '官方榜',
        artworkUrl: NeteaseService.upgradeCover(getStr(item, 'coverImgUrl'), 480)
      });
    }
    if (chartCards.length > 0) {
      shelves.push({
        id: 'ne-toplists',
        title: '官方排行榜',
        subtitle: '飙升榜 · 新歌榜 · 热歌榜 · 原创榜',
        cards: chartCards,
        tracks: []
      });
    }

    const albRaw = getObjArray(newAlb, 'albums').slice(0, 12);
    const albumCards: CatalogCard[] = [];
    for (let i = 0; i < albRaw.length; i++) {
      const item = albRaw[i];
      const id = getStr(item, 'id');
      if (id.length === 0) { continue; }
      const artistObj = getObj(item, 'artist');
      const pic = getStr(item, 'picUrl', getStr(item, 'blurPicUrl'));
      albumCards.push({
        id,
        kind: 'ne-album',
        backend: 'netease',
        title: getStr(item, 'name'),
        subtitle: getStr(artistObj, 'name', '新碟首发'),
        badge: '新碟',
        artworkUrl: NeteaseService.upgradeCover(pic, 480)
      });
    }
    if (albumCards.length > 0) {
      shelves.push({
        id: 'ne-new-albums',
        title: '新碟首发',
        cards: albumCards,
        tracks: []
      });
    }

    const hotRaw = getObjArray(hotPl, 'playlists').slice(0, 12);
    const hotCards: CatalogCard[] = [];
    for (let i = 0; i < hotRaw.length; i++) {
      const item = hotRaw[i];
      const id = getStr(item, 'id');
      if (id.length === 0) { continue; }
      const creator = getObj(item, 'creator');
      hotCards.push({
        id,
        kind: 'ne-playlist',
        backend: 'netease',
        title: getStr(item, 'name'),
        subtitle: `by ${getStr(creator, 'nickname', '网友精选')}`,
        badge: '歌单广场',
        artworkUrl: NeteaseService.upgradeCover(getStr(item, 'coverImgUrl'), 480)
      });
    }
    if (hotCards.length > 0) {
      shelves.push({
        id: 'ne-hot-playlists',
        title: '网友精选碟',
        cards: hotCards,
        tracks: []
      });
    }

    return shelves;
  }

  async fetchDetail(kind: string, id: string, titleHint: string = ''): Promise<CatalogDetail> {
    const cookie = await this.loadSavedCookie();
    const encId = encodeURIComponent(id);

    if (kind === 'ne-daily') {
      if (!NeteaseService.hasMusicU(cookie)) {
        throw new Error('请先在设置中登录网易云账号');
      }
      const json = await this.fetchJson('https://music.163.com/api/v3/discovery/recommend/songs', 'GET', undefined, cookie);
      const dataObj = getObj(json, 'data');
      const rawArr = getObjArray(dataObj, 'dailySongs').length > 0
        ? getObjArray(dataObj, 'dailySongs')
        : getObjArray(json, 'recommend');
      const tracks = NeteaseService.parseSongArray(rawArr);
      return {
        id: 'daily',
        kind: 'ne-daily',
        backend: 'netease',
        title: '每日歌曲推荐',
        subtitle: `网易云每日定制 · ${tracks.length} 首`,
        description: '每日 6:00 更新',
        artworkUrl: tracks.length > 0 ? tracks[0].artworkUrl : '',
        tracks
      };
    }

    if (kind === 'ne-album') {
      const json = await this.fetchJson(`https://music.163.com/api/v1/album/${encId}`, 'GET', undefined, cookie);
      const alb = getObj(json, 'album');
      const art = NeteaseService.upgradeCover(getStr(alb, 'picUrl'), 600);
      const tracks = NeteaseService.parseSongArray(getObjArray(json, 'songs'), art);
      const artistObj = getObj(alb, 'artist');
      return {
        id,
        kind: 'ne-album',
        backend: 'netease',
        title: getStr(alb, 'name', titleHint.length > 0 ? titleHint : '网易云专辑'),
        subtitle: getStr(artistObj, 'name', '网易云专辑'),
        description: getStr(alb, 'description'),
        artworkUrl: art,
        tracks
      };
    }

    if (kind === 'ne-artist') {
      const json = await this.fetchJson(`https://music.163.com/api/v1/artist/${encId}`, 'GET', undefined, cookie);
      const artist = getObj(json, 'artist');
      const pic = getStr(artist, 'picUrl', getStr(artist, 'img1v1Url'));
      const tracks = NeteaseService.parseSongArray(getObjArray(json, 'hotSongs'));
      return {
        id,
        kind: 'ne-artist',
        backend: 'netease',
        title: getStr(artist, 'name', titleHint.length > 0 ? titleHint : '网易云艺人'),
        subtitle: `网易云艺人 · ${tracks.length} 首热门`,
        description: getStr(artist, 'briefDesc'),
        artworkUrl: NeteaseService.upgradeCover(pic, 600),
        tracks
      };
    }

    // ne-playlist
    const json = await this.fetchJson(
      `https://music.163.com/api/v6/playlist/detail?id=${encId}&n=500&s=0`,
      'GET',
      undefined,
      cookie
    );
    const pl = getObj(json, 'playlist');
    if (pl === undefined) {
      throw new Error('未能加载网易云歌单详情');
    }
    const inlineTracks = NeteaseService.parseSongArray(getObjArray(pl, 'tracks'));
    const byId = new Map<string, TrackItem>();
    for (let i = 0; i < inlineTracks.length; i++) {
      byId.set(inlineTracks[i].rawId, inlineTracks[i]);
    }

    const trackIdObjs = getObjArray(pl, 'trackIds');
    const orderedIds: string[] = [];
    for (let i = 0; i < trackIdObjs.length && orderedIds.length < 200; i++) {
      const sid = getStr(trackIdObjs[i], 'id');
      if (/^\d+$/.test(sid)) {
        orderedIds.push(sid);
      }
    }

    const missing: string[] = [];
    for (let i = 0; i < orderedIds.length; i++) {
      if (!byId.has(orderedIds[i])) {
        missing.push(orderedIds[i]);
      }
    }
    if (missing.length > 0) {
      const hydrated = await this.fetchSongsDetailBatch(missing, cookie);
      for (let i = 0; i < hydrated.tracks.length; i++) {
        if (!byId.has(hydrated.tracks[i].rawId)) {
          byId.set(hydrated.tracks[i].rawId, hydrated.tracks[i]);
        }
      }
    }

    const tracks: TrackItem[] = [];
    if (orderedIds.length === 0) {
      for (let i = 0; i < inlineTracks.length; i++) {
        tracks.push(inlineTracks[i]);
      }
    } else {
      for (let i = 0; i < orderedIds.length; i++) {
        const hit = byId.get(orderedIds[i]);
        if (hit !== undefined) {
          tracks.push(hit);
        }
      }
    }
    const creator = getObj(pl, 'creator');
    return {
      id,
      kind: 'ne-playlist',
      backend: 'netease',
      title: getStr(pl, 'name', titleHint.length > 0 ? titleHint : '网易云歌单'),
      subtitle: `${getStr(creator, 'nickname', '网易云歌单')} · ${tracks.length} 首`,
      description: getStr(pl, 'description'),
      artworkUrl: NeteaseService.upgradeCover(getStr(pl, 'coverImgUrl'), 600),
      tracks
    };
  }

  async fetchArtistProfile(id: string, nameHint: string = ''): Promise<ArtistProfile> {
    const cookie = await this.loadSavedCookie();
    let resolvedId = id.trim();
    if (resolvedId.length === 0 || !/^\d+$/.test(resolvedId)) {
      const q = nameHint.trim();
      if (q.length > 0) {
        const found = await this.searchCatalogWithStatus(q, SearchEntityScope.SONGS_AND_ARTISTS);
        if (found.bucket.artists.length > 0) {
          resolvedId = found.bucket.artists[0].id;
        }
      }
    }
    if (resolvedId.length === 0) {
      throw new Error('未找到该网易云艺人信息');
    }
    const encId = encodeURIComponent(resolvedId);
    const res = await Promise.all([
      this.fetchJsonOptional(`https://music.163.com/api/v1/artist/${encId}`, 'GET', undefined, cookie),
      this.fetchJsonOptional(`https://music.163.com/api/artist/albums/${encId}?limit=40&offset=0`, 'GET', undefined, cookie)
    ]);
    const baseJson = res[0];
    const albumsJson = res[1];
    if (baseJson === undefined && albumsJson === undefined) {
      throw new Error('加载网易云艺人资料失败');
    }

    const artistObj = getObj(baseJson, 'artist');
    const name = getStr(artistObj, 'name', nameHint.length > 0 ? nameHint : '网易云艺人');
    const avatarUrl = NeteaseService.upgradeCover(
      getStr(artistObj, 'picUrl', getStr(artistObj, 'img1v1Url')),
      600
    );
    const topTracks = NeteaseService.parseSongArray(getObjArray(baseJson, 'hotSongs'));
    const albumsRaw = getObjArray(albumsJson, 'hotAlbums');
    const albums: CatalogCard[] = [];
    for (let i = 0; i < albumsRaw.length; i++) {
      const a = albumsRaw[i];
      const aid = getStr(a, 'id');
      const title = getStr(a, 'name');
      if (aid.length === 0 || title.length === 0) { continue; }
      albums.push({
        id: aid,
        kind: 'ne-album',
        backend: 'netease',
        title,
        subtitle: name,
        badge: getStr(a, 'type', '专辑'),
        artworkUrl: NeteaseService.upgradeCover(getStr(a, 'picUrl', getStr(a, 'blurPicUrl')), 480),
        trackCount: getInt(a, 'size', 0) > 0 ? getInt(a, 'size', 0) : undefined
      });
    }

    return {
      id: resolvedId,
      backend: 'netease',
      name,
      avatarUrl,
      bio: getStr(artistObj, 'briefDesc'),
      topTracks,
      albums
    };
  }

  async fetchAlbumProfile(id: string, titleHint: string = '', artistHint: string = ''): Promise<AlbumProfile> {
    const detail = await this.fetchDetail('ne-album', id, titleHint);
    return {
      id: detail.id,
      backend: 'netease',
      title: detail.title,
      artist: detail.subtitle.length > 0 ? detail.subtitle : artistHint,
      releaseDate: '',
      artworkUrl: detail.artworkUrl,
      description: detail.description,
      tracks: detail.tracks
    };
  }

  async searchCatalog(query: string, scope: SearchEntityScope = SearchEntityScope.ALL): Promise<CatalogSearchBucket> {
    const res = await this.searchCatalogWithStatus(query, scope);
    return res.bucket;
  }

  async searchCatalogWithStatus(
    query: string,
    scope: SearchEntityScope = SearchEntityScope.ALL
  ): Promise<CatalogSearchSourceUpdate> {
    const q = query.trim();
    if (q.length === 0) {
      return { platform: SearchSourceFilter.NETEASE, bucket: emptySearchBucket(), succeeded: true };
    }
    const cookie = await this.loadSavedCookie();
    const needPlaylists = scope === SearchEntityScope.ALL;
    const needAlbums = scope === SearchEntityScope.ALL;
    const needArtists = scope === SearchEntityScope.ALL || scope === SearchEntityScope.SONGS_AND_ARTISTS;

    const results = await Promise.all([
      this.fetchJsonOptional('https://music.163.com/api/cloudsearch/pc', 'POST', [
        { key: 's', value: q }, { key: 'type', value: '1' }, { key: 'limit', value: '20' }, { key: 'offset', value: '0' }
      ], cookie),
      needPlaylists
        ? this.fetchJsonOptional('https://music.163.com/api/cloudsearch/pc', 'POST', [
          { key: 's', value: q }, { key: 'type', value: '1000' }, { key: 'limit', value: '10' }, { key: 'offset', value: '0' }
        ], cookie)
        : Promise.resolve(undefined),
      needAlbums
        ? this.fetchJsonOptional('https://music.163.com/api/cloudsearch/pc', 'POST', [
          { key: 's', value: q }, { key: 'type', value: '10' }, { key: 'limit', value: '10' }, { key: 'offset', value: '0' }
        ], cookie)
        : Promise.resolve(undefined),
      needArtists
        ? this.fetchJsonOptional('https://music.163.com/api/cloudsearch/pc', 'POST', [
          { key: 's', value: q }, { key: 'type', value: '100' }, { key: 'limit', value: '8' }, { key: 'offset', value: '0' }
        ], cookie)
        : Promise.resolve(undefined)
    ]);

    const rSongs = results[0];
    const rPlaylists = results[1];
    const rAlbums = results[2];
    const rArtists = results[3];
    const succeeded = rSongs !== undefined || rPlaylists !== undefined || rAlbums !== undefined || rArtists !== undefined;

    const songs = NeteaseService.parseSongArray(getObjArray(getObj(rSongs, 'result'), 'songs'));
    const playlists: CatalogCard[] = [];
    const plRaw = getObjArray(getObj(rPlaylists, 'result'), 'playlists');
    for (let i = 0; i < plRaw.length; i++) {
      const v = plRaw[i];
      const pid = getStr(v, 'id');
      if (pid.length === 0) { continue; }
      playlists.push({
        id: pid,
        kind: 'ne-playlist',
        backend: 'netease',
        title: getStr(v, 'name'),
        subtitle: getStr(getObj(v, 'creator'), 'nickname', '网易云歌单'),
        badge: '歌单',
        artworkUrl: NeteaseService.upgradeCover(getStr(v, 'coverImgUrl'), 480)
      });
    }

    const albums: CatalogCard[] = [];
    const albRaw = getObjArray(getObj(rAlbums, 'result'), 'albums');
    for (let i = 0; i < albRaw.length; i++) {
      const v = albRaw[i];
      const aid = getStr(v, 'id');
      if (aid.length === 0) { continue; }
      albums.push({
        id: aid,
        kind: 'ne-album',
        backend: 'netease',
        title: getStr(v, 'name'),
        subtitle: getStr(getObj(v, 'artist'), 'name', '网易云专辑'),
        badge: '专辑',
        artworkUrl: NeteaseService.upgradeCover(getStr(v, 'picUrl', getStr(v, 'blurPicUrl')), 480)
      });
    }

    const artists: CatalogCard[] = [];
    const artRaw = getObjArray(getObj(rArtists, 'result'), 'artists');
    for (let i = 0; i < artRaw.length; i++) {
      const v = artRaw[i];
      const aid = getStr(v, 'id');
      if (aid.length === 0) { continue; }
      const albSize = getInt(v, 'albumSize', 0);
      artists.push({
        id: aid,
        kind: 'ne-artist',
        backend: 'netease',
        title: getStr(v, 'name'),
        subtitle: albSize > 0 ? `艺人 · ${albSize} 张专辑` : '网易云艺人',
        badge: '艺人',
        artworkUrl: NeteaseService.upgradeCover(getStr(v, 'img1v1Url', getStr(v, 'picUrl')), 480)
      });
    }

    return {
      platform: SearchSourceFilter.NETEASE,
      bucket: { songs, playlists, albums, artists },
      succeeded,
      errorMessage: succeeded ? undefined : '网易云搜索请求失败'
    };
  }

  // MARK: - Podcast APIs (1:1 NativeNeteaseService+Podcast)

  async searchPodcastShows(query: string, limit: number = 16, offset: number = 0): Promise<PodcastShow[]> {
    const q = query.trim();
    if (q.length === 0) { return []; }
    const cookie = await this.loadSavedCookie();
    const json = await this.fetchJsonOptional(
      'https://music.163.com/api/cloudsearch/pc',
      'POST',
      [
        { key: 's', value: q },
        { key: 'type', value: '1009' },
        { key: 'limit', value: `${limit}` },
        { key: 'offset', value: `${offset}` }
      ],
      cookie
    );
    const raw = getObjArray(getObj(json, 'result'), 'djRadios');
    const out: PodcastShow[] = [];
    for (let i = 0; i < raw.length; i++) {
      const parsed = NeteaseService.parsePodcastShow(raw[i]);
      if (parsed !== undefined) { out.push(parsed); }
    }
    return out;
  }

  async searchPodcastEpisodes(query: string, limit: number = 24, offset: number = 0): Promise<TrackItem[]> {
    const q = query.trim();
    if (q.length === 0) { return []; }
    const cookie = await this.loadSavedCookie();
    const json = await this.fetchJsonOptional(
      'https://music.163.com/api/search/voice/get',
      'POST',
      [
        { key: 'keyword', value: q },
        { key: 'scene', value: 'normal' },
        { key: 'limit', value: `${limit}` },
        { key: 'offset', value: `${offset}` }
      ],
      cookie
    );
    const resources = getObjArray(getObj(json, 'data'), 'resources');
    const out: TrackItem[] = [];
    for (let i = 0; i < resources.length; i++) {
      const base = getObj(resources[i], 'baseInfo');
      if (base !== undefined) {
        const parsed = NeteaseService.parsePodcastProgram(base);
        if (parsed !== undefined) { out.push(parsed); }
      }
    }
    return out;
  }

  async searchPodcasts(query: string): Promise<PodcastSearchResult> {
    const q = query.trim();
    if (q.length === 0) {
      return { shows: [], episodes: [], succeeded: true };
    }
    const res = await Promise.all([
      this.searchPodcastShows(q, 16, 0),
      this.searchPodcastEpisodes(q, 24, 0)
    ]);
    return {
      shows: res[0],
      episodes: res[1],
      succeeded: true
    };
  }

  async fetchPodcastShowDetail(radioId: string): Promise<PodcastShow> {
    const rid = radioId.trim();
    if (rid.length === 0) { throw new Error('无效的播客节目 ID'); }
    const cookie = await this.loadSavedCookie();
    const json = await this.fetchJson(
      'https://music.163.com/api/djradio/v2/get',
      'POST',
      [{ key: 'id', value: rid }],
      cookie
    );
    const show = NeteaseService.parsePodcastShow(getObj(json, 'data'));
    if (show === undefined) {
      throw new Error('未能加载该播客节目详情');
    }
    return show;
  }

  async fetchPodcastEpisodes(
    radioId: string,
    limit: number = 50,
    offset: number = 0,
    ascending: boolean = false
  ): Promise<PodcastEpisodePage> {
    const rid = radioId.trim();
    if (rid.length === 0) { throw new Error('无效的播客节目 ID'); }
    const cookie = await this.loadSavedCookie();
    const safeLimit = Math.max(1, Math.min(100, limit));
    const json = await this.fetchJson(
      'https://music.163.com/api/dj/program/byradio',
      'POST',
      [
        { key: 'radioId', value: rid },
        { key: 'limit', value: `${safeLimit}` },
        { key: 'offset', value: `${Math.max(0, offset)}` },
        { key: 'asc', value: ascending ? 'true' : 'false' }
      ],
      cookie,
      12000
    );
    const rawList = getObjArray(json, 'programs');
    const episodes: TrackItem[] = [];
    for (let i = 0; i < rawList.length; i++) {
      const parsed = NeteaseService.parsePodcastProgram(rawList[i]);
      if (parsed !== undefined) { episodes.push(parsed); }
    }
    const totalCount = getInt(json, 'count', episodes.length);
    const hasMore = getBool(json, 'more', offset + episodes.length < totalCount);
    return { episodes, totalCount, hasMore };
  }

  async fetchSubscribedPodcasts(limit: number = 60, offset: number = 0): Promise<PodcastShow[]> {
    const cookie = await this.loadSavedCookie();
    if (!NeteaseService.hasMusicU(cookie)) { return []; }
    const json = await this.fetchJsonOptional(
      'https://music.163.com/api/djradio/get/subed',
      'POST',
      [
        { key: 'limit', value: `${limit}` },
        { key: 'offset', value: `${offset}` },
        { key: 'total', value: 'true' }
      ],
      cookie
    );
    const raw = getObjArray(json, 'djRadios');
    const out: PodcastShow[] = [];
    for (let i = 0; i < raw.length; i++) {
      const parsed = NeteaseService.parsePodcastShow(raw[i]);
      if (parsed !== undefined) {
        parsed.isSubscribed = true;
        out.push(parsed);
      }
    }
    return out;
  }

  async setPodcastSubscribed(radioId: string, subscribed: boolean): Promise<boolean> {
    const cookie = await this.loadSavedCookie();
    if (!NeteaseService.hasMusicU(cookie)) {
      throw new Error('请先登录网易云音乐账号后再订阅播客');
    }
    const rid = radioId.trim();
    if (rid.length === 0) { throw new Error('无效的播客 ID'); }
    const csrf = NeteaseService.extractCsrfToken(cookie);
    let url = `https://music.163.com/api/djradio/${subscribed ? 'sub' : 'unsub'}`;
    if (csrf.length > 0) {
      url += `?csrf_token=${encodeURIComponent(csrf)}`;
    }
    const json = await this.fetchJson(url, 'POST', [{ key: 'id', value: rid }], cookie);
    const code = getInt(json, 'code', 0);
    if (code === 301 || code === 401) {
      throw new Error('网易云登录态已过期，请重新登录');
    }
    return code === 200 || code === 400;
  }

  async fetchPodcastHomeSections(): Promise<NetEasePodcastHomeResult> {
    const cookie = await this.loadSavedCookie();
    const loggedIn = NeteaseService.hasMusicU(cookie);

    const results = await Promise.all([
      loggedIn ? this.fetchSubscribedPodcasts() : Promise.resolve([] as PodcastShow[]),
      this.fetchJsonOptional('https://music.163.com/api/djradio/personalize/rcmd', 'POST', [{ key: 'limit', value: '10' }], cookie),
      this.fetchJsonOptional('https://music.163.com/api/djradio/recommend/v1', 'POST', [], cookie),
      this.fetchJsonOptional('https://music.163.com/api/djradio/toplist', 'POST', [
        { key: 'limit', value: '16' }, { key: 'offset', value: '0' }, { key: 'type', value: '1' }
      ], cookie),
      this.fetchJsonOptional('https://music.163.com/api/program/toplist/v1', 'POST', [
        { key: 'limit', value: '16' }, { key: 'offset', value: '0' }
      ], cookie)
    ]);

    const subShows = results[0];
    const persJson = results[1];
    const recJson = results[2];
    const topShowJson = results[3];
    const topProgJson = results[4];

    const sections: PodcastHomeSection[] = [];
    if (subShows.length > 0) {
      sections.push({
        id: 'podcast-subscribed',
        title: '我的订阅播客',
        subtitle: `已同步 ${subShows.length} 档`,
        shows: subShows,
        episodes: []
      });
    }

    const curated: PodcastShow[] = [];
    const seen = new Set<string>();
    const rawCurated = [...getObjArray(persJson, 'data'), ...getObjArray(recJson, 'djRadios')];
    for (let i = 0; i < rawCurated.length && curated.length < 14; i++) {
      const show = NeteaseService.parsePodcastShow(rawCurated[i]);
      if (show !== undefined && !seen.has(show.id)) {
        seen.add(show.id);
        curated.push(show);
      }
    }
    if (curated.length > 0) {
      sections.push({
        id: 'podcast-curated',
        title: '精选推荐播客',
        shows: curated,
        episodes: []
      });
    }

    const topProgRows = getObjArray(topProgJson, 'toplist');
    const topEpisodes: TrackItem[] = [];
    for (let i = 0; i < topProgRows.length && topEpisodes.length < 12; i++) {
      const prog = getObj(topProgRows[i], 'program');
      if (prog !== undefined) {
        const ep = NeteaseService.parsePodcastProgram(prog);
        if (ep !== undefined) { topEpisodes.push(ep); }
      }
    }
    if (topEpisodes.length > 0) {
      sections.push({
        id: 'podcast-hot-episodes',
        title: '热门单集声音榜',
        shows: [],
        episodes: topEpisodes
      });
    }

    const hotShowRows = getObjArray(topShowJson, 'toplist');
    const hotShows: PodcastShow[] = [];
    for (let i = 0; i < hotShowRows.length && hotShows.length < 16; i++) {
      const show = NeteaseService.parsePodcastShow(hotShowRows[i]);
      if (show !== undefined) { hotShows.push(show); }
    }
    if (hotShows.length > 0) {
      sections.push({
        id: 'podcast-hot-shows',
        title: '热门播客榜',
        shows: hotShows,
        episodes: []
      });
    }

    return { sections, subscribed: subShows };
  }

  // MARK: - Personal Library & Favorite Sync

  async fetchUserPlaylists(uid: number): Promise<NetEaseUserPlaylistsResult> {
    const cookie = await this.loadSavedCookie();
    if (!NeteaseService.hasMusicU(cookie) || uid <= 0) {
      throw new Error('请先登录网易云音乐账号');
    }
    const json = await this.fetchJson(
      `https://music.163.com/api/user/playlist?uid=${uid}&limit=100&offset=0`,
      'GET',
      undefined,
      cookie
    );
    const code = getInt(json, 'code', 200);
    if (code === 301 || code === 401) {
      throw new Error('网易云登录态已过期');
    }
    const list = getObjArray(json, 'playlist');
    let likedPlaylistId: string | undefined = undefined;
    const created: CatalogCard[] = [];
    const collected: CatalogCard[] = [];

    for (let i = 0; i < list.length; i++) {
      const item = list[i];
      const pid = getStr(item, 'id');
      if (pid.length === 0) { continue; }
      const specialType = getInt(item, 'specialType', 0);
      const creator = getObj(item, 'creator');
      const creatorUid = getInt(creator, 'userId', 0);
      const creatorNick = getStr(creator, 'nickname', '网易云歌单');
      const trackCount = getInt(item, 'trackCount', 0);
      const name = getStr(item, 'name').trim();
      if (specialType === 5 && creatorUid === uid) {
        likedPlaylistId = pid;
        continue;
      }
      if (name.length === 0) { continue; }
      const card: CatalogCard = {
        id: pid,
        kind: 'ne-playlist',
        backend: 'netease',
        title: name,
        subtitle: creatorUid === uid ? `${trackCount} 首 · 自建歌单` : `by ${creatorNick} · ${trackCount} 首`,
        description: getStr(item, 'description'),
        badge: creatorUid === uid ? '自建' : '收藏',
        artworkUrl: NeteaseService.upgradeCover(getStr(item, 'coverImgUrl'), 480),
        trackCount
      };
      if (creatorUid === uid) {
        created.push(card);
      } else {
        collected.push(card);
      }
    }
    return { likedPlaylistId, created, collected };
  }

  async fetchLikedPlaylistTrackIds(playlistId: string): Promise<string[]> {
    const cookie = await this.loadSavedCookie();
    const pid = playlistId.trim();
    if (!NeteaseService.hasMusicU(cookie) || pid.length === 0) {
      throw new Error('请先登录网易云音乐账号');
    }
    const ts = Date.now();
    const json = await this.fetchJson(
      `https://music.163.com/api/v6/playlist/detail?id=${encodeURIComponent(pid)}&n=1000&s=0&timestamp=${ts}`,
      'GET',
      undefined,
      cookie,
      12000
    );
    const code = getInt(json, 'code', 200);
    if (code === 301 || code === 401) {
      throw new Error('网易云登录态已过期');
    }
    const pl = getObj(json, 'playlist');
    const trackIdObjs = getObjArray(pl, 'trackIds');
    const ids: string[] = [];
    for (let i = 0; i < trackIdObjs.length; i++) {
      const s = getStr(trackIdObjs[i], 'id');
      if (/^\d+$/.test(s)) {
        ids.push(s);
      }
    }
    return ids;
  }

  async fetchUserLikedSongIds(uid: number): Promise<string[]> {
    const cookie = await this.loadSavedCookie();
    if (!NeteaseService.hasMusicU(cookie) || uid <= 0) {
      throw new Error('请先登录网易云音乐账号');
    }
    const ts = Date.now();
    const json = await this.fetchJson(
      `https://music.163.com/api/song/like/get?uid=${uid}&timestamp=${ts}`,
      'POST',
      [{ key: 'uid', value: `${uid}` }],
      cookie
    );
    const code = getInt(json, 'code', 200);
    if (code === 301 || code === 401) {
      throw new Error('网易云登录态已过期');
    }
    const rawIds = asRawArray(json['ids']);
    const out: string[] = [];
    for (let i = 0; i < rawIds.length; i++) {
      const s = `${rawIds[i]}`;
      if (/^\d+$/.test(s)) { out.push(s); }
    }
    return out;
  }

  async fetchUserLikedTracks(
    uid: number,
    likedPlaylistId?: string,
    maxCount: number = 5000
  ): Promise<NetEaseUserLikedTracksResult> {
    const cookie = await this.loadSavedCookie();
    let ids: string[] = [];
    if (likedPlaylistId !== undefined && likedPlaylistId.length > 0) {
      try {
        ids = await this.fetchLikedPlaylistTrackIds(likedPlaylistId);
      } catch {
        ids = await this.fetchUserLikedSongIds(uid);
      }
    } else {
      ids = await this.fetchUserLikedSongIds(uid);
    }
    if (ids.length === 0) {
      return { orderedIds: [], tracks: [], isComplete: true, isCapped: false };
    }
    const truncated = ids.length > maxCount;
    const targetIds = truncated ? ids.slice(0, maxCount) : ids;
    const batch = await this.fetchSongsDetailBatch(targetIds, cookie);
    const byId = new Map<string, TrackItem>();
    for (let i = 0; i < batch.tracks.length; i++) {
      byId.set(batch.tracks[i].rawId, batch.tracks[i]);
    }
    const orderedTracks: TrackItem[] = [];
    for (let i = 0; i < targetIds.length; i++) {
      const hit = byId.get(targetIds[i]);
      if (hit !== undefined) {
        orderedTracks.push(hit);
      }
    }
    const clean = batch.failedChunks === 0 && orderedTracks.length === targetIds.length;
    return {
      orderedIds: ids,
      tracks: orderedTracks,
      isComplete: clean && !truncated,
      isCapped: clean && truncated
    };
  }

  async setSongFavorite(
    songId: string,
    like: boolean,
    uid: number,
    likedPlaylistId?: string
  ): Promise<boolean> {
    const cookie = await this.loadSavedCookie();
    if (!NeteaseService.hasMusicU(cookie) || uid <= 0) {
      throw new Error('请先登录网易云账号');
    }
    const sid = songId.replace(/^(?:ne-song:|ne:|netease:)/i, '').trim();
    if (!/^\d+$/.test(sid)) {
      throw new Error('无效的网易云歌曲 ID');
    }

    let resolvedPid = (likedPlaylistId ?? '').trim();
    if (resolvedPid.length === 0) {
      try {
        const plRes = await this.fetchUserPlaylists(uid);
        resolvedPid = plRes.likedPlaylistId ?? '';
      } catch {
        // continue with radio/like
      }
    }

    const csrf = NeteaseService.extractCsrfToken(cookie);
    const ts = Date.now();
    let playlistOk = false;
    let radioOk = false;

    if (resolvedPid.length > 0) {
      let plUrl = `https://music.163.com/api/playlist/tracks?timestamp=${ts}`;
      if (csrf.length > 0) { plUrl += `&csrf_token=${encodeURIComponent(csrf)}`; }
      const plJson = await this.fetchJsonOptional(
        plUrl,
        'POST',
        [
          { key: 'op', value: like ? 'add' : 'del' },
          { key: 'pid', value: resolvedPid },
          { key: 'trackIds', value: `[${sid}]` },
          { key: 'tracks', value: `[${sid}]` }
        ],
        cookie
      );
      const code = getInt(plJson, 'code', 0);
      if (code === 301 || code === 401) {
        throw new Error('网易云登录态失效，请重新登录');
      }
      if (code === 200 || (like && code === 502)) {
        playlistOk = true;
      }
    }

    let radioUrl = `https://music.163.com/api/radio/like?alg=itembased&trackId=${sid}&like=${like ? 'true' : 'false'}&time=25&timestamp=${ts}`;
    if (csrf.length > 0) { radioUrl += `&csrf_token=${encodeURIComponent(csrf)}`; }
    const radioJson = await this.fetchJsonOptional(
      radioUrl,
      'POST',
      [
        { key: 'trackId', value: sid },
        { key: 'like', value: like ? 'true' : 'false' },
        { key: 'alg', value: 'itembased' },
        { key: 'time', value: '25' }
      ],
      cookie
    );
    const rCode = getInt(radioJson, 'code', 0);
    if (rCode === 301 || rCode === 401) {
      throw new Error('网易云登录态失效，请重新登录');
    }
    if (rCode === 200) {
      radioOk = true;
    }

    if (!playlistOk && !radioOk) {
      throw new Error('网易云同步喜欢未生效');
    }
    return true;
  }

  // MARK: - Audio Stream & Download Resolver

  async resolveStream(rawSongId: string, quality: NetEaseQuality): Promise<DirectStream | undefined> {
    const sid = rawSongId.replace(/^(?:ne-song:|ne-ep:|ne:)/i, '').trim();
    if (!/^\d+$/.test(sid)) {
      return undefined;
    }
    const cookie = await this.loadSavedCookie();
    let levels: string[];
    switch (quality) {
      case NetEaseQuality.HIRES:
        levels = ['hires', 'lossless', 'exhigh', 'standard'];
        break;
      case NetEaseQuality.LOSSLESS:
        levels = ['lossless', 'exhigh', 'standard'];
        break;
      case NetEaseQuality.EXHIGH:
        levels = ['exhigh', 'standard'];
        break;
      default:
        levels = ['standard'];
        break;
    }

    const endpoints = [
      'https://interface3.music.163.com/api/song/enhance/player/url/v1',
      'https://music.163.com/api/song/enhance/player/url/v1'
    ];

    for (let li = 0; li < levels.length; li++) {
      const level = levels[li];
      const encodeType = (level === 'lossless' || level === 'hires') ? 'flac' : 'mp3';
      for (let ei = 0; ei < endpoints.length; ei++) {
        const json = await this.fetchJsonOptional(
          endpoints[ei],
          'POST',
          [
            { key: 'ids', value: `[${sid}]` },
            { key: 'level', value: level },
            { key: 'encodeType', value: encodeType }
          ],
          cookie,
          8000
        );
        const dataArr = getObjArray(json, 'data');
        if (dataArr.length === 0) { continue; }
        const first = dataArr[0];
        const rawUrl = getStr(first, 'url');
        if (!rawUrl.startsWith('http')) { continue; }

        const httpsUrl = upgradeHttpsUrl(rawUrl);
        const br = getInt(first, 'br', 128000);
        const sizeVal = getInt(first, 'size', 0);
        const feeVal = hasNonNullField(first, 'fee') ? getInt(first, 'fee', 0) : undefined;
        const extRaw = getStr(first, 'type').toLowerCase();
        const ext = extRaw.length > 0 ? extRaw : encodeType;
        const isTrial = hasNonNullField(first, 'freeTrialInfo');
        let baseLabel = '标准音频';
        if (ext === 'flac') {
          baseLabel = level === 'hires' ? 'Hi-Res FLAC' : '无损 FLAC';
        } else if (br >= 300000) {
          baseLabel = '极高 320k';
        }
        const cookieHeader = cookie.length === 0
          ? NeteaseService.BASE_COOKIE
          : `${NeteaseService.BASE_COOKIE}; ${cookie}`;

        return {
          url: httpsUrl,
          backupUrls: [],
          ext,
          mimeType: mimeTypeForAudioExt(ext),
          qualityLabel: isTrial ? `${baseLabel} (试听)` : baseLabel,
          bitrateKbps: Math.round(br / 1000),
          isTrial,
          headers: {
            'User-Agent': NeteaseService.DEFAULT_UA,
            'Referer': NeteaseService.REFERER,
            'Cookie': cookieHeader
          },
          expectedSizeBytes: sizeVal > 0 ? sizeVal : undefined,
          fee: feeVal
        };
      }
    }
    return undefined;
  }

  async resolveDownloadableStream(track: TrackItem, quality: NetEaseQuality): Promise<DownloadResolveOutcome> {
    if (track.isLikelyPaidRestrictedPodcast) {
      return { status: DownloadResolveStatus.RESTRICTED, reason: '付费播客未购买，已跳过' };
    }
    const sid = track.rawId.replace(/^(?:ne-song:|ne-ep:|ne:)/i, '').trim();
    if (!/^\d+$/.test(sid)) {
      return { status: DownloadResolveStatus.FAILED, reason: '无效的网易云音频 ID' };
    }

    const direct = await this.resolveStream(sid, quality);
    if (direct !== undefined) {
      if (direct.isTrial) {
        return { status: DownloadResolveStatus.RESTRICTED, reason: '需网易云黑胶 VIP 解锁完整版' };
      }
      if (NeteaseService.isSuspiciouslyTinyPaidNotice(direct.expectedSizeBytes, track.durationSec, track.isPodcastEpisode, direct.fee)) {
        return { status: DownloadResolveStatus.RESTRICTED, reason: '付费内容或版权受限，无法下载完整音频' };
      }
      return { status: DownloadResolveStatus.READY, stream: direct };
    }

    const fallback = await this.resolveDownloadFallbackStream(sid, quality);
    if (fallback !== undefined) {
      if (NeteaseService.isSuspiciouslyTinyPaidNotice(fallback.expectedSizeBytes, track.durationSec, track.isPodcastEpisode, fallback.fee)) {
        return { status: DownloadResolveStatus.RESTRICTED, reason: '付费内容或版权受限，无法下载完整音频' };
      }
      return { status: DownloadResolveStatus.READY, stream: fallback };
    }
    return { status: DownloadResolveStatus.FAILED, reason: '未能获取到有效音频下载链接' };
  }

  static isSuspiciouslyTinyPaidNotice(
    sizeBytes: number | undefined,
    durationSec: number,
    isPodcast: boolean,
    fee: number | undefined
  ): boolean {
    if (sizeBytes === undefined || sizeBytes <= 0 || durationSec < 45) {
      return false;
    }
    const minExpected = Math.floor(durationSec * 3500);
    if (sizeBytes < 120000 && sizeBytes < minExpected) {
      return true;
    }
    if (isPodcast && (fee ?? 0) > 0 && sizeBytes < Math.floor(durationSec * 2000)) {
      return true;
    }
    return false;
  }

  private async resolveDownloadFallbackStream(songId: string, quality: NetEaseQuality): Promise<DirectStream | undefined> {
    const cookie = await this.loadSavedCookie();
    const json = await this.fetchJsonOptional(
      'https://interface3.music.163.com/api/song/enhance/download/url/v1',
      'POST',
      [
        { key: 'id', value: songId },
        { key: 'immerseType', value: 'c51' },
        { key: 'level', value: quality }
      ],
      cookie
    );
    const data = getObj(json, 'data');
    const rawUrl = getStr(data, 'url');
    if (!rawUrl.startsWith('http')) {
      return undefined;
    }
    const br = getInt(data, 'br', 128000);
    const sizeVal = getInt(data, 'size', 0);
    const ext = getStr(data, 'type', 'mp3').toLowerCase();
    const feeVal = hasNonNullField(data, 'fee') ? getInt(data, 'fee', 0) : undefined;
    const cookieHeader = cookie.length === 0 ? NeteaseService.BASE_COOKIE : `${NeteaseService.BASE_COOKIE}; ${cookie}`;
    return {
      url: upgradeHttpsUrl(rawUrl),
      backupUrls: [],
      ext,
      mimeType: mimeTypeForAudioExt(ext),
      qualityLabel: ext === 'flac' ? '无损 FLAC' : (br >= 300000 ? '极高 320k' : '标准音频'),
      bitrateKbps: Math.round(br / 1000),
      isTrial: false,
      headers: {
        'User-Agent': NeteaseService.DEFAULT_UA,
        'Referer': NeteaseService.REFERER,
        'Cookie': cookieHeader
      },
      expectedSizeBytes: sizeVal > 0 ? sizeVal : undefined,
      fee: feeVal
    };
  }

  // MARK: - Internal Batch & HTTP Helpers

  private async fetchSongsDetailBatch(ids: string[], cookie: string): Promise<SongDetailBatchResult> {
    if (ids.length === 0) {
      return { tracks: [], failedChunks: 0 };
    }
    const chunkSize = 200;
    const chunks: string[][] = [];
    for (let i = 0; i < ids.length; i += chunkSize) {
      chunks.push(ids.slice(i, Math.min(i + chunkSize, ids.length)));
    }
    const out: TrackItem[] = [];
    let failedChunks = 0;
    for (let i = 0; i < chunks.length; i++) {
      const cParam = '[' + chunks[i].map((sid: string) => `{"id":${sid}}`).join(',') + ']';
      const json = await this.fetchJsonOptional(
        'https://music.163.com/api/v3/song/detail',
        'POST',
        [{ key: 'c', value: cParam }],
        cookie,
        12000
      );
      if (json === undefined) {
        failedChunks += 1;
        continue;
      }
      const part = NeteaseService.parseSongArray(getObjArray(json, 'songs'));
      for (let j = 0; j < part.length; j++) {
        out.push(part[j]);
      }
    }
    return { tracks: out, failedChunks };
  }

  private async fetchJsonOptional(
    url: string,
    method: 'GET' | 'POST' = 'GET',
    form?: HttpQueryPair[],
    cookie: string = '',
    timeoutMs: number = 10000
  ): Promise<JsonObj | undefined> {
    try {
      return await this.fetchJson(url, method, form, cookie, timeoutMs);
    } catch {
      return undefined;
    }
  }

  private async fetchJson(
    url: string,
    method: 'GET' | 'POST' = 'GET',
    form?: HttpQueryPair[],
    cookie: string = '',
    timeoutMs: number = 10000
  ): Promise<JsonObj> {
    const headers: Record<string, string> = {
      'User-Agent': NeteaseService.DEFAULT_UA,
      'Referer': NeteaseService.REFERER,
      'Origin': 'https://music.163.com',
      'Cookie': cookie.length === 0 ? NeteaseService.BASE_COOKIE : `${NeteaseService.BASE_COOKIE}; ${cookie}`
    };
    let body: string | undefined = undefined;
    if (form !== undefined) {
      headers['Content-Type'] = 'application/x-www-form-urlencoded; charset=UTF-8';
      body = encodeFormPairs(form);
    }
    const resp = await this.transport.request({ url, method, headers, body, timeoutMs });
    if ((resp.statusCode === 301 || resp.statusCode === 401) && url.includes('/api/nuser/account/get')) {
      return { 'code': resp.statusCode };
    }
    if (resp.statusCode < 200 || resp.statusCode >= 300) {
      throw new Error(`HTTP ${resp.statusCode}`);
    }
    const parsed = parseJsonObject(resp.bodyText);
    if (parsed === undefined) {
      throw new Error('无效的 JSON 响应');
    }
    return parsed;
  }

  // MARK: - Parsers

  static upgradeCover(raw: string, dim: number): string {
    const u = raw.trim();
    if (u.length === 0 || u.includes(NeteaseService.PLACEHOLDER_PIC_ID)) {
      return '';
    }
    const https = upgradeHttpsUrl(u);
    if (!https.startsWith('https://')) {
      return '';
    }
    return https.includes('?') ? https : `${https}?param=${dim}y${dim}`;
  }

  private static formatPlayCount(num: number): string {
    if (num >= 100_000_000) { return `${(num / 100_000_000).toFixed(1)}亿次播放`; }
    if (num >= 10_000) { return `${(num / 10_000).toFixed(1)}万次播放`; }
    if (num > 0) { return `${Math.floor(num)}次播放`; }
    return '网易云精选';
  }

  static parseSongArray(arr: JsonObj[], fallbackArt: string = ''): TrackItem[] {
    const out: TrackItem[] = [];
    for (let i = 0; i < arr.length; i++) {
      const parsed = NeteaseService.parseSong(arr[i], fallbackArt);
      if (parsed !== undefined) {
        out.push(parsed);
      }
    }
    return out;
  }

  static parseSong(v: JsonObj, fallbackArt: string = ''): TrackItem | undefined {
    const rawId = getStr(v, 'id').trim();
    if (!/^\d+$/.test(rawId)) { return undefined; }
    const name = getStr(v, 'name').trim();
    if (name.length === 0) { return undefined; }

    const artistsArr = getObjArray(v, 'ar').length > 0 ? getObjArray(v, 'ar') : getObjArray(v, 'artists');
    const artistNames: string[] = [];
    let primaryArtistId: string | undefined = undefined;
    for (let i = 0; i < artistsArr.length; i++) {
      const n = getStr(artistsArr[i], 'name').trim();
      if (n.length > 0) { artistNames.push(n); }
      if (i === 0) {
        const aid = getStr(artistsArr[i], 'id');
        if (aid.length > 0 && aid !== '0') { primaryArtistId = aid; }
      }
    }

    const al = getObj(v, 'al') ?? getObj(v, 'album');
    const album = getStr(al, 'name').trim();
    const albumIdRaw = getStr(al, 'id');
    const albumId = albumIdRaw.length > 0 && albumIdRaw !== '0' ? albumIdRaw : undefined;
    const discNumber = getInt(v, 'cd', 0) > 0 ? getInt(v, 'cd', 0) : undefined;
    const trackNumber = getInt(v, 'no', 0) > 0 ? getInt(v, 'no', 0) : undefined;

    const artCandidates = [
      NeteaseService.upgradeCover(getStr(al, 'picUrl'), 480),
      NeteaseService.upgradeCover(getStr(al, 'blurPicUrl'), 480),
      NeteaseService.upgradeCover(getStr(v, 'picUrl'), 480),
      NeteaseService.upgradeCover(fallbackArt, 480)
    ];
    let artworkUrl = '';
    for (let i = 0; i < artCandidates.length; i++) {
      if (artCandidates[i].length > 0) {
        artworkUrl = artCandidates[i];
        break;
      }
    }

    const rawDur = getNum(v, 'dt', getNum(v, 'duration', 0));
    const durSec = rawDur > 1000 ? Math.round(rawDur / 1000) : Math.round(rawDur);

    const traits: string[] = [];
    if (hasNonNullField(v, 'hr')) { traits.push('hi-res'); }
    else if (hasNonNullField(v, 'sq')) { traits.push('lossless'); }
    if (getInt(v, 'fee', 0) === 1) { traits.push('vip'); }

    return new TrackItem({
      id: `ne:${rawId}`,
      rawId,
      backend: 'netease',
      title: name,
      artist: artistNames.length > 0 ? artistNames.join(' / ') : '未知艺人',
      album,
      durationSec: durSec,
      artworkUrl,
      traits,
      artistId: primaryArtistId,
      albumId,
      discNumber,
      trackNumber,
      origin: new TrackOrigin('netease', 'song_id', rawId).toJSON()
    });
  }

  static parsePodcastShow(v: JsonObj | undefined): PodcastShow | undefined {
    if (v === undefined) { return undefined; }
    const rid = getStr(v, 'id').trim();
    const name = getStr(v, 'name').trim();
    if (rid.length === 0 || rid === '0' || name.length === 0) {
      return undefined;
    }
    const dj = getObj(v, 'dj');
    const hostName = getStr(dj, 'nickname', getStr(v, 'creatorName', '网易云主播')).trim();
    const lastProg = getStr(v, 'lastProgramName').trim();
    return new PodcastShow({
      id: rid,
      name,
      hostName: hostName.length > 0 ? hostName : '网易云主播',
      hostAvatarUrl: NeteaseService.upgradeCover(getStr(dj, 'avatarUrl'), 160),
      coverUrl: NeteaseService.upgradeCover(getStr(v, 'picUrl', getStr(v, 'intervenePicUrl')), 600),
      category: getStr(v, 'category', getStr(v, 'secondCategory')).trim(),
      description: getStr(v, 'desc', getStr(v, 'rcmdText', getStr(v, 'rcmdtext'))).trim(),
      programCount: getInt(v, 'programCount', 0),
      subCount: getInt(v, 'subCount', 0),
      feeScope: getInt(v, 'feeScope', 0),
      isSubscribed: getBool(v, 'subed', false),
      lastProgramName: lastProg.length > 0 ? lastProg : undefined
    });
  }

  static parsePodcastProgram(p: JsonObj): TrackItem | undefined {
    const programId = getStr(p, 'id').trim();
    if (programId.length === 0) { return undefined; }
    const mainSong = getObj(p, 'mainSong');
    const mainSongId = getStr(mainSong, 'id', getStr(p, 'mainTrackId')).trim();
    if (!/^\d+$/.test(mainSongId)) { return undefined; }

    const name = getStr(p, 'name', getStr(mainSong, 'name')).trim();
    if (name.length === 0) { return undefined; }

    const radio = getObj(p, 'radio');
    const radioId = getStr(radio, 'id');
    const showName = getStr(radio, 'name').trim();
    const dj = getObj(p, 'dj') ?? getObj(radio, 'dj');
    const hostName = getStr(dj, 'nickname').trim();
    const artistDisplay = showName.length > 0 ? showName : (hostName.length > 0 ? hostName : '网易云播客');

    const coverCands = [
      NeteaseService.upgradeCover(getStr(p, 'coverUrl'), 600),
      NeteaseService.upgradeCover(getStr(radio, 'picUrl'), 600),
      NeteaseService.upgradeCover(getStr(p, 'blurCoverUrl'), 600)
    ];
    let cover = '';
    for (let i = 0; i < coverCands.length; i++) {
      if (coverCands[i].length > 0) { cover = coverCands[i]; break; }
    }

    const rawDur = getNum(p, 'duration', getNum(mainSong, 'duration', 0));
    const durSec = rawDur > 1000 ? Math.round(rawDur / 1000) : Math.round(rawDur);
    const desc = getStr(p, 'description').trim();
    const createTime = getNum(p, 'createTime', 0);
    const serial = getInt(p, 'serialNum', getInt(p, 'seqNo', 0));
    const feeType = getInt(p, 'programFeeType', 0);
    const buyed = getBool(p, 'buyed', getBool(p, 'buyedNew', false));

    const traits: string[] = ['podcast'];
    if (feeType > 0 && !buyed) { traits.push('paid'); }

    return new TrackItem({
      id: `ne-ep:${programId}`,
      rawId: mainSongId,
      backend: 'netease',
      title: name,
      artist: artistDisplay,
      album: showName,
      durationSec: durSec,
      artworkUrl: cover,
      traits,
      origin: new TrackOrigin('netease', 'program_id', programId).toJSON(),
      mediaKind: TrackMediaKind.PODCAST_EPISODE,
      podcastRadioId: radioId.length > 0 ? radioId : undefined,
      podcastProgramId: programId,
      podcastShowName: showName.length > 0 ? showName : undefined,
      episodeDescription: desc.length > 0 ? desc : undefined,
      publishTimeMs: createTime > 0 ? createTime : undefined,
      serialNumber: serial > 0 ? serial : undefined,
      programFeeType: feeType > 0 ? feeType : undefined,
      isPurchased: feeType > 0 ? buyed : undefined
    });
  }

  private static parseVipInfo(vipJson: JsonObj | undefined, fallbackVipType: number): [boolean, string] {
    const data = getObj(vipJson, 'data') ?? vipJson;
    const redLvl = Math.max(0, getInt(data, 'redVipLevel', 0));
    const redplus = getBool(getObj(data, 'redplus'), 'rights', false);
    const assoc = getBool(getObj(data, 'associator'), 'rights', false);
    const pkg = getBool(getObj(data, 'musicPackage'), 'rights', false);
    const assocCode = getInt(getObj(data, 'associator'), 'vipCode', 0);
    const isVip = redplus || assoc || pkg || fallbackVipType >= 11;
    let baseName = '普通用户';
    if (redplus) { baseName = '黑胶 SVIP'; }
    else if (assoc || fallbackVipType >= 11 || assocCode >= 100) { baseName = '黑胶 VIP'; }
    else if (pkg || fallbackVipType > 0) { baseName = '音乐包'; }
    const label = redLvl > 0 && isVip ? `${baseName} Lv.${redLvl}` : baseName;
    return [isVip, label];
  }
}
