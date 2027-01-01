import {
  AlbumProfile,
  ArtistProfile,
  CatalogCard,
  CatalogDetail,
  CatalogShelf,
  QQQuality,
  SearchEntityScope,
  SearchSourceFilter,
  TrackItem,
  TrackOrigin
} from '../models/TrackModels';
import { calcQqGtk } from '../network/CryptoUtil';
import {
  asStringArray,
  decodeHtmlEntities,
  defaultHttpTransport,
  getInt,
  getNum,
  getObj,
  getObjArray,
  getStr,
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
  emptyQQAccount,
  emptySearchBucket,
  mimeTypeForAudioExt,
  QQAccountInfo
} from './MusicTypes';

export interface QqCookieFields {
  uin: string;
  keyst: string;
  tmeLoginType: string;
}

interface QqRpcCall {
  module: string;
  method: string;
  param: Record<string, Object>;
}

function qqRpc(module: string, method: string, param: Record<string, Object>): QqRpcCall {
  return { module, method, param };
}

export interface QqUserLibraryPayload {
  accountKey: string;
  likedDisstid: string;
  likedDirId: number;
  likedTracks: TrackItem[];
  createdPlaylists: CatalogCard[];
  collectedPlaylists: CatalogCard[];
  isComplete: boolean;
  isCapped: boolean;
}

/**
 * 纯 ArkTS 原生 QQ 音乐直连服务（1:1 移植 iOS `NativeQqService`，按需开启）：
 * - 支持 Cookie 绑定与 `g_tk` / `authst` 校验；
 * - 支持 `musicu.fcg` 首页书架与榜单、登录态与公开 `shc6` 双通道搜索、歌单/榜单/专辑/艺人详情；
 * - 支持个人「我喜欢」与歌单同步、单曲收藏写入及 `CgiGetVkey` 多音质（FLAC / 320k / 128k / M4A）流解析。
 */
export class QqService {
  static readonly REFERER: string = 'https://y.qq.com/';
  static readonly MUSICU_URL: string = 'https://u.y.qq.com/cgi-bin/musicu.fcg';
  static readonly DEFAULT_UA: string =
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';
  private static readonly CRED_COOKIE_KEY: string = 'qq.cookie.v1';

  private readonly transport: HttpTransport;
  private readonly credentials: AssetCredentialStore;
  private cachedCookie: string = '';
  private cookieLoaded: boolean = false;

  constructor(
    credentials: AssetCredentialStore = new AssetCredentialStore(),
    transport: HttpTransport = defaultHttpTransport
  ) {
    this.credentials = credentials;
    this.transport = transport;
  }

  // MARK: - Cookie Persistence & Parsing

  async loadSavedCookie(): Promise<string> {
    if (!this.cookieLoaded) {
      this.cachedCookie = (await this.credentials.getSecret(QqService.CRED_COOKIE_KEY)) ?? '';
      this.cookieLoaded = true;
    }
    return this.cachedCookie;
  }

  async saveCookie(raw: string): Promise<string> {
    const norm = QqService.normalizedCookieHeader(raw);
    this.cachedCookie = norm;
    this.cookieLoaded = true;
    if (norm.length === 0) {
      await this.credentials.removeSecret(QqService.CRED_COOKIE_KEY);
    } else {
      await this.credentials.setSecret(QqService.CRED_COOKIE_KEY, norm);
    }
    return norm;
  }

  async clearCookie(): Promise<void> {
    this.cachedCookie = '';
    this.cookieLoaded = true;
    await this.credentials.removeSecret(QqService.CRED_COOKIE_KEY);
  }

  static parseCookieFields(raw: string): QqCookieFields {
    const map = new Map<string, string>();
    const cleaned = raw.replace(/\r?\n/g, '; ');
    const parts = cleaned.split(';');
    for (let i = 0; i < parts.length; i++) {
      const seg = parts[i].trim();
      const eq = seg.indexOf('=');
      if (eq > 0) {
        const k = seg.substring(0, eq).trim().toLowerCase();
        const v = seg.substring(eq + 1).trim();
        if (v.length > 0) {
          map.set(k, v);
        }
      }
    }
    const rawUin = map.get('uin') ?? map.get('p_uin') ?? map.get('wxuin') ?? '';
    const uin = rawUin.replace(/^[oO]0*/, '').trim();
    const keyst = map.get('qm_keyst') ?? map.get('qqmusic_key') ?? map.get('p_skey') ?? map.get('skey') ?? '';
    const tmeLoginType = map.get('tme_login_type') ?? (map.has('wxuin') ? '1' : '2');
    return { uin, keyst, tmeLoginType };
  }

  static normalizedCookieHeader(raw: string): string {
    const trimmed = raw.trim().replace(/^cookie:/i, '').replace(/\r?\n/g, '; ').trim();
    return trimmed;
  }

  async verifyAccount(rawCookie?: string): Promise<QQAccountInfo> {
    const cookie = rawCookie !== undefined ? QqService.normalizedCookieHeader(rawCookie) : await this.loadSavedCookie();
    const fields = QqService.parseCookieFields(cookie);
    if (fields.uin.length === 0) {
      return emptyQQAccount();
    }
    const hasKey = fields.keyst.length > 0;
    let nick = `QQ ${fields.uin}`;
    let avatar = '';
    try {
      const body: Record<string, Object> = {
        'profile': qqRpc('music.UserProfile.UserProfileServer', 'GetUserProfile', { 'uin': fields.uin })
      };
      const json = await this.qqMusicu(body, cookie, 8000);
      const data = getObj(getObj(json, 'profile'), 'data');
      const base = getObj(data, 'creator') ?? data;
      const fetchedNick = getStr(base, 'nick', getStr(base, 'nickname'));
      if (fetchedNick.length > 0) { nick = decodeHtmlEntities(fetchedNick); }
      avatar = upgradeHttpsUrl(getStr(base, 'headpic', getStr(base, 'avatar')));
    } catch {
      // keep uin fallback
    }
    return {
      loggedIn: hasKey,
      uin: fields.uin,
      nickname: nick,
      avatarUrl: avatar,
      hasKey,
      message: hasKey ? `已连接：${nick}` : `已识别 ${nick}（缺少 qm_keyst）`
    };
  }

  // MARK: - Home / Detail / Search

  async fetchHome(): Promise<CatalogShelf[]> {
    const cookie = await this.loadSavedCookie();
    const body: Record<string, Object> = {
      'rec_square': qqRpc('music.playlist.PlaylistSquare', 'GetRecommendFeed', { 'From': 0, 'Size': 12 }),
      'toplist_all': qqRpc('musicToplist.ToplistInfoServer', 'GetAll', {}),
      'hot_songs': qqRpc('musicToplist.ToplistInfoServer', 'GetDetail', { 'topId': 26, 'offset': 0, 'num': 12 }),
      'new_albums': qqRpc('newalbum.NewAlbumServer', 'get_new_album_info', { 'area': 1, 'sin': 0, 'num': 12 })
    };
    let json: JsonObj;
    try {
      json = await this.qqMusicu(body, cookie);
    } catch {
      return [];
    }

    const shelves: CatalogShelf[] = [];
    const recList = getObjArray(getObj(getObj(json, 'rec_square'), 'data'), 'List').slice(0, 12);
    const recCards: CatalogCard[] = [];
    for (let i = 0; i < recList.length; i++) {
      const basic = getObj(getObj(recList[i], 'Playlist'), 'basic');
      const tid = getStr(basic, 'tid');
      if (tid.length === 0) { continue; }
      const cover = getObj(basic, 'cover');
      recCards.push({
        id: tid,
        kind: 'qq-playlist',
        backend: 'qq',
        title: decodeHtmlEntities(getStr(basic, 'title')),
        subtitle: `by ${decodeHtmlEntities(getStr(getObj(basic, 'creator'), 'nick', 'QQ 音乐达人'))}`,
        badge: '精选歌单',
        artworkUrl: upgradeHttpsUrl(getStr(cover, 'default_url', getStr(cover, 'medium_url')))
      });
    }
    if (recCards.length > 0) {
      shelves.push({ id: 'qq-rec-playlists', title: 'QQ 音乐精选歌单', cards: recCards, tracks: [] });
    }

    const hotRaw = getObjArray(getObj(getObj(json, 'hot_songs'), 'data'), 'songInfoList').slice(0, 12);
    const hotTracks = QqService.parseSongList(hotRaw);
    if (hotTracks.length > 0) {
      shelves.push({ id: 'qq-hot-songs', title: '巅峰热歌榜精选', cards: [], tracks: hotTracks });
    }

    const groups = getObjArray(getObj(getObj(json, 'toplist_all'), 'data'), 'group');
    const charts: CatalogCard[] = [];
    for (let g = 0; g < groups.length && charts.length < 12; g++) {
      const tops = getObjArray(groups[g], 'toplist');
      for (let t = 0; t < tops.length && charts.length < 12; t++) {
        const item = tops[t];
        const topId = getStr(item, 'topId');
        if (topId.length === 0) { continue; }
        charts.push({
          id: topId,
          kind: 'qq-toplist',
          backend: 'qq',
          title: decodeHtmlEntities(getStr(item, 'title')),
          subtitle: decodeHtmlEntities(getStr(item, 'updateTips', getStr(item, 'period', '巅峰榜'))),
          badge: '巅峰榜',
          artworkUrl: upgradeHttpsUrl(getStr(item, 'frontPicUrl', getStr(item, 'headPicUrl')))
        });
      }
    }
    if (charts.length > 0) {
      shelves.push({ id: 'qq-toplists', title: 'QQ 音乐巅峰榜', cards: charts, tracks: [] });
    }

    const albRaw = getObjArray(getObj(getObj(json, 'new_albums'), 'data'), 'albums').slice(0, 12);
    const albCards: CatalogCard[] = [];
    for (let i = 0; i < albRaw.length; i++) {
      const item = albRaw[i];
      const mid = getStr(item, 'mid').trim();
      if (mid.length === 0) { continue; }
      const singers = getObjArray(item, 'singers').map((s: JsonObj) => getStr(s, 'name')).filter((s: string) => s.length > 0);
      albCards.push({
        id: mid,
        kind: 'qq-album',
        backend: 'qq',
        title: decodeHtmlEntities(getStr(item, 'name')),
        subtitle: decodeHtmlEntities(singers.length > 0 ? singers.join(' / ') : 'QQ 音乐新碟'),
        badge: '新碟',
        artworkUrl: QqService.albumCover(mid)
      });
    }
    if (albCards.length > 0) {
      shelves.push({ id: 'qq-new-albums', title: '新碟首发', cards: albCards, tracks: [] });
    }

    return shelves;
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
      return { platform: SearchSourceFilter.QQ, bucket: emptySearchBucket(), succeeded: true };
    }
    const cookie = await this.loadSavedCookie();
    let songs: TrackItem[] = [];
    let artists: CatalogCard[] = [];
    let albums: CatalogCard[] = [];
    let playlists: CatalogCard[] = [];
    let succeeded = false;

    const body: Record<string, Object> = {
      's_song': qqRpc('music.search.SearchCgiService', 'DoSearchForQQMusicDesktop', {
        'query': q, 'search_type': 0, 'num_per_page': 20, 'page_num': 1, 'grp': 1
      })
    };
    if (scope !== SearchEntityScope.SONGS_ONLY) {
      body['s_art'] = qqRpc('music.search.SearchCgiService', 'DoSearchForQQMusicDesktop', {
        'query': q, 'search_type': 1, 'num_per_page': 8, 'page_num': 1
      });
    }
    if (scope === SearchEntityScope.ALL) {
      body['s_alb'] = qqRpc('music.search.SearchCgiService', 'DoSearchForQQMusicDesktop', {
        'query': q, 'search_type': 2, 'num_per_page': 10, 'page_num': 1, 'grp': 1
      });
      body['s_pl'] = qqRpc('music.search.SearchCgiService', 'DoSearchForQQMusicDesktop', {
        'query': q, 'search_type': 3, 'num_per_page': 10, 'page_num': 1
      });
    }

    try {
      const json = await this.qqMusicu(body, cookie, 7000);
      succeeded = true;
      const songList = getObjArray(getObj(getObj(getObj(json, 's_song'), 'data'), 'body'), 'song');
      const songItems = getObjArray(getObj(getObj(getObj(getObj(json, 's_song'), 'data'), 'body'), 'song'), 'list');
      songs = QqService.parseSongList(songItems.length > 0 ? songItems : songList);

      const artList = getObjArray(getObj(getObj(getObj(getObj(json, 's_art'), 'data'), 'body'), 'singer'), 'list');
      for (let i = 0; i < artList.length; i++) {
        const a = artList[i];
        const mid = getStr(a, 'singerMID', getStr(a, 'singerMid'));
        const name = decodeHtmlEntities(getStr(a, 'singerName'));
        if (mid.length === 0 || name.length === 0) { continue; }
        artists.push({
          id: mid,
          kind: 'qq-artist',
          backend: 'qq',
          title: name,
          subtitle: 'QQ 音乐艺人',
          badge: '艺人',
          artworkUrl: upgradeHttpsUrl(getStr(a, 'singerPic', QqService.singerCover(mid)))
        });
      }

      const albList = getObjArray(getObj(getObj(getObj(getObj(json, 's_alb'), 'data'), 'body'), 'album'), 'list');
      for (let i = 0; i < albList.length; i++) {
        const al = albList[i];
        const mid = getStr(al, 'albumMID', getStr(al, 'albumMid'));
        if (mid.length === 0) { continue; }
        albums.push({
          id: mid,
          kind: 'qq-album',
          backend: 'qq',
          title: decodeHtmlEntities(getStr(al, 'albumName')),
          subtitle: decodeHtmlEntities(getStr(al, 'singerName', 'QQ 音乐专辑')),
          badge: '专辑',
          artworkUrl: upgradeHttpsUrl(getStr(al, 'albumPic', QqService.albumCover(mid)))
        });
      }

      const plList = getObjArray(getObj(getObj(getObj(getObj(json, 's_pl'), 'data'), 'body'), 'songlist'), 'list');
      for (let i = 0; i < plList.length; i++) {
        const pl = plList[i];
        const dissid = getStr(pl, 'dissid');
        if (dissid.length === 0) { continue; }
        playlists.push({
          id: dissid,
          kind: 'qq-playlist',
          backend: 'qq',
          title: decodeHtmlEntities(getStr(pl, 'dissname')),
          subtitle: decodeHtmlEntities(getStr(getObj(pl, 'creator'), 'name', 'QQ 音乐歌单')),
          badge: '歌单',
          artworkUrl: upgradeHttpsUrl(getStr(pl, 'imgurl'))
        });
      }
    } catch {
      // Fall back to public shc6 endpoint for songs
    }

    if (songs.length === 0) {
      const pubSongs = await this.fetchPublicSearchSongs(q);
      if (pubSongs.length > 0) {
        songs = pubSongs;
        succeeded = true;
      }
    }

    return {
      platform: SearchSourceFilter.QQ,
      bucket: { songs, playlists, albums, artists },
      succeeded,
      errorMessage: succeeded ? undefined : 'QQ 音乐搜索失败'
    };
  }

  private async fetchPublicSearchSongs(query: string): Promise<TrackItem[]> {
    const encoded = encodeURIComponent(query);
    const urls = [
      `https://shc6.y.qq.com/soso/fcgi-bin/client_search_cp?p=1&n=20&w=${encoded}&format=json`,
      `https://c.y.qq.com/soso/fcgi-bin/client_search_cp?p=1&n=20&w=${encoded}&format=json`
    ];
    for (let i = 0; i < urls.length; i++) {
      try {
        const resp = await this.transport.request({
          url: urls[i],
          method: 'GET',
          headers: { 'User-Agent': QqService.DEFAULT_UA, 'Referer': QqService.REFERER },
          timeoutMs: 6000
        });
        const obj = QqService.decodeQQJsonObject(resp.bodyText);
        const list = getObjArray(getObj(getObj(obj, 'data'), 'song'), 'list');
        const parsed = QqService.parseSongList(list);
        if (parsed.length > 0) { return parsed; }
      } catch {
        // try next endpoint
      }
    }
    return [];
  }

  async fetchDetail(kind: string, id: string, titleHint: string = ''): Promise<CatalogDetail> {
    const cookie = await this.loadSavedCookie();
    if (kind === 'qq-toplist') {
      const topId = parseInt(id, 10) || 26;
      const json = await this.qqMusicu({
        'detail': qqRpc('musicToplist.ToplistInfoServer', 'GetDetail', {
          'topId': topId, 'offset': 0, 'num': 60
        })
      }, cookie);
      const data = getObj(getObj(json, 'detail'), 'data');
      const info = getObj(data, 'data');
      const tracks = QqService.parseSongList(getObjArray(data, 'songInfoList'));
      return {
        id,
        kind,
        backend: 'qq',
        title: decodeHtmlEntities(getStr(info, 'title', titleHint.length > 0 ? titleHint : 'QQ 音乐巅峰榜')),
        subtitle: decodeHtmlEntities(getStr(info, 'updateTips', `${tracks.length} 首`)),
        description: decodeHtmlEntities(getStr(info, 'intro')),
        artworkUrl: upgradeHttpsUrl(getStr(info, 'frontPicUrl', tracks.length > 0 ? tracks[0].artworkUrl : '')),
        tracks
      };
    }
    if (kind === 'qq-album') {
      const json = await this.qqMusicu({
        'detail': qqRpc('music.musichallAlbum.AlbumSongList', 'GetAlbumSongList', {
          'albumMid': id, 'begin': 0, 'num': 80, 'order': 2
        })
      }, cookie);
      const list = getObjArray(getObj(getObj(json, 'detail'), 'data'), 'songList');
      const songObjs: JsonObj[] = [];
      for (let i = 0; i < list.length; i++) {
        const s = getObj(list[i], 'songInfo') ?? list[i];
        songObjs.push(s);
      }
      const tracks = QqService.parseSongList(songObjs);
      return {
        id,
        kind,
        backend: 'qq',
        title: titleHint.length > 0 ? titleHint : (tracks.length > 0 ? tracks[0].album : 'QQ 音乐专辑'),
        subtitle: tracks.length > 0 ? tracks[0].artist : 'QQ 音乐专辑',
        description: '',
        artworkUrl: QqService.albumCover(id),
        tracks
      };
    }
    if (kind === 'qq-artist') {
      const prof = await this.fetchArtistProfile(id, titleHint);
      return {
        id: prof.id,
        kind,
        backend: 'qq',
        title: prof.name,
        subtitle: `QQ 音乐艺人 · ${prof.topTracks.length} 首`,
        description: prof.bio,
        artworkUrl: prof.avatarUrl,
        tracks: prof.topTracks
      };
    }

    // qq-playlist
    const disstid = parseInt(id, 10) || 0;
    const json = await this.qqMusicu({
      'detail': qqRpc('music.srfDissInfo.aiDissInfo', 'uniform_get_Dissinfo', {
        'disstid': disstid, 'song_begin': 0, 'song_num': 120, 'onlysonglist': 0
      })
    }, cookie);
    const data = getObj(getObj(json, 'detail'), 'data');
    const dirinfo = getObj(data, 'dirinfo');
    const tracks = QqService.parseSongList(getObjArray(data, 'songlist'));
    return {
      id,
      kind: 'qq-playlist',
      backend: 'qq',
      title: decodeHtmlEntities(getStr(dirinfo, 'title', titleHint.length > 0 ? titleHint : 'QQ 音乐歌单')),
      subtitle: `${decodeHtmlEntities(getStr(getObj(dirinfo, 'creator'), 'nick', 'QQ 音乐'))} · ${tracks.length} 首`,
      description: decodeHtmlEntities(getStr(dirinfo, 'desc')),
      artworkUrl: upgradeHttpsUrl(getStr(dirinfo, 'picurl', tracks.length > 0 ? tracks[0].artworkUrl : '')),
      tracks
    };
  }

  async fetchArtistProfile(mid: string, nameHint: string = ''): Promise<ArtistProfile> {
    const cookie = await this.loadSavedCookie();
    const json = await this.qqMusicu({
      'songs': qqRpc('musichall.song_list_server', 'GetSingerSongList', {
        'singerMid': mid, 'begin': 0, 'num': 30, 'order': 1
      })
    }, cookie);
    const list = getObjArray(getObj(getObj(json, 'songs'), 'data'), 'songList');
    const songObjs: JsonObj[] = [];
    for (let i = 0; i < list.length; i++) {
      songObjs.push(getObj(list[i], 'songInfo') ?? list[i]);
    }
    const topTracks = QqService.parseSongList(songObjs);
    return {
      id: mid,
      backend: 'qq',
      name: nameHint.length > 0 ? nameHint : (topTracks.length > 0 ? topTracks[0].artist : 'QQ 音乐艺人'),
      avatarUrl: QqService.singerCover(mid),
      bio: '',
      topTracks,
      albums: []
    };
  }

  async fetchAlbumProfile(mid: string, titleHint: string = '', artistHint: string = ''): Promise<AlbumProfile> {
    const detail = await this.fetchDetail('qq-album', mid, titleHint);
    return {
      id: mid,
      backend: 'qq',
      title: detail.title,
      artist: detail.subtitle.length > 0 ? detail.subtitle : artistHint,
      releaseDate: '',
      artworkUrl: detail.artworkUrl,
      description: detail.description,
      tracks: detail.tracks
    };
  }

  async fetchUserLibraryOverview(expectedAccountKey?: string): Promise<QqUserLibraryPayload> {
    const cookie = await this.loadSavedCookie();
    const fields = QqService.parseCookieFields(cookie);
    if (fields.uin.length === 0 || fields.keyst.length === 0) {
      throw new Error('请先在设置中绑定 QQ 音乐 Cookie');
    }
    if (expectedAccountKey !== undefined && expectedAccountKey.length > 0 && fields.uin !== expectedAccountKey) {
      throw new Error('QQ 音乐账号已切换');
    }

    const resp = await this.transport.request({
      url: `https://c.y.qq.com/rsc/fcgi-bin/fcg_get_profile_homepage.fcg?cid=205360838&ct=20&userid=${fields.uin}&reqfrom=1&reqtype=0&format=json`,
      method: 'GET',
      headers: {
        'User-Agent': QqService.DEFAULT_UA,
        'Referer': QqService.REFERER,
        'Cookie': cookie
      },
      timeoutMs: 10000
    });
    const root = QqService.decodeQQJsonObject(resp.bodyText);
    const data = getObj(root, 'data');
    const mymusic = getObjArray(data, 'mymusic');
    let likedDisstid = '';
    if (mymusic.length > 0) {
      likedDisstid = getStr(mymusic[0], 'id');
    }

    const createdPlaylists: CatalogCard[] = [];
    const rawDiss = getObjArray(getObj(data, 'mydiss'), 'list');
    for (let i = 0; i < rawDiss.length; i++) {
      const d = rawDiss[i];
      const did = getStr(d, 'dissid');
      if (did.length === 0 || did === likedDisstid) { continue; }
      createdPlaylists.push({
        id: did,
        kind: 'qq-playlist',
        backend: 'qq',
        title: decodeHtmlEntities(getStr(d, 'title')),
        subtitle: decodeHtmlEntities(getStr(d, 'subtitle', 'QQ 自建歌单')),
        badge: '自建',
        artworkUrl: upgradeHttpsUrl(getStr(d, 'picurl'))
      });
    }

    let likedTracks: TrackItem[] = [];
    if (likedDisstid.length > 0) {
      try {
        const detail = await this.fetchDetail('qq-playlist', likedDisstid, 'QQ 音乐 · 我喜欢');
        likedTracks = detail.tracks;
      } catch {
        // leave empty
      }
    }

    return {
      accountKey: fields.uin,
      likedDisstid,
      likedDirId: 201,
      likedTracks,
      createdPlaylists,
      collectedPlaylists: [],
      isComplete: likedDisstid.length > 0,
      isCapped: false
    };
  }

  async setSongFavorite(track: TrackItem, like: boolean, likedDirId: number = 201): Promise<boolean> {
    const cookie = await this.loadSavedCookie();
    const fields = QqService.parseCookieFields(cookie);
    if (fields.uin.length === 0 || fields.keyst.length === 0) {
      throw new Error('请先绑定 QQ 音乐账号');
    }
    const numericId = (track.qqSongId ?? '').trim();
    if (!/^\d+$/.test(numericId)) {
      throw new Error('缺少 QQ 音乐数字歌曲 ID');
    }
    const gtk = calcQqGtk(fields.keyst);
    const url = like
      ? 'https://c.y.qq.com/splcloud/fcgi-bin/fcg_music_add2songdir.fcg?g_tk=' + gtk
      : 'https://c.y.qq.com/qzone/fcg-bin/fcg_music_delbatchsong.fcg?g_tk=' + gtk;
    const body = like
      ? `loginUin=${fields.uin}&hostUin=0&format=json&inCharset=utf8&outCharset=utf-8&platform=yqq.post&needNewCode=0&uin=${fields.uin}&midlist=${encodeURIComponent(track.rawId)}&typelist=13&dirid=${likedDirId}&addtype=&formsender=4&source=153&r2=0&r3=1&utf8=1&g_tk=${gtk}`
      : `loginUin=${fields.uin}&hostUin=0&format=json&inCharset=utf8&outCharset=utf-8&platform=yqq.post&needNewCode=0&uin=${fields.uin}&dirid=${likedDirId}&ids=${numericId}&source=103&types=3&formsender=4&flag=2&utf8=1&from=3&g_tk=${gtk}`;

    const resp = await this.transport.request({
      url,
      method: 'POST',
      headers: {
        'User-Agent': QqService.DEFAULT_UA,
        'Referer': QqService.REFERER,
        'Origin': 'https://y.qq.com',
        'Content-Type': 'application/x-www-form-urlencoded; charset=UTF-8',
        'Cookie': cookie
      },
      body,
      timeoutMs: 10000
    });
    const obj = QqService.decodeQQJsonObject(resp.bodyText);
    if (getInt(obj, 'code', -1) === 0) {
      return true;
    }
    throw new Error(getStr(obj, 'msg', 'QQ 音乐收藏写入被拒绝'));
  }

  // MARK: - Audio Stream Resolver (CgiGetVkey)

  async resolveStream(
    rawSongMid: string,
    mediaMidOpt: string | undefined,
    quality: QQQuality
  ): Promise<DirectStream | undefined> {
    const songMid = rawSongMid.replace(/^(?:qq-song:|qq:)/i, '').trim();
    if (songMid.length === 0) { return undefined; }
    const mediaMid = (mediaMidOpt !== undefined && mediaMidOpt.trim().length > 0) ? mediaMidOpt.trim() : songMid;
    const cookie = await this.loadSavedCookie();
    const fields = QqService.parseCookieFields(cookie);
    const uinParam = fields.uin.length === 0 ? '0' : fields.uin;

    let chain: [string, string, string, number][];
    if (quality === QQQuality.FLAC) {
      chain = [['F000', 'flac', '无损 FLAC', 900], ['M800', 'mp3', 'HQ 320k', 320], ['M500', 'mp3', '标准 128k', 128], ['C400', 'm4a', 'M4A 标准', 96]];
    } else if (quality === QQQuality.MP3_320) {
      chain = [['M800', 'mp3', 'HQ 320k', 320], ['M500', 'mp3', '标准 128k', 128], ['C400', 'm4a', 'M4A 标准', 96]];
    } else if (quality === QQQuality.MP3_128) {
      chain = [['M500', 'mp3', '标准 128k', 128], ['C400', 'm4a', 'M4A 标准', 96]];
    } else {
      chain = [['C400', 'm4a', 'M4A 标准', 96]];
    }

    for (let i = 0; i < chain.length; i++) {
      const filename = `${chain[i][0]}${mediaMid}.${chain[i][1]}`;
      const stream = await this.requestVkeyStream(songMid, uinParam, filename, chain[i][1], chain[i][2], chain[i][3], cookie);
      if (stream !== undefined) { return stream; }
    }
    return this.requestVkeyStream(songMid, uinParam, undefined, 'm4a', 'M4A 标准', 96, cookie);
  }

  private async requestVkeyStream(
    songMid: string,
    uin: string,
    filename: string | undefined,
    ext: string,
    label: string,
    kbps: number,
    cookie: string
  ): Promise<DirectStream | undefined> {
    const normCookie = QqService.normalizedCookieHeader(cookie);
    const fields = QqService.parseCookieFields(normCookie);
    const param: Record<string, Object> = {
      'guid': fields.uin.length === 0 ? '542516244' : fields.uin,
      'songmid': [songMid],
      'songtype': [0],
      'uin': uin,
      'loginflag': 1,
      'platform': '20'
    };
    if (filename !== undefined) {
      param['filename'] = [filename];
    }

    const modes: boolean[] = [true, false];
    for (let m = 0; m < modes.length; m++) {
      const payload: Record<string, Object> = {
        'comm': this.makeComm(fields, modes[m]),
        'req_0': qqRpc('vkey.GetVkeyServer', 'CgiGetVkey', param)
      };
      try {
        const vj = await this.rawPostJson(QqService.MUSICU_URL, payload, normCookie, 8000);
        const data = getObj(getObj(vj, 'req_0'), 'data');
        const infoArr = getObjArray(data, 'midurlinfo');
        if (infoArr.length === 0) { continue; }
        const purl = getStr(infoArr[0], 'purl').trim();
        if (purl.length === 0) { continue; }
        const sips = asStringArray(data !== undefined ? data['sip'] : undefined);
        let sip = 'https://ws.stream.qqmusic.qq.com/';
        for (let s = 0; s < sips.length; s++) {
          if (sips[s].startsWith('http')) { sip = sips[s]; break; }
        }
        const fullUrl = upgradeHttpsUrl(purl.startsWith('http') ? purl : `${sip}${purl}`);
        const headers: Record<string, string> = {
          'User-Agent': QqService.DEFAULT_UA,
          'Referer': QqService.REFERER
        };
        if (normCookie.length > 0) { headers['Cookie'] = normCookie; }
        return {
          url: fullUrl,
          backupUrls: [],
          ext,
          mimeType: mimeTypeForAudioExt(ext),
          qualityLabel: label,
          bitrateKbps: kbps,
          isTrial: false,
          headers
        };
      } catch {
        // try next channel
      }
    }
    return undefined;
  }

  // MARK: - Internal Helpers & Parsers

  private makeComm(fields: QqCookieFields, webMode: boolean): Record<string, Object> {
    const gtk = fields.keyst.length === 0 ? 5381 : calcQqGtk(fields.keyst);
    const comm: Record<string, Object> = webMode
      ? { 'ct': 24, 'cv': 0, 'format': 'json', 'platform': 'yqq', 'tmeAppID': 'qqmusic', 'g_tk': gtk }
      : { 'ct': 11, 'cv': 13050008, 'v': 13050008, 'os_ver': '12', 'phonetype': '0', 'devicelevel': '31', 'tmeAppID': 'qqmusic', 'g_tk': gtk };
    if (fields.uin.length > 0) { comm['uin'] = fields.uin; }
    if (fields.keyst.length > 0) { comm['authst'] = fields.keyst; }
    if (fields.tmeLoginType.length > 0) { comm['tmeLoginType'] = fields.tmeLoginType; }
    return comm;
  }

  private async qqMusicu(bodyObj: Record<string, Object>, cookie: string, timeoutMs: number = 10000): Promise<JsonObj> {
    const normCookie = QqService.normalizedCookieHeader(cookie);
    const fields = QqService.parseCookieFields(normCookie);
    bodyObj['comm'] = this.makeComm(fields, false);
    return this.rawPostJson(QqService.MUSICU_URL, bodyObj, normCookie, timeoutMs);
  }

  private async rawPostJson(
    url: string,
    bodyObj: Record<string, Object>,
    cookie: string,
    timeoutMs: number
  ): Promise<JsonObj> {
    const headers: Record<string, string> = {
      'User-Agent': QqService.DEFAULT_UA,
      'Referer': QqService.REFERER,
      'Origin': 'https://y.qq.com',
      'Content-Type': 'application/json'
    };
    if (cookie.length > 0) { headers['Cookie'] = cookie; }
    const resp = await this.transport.request({
      url,
      method: 'POST',
      headers,
      body: JSON.stringify(bodyObj),
      timeoutMs
    });
    if (resp.statusCode < 200 || resp.statusCode >= 300) {
      throw new Error(`QQ HTTP ${resp.statusCode}`);
    }
    const obj = parseJsonObject(resp.bodyText);
    if (obj === undefined) {
      throw new Error('QQ JSON 解析失败');
    }
    return obj;
  }

  static decodeQQJsonObject(rawText: string): JsonObj | undefined {
    const direct = parseJsonObject(rawText);
    if (direct !== undefined) { return direct; }
    const trimmed = rawText.trim();
    const first = trimmed.indexOf('{');
    const last = trimmed.lastIndexOf('}');
    if (first >= 0 && last > first) {
      return parseJsonObject(trimmed.substring(first, last + 1));
    }
    return undefined;
  }

  static albumCover(albumMid: string): string {
    const m = albumMid.trim();
    if (m.length === 0) { return ''; }
    return `https://y.gtimg.cn/music/photo_new/T002R500x500M000${m}.jpg`;
  }

  static singerCover(singerMid: string): string {
    const m = singerMid.trim();
    if (m.length === 0) { return ''; }
    return `https://y.gtimg.cn/music/photo_new/T001R500x500M000${m}.jpg`;
  }

  static parseSongList(arr: JsonObj[]): TrackItem[] {
    const out: TrackItem[] = [];
    for (let i = 0; i < arr.length; i++) {
      const parsed = QqService.parseSong(arr[i]);
      if (parsed !== undefined) { out.push(parsed); }
    }
    return out;
  }

  static parseSong(v: JsonObj): TrackItem | undefined {
    const songMid = getStr(v, 'mid', getStr(v, 'songmid')).trim();
    const songId = getStr(v, 'id', getStr(v, 'songid')).trim();
    const title = decodeHtmlEntities(getStr(v, 'title', getStr(v, 'name', getStr(v, 'songname'))));
    if (songMid.length === 0 || title.length === 0) { return undefined; }

    const singers = getObjArray(v, 'singer');
    const artistNames: string[] = [];
    let artistId: string | undefined = undefined;
    for (let i = 0; i < singers.length; i++) {
      const n = decodeHtmlEntities(getStr(singers[i], 'name'));
      if (n.length > 0) { artistNames.push(n); }
      if (i === 0) {
        const smid = getStr(singers[i], 'mid');
        if (smid.length > 0) { artistId = smid; }
      }
    }

    const albumObj = getObj(v, 'album');
    const albumName = decodeHtmlEntities(getStr(albumObj, 'name', getStr(v, 'albumname')));
    const albumMid = getStr(albumObj, 'mid', getStr(v, 'albummid')).trim();
    const fileObj = getObj(v, 'file');
    const mediaMid = getStr(fileObj, 'media_mid', getStr(v, 'strMediaMid', songMid)).trim();
    const durSec = getNum(v, 'interval', 0);

    return new TrackItem({
      id: `qq:${songMid}`,
      rawId: songMid,
      mediaMid: mediaMid.length > 0 ? mediaMid : songMid,
      qqSongId: /^\d+$/.test(songId) ? songId : undefined,
      backend: 'qq',
      title,
      artist: artistNames.length > 0 ? artistNames.join(' / ') : '未知艺人',
      album: albumName,
      durationSec: durSec,
      artworkUrl: albumMid.length > 0 ? QqService.albumCover(albumMid) : '',
      artistId,
      albumId: albumMid.length > 0 ? albumMid : undefined,
      origin: new TrackOrigin('qq', 'song_mid', songMid).toJSON()
    });
  }
}
