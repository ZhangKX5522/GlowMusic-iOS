import { TrackItem } from '../models/TrackModels';
import {
  buildUrlWithQuery,
  defaultHttpTransport,
  getBool,
  getInt,
  getStr,
  HttpQueryPair,
  HttpTransport,
  JsonObj,
  parseJsonObject
} from '../network/HttpClient';
import { DirectStream, mimeTypeForAudioExt } from './MusicTypes';

export interface BridgeHealthStatus {
  ok: boolean;
  version: string;
  message: string;
}

/**
 * 可选的电脑端 Bridge (:5174) 客户端（仅当用户在设置 → 备份与连接 → 电脑桥接服务中手动配置时启用）。
 */
export class BridgeAPIClient {
  readonly baseUrl: string;
  private readonly transport: HttpTransport;

  constructor(baseUrl: string, transport: HttpTransport = defaultHttpTransport) {
    this.baseUrl = baseUrl.trim().replace(/\/+$/, '');
    this.transport = transport;
  }

  get isConfigured(): boolean {
    return this.baseUrl.startsWith('http://') || this.baseUrl.startsWith('https://');
  }

  resolveAbsoluteUrl(pathOrUrl: string): string {
    const trimmed = pathOrUrl.trim();
    if (trimmed.startsWith('http://') || trimmed.startsWith('https://')) {
      return trimmed;
    }
    const prefix = trimmed.startsWith('/') ? trimmed : `/${trimmed}`;
    return `${this.baseUrl}${prefix}`;
  }

  async checkHealth(): Promise<BridgeHealthStatus> {
    if (!this.isConfigured) {
      return { ok: false, version: '', message: '未配置桥接地址' };
    }
    try {
      const resp = await this.transport.request({
        url: `${this.baseUrl}/api/health`,
        method: 'GET',
        timeoutMs: 4000
      });
      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        return { ok: false, version: '', message: `HTTP ${resp.statusCode}` };
      }
      const obj = parseJsonObject(resp.bodyText);
      const ok = getBool(obj, 'ok', true);
      const version = getStr(obj, 'version', 'bridge');
      return { ok, version, message: ok ? `已连接 (${version})` : '桥接未就绪' };
    } catch (err) {
      return {
        ok: false,
        version: '',
        message: err instanceof Error ? err.message : '连接失败'
      };
    }
  }

  async resolveTrackStream(track: TrackItem, allowFallback: boolean = true): Promise<DirectStream | undefined> {
    if (!this.isConfigured) { return undefined; }
    const query: HttpQueryPair[] = [
      { key: 'backend', value: track.backend },
      { key: 'id', value: track.rawId },
      { key: 'title', value: track.title },
      { key: 'artist', value: track.artist },
      { key: 'album', value: track.album }
    ];
    if (track.mediaMid !== undefined && track.mediaMid.length > 0) {
      query.push({ key: 'mediaMid', value: track.mediaMid });
    }
    if (track.durationSec > 0) {
      query.push({ key: 'duration', value: `${Math.round(track.durationSec)}` });
    }
    if (!allowFallback) {
      query.push({ key: 'fallback', value: '0' });
    }
    try {
      const resp = await this.transport.request({
        url: buildUrlWithQuery(`${this.baseUrl}/api/stream/resolve`, query),
        method: 'GET',
        timeoutMs: 12000
      });
      if (resp.statusCode < 200 || resp.statusCode >= 300) { return undefined; }
      const obj: JsonObj | undefined = parseJsonObject(resp.bodyText);
      const rawUrl = getStr(obj, 'url');
      if (rawUrl.length === 0) { return undefined; }
      const ext = getStr(obj, 'ext', 'mp3').toLowerCase();
      return {
        url: this.resolveAbsoluteUrl(rawUrl),
        backupUrls: [],
        ext,
        mimeType: mimeTypeForAudioExt(ext),
        qualityLabel: getStr(obj, 'qualityLabel', 'Bridge'),
        bitrateKbps: getInt(obj, 'bitrateKbps', 320),
        isTrial: getBool(obj, 'isTrial', false),
        headers: {}
      };
    } catch {
      return undefined;
    }
  }
}
