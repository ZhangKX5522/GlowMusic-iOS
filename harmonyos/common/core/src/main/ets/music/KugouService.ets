import {
  AlbumProfile,
  ArtistProfile,
  CatalogCard,
  CatalogDetail,
  CatalogShelf,
  KugouQuality,
  SearchEntityScope,
  SearchSourceFilter,
  TrackItem,
  TrackOrigin
} from '../models/TrackModels';
import { base64EncodeString, md5Hex } from '../network/CryptoUtil';
import {
  asStringArray,
  buildUrlWithQuery,
  decodeHtmlEntities,
  defaultHttpTransport,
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
  emptyKugouAccount,
  emptySearchBucket,
  KugouAccountInfo,
  mimeTypeForAudioExt,
  QRPollResponse,
  QRStartResponse
} from './MusicTypes';

export interface KugouStoredSession {
  token: string;
  userid: string;
  nickname: string;
  avatarUrl: string;
  dfid: string;
}

export interface KugouQrPollOutcome {
  poll: QRPollResponse;
  session?: KugouStoredSession;
}

export interface KugouUserLibraryPayload {
  userid: string;
  likedGlobalCollectionId: string;
  likedListId: number;
  likedListVer: number;
  likedTracks: TrackItem[];
  createdPlaylists: CatalogCard[];
  collectedPlaylists: CatalogCard[];
  isComplete: boolean;
}

/**
 * 纯 ArkTS 原生酷狗概念版（Lite / appid=3116）直连服务（1:1 移植 iOS `NativeKugouService`，按需开启）：
 * - 完整实现 `signatureAndroid` / `signatureWeb` / `signKey` 签名；
 * - 支持概念版扫码登录、Token/UID 绑定与 VIP 状态校验；
 * - 支持推荐歌单、官方榜单、TOP500、曲库搜索及 `v5/url` 无损/高品/试听流解析（带多节点 CDN 容灾）。
 */
export class KugouService {
  static readonly LITE_APPID: number = 3116;
  static readonly LITE_CLIENTVER: number = 11440;
  static readonly SRC_APPID: number = 2919;
  private static readonly LITE_SALT: string = 'LnT6xpN3khm36zse0QzvmgTZ3waWdRSA';
  private static readonly WEB_SALT: string = 'NVPh5oo715z5DIWAeQlhMDsWXXQV4hwt';
  private static readonly LITE_SIGN_KEY_SALT: string = '185672dd44712f60bb1736df5a377e82';
  private static readonly DEFAULT_UA: string = 'Android15-1070-11083-46-0-DiscoveryDRADProtocol-wifi';
  private static readonly MOBILE_UA: string =
    'Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15';

  private static readonly CRED_SESSION_KEY: string = 'kugou.session.v1';
  private static readonly CRED_MID_KEY: string = 'kugou.mid.v1';
  private static readonly CRED_DFID_KEY: string = 'kugou.dfid.v1';

  private readonly transport: HttpTransport;
  private readonly credentials: AssetCredentialStore;
  private cachedSession?: KugouStoredSession;
  private sessionLoaded: boolean = false;
  private cachedMid: string = '';
  private cachedDfid: string = '-';

  constructor(
    credentials: AssetCredentialStore = new AssetCredentialStore(),
    transport: HttpTransport = defaultHttpTransport
  ) {
    this.credentials = credentials;
    this.transport = transport;
  }

  // MARK: - Signing Helpers (Pure & Static for Unit Testing)

  static signatureAndroid(params: Record<string, string>, body: string = ''): string {
    const sorted = Object.keys(params).sort();
    let joined = '';
    for (let i = 0; i < sorted.length; i++) {
      const k = sorted[i];
      joined += `${k}=${params[k]}`;
    }
    return md5Hex(`${KugouService.LITE_SALT}${joined}${body}${KugouService.LITE_SALT}`);
  }

  static signatureWeb(params: Record<string, string>, body: string = ''): string {
    const sorted = Object.keys(params).sort();
    let joined = '';
    for (let i = 0; i < sorted.length; i++) {
      const k = sorted[i];
      joined += `${k}=${params[k]}`;
    }
    return md5Hex(`${KugouService.WEB_SALT}${joined}${body}${KugouService.WEB_SALT}`);
  }

  static signKey(hash: string, mid: string, userid: string): string {
    return md5Hex(`${hash}${KugouService.LITE_SIGN_KEY_SALT}${KugouService.LITE_APPID}${mid}${userid}`);
  }

  // MARK: - Credentials & Device Identity

  async loadSession(): Promise<KugouStoredSession | undefined> {
    if (!this.sessionLoaded) {
      const raw = await this.credentials.getSecret(KugouService.CRED_SESSION_KEY);
      if (raw !== undefined && raw.length > 0) {
        try {
          const parsed = JSON.parse(raw) as KugouStoredSession;
          if (parsed.token.length > 0 && parsed.userid.length > 0) {
            this.cachedSession = parsed;
          }
        } catch {
          this.cachedSession = undefined;
        }
      }
      this.sessionLoaded = true;
    }
    return this.cachedSession;
  }

  async persistSession(sess: KugouStoredSession): Promise<void> {
    this.cachedSession = sess;
    this.sessionLoaded = true;
    await this.credentials.setSecret(KugouService.CRED_SESSION_KEY, JSON.stringify(sess));
    if (sess.dfid.length > 0 && sess.dfid !== '-') {
      this.cachedDfid = sess.dfid;
      await this.credentials.setSecret(KugouService.CRED_DFID_KEY, sess.dfid);
    }
  }

  async clearSession(): Promise<void> {
    this.cachedSession = undefined;
    this.sessionLoaded = true;
    await this.credentials.removeSecret(KugouService.CRED_SESSION_KEY);
  }

  async saveManualCredentials(raw: string): Promise<KugouStoredSession | undefined> {
    const trimmed = raw.replace(/\r/g, '').replace(/\n/g, '; ').trim();
    if (trimmed.length === 0) {
      await this.clearSession();
      return undefined;
    }
    let token = '';
    let userid = '';
    let nickname = '';
    let avatar = '';
    let dfid = await this.getDeviceDfid();

    if (trimmed.startsWith('{')) {
      const obj = parseJsonObject(trimmed);
      const inner = getObj(obj, 'data') ?? obj;
      token = getStr(inner, 'token');
      userid = getStr(inner, 'userid');
      nickname = getStr(inner, 'nickname', getStr(inner, 'username'));
      avatar = getStr(inner, 'pic');
      const d = getStr(inner, 'dfid');
      if (d.length > 0) { dfid = d; }
    } else {
      const cleaned = trimmed.replace(/^cookie:/i, '').trim();
      const segs = cleaned.split(';');
      for (let i = 0; i < segs.length; i++) {
        const eq = segs[i].indexOf('=');
        if (eq <= 0) { continue; }
        const k = segs[i].substring(0, eq).trim().toLowerCase();
        const v = segs[i].substring(eq + 1).trim();
        if ((k === 'token' || k === 't' || k === 'kugou_api_token') && v.length > 0) { token = v; }
        else if ((k === 'userid' || k === 'uid' || k === 'kugou_userid') && v.length > 0 && v !== '0') { userid = v; }
        else if (k === 'dfid' && v.length > 0) { dfid = v; }
        else if ((k === 'nickname' || k === 'username') && v.length > 0) { nickname = v; }
      }
    }

    if (token.length === 0 || userid.length === 0) { return undefined; }
    const sess: KugouStoredSession = {
      token,
      userid,
      nickname: nickname.length > 0 ? nickname : `酷狗概念版用户 ${userid}`,
      avatarUrl: KugouService.upgradeCover(avatar),
      dfid
    };
    await this.persistSession(sess);
    return sess;
  }

  private async getDeviceMid(): Promise<string> {
    if (this.cachedMid.length > 0) { return this.cachedMid; }
    const saved = await this.credentials.getSecret(KugouService.CRED_MID_KEY);
    if (saved !== undefined && saved.length > 0) {
      this.cachedMid = saved;
      return saved;
    }
    let digits = `${1 + Math.floor(Math.random() * 9)}`;
    for (let i = 0; i < 30; i++) {
      digits += `${Math.floor(Math.random() * 10)}`;
    }
    this.cachedMid = digits;
    await this.credentials.setSecret(KugouService.CRED_MID_KEY, digits);
    return digits;
  }

  private async getDeviceDfid(): Promise<string> {
    const sess = await this.loadSession();
    if (sess !== undefined && sess.dfid.length > 0 && sess.dfid !== '-') {
      return sess.dfid;
    }
    if (this.cachedDfid.length > 0 && this.cachedDfid !== '-') {
      return this.cachedDfid;
    }
    const saved = await this.credentials.getSecret(KugouService.CRED_DFID_KEY);
    if (saved !== undefined && saved.length > 0 && saved !== '-') {
      this.cachedDfid = saved;
      return saved;
    }
    return '-';
  }

  async ensureDeviceDfid(): Promise<string> {
    const cur = await this.getDeviceDfid();
    if (cur.length > 0 && cur !== '-') { return cur; }
    const ts = Math.floor(Date.now() / 1000);
    const mid = await this.getDeviceMid();
    const sess = await this.loadSession();
    const uid = sess?.userid ?? '0';
    const b64Body = base64EncodeString(JSON.stringify({
      mid,
      uuid: '',
      appid: `${KugouService.LITE_APPID}`,
      userid: uid
    }));
    const params: Record<string, string> = {
      'mid': mid,
      'uuid': '',
      'appid': '1014',
      'p.token': '',
      'platid': '4',
      'clientver': '0',
      'clienttime': `${ts}`,
      'userid': uid,
      'dfid': '-'
    };
    params['signature'] = KugouService.signatureWeb(params, b64Body);
    try {
      const resp = await this.transport.request({
        url: KugouService.buildSignedUrl('https://userservice.kugou.com/risk/v1/r_register_dev', params),
        method: 'POST',
        headers: {
          'User-Agent': KugouService.DEFAULT_UA,
          'Content-Type': 'application/x-www-form-urlencoded'
        },
        body: b64Body,
        timeoutMs: 8000
      });
      const json = parseJsonObject(resp.bodyText);
      const newDfid = getStr(getObj(json, 'data'), 'dfid').trim();
      if (newDfid.length > 0 && newDfid !== '-') {
        this.cachedDfid = newDfid;
        await this.credentials.setSecret(KugouService.CRED_DFID_KEY, newDfid);
        if (sess !== undefined) {
          sess.dfid = newDfid;
          await this.persistSession(sess);
        }
        return newDfid;
      }
    } catch {
      // fall through
    }
    return '-';
  }

  // MARK: - QR Login & Account Verification

  async startQRLogin(): Promise<QRStartResponse> {
    try {
      const ts = Math.floor(Date.now() / 1000);
      const mid = await this.getDeviceMid();
      const params: Record<string, string> = {
        'dfid': '-',
        'mid': mid,
        'uuid': '-',
        'appid': '1001',
        'clientver': `${KugouService.LITE_CLIENTVER}`,
        'clienttime': `${ts}`,
        'type': '1',
        'plat': '4',
        'srcappid': `${KugouService.SRC_APPID}`,
        'qrcode_txt': `https://h5.kugou.com/apps/loginQRCode/html/index.html?appid=${KugouService.LITE_APPID}&`
      };
      params['signature'] = KugouService.signatureWeb(params);
      const resp = await this.transport.request({
        url: KugouService.buildSignedUrl('https://login-user.kugou.com/v2/qrcode', params),
        method: 'GET',
        headers: { 'User-Agent': KugouService.DEFAULT_UA },
        timeoutMs: 10000
      });
      const json = parseJsonObject(resp.bodyText);
      const d = getObj(json, 'data');
      const qrcode = getStr(d, 'qrcode');
      const img = getStr(d, 'qrcode_img');
      if (qrcode.length === 0) {
        return { ok: false, error: '酷狗概念版二维码生成失败' };
      }
      return {
        ok: true,
        key: qrcode,
        mode: 'kugou',
        qrUrl: `https://h5.kugou.com/apps/loginQRCode/html/index.html?appid=${KugouService.LITE_APPID}&qrcode=${qrcode}`,
        qrImageBase64: img.length > 0 ? img : undefined,
        message: '请使用「酷狗概念版」App 扫码登录'
      };
    } catch (err) {
      return { ok: false, error: err instanceof Error ? err.message : String(err) };
    }
  }

  async pollQRLogin(key: string): Promise<KugouQrPollOutcome> {
    const ts = Math.floor(Date.now() / 1000);
    const mid = await this.getDeviceMid();
    const params: Record<string, string> = {
      'dfid': '-',
      'mid': mid,
      'uuid': '-',
      'plat': '4',
      'appid': `${KugouService.LITE_APPID}`,
      'clientver': `${KugouService.LITE_CLIENTVER}`,
      'clienttime': `${ts}`,
      'srcappid': `${KugouService.SRC_APPID}`,
      'qrcode': key
    };
    params['signature'] = KugouService.signatureWeb(params);
    const resp = await this.transport.request({
      url: KugouService.buildSignedUrl('https://login-user.kugou.com/v2/get_userinfo_qrcode', params),
      method: 'GET',
      headers: { 'User-Agent': KugouService.DEFAULT_UA },
      timeoutMs: 8000
    });
    const d = getObj(parseJsonObject(resp.bodyText), 'data');
    const status = getInt(d, 'status', 1);
    if (status === 0) {
      return { poll: { ok: true, code: 800, message: '二维码已过期，请重新生成', loggedIn: false } };
    }
    if (status === 2) {
      return { poll: { ok: true, code: 802, message: '已扫码，请在酷狗概念版确认登录', loggedIn: false } };
    }
    if (status === 4) {
      const token = getStr(d, 'token');
      const userid = getStr(d, 'userid');
      if (token.length > 0 && userid.length > 0) {
        const sess: KugouStoredSession = {
          token,
          userid,
          nickname: getStr(d, 'nickname', `酷狗用户 ${userid}`),
          avatarUrl: KugouService.upgradeCover(getStr(d, 'pic')),
          dfid: await this.getDeviceDfid()
        };
        return {
          poll: { ok: true, code: 803, message: '酷狗概念版登录成功', loggedIn: true },
          session: sess
        };
      }
    }
    return { poll: { ok: true, code: 801, message: '等待酷狗概念版扫码…', loggedIn: false } };
  }

  async verifyAccount(): Promise<KugouAccountInfo> {
    const sess = await this.loadSession();
    if (sess === undefined) { return emptyKugouAccount(); }
    const ts = Math.floor(Date.now() / 1000);
    const mid = await this.getDeviceMid();
    const dfid = await this.getDeviceDfid();
    const params: Record<string, string> = {
      'dfid': dfid,
      'mid': mid,
      'uuid': '-',
      'appid': `${KugouService.LITE_APPID}`,
      'clientver': `${KugouService.LITE_CLIENTVER}`,
      'clienttime': `${ts}`,
      'token': sess.token,
      'userid': sess.userid,
      'busi_type': 'concept'
    };
    params['signature'] = KugouService.signatureAndroid(params);

    let isVip = false;
    let vipLabel = '概念版普通账号';
    try {
      const resp = await this.transport.request({
        url: KugouService.buildSignedUrl('https://kugouvip.kugou.com/v1/get_union_vip', params),
        method: 'GET',
        headers: KugouService.androidHeaders(dfid, mid, ts),
        timeoutMs: 8000
      });
      const d = getObj(parseJsonObject(resp.bodyText), 'data');
      const busiList = getObjArray(d, 'busi_vip');
      let activeConcept: JsonObj | undefined = undefined;
      for (let i = 0; i < busiList.length; i++) {
        if (getInt(busiList[i], 'is_vip', 0) === 1) {
          activeConcept = busiList[i];
          break;
        }
      }
      if (getInt(d, 'is_vip', 0) === 1 || getInt(d, 'vip_type', 0) > 0 || activeConcept !== undefined) {
        isVip = true;
        const endTime = getStr(activeConcept, 'vip_end_time', getStr(d, 'vip_end_time')).substring(0, 10);
        vipLabel = endTime.length > 0 ? `概念版 VIP（至 ${endTime}）` : '概念版 VIP';
      }
    } catch {
      // keep logged-in session fallback
    }
    return {
      loggedIn: true,
      userid: sess.userid,
      nickname: sess.nickname,
      avatarUrl: sess.avatarUrl,
      isVip,
      vipLabel,
      message: `${sess.nickname} · ${vipLabel}`
    };
  }

  // MARK: - Home / Detail / Search

  async fetchHome(): Promise<CatalogShelf[]> {
    const res = await Promise.all([
      this.fetchRecommendedPlaylists(14),
      this.fetchOfficialRankCards(12),
      this.fetchRankSongs('8888', 12)
    ]);
    const playlists = res[0];
    const ranks = res[1];
    const hotTracks = res[2];
    const shelves: CatalogShelf[] = [];
    if (playlists.length > 0) {
      shelves.push({ id: 'kg-rec-playlists', title: '酷狗精选歌单', cards: playlists, tracks: [] });
    }
    if (hotTracks.length > 0) {
      shelves.push({ id: 'kg-hot-songs', title: '酷狗 TOP500 热歌', cards: [], tracks: hotTracks });
    }
    if (ranks.length > 0) {
      shelves.push({ id: 'kg-toplists', title: '酷狗官方排行榜', cards: ranks, tracks: [] });
    }
    return shelves;
  }

  private async fetchRecommendedPlaylists(limit: number): Promise<CatalogCard[]> {
    try {
      const resp = await this.transport.request({
        url: 'https://m.kugou.com/plist/index&json=true',
        method: 'GET',
        headers: { 'User-Agent': KugouService.MOBILE_UA },
        timeoutMs: 10000
      });
      const json = parseJsonObject(resp.bodyText);
      const list = getObjArray(getObj(getObj(json, 'plist'), 'list'), 'info').slice(0, limit);
      const out: CatalogCard[] = [];
      for (let i = 0; i < list.length; i++) {
        const item = list[i];
        const sid = getStr(item, 'specialid');
        if (sid.length === 0) { continue; }
        out.push({
          id: sid,
          kind: 'kg-playlist',
          backend: 'kugou',
          title: decodeHtmlEntities(getStr(item, 'specialname')),
          subtitle: decodeHtmlEntities(getStr(item, 'username', '酷狗精选')),
          badge: '精选歌单',
          artworkUrl: KugouService.upgradeCover(getStr(item, 'imgurl'))
        });
      }
      return out;
    } catch {
      return [];
    }
  }

  private async fetchOfficialRankCards(limit: number): Promise<CatalogCard[]> {
    try {
      const resp = await this.transport.request({
        url: 'https://m.kugou.com/rank/list&json=true',
        method: 'GET',
        headers: { 'User-Agent': KugouService.MOBILE_UA },
        timeoutMs: 8000
      });
      const list = getObjArray(getObj(parseJsonObject(resp.bodyText), 'rank'), 'list').slice(0, limit);
      const out: CatalogCard[] = [];
      for (let i = 0; i < list.length; i++) {
        const item = list[i];
        const rid = getStr(item, 'rankid');
        if (rid.length === 0) { continue; }
        out.push({
          id: rid,
          kind: 'kg-rank',
          backend: 'kugou',
          title: decodeHtmlEntities(getStr(item, 'rankname')),
          subtitle: decodeHtmlEntities(getStr(item, 'update_frequency', '官方榜单')),
          badge: '官方榜',
          artworkUrl: KugouService.upgradeCover(getStr(item, 'imgurl', getStr(item, 'banner7url')))
        });
      }
      return out;
    } catch {
      return [];
    }
  }

  private async fetchRankSongs(rankId: string, limit: number): Promise<TrackItem[]> {
    try {
      const resp = await this.transport.request({
        url: `https://m.kugou.com/rank/info/?rankid=${encodeURIComponent(rankId)}&page=1&json=true`,
        method: 'GET',
        headers: { 'User-Agent': KugouService.MOBILE_UA },
        timeoutMs: 8000
      });
      const list = getObjArray(getObj(parseJsonObject(resp.bodyText), 'songs'), 'list').slice(0, limit);
      return KugouService.parseSongList(list);
    } catch {
      return [];
    }
  }

  async fetchDetail(kind: string, id: string, titleHint: string = ''): Promise<CatalogDetail> {
    if (kind === 'kg-rank') {
      const tracks = await this.fetchRankSongs(id, 60);
      return {
        id,
        kind,
        backend: 'kugou',
        title: titleHint.length > 0 ? titleHint : '酷狗排行榜',
        subtitle: `酷狗官方榜 · ${tracks.length} 首`,
        description: '',
        artworkUrl: tracks.length > 0 ? tracks[0].artworkUrl : '',
        tracks
      };
    }
    const resp = await this.transport.request({
      url: `https://m.kugou.com/plist/list/${encodeURIComponent(id)}?json=true`,
      method: 'GET',
      headers: { 'User-Agent': KugouService.MOBILE_UA },
      timeoutMs: 10000
    });
    const json = parseJsonObject(resp.bodyText);
    const info = getObj(getObj(json, 'info'), 'list');
    const tracks = KugouService.parseSongList(getObjArray(getObj(json, 'list'), 'list'));
    return {
      id,
      kind: 'kg-playlist',
      backend: 'kugou',
      title: decodeHtmlEntities(getStr(info, 'specialname', titleHint.length > 0 ? titleHint : '酷狗歌单')),
      subtitle: `${decodeHtmlEntities(getStr(info, 'nickname', '酷狗概念版'))} · ${tracks.length} 首`,
      description: decodeHtmlEntities(getStr(info, 'intro')),
      artworkUrl: KugouService.upgradeCover(getStr(info, 'imgurl', tracks.length > 0 ? tracks[0].artworkUrl : '')),
      tracks
    };
  }

  async fetchArtistProfile(id: string, nameHint: string = ''): Promise<ArtistProfile> {
    const search = await this.searchCatalog(nameHint.length > 0 ? nameHint : id, SearchEntityScope.SONGS_ONLY);
    return {
      id,
      backend: 'kugou',
      name: nameHint.length > 0 ? nameHint : '酷狗艺人',
      avatarUrl: search.songs.length > 0 ? search.songs[0].artworkUrl : '',
      bio: '',
      topTracks: search.songs,
      albums: []
    };
  }

  async fetchAlbumProfile(id: string, titleHint: string = '', artistHint: string = ''): Promise<AlbumProfile> {
    const search = await this.searchCatalog(`${titleHint} ${artistHint}`.trim(), SearchEntityScope.SONGS_ONLY);
    return {
      id,
      backend: 'kugou',
      title: titleHint.length > 0 ? titleHint : '酷狗专辑',
      artist: artistHint,
      releaseDate: '',
      artworkUrl: search.songs.length > 0 ? search.songs[0].artworkUrl : '',
      description: '',
      tracks: search.songs
    };
  }

  async searchCatalog(query: string, scope: SearchEntityScope = SearchEntityScope.ALL): Promise<CatalogSearchBucket> {
    return (await this.searchCatalogWithStatus(query, scope)).bucket;
  }

  async searchCatalogWithStatus(
    query: string,
    scope: SearchEntityScope = SearchEntityScope.ALL
  ): Promise<CatalogSearchSourceUpdate> {
    const q = query.trim();
    if (q.length === 0) {
      return { platform: SearchSourceFilter.KUGOU, bucket: emptySearchBucket(), succeeded: true };
    }
    try {
      const url = buildUrlWithQuery('https://mobilecdn.kugou.com/api/v3/search/song', [
        { key: 'format', value: 'json' },
        { key: 'keyword', value: q },
        { key: 'page', value: '1' },
        { key: 'pagesize', value: '20' },
        { key: 'showtype', value: '1' }
      ]);
      const resp = await this.transport.request({
        url,
        method: 'GET',
        headers: { 'User-Agent': KugouService.MOBILE_UA },
        timeoutMs: 8000
      });
      const list = getObjArray(getObj(parseJsonObject(resp.bodyText), 'data'), 'info');
      const songs = KugouService.parseSongList(list);
      return {
        platform: SearchSourceFilter.KUGOU,
        bucket: { songs, playlists: [], albums: [], artists: [] },
        succeeded: true
      };
    } catch (err) {
      return {
        platform: SearchSourceFilter.KUGOU,
        bucket: emptySearchBucket(),
        succeeded: false,
        errorMessage: err instanceof Error ? err.message : '酷狗搜索失败'
      };
    }
  }

  async fetchUserLibraryOverview(expectedAccountKey?: string): Promise<KugouUserLibraryPayload> {
    const sess = await this.loadSession();
    if (sess === undefined) {
      throw new Error('请先登录酷狗概念版');
    }
    if (expectedAccountKey !== undefined && expectedAccountKey.length > 0 && sess.userid !== expectedAccountKey) {
      throw new Error('酷狗账号已切换');
    }
    const dfid = await this.ensureDeviceDfid();
    const mid = await this.getDeviceMid();
    const ts = Math.floor(Date.now() / 1000);
    const params: Record<string, string> = {
      'dfid': dfid,
      'mid': mid,
      'uuid': '-',
      'appid': `${KugouService.LITE_APPID}`,
      'clientver': `${KugouService.LITE_CLIENTVER}`,
      'clienttime': `${ts}`,
      'token': sess.token,
      'userid': sess.userid,
      'total_ver': '0',
      'type': '1'
    };
    params['signature'] = KugouService.signatureAndroid(params);
    const resp = await this.transport.request({
      url: KugouService.buildSignedUrl('https://gateway.kugou.com/v7/get_all_list', params),
      method: 'GET',
      headers: KugouService.androidHeaders(dfid, mid, ts),
      timeoutMs: 10000
    });
    const info = getObjArray(getObj(parseJsonObject(resp.bodyText), 'data'), 'info');
    let likedGcid = '';
    let likedListId = 2;
    let likedListVer = 0;
    const created: CatalogCard[] = [];
    const collected: CatalogCard[] = [];

    for (let i = 0; i < info.length; i++) {
      const pl = info[i];
      const listId = getInt(pl, 'listid', 0);
      const gcid = getStr(pl, 'global_collection_id');
      const name = decodeHtmlEntities(getStr(pl, 'name'));
      const count = getInt(pl, 'count', 0);
      if (listId === 2 || name === '我喜欢') {
        likedGcid = gcid;
        likedListId = listId > 0 ? listId : 2;
        likedListVer = getInt(pl, 'list_ver', 0);
        continue;
      }
      if (gcid.length === 0 || name.length === 0) { continue; }
      const card: CatalogCard = {
        id: gcid,
        kind: 'kg-playlist',
        backend: 'kugou',
        title: name,
        subtitle: `${count} 首`,
        badge: getInt(pl, 'source', 1) === 1 ? '自建' : '收藏',
        artworkUrl: KugouService.upgradeCover(getStr(pl, 'pic')),
        trackCount: count
      };
      if (getInt(pl, 'source', 1) === 1) {
        created.push(card);
      } else {
        collected.push(card);
      }
    }

    return {
      userid: sess.userid,
      likedGlobalCollectionId: likedGcid,
      likedListId,
      likedListVer,
      likedTracks: [],
      createdPlaylists: created,
      collectedPlaylists: collected,
      isComplete: true
    };
  }

  // MARK: - Audio Stream Resolver (v5/url)

  async resolveStream(track: TrackItem, quality: KugouQuality): Promise<DirectStream | undefined> {
    const stdHash = track.rawId.replace(/^kugou:/i, '').trim().toLowerCase();
    if (stdHash.length === 0) { return undefined; }

    const hqHash = (track.kugouHqHash ?? '').trim().toLowerCase();
    const sqHash = (track.kugouSqHash ?? '').trim().toLowerCase();
    const albumId = parseInt(track.kugouAlbumId ?? '0', 10) || 0;
    const audioId = parseInt(track.kugouAlbumAudioId ?? '0', 10) || 0;

    const candidates: [string, string, string, string, number][] = [];
    if (quality === KugouQuality.FLAC) {
      if (sqHash.length > 0) { candidates.push(['flac', sqHash, 'flac', '无损 FLAC', 900]); }
      if (hqHash.length > 0) { candidates.push(['320', hqHash, 'mp3', 'HQ 320k', 320]); }
      candidates.push(['128', stdHash, 'mp3', '标准 128k', 128]);
    } else if (quality === KugouQuality.MP3_320) {
      if (hqHash.length > 0) { candidates.push(['320', hqHash, 'mp3', 'HQ 320k', 320]); }
      candidates.push(['128', stdHash, 'mp3', '标准 128k', 128]);
    } else {
      candidates.push(['128', stdHash, 'mp3', '标准 128k', 128]);
    }

    for (let i = 0; i < candidates.length; i++) {
      const c = candidates[i];
      const stream = await this.requestV5Url(c[1], c[0], albumId, audioId, false, c[2], c[3], c[4]);
      if (stream !== undefined) { return stream; }
    }
    return this.requestV5Url(stdHash, '128', albumId, audioId, true, 'mp3', '概念版 试听', 128);
  }

  private async requestV5Url(
    hash: string,
    qualityParam: string,
    albumId: number,
    albumAudioId: number,
    freePart: boolean,
    defaultExt: string,
    label: string,
    kbps: number
  ): Promise<DirectStream | undefined> {
    const ts = Math.floor(Date.now() / 1000);
    const mid = await this.getDeviceMid();
    const dfid = await this.getDeviceDfid();
    const sess = await this.loadSession();
    const uidStr = sess?.userid ?? '0';

    const params: Record<string, string> = {
      'dfid': dfid,
      'mid': mid,
      'uuid': '-',
      'appid': `${KugouService.LITE_APPID}`,
      'clientver': '11430',
      'clienttime': `${ts}`,
      'album_id': `${albumId}`,
      'area_code': '1',
      'hash': hash,
      'ssa_flag': 'is_fromtrack',
      'version': '11430',
      'page_id': '967177915',
      'quality': qualityParam,
      'album_audio_id': `${albumAudioId}`,
      'behavior': 'play',
      'pid': '411',
      'cmd': '26',
      'pidversion': '3001',
      'IsFreePart': freePart ? '1' : '0',
      'ppage_id': '356753938,823673182,967485191',
      'cdnBackup': '1',
      'module': ''
    };
    if (sess !== undefined) {
      params['token'] = sess.token;
      params['userid'] = sess.userid;
    }
    params['key'] = KugouService.signKey(hash, mid, uidStr);
    params['signature'] = KugouService.signatureAndroid(params);

    try {
      const headers = KugouService.androidHeaders(dfid, mid, ts);
      headers['x-router'] = 'trackercdn.kugou.com';
      const resp = await this.transport.request({
        url: KugouService.buildSignedUrl('https://gateway.kugou.com/v5/url', params),
        method: 'GET',
        headers,
        timeoutMs: 10000
      });
      const json = parseJsonObject(resp.bodyText);
      const rawUrls = [...asStringArray(json?.['url']), ...asStringArray(json?.['backupUrl'])];
      const validUrls: string[] = [];
      const seen = new Set<string>();
      for (let i = 0; i < rawUrls.length; i++) {
        const trimmed = rawUrls[i].trim();
        const low = trimmed.toLowerCase();
        if (
          trimmed.startsWith('http') &&
          !seen.has(trimmed) &&
          !low.includes('.kgm') &&
          !low.includes('.vpr') &&
          !low.includes('.ogg') &&
          !low.includes('.ape')
        ) {
          seen.add(trimmed);
          validUrls.push(trimmed);
        }
      }
      if (validUrls.length === 0) { return undefined; }

      const ext = getStr(json, 'extName', defaultExt).toLowerCase();
      if (ext === 'kgm' || ext === 'vpr' || ext === 'ogg' || ext === 'ape') {
        return undefined;
      }
      const isTrial = freePart || (hasNonNullField(json, 'hash_offset') && getInt(json, 'priv_status', 1) === 0);
      return {
        url: validUrls[0],
        backupUrls: validUrls.slice(1),
        ext,
        mimeType: mimeTypeForAudioExt(ext),
        qualityLabel: isTrial ? '概念版 试听' : `酷狗 ${label}`,
        bitrateKbps: kbps,
        isTrial,
        headers: { 'User-Agent': KugouService.DEFAULT_UA }
      };
    } catch {
      return undefined;
    }
  }

  // MARK: - Helpers & Parsers

  private static androidHeaders(dfid: string, mid: string, ts: number): Record<string, string> {
    return {
      'User-Agent': KugouService.DEFAULT_UA,
      'dfid': dfid,
      'mid': mid,
      'clienttime': `${ts}`,
      'kg-rc': '1',
      'kg-thash': '5d816a0',
      'kg-rec': '1',
      'kg-rf': 'B9EDA08A64250DEFFBCADDEE00F8F25F'
    };
  }

  private static buildSignedUrl(base: string, params: Record<string, string>): string {
    const keys = Object.keys(params).sort();
    const pairs: HttpQueryPair[] = [];
    for (let i = 0; i < keys.length; i++) {
      pairs.push({ key: keys[i], value: params[keys[i]] });
    }
    return buildUrlWithQuery(base, pairs);
  }

  static upgradeCover(raw: string): string {
    const replaced = raw
      .replace(/\{size\}/g, '480')
      .replace('/custom/150/', '/custom/400/')
      .trim();
    return upgradeHttpsUrl(replaced);
  }

  static parseSongList(arr: JsonObj[]): TrackItem[] {
    const out: TrackItem[] = [];
    for (let i = 0; i < arr.length; i++) {
      const parsed = KugouService.parseSong(arr[i]);
      if (parsed !== undefined) { out.push(parsed); }
    }
    return out;
  }

  static parseSong(v: JsonObj): TrackItem | undefined {
    const hash = getStr(v, 'hash', getStr(v, 'FileHash')).trim().toLowerCase();
    if (hash.length < 16) { return undefined; }

    let title = decodeHtmlEntities(getStr(v, 'songname', getStr(v, 'SongName')));
    let artist = decodeHtmlEntities(getStr(v, 'singername', getStr(v, 'SingerName')));
    const filename = decodeHtmlEntities(getStr(v, 'filename', getStr(v, 'FileName')));
    if ((title.length === 0 || artist.length === 0) && filename.includes(' - ')) {
      const parts = filename.split(' - ');
      if (artist.length === 0) { artist = parts[0].trim(); }
      if (title.length === 0) { title = parts.slice(1).join(' - ').trim(); }
    }
    if (title.length === 0) { return undefined; }

    const hqHash = getStr(v, '320hash', getStr(v, 'HQFileHash')).trim().toLowerCase();
    const sqHash = getStr(v, 'sqhash', getStr(v, 'SQFileHash')).trim().toLowerCase();
    const albumId = getStr(v, 'album_id', getStr(v, 'AlbumID'));
    const mixSongId = getStr(v, 'album_audio_id', getStr(v, 'MixSongID'));
    const dur = getNum(v, 'duration', getNum(v, 'Duration', 0));

    return new TrackItem({
      id: `kugou:${hash}`,
      rawId: hash,
      backend: 'kugou',
      title,
      artist: artist.length > 0 ? artist : '未知艺人',
      album: decodeHtmlEntities(getStr(v, 'album_name', getStr(v, 'AlbumName'))),
      durationSec: dur > 10000 ? Math.round(dur / 1000) : dur,
      artworkUrl: KugouService.upgradeCover(getStr(v, 'trans_param_union_cover', getStr(v, 'imgurl'))),
      albumId: albumId.length > 0 && albumId !== '0' ? albumId : undefined,
      origin: new TrackOrigin('kugou', 'hash', hash).toJSON(),
      kugouHqHash: hqHash.length > 0 ? hqHash : undefined,
      kugouSqHash: sqHash.length > 0 ? sqHash : undefined,
      kugouAlbumId: albumId.length > 0 ? albumId : undefined,
      kugouAlbumAudioId: mixSongId.length > 0 ? mixSongId : undefined
    });
  }
}
