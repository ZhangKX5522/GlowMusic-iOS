import { NetEaseQuality, TrackItem, TrackItemData } from './TrackModels';

export enum DownloadTaskState {
  QUEUED = 'queued',
  RESOLVING = 'resolving',
  DOWNLOADING = 'downloading',
  PAUSED = 'paused',
  COMPLETED = 'completed',
  FAILED = 'failed',
  RESTRICTED = 'restricted'
}

export function isDownloadStateActiveOrPending(state: DownloadTaskState): boolean {
  return (
    state === DownloadTaskState.QUEUED ||
    state === DownloadTaskState.RESOLVING ||
    state === DownloadTaskState.DOWNLOADING
  );
}

export function getDownloadStateLabel(state: DownloadTaskState): string {
  switch (state) {
    case DownloadTaskState.QUEUED:
      return '等待下载';
    case DownloadTaskState.RESOLVING:
      return '解析链接...';
    case DownloadTaskState.DOWNLOADING:
      return '下载中';
    case DownloadTaskState.PAUSED:
      return '已暂停';
    case DownloadTaskState.COMPLETED:
      return '已下载';
    case DownloadTaskState.FAILED:
      return '下载失败';
    case DownloadTaskState.RESTRICTED:
      return '版权/VIP 受限';
  }
}

export interface DownloadSettingsData {
  musicQuality?: string;
  podcastQuality?: string;
  wifiOnly?: boolean;
  maxConcurrentDownloads?: number;
  cacheLyricsWithAudio?: boolean;
}

export class DownloadSettings {
  musicQuality: NetEaseQuality;
  podcastQuality: NetEaseQuality;
  wifiOnly: boolean;
  maxConcurrentDownloads: number;
  cacheLyricsWithAudio: boolean;

  constructor(data?: DownloadSettingsData) {
    this.musicQuality = parseNetEaseQuality(data?.musicQuality, NetEaseQuality.EXHIGH);
    this.podcastQuality = parseNetEaseQuality(data?.podcastQuality, NetEaseQuality.STANDARD);
    this.wifiOnly = data?.wifiOnly ?? false;
    const rawMax = data?.maxConcurrentDownloads ?? 2;
    this.maxConcurrentDownloads = Math.max(1, Math.min(3, Math.floor(rawMax)));
    this.cacheLyricsWithAudio = data?.cacheLyricsWithAudio ?? true;
  }

  static createDefault(): DownloadSettings {
    return new DownloadSettings();
  }

  toJSON(): DownloadSettingsData {
    return {
      musicQuality: this.musicQuality,
      podcastQuality: this.podcastQuality,
      wifiOnly: this.wifiOnly,
      maxConcurrentDownloads: this.maxConcurrentDownloads,
      cacheLyricsWithAudio: this.cacheLyricsWithAudio
    };
  }
}

function parseNetEaseQuality(raw: string | undefined, fallback: NetEaseQuality): NetEaseQuality {
  if (raw === NetEaseQuality.STANDARD) { return NetEaseQuality.STANDARD; }
  if (raw === NetEaseQuality.EXHIGH) { return NetEaseQuality.EXHIGH; }
  if (raw === NetEaseQuality.LOSSLESS) { return NetEaseQuality.LOSSLESS; }
  if (raw === NetEaseQuality.HIRES) { return NetEaseQuality.HIRES; }
  return fallback;
}

export interface DownloadedRecordData {
  id: string;
  track: TrackItemData;
  sourceGroupTitle?: string;
  state?: string;
  progress?: number;
  bytesWritten?: number;
  totalBytes?: number;
  localRelativePath?: string;
  fileExtension?: string;
  qualityLabel?: string;
  errorMessage?: string;
  createdAt?: number;
  completedAt?: number;
}

export class DownloadedRecord {
  id: string;
  track: TrackItem;
  sourceGroupTitle?: string;
  state: DownloadTaskState;
  progress: number;
  bytesWritten: number;
  totalBytes: number;
  localRelativePath?: string;
  fileExtension?: string;
  qualityLabel?: string;
  errorMessage?: string;
  createdAt: number;
  completedAt?: number;

  constructor(data: DownloadedRecordData) {
    this.id = data.id;
    this.track = TrackItem.fromJSON(data.track);
    this.sourceGroupTitle = data.sourceGroupTitle;
    this.state = parseDownloadTaskState(data.state);
    const p = data.progress ?? 0;
    this.progress = Math.max(0, Math.min(1, Number.isFinite(p) ? p : 0));
    this.bytesWritten = Math.max(0, data.bytesWritten ?? 0);
    this.totalBytes = Math.max(0, data.totalBytes ?? 0);
    this.localRelativePath = data.localRelativePath;
    this.fileExtension = data.fileExtension;
    this.qualityLabel = data.qualityLabel;
    this.errorMessage = data.errorMessage;
    this.createdAt = data.createdAt ?? Date.now() / 1000;
    this.completedAt = data.completedAt;
  }

  get isPodcast(): boolean {
    return this.track.isPodcastEpisode;
  }

  get isCompleted(): boolean {
    return (
      this.state === DownloadTaskState.COMPLETED &&
      this.localRelativePath !== undefined &&
      this.localRelativePath.length > 0
    );
  }
}

function parseDownloadTaskState(raw: string | undefined): DownloadTaskState {
  switch (raw) {
    case DownloadTaskState.RESOLVING:
      return DownloadTaskState.RESOLVING;
    case DownloadTaskState.DOWNLOADING:
      return DownloadTaskState.DOWNLOADING;
    case DownloadTaskState.PAUSED:
      return DownloadTaskState.PAUSED;
    case DownloadTaskState.COMPLETED:
      return DownloadTaskState.COMPLETED;
    case DownloadTaskState.FAILED:
      return DownloadTaskState.FAILED;
    case DownloadTaskState.RESTRICTED:
      return DownloadTaskState.RESTRICTED;
    default:
      return DownloadTaskState.QUEUED;
  }
}

export interface DownloadsPersistenceBundleData {
  version: number;
  records: DownloadedRecordData[];
  updatedAt: number;
}
