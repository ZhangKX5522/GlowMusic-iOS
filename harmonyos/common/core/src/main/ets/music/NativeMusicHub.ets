import { PodcastEpisodePage, PodcastSearchResult, PodcastShow } from '../models/PodcastModels';
import {
  AlbumProfile,
  ArtistProfile,
  BilibiliQuality,
  CatalogDetail,
  CatalogShelf,
  KugouQuality,
  NetEaseQuality,
  QQQuality,
  SearchEntityScope,
  SearchSourceFilter,
  StorefrontCode,
  TrackItem
} from '../models/TrackModels';
import { defaultHttpTransport, HttpTransport } from '../network/HttpClient';
import { AssetCredentialStore } from '../storage/AssetCredentialStore';
import { AppleCatalogService } from './AppleCatalogService';
import { BilibiliService, CleanedLyricQuery } from './BilibiliService';
import { KugouService } from './KugouService';
import {
  CatalogSearchSourceUpdate,
  DirectStream,
  emptySearchBucket,
  rankBestTrackMatches,
  ResolvedDirectPlayback
} from './MusicTypes';
import { NetEasePodcastHomeResult, NeteaseService } from './NeteaseService';
import { QqService } from './QqService';

export interface StreamResolutionOptions {
  neteaseQuality: NetEaseQuality;
  qqQuality: QQQuality;
  kugouQuality: KugouQuality;
  bilibiliQuality: BilibiliQuality;
  allowFallback: boolean;
  skipOriginal?: boolean;
  enabledBackends: Set<string>;
}

/**
 * Lumia HarmonyOS 原生多源音乐与播客聚合中心（1:1 移植 iOS `NativeMusicHub`）：
 * - 统筹网易云（含播客）、哔哩哔哩、QQ 音乐、酷狗概念版与 Apple Music 目录；
 * - 严格遵守 `AudioSourcePolicy.enabledBackends` 省流策略，未开启扩展源绝不发出任何网络请求；
 * - 支持分源流式并发搜索（慢平台不阻塞快平台）与跨平台容灾音轨解析。
 */
export class NativeMusicHub {
  readonly netease: NeteaseService;
  readonly bilibili: BilibiliService;
  readonly qq: QqService;
  readonly kugou: KugouService;
  readonly apple: AppleCatalogService;

  constructor(
    credentials: AssetCredentialStore = new AssetCredentialStore(),
    transport: HttpTransport = defaultHttpTransport
  ) {
    this.netease = new NeteaseService(credentials, transport);
    this.bilibili = new BilibiliService(credentials, transport);
    this.qq = new QqService(credentials, transport);
    this.kugou = new KugouService(credentials, transport);
    this.apple = new AppleCatalogService(transport);
  }

  // MARK: - Home Discovery & Podcasts

  async fetchHomeForBackend(backend: string): Promise<CatalogShelf[]> {
    switch (backend.toLowerCase()) {
      case 'bilibili':
        return this.bilibili.fetchHome();
      case 'qq':
        return this.qq.fetchHome();
      case 'kugou':
        return this.kugou.fetchHome();
      default:
        return this.netease.fetchHome();
    }
  }

  async fetchPodcastHome(): Promise<NetEasePodcastHomeResult> {
    return this.netease.fetchPodcastHomeSections();
  }

  async searchPodcasts(query: string): Promise<PodcastSearchResult> {
    return this.netease.searchPodcasts(query);
  }

  async fetchPodcastShowDetail(radioId: string): Promise<PodcastShow> {
    return this.netease.fetchPodcastShowDetail(radioId);
  }

  async fetchPodcastEpisodes(
    radioId: string,
    limit: number = 50,
    offset: number = 0,
    ascending: boolean = false
  ): Promise<PodcastEpisodePage> {
    return this.netease.fetchPodcastEpisodes(radioId, limit, offset, ascending);
  }

  // MARK: - Progressive Multi-Source Search

  async searchSinglePlatform(
    platform: SearchSourceFilter,
    query: string,
    storefront: StorefrontCode,
    scope: SearchEntityScope = SearchEntityScope.ALL
  ): Promise<CatalogSearchSourceUpdate> {
    switch (platform) {
      case SearchSourceFilter.NETEASE:
        return this.netease.searchCatalogWithStatus(query, scope);
      case SearchSourceFilter.BILIBILI:
        return this.bilibili.searchCatalogWithStatus(query, scope);
      case SearchSourceFilter.QQ:
        return this.qq.searchCatalogWithStatus(query, scope);
      case SearchSourceFilter.KUGOU:
        return this.kugou.searchCatalogWithStatus(query, scope);
      case SearchSourceFilter.ITUNES:
        return this.apple.searchCatalogWithStatus(query, storefront, scope);
      default:
        return { platform: SearchSourceFilter.NETEASE, bucket: emptySearchBucket(), succeeded: true };
    }
  }

  /**
   * 分源流式搜索：每个目标平台完成后立即通过 `onUpdate` 增量回调，慢源绝不拖慢首屏渲染。
   */
  async searchCatalogProgressive(
    platforms: SearchSourceFilter[],
    query: string,
    storefront: StorefrontCode,
    scope: SearchEntityScope,
    onUpdate: (update: CatalogSearchSourceUpdate) => void
  ): Promise<void> {
    const q = query.trim();
    if (q.length === 0 || platforms.length === 0) {
      return;
    }
    const tasks: Promise<void>[] = [];
    for (let i = 0; i < platforms.length; i++) {
      const platform = platforms[i];
      if (platform === SearchSourceFilter.ALL) { continue; }
      tasks.push(
        this.searchSinglePlatform(platform, q, storefront, scope).then((update: CatalogSearchSourceUpdate) => {
          onUpdate(update);
        })
      );
    }
    await Promise.all(tasks);
  }

  // MARK: - Detail / Artist / Album

  async fetchCatalogDetail(
    backend: string,
    kind: string,
    id: string,
    title: string = '',
    storefront: StorefrontCode = StorefrontCode.CN
  ): Promise<CatalogDetail> {
    if (backend === 'bilibili' || kind.startsWith('bili-')) {
      return this.bilibili.fetchCatalogDetail(kind, id, title);
    }
    if (backend === 'qq' || kind.startsWith('qq-')) {
      return this.qq.fetchDetail(kind, id, title);
    }
    if (backend === 'kugou' || kind.startsWith('kg-')) {
      return this.kugou.fetchDetail(kind, id, title);
    }
    if (backend === 'itunes' || kind.startsWith('itunes-')) {
      const album = await this.apple.fetchAlbumProfile(id, title, '', storefront);
      return {
        id: album.id,
        kind,
        backend: 'itunes',
        title: album.title,
        subtitle: album.artist,
        description: album.description,
        artworkUrl: album.artworkUrl,
        tracks: album.tracks
      };
    }
    return this.netease.fetchDetail(kind, id, title);
  }

  async fetchArtistProfile(
    backend: string,
    id: string,
    nameHint: string,
    storefront: StorefrontCode
  ): Promise<ArtistProfile> {
    switch (backend.toLowerCase()) {
      case 'bilibili':
        return this.bilibili.fetchArtistProfile(id, nameHint);
      case 'qq':
        return this.qq.fetchArtistProfile(id, nameHint);
      case 'kugou':
        return this.kugou.fetchArtistProfile(id, nameHint);
      case 'itunes':
        return this.apple.fetchArtistProfile(id, nameHint, storefront);
      default:
        return this.netease.fetchArtistProfile(id, nameHint);
    }
  }

  async fetchAlbumProfile(
    backend: string,
    id: string,
    titleHint: string,
    artistHint: string,
    storefront: StorefrontCode
  ): Promise<AlbumProfile> {
    switch (backend.toLowerCase()) {
      case 'bilibili': {
        const detail = await this.bilibili.fetchVideoPartsOrSeasonDetail(id, titleHint);
        return {
          id: detail.id,
          backend: 'bilibili',
          title: detail.title,
          artist: detail.subtitle,
          releaseDate: '',
          artworkUrl: detail.artworkUrl,
          description: detail.description,
          tracks: detail.tracks
        };
      }
      case 'qq':
        return this.qq.fetchAlbumProfile(id, titleHint, artistHint);
      case 'kugou':
        return this.kugou.fetchAlbumProfile(id, titleHint, artistHint);
      case 'itunes':
        return this.apple.fetchAlbumProfile(id, titleHint, artistHint, storefront);
      default:
        return this.netease.fetchAlbumProfile(id, titleHint, artistHint);
    }
  }

  // MARK: - Direct Stream Resolution with Policy-Guarded Cross-Platform Fallback

  async resolveTrackStream(
    track: TrackItem,
    opts: StreamResolutionOptions
  ): Promise<ResolvedDirectPlayback | undefined> {
    const skipOrig = opts.skipOriginal ?? false;

    if (track.backend === 'bilibili') {
      if (!skipOrig) {
        const direct = await this.bilibili.resolveStream(track.rawId, track.bilibiliCid, opts.bilibiliQuality);
        if (direct !== undefined) {
          return this.wrap(direct, false);
        }
      }
      if (opts.allowFallback && opts.enabledBackends.has('netease')) {
        const cross = await this.resolveCrossPlatformMatch(track, 'netease', opts);
        if (cross !== undefined && !cross.isTrial) {
          return this.wrap(cross, true, 'B 站流解析失败，已自动切换网易云音源');
        }
      }
      return undefined;
    }

    if (track.backend === 'netease') {
      const direct = skipOrig ? undefined : await this.netease.resolveStream(track.rawId, opts.neteaseQuality);
      if (direct !== undefined && !direct.isTrial) {
        return this.wrap(direct, false);
      }
      if (opts.allowFallback && opts.enabledBackends.has('qq')) {
        const cross = await this.resolveCrossPlatformMatch(track, 'qq', opts);
        if (cross !== undefined) {
          return this.wrap(cross, true, '网易云受限，已切换 QQ 音乐音源');
        }
      }
      if (opts.allowFallback && opts.enabledBackends.has('kugou')) {
        const cross = await this.resolveCrossPlatformMatch(track, 'kugou', opts);
        if (cross !== undefined && !cross.isTrial) {
          return this.wrap(cross, true, '网易云受限，已切换酷狗概念版音源');
        }
      }
      if (direct !== undefined) {
        return this.wrap(direct, false);
      }
      return undefined;
    }

    if (track.backend === 'qq') {
      if (!skipOrig) {
        const direct = await this.qq.resolveStream(track.rawId, track.mediaMid, opts.qqQuality);
        if (direct !== undefined) { return this.wrap(direct, false); }
      }
      if (opts.allowFallback && opts.enabledBackends.has('kugou')) {
        const cross = await this.resolveCrossPlatformMatch(track, 'kugou', opts);
        if (cross !== undefined && !cross.isTrial) {
          return this.wrap(cross, true, 'QQ 音乐受限，已切换酷狗概念版音源');
        }
      }
      if (opts.allowFallback && opts.enabledBackends.has('netease')) {
        const cross = await this.resolveCrossPlatformMatch(track, 'netease', opts);
        if (cross !== undefined && !cross.isTrial) {
          return this.wrap(cross, true, 'QQ 音乐受限，已切换网易云音源');
        }
      }
      return undefined;
    }

    if (track.backend === 'kugou') {
      const direct = skipOrig ? undefined : await this.kugou.resolveStream(track, opts.kugouQuality);
      if (direct !== undefined && !direct.isTrial) {
        return this.wrap(direct, false);
      }
      if (opts.allowFallback && opts.enabledBackends.has('qq')) {
        const cross = await this.resolveCrossPlatformMatch(track, 'qq', opts);
        if (cross !== undefined) {
          return this.wrap(cross, true, '酷狗受限，已切换 QQ 音乐音源');
        }
      }
      if (opts.allowFallback && opts.enabledBackends.has('netease')) {
        const cross = await this.resolveCrossPlatformMatch(track, 'netease', opts);
        if (cross !== undefined && !cross.isTrial) {
          return this.wrap(cross, true, '酷狗受限，已切换网易云音源');
        }
      }
      if (direct !== undefined) { return this.wrap(direct, false); }
      return undefined;
    }

    // Apple Music / iTunes 曲目仅在已启用国内音源内匹配完整可播音轨
    if (opts.allowFallback) {
      if (opts.enabledBackends.has('netease')) {
        const ne = await this.resolveCrossPlatformMatch(track, 'netease', opts);
        if (ne !== undefined && !ne.isTrial) {
          return this.wrap(ne, true, '已自动匹配网易云完整音源');
        }
      }
      if (opts.enabledBackends.has('qq')) {
        const qq = await this.resolveCrossPlatformMatch(track, 'qq', opts);
        if (qq !== undefined) {
          return this.wrap(qq, true, '已自动匹配 QQ 音乐完整音源');
        }
      }
      if (opts.enabledBackends.has('kugou')) {
        const kg = await this.resolveCrossPlatformMatch(track, 'kugou', opts);
        if (kg !== undefined && !kg.isTrial) {
          return this.wrap(kg, true, '已自动匹配酷狗概念版完整音源');
        }
      }
    }
    return undefined;
  }

  private async resolveCrossPlatformMatch(
    track: TrackItem,
    target: string,
    opts: StreamResolutionOptions
  ): Promise<DirectStream | undefined> {
    const queryParts: CleanedLyricQuery = track.backend === 'bilibili'
      ? BilibiliService.cleanedLyricQuery(track.title, track.artist)
      : { title: track.title, artist: track.artist };
    const q = `${queryParts.title} ${queryParts.artist}`.trim();
    if (q.length === 0) { return undefined; }

    if (target === 'netease') {
      const bucket = await this.netease.searchCatalog(q, SearchEntityScope.SONGS_ONLY);
      const ranked = rankBestTrackMatches(track, bucket.songs).slice(0, 3);
      for (let i = 0; i < ranked.length; i++) {
        const stream = await this.netease.resolveStream(ranked[i].rawId, opts.neteaseQuality);
        if (stream !== undefined && !stream.isTrial) { return stream; }
      }
    } else if (target === 'qq') {
      const bucket = await this.qq.searchCatalog(q, SearchEntityScope.SONGS_ONLY);
      const ranked = rankBestTrackMatches(track, bucket.songs).slice(0, 3);
      for (let i = 0; i < ranked.length; i++) {
        const stream = await this.qq.resolveStream(ranked[i].rawId, ranked[i].mediaMid, opts.qqQuality);
        if (stream !== undefined) { return stream; }
      }
    } else if (target === 'kugou') {
      const bucket = await this.kugou.searchCatalog(q, SearchEntityScope.SONGS_ONLY);
      const ranked = rankBestTrackMatches(track, bucket.songs).slice(0, 3);
      for (let i = 0; i < ranked.length; i++) {
        const stream = await this.kugou.resolveStream(ranked[i], opts.kugouQuality);
        if (stream !== undefined && !stream.isTrial) { return stream; }
      }
    }
    return undefined;
  }

  private wrap(stream: DirectStream, fallbackUsed: boolean, fallbackReason?: string): ResolvedDirectPlayback {
    return {
      url: stream.url,
      backupUrls: stream.backupUrls,
      ext: stream.ext,
      mimeType: stream.mimeType,
      qualityLabel: stream.qualityLabel,
      bitrateKbps: stream.bitrateKbps,
      isTrial: stream.isTrial,
      headers: stream.headers,
      fallbackUsed,
      fallbackReason
    };
  }
}
