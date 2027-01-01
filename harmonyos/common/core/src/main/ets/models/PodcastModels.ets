import { CatalogCard, TrackItem } from './TrackModels';

export interface PodcastShowData {
  id: string;
  name: string;
  hostName: string;
  hostAvatarUrl: string;
  coverUrl: string;
  category: string;
  description: string;
  programCount: number;
  subCount: number;
  feeScope: number;
  isSubscribed: boolean;
  lastProgramName?: string;
}

export class PodcastShow {
  id: string;
  name: string;
  hostName: string;
  hostAvatarUrl: string;
  coverUrl: string;
  category: string;
  description: string;
  programCount: number;
  subCount: number;
  feeScope: number;
  isSubscribed: boolean;
  lastProgramName?: string;

  constructor(data: PodcastShowData) {
    this.id = data.id;
    this.name = data.name;
    this.hostName = data.hostName;
    this.hostAvatarUrl = data.hostAvatarUrl;
    this.coverUrl = data.coverUrl;
    this.category = data.category;
    this.description = data.description;
    this.programCount = data.programCount;
    this.subCount = data.subCount;
    this.feeScope = data.feeScope;
    this.isSubscribed = data.isSubscribed;
    this.lastProgramName = data.lastProgramName;
  }

  get isPaidShow(): boolean {
    return this.feeScope > 0;
  }

  get formattedSubCount(): string {
    if (this.subCount >= 100_000_000) {
      return `${(this.subCount / 100_000_000).toFixed(1)}亿订阅`;
    }
    if (this.subCount >= 10_000) {
      return `${(this.subCount / 10_000).toFixed(1)}万订阅`;
    }
    if (this.subCount > 0) {
      return `${this.subCount} 订阅`;
    }
    return '';
  }

  toCatalogCard(): CatalogCard {
    return {
      id: this.id,
      kind: 'ne-podcast',
      backend: 'netease',
      title: this.name,
      subtitle: this.hostName.length === 0 ? '网易云播客' : this.hostName,
      description: this.description.length === 0 ? undefined : this.description,
      badge: this.category.length === 0 ? '播客' : this.category,
      artworkUrl: this.coverUrl,
      trackCount: this.programCount > 0 ? this.programCount : undefined
    };
  }
}

export interface PodcastEpisodePage {
  episodes: TrackItem[];
  totalCount: number;
  hasMore: boolean;
}

export interface PodcastSearchResult {
  shows: PodcastShow[];
  episodes: TrackItem[];
  succeeded: boolean;
  errorMessage?: string;
}

export interface PodcastHomeSection {
  id: string;
  title: string;
  subtitle?: string;
  shows: PodcastShow[];
  episodes: TrackItem[];
}
