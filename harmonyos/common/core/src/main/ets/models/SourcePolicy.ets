import { SearchSourceFilter } from './TrackModels';

export enum SyncPlatform {
  NETEASE = 'netease',
  QQ = 'qq',
  KUGOU = 'kugou',
  BILIBILI = 'bilibili'
}

export function getSyncPlatformLabel(platform: SyncPlatform): string {
  switch (platform) {
    case SyncPlatform.NETEASE:
      return '网易云音乐';
    case SyncPlatform.QQ:
      return 'QQ 音乐';
    case SyncPlatform.KUGOU:
      return '酷狗概念版';
    case SyncPlatform.BILIBILI:
      return '哔哩哔哩';
  }
}

export function getSyncPlatformAccentHex(platform: SyncPlatform): string {
  switch (platform) {
    case SyncPlatform.NETEASE:
      return '#E60026';
    case SyncPlatform.QQ:
      return '#12B76A';
    case SyncPlatform.KUGOU:
      return '#2589FF';
    case SyncPlatform.BILIBILI:
      return '#FB7299';
  }
}

export interface AudioSourcePolicyData {
  enableQQMusic?: boolean;
  enableKugou?: boolean;
  enableBilibili?: boolean;
  enableAppleMusicSearch?: boolean;
  enableMultiPlatformLyricRacing?: boolean;
}

/**
 * 音源与省流策略配置（1:1 对齐 iOS AudioSourcePolicy）：
 * - 默认仅启用网易云主源，隐藏并阻断 QQ / 酷狗 / 哔哩哔哩 / Apple Music 搜索的一切加载与请求。
 * - 逐字歌词默认开启全平台竞速（TTML / QQ / 酷狗 / 网易云），可在设置中关闭。
 */
export class AudioSourcePolicy {
  enableQQMusic: boolean;
  enableKugou: boolean;
  enableBilibili: boolean;
  enableAppleMusicSearch: boolean;
  enableMultiPlatformLyricRacing: boolean;

  constructor(data?: AudioSourcePolicyData) {
    this.enableQQMusic = data?.enableQQMusic ?? false;
    this.enableKugou = data?.enableKugou ?? false;
    this.enableBilibili = data?.enableBilibili ?? false;
    this.enableAppleMusicSearch = data?.enableAppleMusicSearch ?? false;
    this.enableMultiPlatformLyricRacing = data?.enableMultiPlatformLyricRacing ?? true;
  }

  static createDefault(): AudioSourcePolicy {
    return new AudioSourcePolicy();
  }

  get enabledSyncPlatforms(): SyncPlatform[] {
    const list: SyncPlatform[] = [SyncPlatform.NETEASE];
    if (this.enableQQMusic) { list.push(SyncPlatform.QQ); }
    if (this.enableKugou) { list.push(SyncPlatform.KUGOU); }
    if (this.enableBilibili) { list.push(SyncPlatform.BILIBILI); }
    return list;
  }

  get enabledCatalogBackends(): string[] {
    const list: string[] = ['netease'];
    if (this.enableQQMusic) { list.push('qq'); }
    if (this.enableKugou) { list.push('kugou'); }
    if (this.enableBilibili) { list.push('bilibili'); }
    return list;
  }

  get enabledSearchFilters(): SearchSourceFilter[] {
    const list: SearchSourceFilter[] = [SearchSourceFilter.NETEASE];
    if (this.enableQQMusic) { list.push(SearchSourceFilter.QQ); }
    if (this.enableKugou) { list.push(SearchSourceFilter.KUGOU); }
    if (this.enableBilibili) { list.push(SearchSourceFilter.BILIBILI); }
    if (this.enableAppleMusicSearch) { list.push(SearchSourceFilter.ITUNES); }
    return list;
  }

  get enabledPlaybackBackends(): Set<string> {
    const set = new Set<string>();
    set.add('netease');
    if (this.enableQQMusic) { set.add('qq'); }
    if (this.enableKugou) { set.add('kugou'); }
    if (this.enableBilibili) { set.add('bilibili'); }
    if (this.enableAppleMusicSearch) { set.add('itunes'); }
    return set;
  }

  get allowedLyricPlatformProviders(): string[] {
    if (this.enableMultiPlatformLyricRacing) {
      return ['qq', 'kugou', 'netease'];
    }
    return this.enabledCatalogBackends.filter((item: string) => item !== 'bilibili');
  }

  get hasAnySecondaryAudioSource(): boolean {
    return (
      this.enableQQMusic ||
      this.enableKugou ||
      this.enableBilibili ||
      this.enableAppleMusicSearch
    );
  }

  isBackendEnabled(backend: string): boolean {
    switch (backend.toLowerCase()) {
      case 'netease':
      case 'local':
        return true;
      case 'qq':
        return this.enableQQMusic;
      case 'kugou':
        return this.enableKugou;
      case 'bilibili':
        return this.enableBilibili;
      case 'itunes':
      case 'apple_music':
      case 'smtc':
        return this.enableAppleMusicSearch;
      default:
        return false;
    }
  }

  isPlatformEnabled(platform: SyncPlatform): boolean {
    switch (platform) {
      case SyncPlatform.NETEASE:
        return true;
      case SyncPlatform.QQ:
        return this.enableQQMusic;
      case SyncPlatform.KUGOU:
        return this.enableKugou;
      case SyncPlatform.BILIBILI:
        return this.enableBilibili;
    }
  }

  clone(): AudioSourcePolicy {
    return new AudioSourcePolicy(this.toJSON());
  }

  toJSON(): AudioSourcePolicyData {
    return {
      enableQQMusic: this.enableQQMusic,
      enableKugou: this.enableKugou,
      enableBilibili: this.enableBilibili,
      enableAppleMusicSearch: this.enableAppleMusicSearch,
      enableMultiPlatformLyricRacing: this.enableMultiPlatformLyricRacing
    };
  }

  static fromJSON(data: AudioSourcePolicyData | undefined): AudioSourcePolicy {
    return new AudioSourcePolicy(data);
  }
}
