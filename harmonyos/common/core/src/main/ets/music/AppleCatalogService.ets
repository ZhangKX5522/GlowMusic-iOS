import {
  AlbumProfile,
  ArtistProfile,
  CatalogCard,
  SearchEntityScope,
  SearchSourceFilter,
  StorefrontCode,
  TrackItem,
  TrackOrigin
} from '../models/TrackModels';
import {
  buildUrlWithQuery,
  defaultHttpTransport,
  getInt,
  getNum,
  getObjArray,
  getStr,
  HttpTransport,
  JsonObj,
  parseJsonObject,
  upgradeHttpsUrl
} from '../network/HttpClient';
import {
  CatalogSearchBucket,
  CatalogSearchSourceUpdate,
  emptySearchBucket
} from './MusicTypes';

/**
 * 公开 Apple Music / iTunes 目录搜索与元数据服务（仅在设置手动开启「Apple Music 搜索」后生效）。
 */
export class AppleCatalogService {
  private readonly transport: HttpTransport;

  constructor(transport: HttpTransport = defaultHttpTransport) {
    this.transport = transport;
  }

  async searchCatalog(
    query: string,
    storefront: StorefrontCode,
    scope: SearchEntityScope = SearchEntityScope.ALL
  ): Promise<CatalogSearchBucket> {
    return (await this.searchCatalogWithStatus(query, storefront, scope)).bucket;
  }

  async searchCatalogWithStatus(
    query: string,
    storefront: StorefrontCode,
    scope: SearchEntityScope = SearchEntityScope.ALL
  ): Promise<CatalogSearchSourceUpdate> {
    const q = query.trim();
    if (q.length === 0) {
      return { platform: SearchSourceFilter.ITUNES, bucket: emptySearchBucket(), succeeded: true };
    }
    const cc = storefront.toLowerCase();
    const needAlbums = scope === SearchEntityScope.ALL;
    const needArtists = scope === SearchEntityScope.ALL || scope === SearchEntityScope.SONGS_AND_ARTISTS;

    const results = await Promise.all([
      this.searchEntity(q, 'song', 20, cc),
      needAlbums ? this.searchEntity(q, 'album', 12, cc) : Promise.resolve([] as JsonObj[]),
      needArtists ? this.searchEntity(q, 'musicArtist', 8, cc) : Promise.resolve([] as JsonObj[])
    ]);

    const songs: TrackItem[] = [];
    for (let i = 0; i < results[0].length; i++) {
      const parsed = AppleCatalogService.parseSong(results[0][i], cc);
      if (parsed !== undefined) { songs.push(parsed); }
    }
    const albums: CatalogCard[] = [];
    for (let i = 0; i < results[1].length; i++) {
      const parsed = AppleCatalogService.parseAlbumCard(results[1][i]);
      if (parsed !== undefined) { albums.push(parsed); }
    }
    const artists: CatalogCard[] = [];
    for (let i = 0; i < results[2].length; i++) {
      const parsed = AppleCatalogService.parseArtistCard(results[2][i]);
      if (parsed !== undefined) { artists.push(parsed); }
    }

    return {
      platform: SearchSourceFilter.ITUNES,
      bucket: { songs, playlists: [], albums, artists },
      succeeded: songs.length > 0 || albums.length > 0 || artists.length > 0
    };
  }

  async fetchArtistProfile(id: string, nameHint: string, storefront: StorefrontCode): Promise<ArtistProfile> {
    const cc = storefront.toLowerCase();
    const cleanId = id.replace(/^(?:itunes:|apple:)/i, '').trim();
    const res = await Promise.all([
      this.lookupEntity(cleanId, 'song', 30, cc),
      this.lookupEntity(cleanId, 'album', 30, cc)
    ]);
    const topTracks: TrackItem[] = [];
    for (let i = 0; i < res[0].length; i++) {
      if (getStr(res[0][i], 'wrapperType') === 'track' && getStr(res[0][i], 'kind') === 'song') {
        const t = AppleCatalogService.parseSong(res[0][i], cc);
        if (t !== undefined) { topTracks.push(t); }
      }
    }
    const albums: CatalogCard[] = [];
    for (let i = 0; i < res[1].length; i++) {
      if (getStr(res[1][i], 'wrapperType') === 'collection') {
        const c = AppleCatalogService.parseAlbumCard(res[1][i]);
        if (c !== undefined) { albums.push(c); }
      }
    }
    return {
      id: cleanId,
      backend: 'itunes',
      name: nameHint.length > 0 ? nameHint : (topTracks.length > 0 ? topTracks[0].artist : 'Apple Music 艺人'),
      avatarUrl: albums.length > 0 ? albums[0].artworkUrl : (topTracks.length > 0 ? topTracks[0].artworkUrl : ''),
      bio: '',
      topTracks,
      albums
    };
  }

  async fetchAlbumProfile(
    id: string,
    titleHint: string,
    artistHint: string,
    storefront: StorefrontCode
  ): Promise<AlbumProfile> {
    const cc = storefront.toLowerCase();
    const cleanId = id.replace(/^(?:itunes:|apple:)/i, '').trim();
    const rows = await this.lookupEntity(cleanId, 'song', 100, cc);
    let title = titleHint;
    let artist = artistHint;
    let artworkUrl = '';
    let releaseDate = '';
    const tracks: TrackItem[] = [];
    for (let i = 0; i < rows.length; i++) {
      const r = rows[i];
      if (getStr(r, 'wrapperType') === 'collection') {
        title = getStr(r, 'collectionName', title);
        artist = getStr(r, 'artistName', artist);
        artworkUrl = AppleCatalogService.upgradeArtwork(getStr(r, 'artworkUrl100'));
        releaseDate = getStr(r, 'releaseDate').substring(0, 10);
      } else if (getStr(r, 'wrapperType') === 'track' && getStr(r, 'kind') === 'song') {
        const t = AppleCatalogService.parseSong(r, cc);
        if (t !== undefined) { tracks.push(t); }
      }
    }
    return {
      id: cleanId,
      backend: 'itunes',
      title: title.length > 0 ? title : 'Apple Music 专辑',
      artist,
      releaseDate,
      artworkUrl,
      description: '',
      tracks
    };
  }

  static upgradeArtwork(raw: string): string {
    const https = upgradeHttpsUrl(raw);
    if (https.length === 0) { return ''; }
    return https.replace(/\d+x\d+bb\./i, '600x600bb.');
  }

  static parseSong(item: JsonObj, storefront: string): TrackItem | undefined {
    const trackId = getStr(item, 'trackId').trim();
    const title = getStr(item, 'trackName').trim();
    if (trackId.length === 0 || title.length === 0) { return undefined; }
    const artist = getStr(item, 'artistName', '未知艺人').trim();
    const durMs = getNum(item, 'trackTimeMillis', 0);
    return new TrackItem({
      id: `itunes:${trackId}`,
      rawId: trackId,
      backend: 'itunes',
      title,
      artist,
      album: getStr(item, 'collectionName').trim(),
      durationSec: durMs > 0 ? Math.round(durMs / 1000) : 0,
      artworkUrl: AppleCatalogService.upgradeArtwork(getStr(item, 'artworkUrl100')),
      previewUrl: upgradeHttpsUrl(getStr(item, 'previewUrl')),
      trackViewUrl: getStr(item, 'trackViewUrl'),
      artistId: getStr(item, 'artistId').length > 0 ? getStr(item, 'artistId') : undefined,
      albumId: getStr(item, 'collectionId').length > 0 ? getStr(item, 'collectionId') : undefined,
      discNumber: getInt(item, 'discNumber', 0) > 0 ? getInt(item, 'discNumber', 0) : undefined,
      trackNumber: getInt(item, 'trackNumber', 0) > 0 ? getInt(item, 'trackNumber', 0) : undefined,
      origin: new TrackOrigin('itunes', 'catalog_id', trackId, storefront).toJSON()
    });
  }

  static parseAlbumCard(item: JsonObj): CatalogCard | undefined {
    const cid = getStr(item, 'collectionId').trim();
    const title = getStr(item, 'collectionName').trim();
    if (cid.length === 0 || title.length === 0) { return undefined; }
    return {
      id: cid,
      kind: 'itunes-album',
      backend: 'itunes',
      title,
      subtitle: getStr(item, 'artistName', 'Apple Music'),
      badge: '专辑',
      artworkUrl: AppleCatalogService.upgradeArtwork(getStr(item, 'artworkUrl100')),
      trackCount: getInt(item, 'trackCount', 0) > 0 ? getInt(item, 'trackCount', 0) : undefined
    };
  }

  static parseArtistCard(item: JsonObj): CatalogCard | undefined {
    const aid = getStr(item, 'artistId').trim();
    const name = getStr(item, 'artistName').trim();
    if (aid.length === 0 || name.length === 0) { return undefined; }
    return {
      id: aid,
      kind: 'itunes-artist',
      backend: 'itunes',
      title: name,
      subtitle: getStr(item, 'primaryGenreName', 'Apple Music 艺人'),
      badge: '艺人',
      artworkUrl: ''
    };
  }

  private async searchEntity(term: string, entity: string, limit: number, country: string): Promise<JsonObj[]> {
    try {
      const url = buildUrlWithQuery('https://itunes.apple.com/search', [
        { key: 'term', value: term },
        { key: 'entity', value: entity },
        { key: 'limit', value: `${limit}` },
        { key: 'country', value: country }
      ]);
      const resp = await this.transport.request({ url, method: 'GET', timeoutMs: 8000 });
      return getObjArray(parseJsonObject(resp.bodyText), 'results');
    } catch {
      return [];
    }
  }

  private async lookupEntity(id: string, entity: string, limit: number, country: string): Promise<JsonObj[]> {
    if (id.length === 0) { return []; }
    try {
      const url = buildUrlWithQuery('https://itunes.apple.com/lookup', [
        { key: 'id', value: id },
        { key: 'entity', value: entity },
        { key: 'limit', value: `${limit}` },
        { key: 'country', value: country }
      ]);
      const resp = await this.transport.request({ url, method: 'GET', timeoutMs: 8000 });
      return getObjArray(parseJsonObject(resp.bodyText), 'results');
    } catch {
      return [];
    }
  }
}
