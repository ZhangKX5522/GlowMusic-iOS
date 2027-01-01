import { wifiManager } from '@kit.ConnectivityKit';
import { fileIo } from '@kit.CoreFileKit';
import { connection, socket } from '@kit.NetworkKit';
import { util } from '@kit.ArkTS';
import { BackgroundRunningCoordinator } from '../audio/BackgroundRunningCoordinator';
import { UserPlaylist, UserPlaylistKind } from '../models/PlaylistModels';
import { TrackItem } from '../models/TrackModels';
import { formatBytesCompact } from '../storage/MediaCacheConfig';
import { PlaylistStore } from '../storage/PlaylistStore';
import {
  extractFileExtension,
  LocalAudioStore,
  SUPPORTED_LOCAL_AUDIO_EXTS
} from './LocalAudioStore';

export interface WiFiTransferEvent {
  id: string;
  timestampMs: number;
  title: string;
  detail: string;
  isHighlight: boolean;
}

export interface WiFiFinalizeResponse {
  importedCount: number;
  skippedCount: number;
  failedCount: number;
  createdPlaylists: string[];
}

export interface ParsedHttpRequestHead {
  method: string;
  path: string;
  headers: Record<string, string>;
  contentLength: number;
}

export interface HttpResponsePayload {
  status: string;
  contentType: string;
  bodyBytes: Uint8Array;
}

interface StatusQueryResult {
  localCount: number;
  autoCreatePlaylists: boolean;
}

interface FinalizeRequestBody {
  sessionId?: string;
  autoCreatePlaylists?: boolean;
}

interface ErrorJsonPayload {
  error: string;
}

interface StatusJsonPayload {
  ok: boolean;
  appName: string;
  localCount: number;
  autoCreatePlaylists: boolean;
}

interface UploadOkJsonPayload {
  ok: boolean;
  path: string;
  bytes: number;
}

const LYRIC_TRANSFER_EXTS: Set<string> = new Set<string>([
  'lrc', 'ttml', 'qrc', 'krc', 'yrc', 'txt'
]);

const utf8Encoder = new util.TextEncoder();
const utf8Decoder = util.TextDecoder.create('utf-8', { ignoreBOM: true });

function encodeUtf8(text: string): Uint8Array {
  return utf8Encoder.encodeInto(text);
}

function decodeUtf8(bytes: Uint8Array): string {
  return utf8Decoder.decodeToString(bytes);
}

function concatBytes(a: Uint8Array, b: Uint8Array): Uint8Array {
  if (a.byteLength === 0) { return b; }
  if (b.byteLength === 0) { return a; }
  const out = new Uint8Array(a.byteLength + b.byteLength);
  out.set(a, 0);
  out.set(b, a.byteLength);
  return out;
}

function findHeaderDelimiter(buf: Uint8Array): number {
  for (let i = 0; i + 3 < buf.byteLength; i++) {
    if (buf[i] === 13 && buf[i + 1] === 10 && buf[i + 2] === 13 && buf[i + 3] === 10) {
      return i;
    }
  }
  return -1;
}

function safeDecodeURIComponent(raw: string): string {
  try {
    return decodeURIComponent(raw);
  } catch {
    return raw;
  }
}

function ensureDirRecursive(dirPath: string): void {
  if (dirPath.length === 0) { return; }
  try {
    if (fileIo.accessSync(dirPath)) { return; }
  } catch {
    // create below
  }
  const parts = dirPath.split('/');
  let cur = dirPath.startsWith('/') ? '' : '.';
  for (let i = 0; i < parts.length; i++) {
    const seg = parts[i];
    if (seg.length === 0) { continue; }
    cur = cur === '' ? `/${seg}` : `${cur}/${seg}`;
    try {
      if (!fileIo.accessSync(cur)) { fileIo.mkdirSync(cur); }
    } catch {
      try { fileIo.mkdirSync(cur); } catch { /* ignore */ }
    }
  }
}

function removePathRecursive(targetPath: string): void {
  try {
    if (!fileIo.accessSync(targetPath)) { return; }
    const st = fileIo.statSync(targetPath);
    if (st.isDirectory()) {
      const names = fileIo.listFileSync(targetPath);
      for (let i = 0; i < names.length; i++) {
        removePathRecursive(`${targetPath}/${names[i]}`);
      }
      fileIo.rmdirSync(targetPath);
    } else {
      fileIo.unlinkSync(targetPath);
    }
  } catch {
    // ignore cleanup errors
  }
}

export interface WiFiHttpConnectionHooks {
  onStatusQuery(): StatusQueryResult;
  onFileStaged(relativePath: string, byteCount: number): void;
  onFinalizeSession(sessionId: string, autoCreatePlaylists: boolean): Promise<WiFiFinalizeResponse>;
  onSendResponse(resp: HttpResponsePayload): void;
}

/**
 * 零内存峰值流式 HTTP/1.1 请求解析器：
 * - 上传音频（`POST /api/upload`）逐片直接写入磁盘 fd，上传 2GB FLAC 专辑内存增量接近 0；
 * - 独立于 TCP Socket，可直接被 Hypium 单测喂入分片字节流验证协议解析与防路径穿越。
 */
export class WiFiHttpRequestStream {
  private readonly stagingRoot: string;
  private readonly hooks: WiFiHttpConnectionHooks;

  private headerBuf: Uint8Array = new Uint8Array(0);
  private head?: ParsedHttpRequestHead;
  private expectedBodyLen: number = 0;
  private receivedBodyLen: number = 0;
  private smallBodyBuf: Uint8Array = new Uint8Array(0);
  private uploadFile?: fileIo.File;
  private uploadRelPath: string = '';
  private completed: boolean = false;

  constructor(stagingRoot: string, hooks: WiFiHttpConnectionHooks) {
    this.stagingRoot = stagingRoot;
    this.hooks = hooks;
  }

  get isCompleted(): boolean {
    return this.completed;
  }

  consumeChunk(chunk: Uint8Array): void {
    if (this.completed || chunk.byteLength === 0) { return; }

    if (this.head === undefined) {
      this.headerBuf = concatBytes(this.headerBuf, chunk);
      if (this.headerBuf.byteLength > 65536) {
        this.emitText('431 Request Header Fields Too Large', 'Headers too large');
        return;
      }
      const delim = findHeaderDelimiter(this.headerBuf);
      if (delim < 0) { return; }

      const headBytes = this.headerBuf.slice(0, delim);
      const leftover = this.headerBuf.slice(delim + 4);
      this.headerBuf = new Uint8Array(0);

      const parsed = WiFiHttpRequestStream.parseHead(decodeUtf8(headBytes));
      if (parsed === undefined) {
        this.emitText('400 Bad Request', 'Malformed HTTP request');
        return;
      }
      this.head = parsed;
      this.expectedBodyLen = parsed.contentLength;

      if (parsed.method === 'POST' && parsed.path === '/api/upload') {
        if (!this.openUploadStagingFile(parsed.headers)) {
          return;
        }
      }

      if (leftover.byteLength > 0) {
        this.appendBody(leftover);
      }
      if (!this.completed && this.receivedBodyLen >= this.expectedBodyLen) {
        this.finishRequest();
      }
    } else {
      this.appendBody(chunk);
      if (!this.completed && this.receivedBodyLen >= this.expectedBodyLen) {
        this.finishRequest();
      }
    }
  }

  dispose(): void {
    this.completed = true;
    this.closeUploadHandle();
  }

  static parseHead(headerText: string): ParsedHttpRequestHead | undefined {
    const lines = headerText.split('\r\n');
    if (lines.length === 0) { return undefined; }
    const firstParts = lines[0].trim().split(' ');
    if (firstParts.length < 2) { return undefined; }
    const method = firstParts[0].toUpperCase();
    const rawTarget = firstParts[1];
    const qIdx = rawTarget.indexOf('?');
    const path = qIdx >= 0 ? rawTarget.substring(0, qIdx) : rawTarget;

    const headers: Record<string, string> = {};
    for (let i = 1; i < lines.length; i++) {
      const colon = lines[i].indexOf(':');
      if (colon <= 0) { continue; }
      const k = lines[i].substring(0, colon).trim().toLowerCase();
      const v = lines[i].substring(colon + 1).trim();
      headers[k] = v;
    }
    const rawLen = Number(headers['content-length'] ?? '0');
    const contentLength = Number.isFinite(rawLen) && rawLen > 0 ? Math.floor(rawLen) : 0;
    return { method, path, headers, contentLength };
  }

  private openUploadStagingFile(headers: Record<string, string>): boolean {
    const sessionRaw = safeDecodeURIComponent(headers['x-session-id'] ?? 'default');
    const relRaw = safeDecodeURIComponent(headers['x-relative-path'] ?? headers['x-file-name'] ?? 'audio.mp3');
    const segments = WiFiTransferServer.sanitizeRelativePath(relRaw);
    if (segments.length === 0) {
      const errObj: ErrorJsonPayload = { error: 'Invalid filename' };
      this.emitJson('400 Bad Request', JSON.stringify(errObj));
      return false;
    }
    const fileName = segments[segments.length - 1];
    const ext = extractFileExtension(fileName);
    if (!WiFiTransferServer.isAcceptedTransferExtension(ext)) {
      const errObj: ErrorJsonPayload = { error: `Unsupported file type: .${ext}` };
      this.emitJson('415 Unsupported Media Type', JSON.stringify(errObj));
      return false;
    }

    const safeSession = WiFiTransferServer.sanitizeSegment(sessionRaw);
    let targetDir = `${this.stagingRoot}/${safeSession}`;
    for (let i = 0; i < segments.length - 1; i++) {
      targetDir = `${targetDir}/${segments[i]}`;
    }
    try {
      ensureDirRecursive(targetDir);
      const finalFile = `${targetDir}/${fileName}`;
      this.uploadFile = fileIo.openSync(
        finalFile,
        fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC
      );
      this.uploadRelPath = segments.join('/');
      return true;
    } catch (err) {
      const msg = err instanceof Error ? err.message : 'Unable to stage upload file';
      const errObj: ErrorJsonPayload = { error: msg };
      this.emitJson('500 Internal Server Error', JSON.stringify(errObj));
      return false;
    }
  }

  private appendBody(data: Uint8Array): void {
    const remaining = Math.max(0, this.expectedBodyLen - this.receivedBodyLen);
    if (remaining <= 0) { return; }
    const slice = data.byteLength > remaining ? data.slice(0, remaining) : data;

    if (this.uploadFile !== undefined) {
      try {
        const copy = new Uint8Array(slice.byteLength);
        copy.set(slice);
        fileIo.writeSync(this.uploadFile.fd, copy.buffer);
        this.receivedBodyLen += slice.byteLength;
      } catch {
        this.closeUploadHandle();
        const errObj: ErrorJsonPayload = { error: 'Disk write failed' };
        this.emitJson('500 Internal Server Error', JSON.stringify(errObj));
      }
    } else {
      if (this.smallBodyBuf.byteLength + slice.byteLength > 512000) {
        this.emitText('413 Payload Too Large', 'Payload too large');
        return;
      }
      this.smallBodyBuf = concatBytes(this.smallBodyBuf, slice);
      this.receivedBodyLen += slice.byteLength;
    }
  }

  private finishRequest(): void {
    if (this.completed || this.head === undefined) { return; }
    this.completed = true;
    this.closeUploadHandle();

    const method = this.head.method;
    const path = this.head.path;

    if (method === 'OPTIONS') {
      this.hooks.onSendResponse({
        status: '204 No Content',
        contentType: 'text/plain',
        bodyBytes: new Uint8Array(0)
      });
      return;
    }

    if (method === 'GET' && (path === '/' || path === '/index.html')) {
      this.hooks.onSendResponse({
        status: '200 OK',
        contentType: 'text/html; charset=utf-8',
        bodyBytes: encodeUtf8(WIFI_UPLOAD_PAGE_HTML)
      });
      return;
    }

    if (method === 'GET' && path === '/api/status') {
      const st = this.hooks.onStatusQuery();
      const payload: StatusJsonPayload = {
        ok: true,
        appName: 'Lumia',
        localCount: st.localCount,
        autoCreatePlaylists: st.autoCreatePlaylists
      };
      this.hooks.onSendResponse({
        status: '200 OK',
        contentType: 'application/json; charset=utf-8',
        bodyBytes: encodeUtf8(JSON.stringify(payload))
      });
      return;
    }

    if (method === 'POST' && path === '/api/upload') {
      const rel = this.uploadRelPath;
      const written = this.receivedBodyLen;
      this.hooks.onFileStaged(rel, written);
      const payload: UploadOkJsonPayload = { ok: true, path: rel, bytes: written };
      this.hooks.onSendResponse({
        status: '200 OK',
        contentType: 'application/json; charset=utf-8',
        bodyBytes: encodeUtf8(JSON.stringify(payload))
      });
      return;
    }

    if (method === 'POST' && path === '/api/finalize') {
      let sessionId = 'default';
      let autoCreate = true;
      try {
        const parsed = JSON.parse(decodeUtf8(this.smallBodyBuf)) as FinalizeRequestBody;
        if (typeof parsed.sessionId === 'string' && parsed.sessionId.trim().length > 0) {
          sessionId = parsed.sessionId;
        }
        if (typeof parsed.autoCreatePlaylists === 'boolean') {
          autoCreate = parsed.autoCreatePlaylists;
        }
      } catch {
        // use defaults
      }
      void this.hooks.onFinalizeSession(sessionId, autoCreate).then((result: WiFiFinalizeResponse) => {
        this.hooks.onSendResponse({
          status: '200 OK',
          contentType: 'application/json; charset=utf-8',
          bodyBytes: encodeUtf8(JSON.stringify(result))
        });
      }).catch(() => {
        this.hooks.onSendResponse({
          status: '500 Internal Server Error',
          contentType: 'application/json; charset=utf-8',
          bodyBytes: encodeUtf8('{"importedCount":0,"skippedCount":0,"failedCount":1,"createdPlaylists":[]}')
        });
      });
      return;
    }

    this.hooks.onSendResponse({
      status: '404 Not Found',
      contentType: 'text/plain; charset=utf-8',
      bodyBytes: encodeUtf8('Not Found')
    });
  }

  private emitText(status: string, body: string): void {
    if (this.completed) { return; }
    this.completed = true;
    this.closeUploadHandle();
    this.hooks.onSendResponse({
      status,
      contentType: 'text/plain; charset=utf-8',
      bodyBytes: encodeUtf8(body)
    });
  }

  private emitJson(status: string, json: string): void {
    if (this.completed) { return; }
    this.completed = true;
    this.closeUploadHandle();
    this.hooks.onSendResponse({
      status,
      contentType: 'application/json; charset=utf-8',
      bodyBytes: encodeUtf8(json)
    });
  }

  private closeUploadHandle(): void {
    if (this.uploadFile !== undefined) {
      try { fileIo.fsyncSync(this.uploadFile.fd); } catch { /* ignore */ }
      try { fileIo.closeSync(this.uploadFile); } catch { /* ignore */ }
      this.uploadFile = undefined;
    }
  }
}

class ServerConnectionHooks implements WiFiHttpConnectionHooks {
  private readonly queryFn: () => StatusQueryResult;
  private readonly stagedFn: (relativePath: string, byteCount: number) => void;
  private readonly finalizeFn: (sessionId: string, autoCreatePlaylists: boolean) => Promise<WiFiFinalizeResponse>;
  private readonly sendFn: (resp: HttpResponsePayload) => void;

  constructor(
    queryFn: () => StatusQueryResult,
    stagedFn: (relativePath: string, byteCount: number) => void,
    finalizeFn: (sessionId: string, autoCreatePlaylists: boolean) => Promise<WiFiFinalizeResponse>,
    sendFn: (resp: HttpResponsePayload) => void
  ) {
    this.queryFn = queryFn;
    this.stagedFn = stagedFn;
    this.finalizeFn = finalizeFn;
    this.sendFn = sendFn;
  }

  onStatusQuery(): StatusQueryResult {
    return this.queryFn();
  }

  onFileStaged(relativePath: string, byteCount: number): void {
    this.stagedFn(relativePath, byteCount);
  }

  onFinalizeSession(sessionId: string, autoCreatePlaylists: boolean): Promise<WiFiFinalizeResponse> {
    return this.finalizeFn(sessionId, autoCreatePlaylists);
  }

  onSendResponse(resp: HttpResponsePayload): void {
    this.sendFn(resp);
  }
}

export function buildRawHttpResponseBytes(resp: HttpResponsePayload): Uint8Array {
  const head =
    `HTTP/1.1 ${resp.status}\r\n` +
    `Content-Type: ${resp.contentType}\r\n` +
    `Content-Length: ${resp.bodyBytes.byteLength}\r\n` +
    'Access-Control-Allow-Origin: *\r\n' +
    'Access-Control-Allow-Methods: GET, POST, OPTIONS\r\n' +
    'Access-Control-Allow-Headers: Content-Type, X-Session-Id, X-File-Name, X-Relative-Path\r\n' +
    'Connection: close\r\n\r\n';
  return concatBytes(encodeUtf8(head), resp.bodyBytes);
}

/**
 * 零依赖局域网 Wi-Fi 传歌 HTTP 服务（基于 `@kit.NetworkKit` `socket.constructTCPSocketServerInstance()`）：
 * - 电脑浏览器打开本机局域网地址即可拖入音频文件或整个文件夹（支持嵌套目录与同名 `.lrc`/`.ttml` 外挂歌词）；
 * - 流式写盘零内存峰值，上传完毕按顶级文件夹自动创建或更新同名播放列表；
 * - 开启时自动持有 `DATA_TRANSFER` 长时任务，关闭弹窗即释放端口并清理暂存区。
 */
@ObservedV2
export class WiFiTransferServer {
  @Trace isRunning: boolean = false;
  @Trace port: number = 8088;
  @Trace ipAddress: string = '';
  @Trace errorMessage: string | undefined = undefined;
  @Trace autoCreatePlaylistsByFolder: boolean = true;
  @Trace receivedFileCount: number = 0;
  @Trace importedTrackCount: number = 0;
  @Trace createdPlaylistCount: number = 0;
  @Trace recentEvents: WiFiTransferEvent[] = [];

  readonly stagingRoot: string;
  private readonly localAudio: LocalAudioStore;
  private readonly playlists: PlaylistStore;
  private readonly bgRunning?: BackgroundRunningCoordinator;
  private readonly onPlaylistUpdated?: (playlistId: string) => void;
  private readonly onBanner?: (message: string) => void;

  private tcpServer?: socket.TCPSocketServer;
  private readonly activeClients: Map<number, socket.TCPSocketConnection> = new Map();
  private readonly activeStreams: Map<number, WiFiHttpRequestStream> = new Map();
  private eventSeq: number = 0;

  constructor(
    storageDir: string,
    localAudio: LocalAudioStore,
    playlists: PlaylistStore,
    bgRunning?: BackgroundRunningCoordinator,
    onPlaylistUpdated?: (playlistId: string) => void,
    onBanner?: (message: string) => void
  ) {
    this.stagingRoot = `${storageDir}/wifi-transfer-staging`;
    this.localAudio = localAudio;
    this.playlists = playlists;
    this.bgRunning = bgRunning;
    this.onPlaylistUpdated = onPlaylistUpdated;
    this.onBanner = onBanner;
  }

  get serverUrl(): string {
    if (!this.isRunning || this.ipAddress.length === 0) { return ''; }
    return `http://${this.ipAddress}:${this.port}`;
  }

  async start(preferredPort: number = 8088): Promise<boolean> {
    await this.stop();
    this.errorMessage = undefined;
    removePathRecursive(this.stagingRoot);
    ensureDirRecursive(this.stagingRoot);

    this.ipAddress = WiFiTransferServer.discoverLocalWiFiIPv4() ?? '127.0.0.1';

    const candidates: number[] = [preferredPort, preferredPort + 1, preferredPort + 2, 0];
    let boundServer: socket.TCPSocketServer | undefined = undefined;
    let boundPort = preferredPort;

    for (let i = 0; i < candidates.length; i++) {
      const candidatePort = candidates[i];
      let candidateSrv: socket.TCPSocketServer | undefined = undefined;
      try {
        candidateSrv = socket.constructTCPSocketServerInstance();
        await candidateSrv.listen({
          address: '0.0.0.0',
          port: candidatePort,
          family: 1
        });
        try {
          const localAddr = await candidateSrv.getLocalAddress();
          boundPort = localAddr.port !== undefined && localAddr.port > 0 ? localAddr.port : candidatePort;
        } catch {
          boundPort = candidatePort > 0 ? candidatePort : preferredPort;
        }
        boundServer = candidateSrv;
        break;
      } catch {
        if (candidateSrv !== undefined) {
          try { await candidateSrv.close(); } catch { /* ignore */ }
        }
      }
    }

    if (boundServer === undefined) {
      this.errorMessage = '无法监听本地 HTTP 端口，请检查局域网权限';
      this.isRunning = false;
      return false;
    }

    this.tcpServer = boundServer;
    this.port = boundPort;
    this.isRunning = true;
    this.errorMessage = undefined;
    if (this.bgRunning !== undefined) {
      void this.bgRunning.ensureDataTransferRunning();
    }

    boundServer.on('connect', (client: socket.TCPSocketConnection) => {
      this.attachClient(client);
    });
    boundServer.on('error', () => {
      this.errorMessage = '局域网连接出现波动，可重新打开传歌页恢复';
    });

    this.appendEvent('Wi-Fi 传歌服务已就绪', this.serverUrl, false);
    return true;
  }

  async stop(): Promise<void> {
    this.activeStreams.forEach((stream: WiFiHttpRequestStream) => {
      stream.dispose();
    });
    this.activeStreams.clear();

    const clients = Array.from(this.activeClients.values());
    this.activeClients.clear();
    for (let i = 0; i < clients.length; i++) {
      try {
        const closePromise: Promise<void> = clients[i].close();
        await closePromise;
      } catch {
        // ignore client close errors
      }
    }

    if (this.tcpServer !== undefined) {
      const srv = this.tcpServer;
      this.tcpServer = undefined;
      try { srv.off('connect'); } catch { /* ignore */ }
      try { srv.off('error'); } catch { /* ignore */ }
      try {
        const srvClosePromise: Promise<void> = srv.close();
        await srvClosePromise;
      } catch {
        // ignore server close errors
      }
    }

    this.isRunning = false;
    removePathRecursive(this.stagingRoot);
    if (this.bgRunning !== undefined) {
      this.bgRunning.releaseDataTransferRunning();
    }
  }

  refreshIPAddress(): void {
    const ip = WiFiTransferServer.discoverLocalWiFiIPv4();
    if (ip !== undefined && ip.length > 0) {
      this.ipAddress = ip;
    }
  }

  setAutoCreatePlaylistsByFolder(enabled: boolean): void {
    this.autoCreatePlaylistsByFolder = enabled;
  }

  /**
   * 对指定批次暂存目录执行音频入库与按文件夹自动建单（同时供真实服务与 Hypium 单测调用）。
   */
  async finalizeSessionDirectory(
    sessionDirPath: string,
    autoCreatePlaylists: boolean,
    folderEntries?: Map<string, string[]>,
    looseSources?: string[]
  ): Promise<WiFiFinalizeResponse> {
    let totalImported = 0;
    let totalSkipped = 0;
    let totalFailed = 0;
    const createdNames: string[] = [];

    if (folderEntries !== undefined) {
      const folderNames = Array.from(folderEntries.keys()).sort((a: string, b: string) => a.localeCompare(b));
      for (let i = 0; i < folderNames.length; i++) {
        const folderName = folderNames[i].trim();
        const sources = folderEntries.get(folderNames[i]) ?? [];
        const report = await this.localAudio.importSources(sources);
        totalImported += report.importedTracks.length;
        totalSkipped += report.skippedDuplicates;
        totalFailed += report.failedCount;
        this.applyFolderPlaylist(folderName, report.resolvedTracks, autoCreatePlaylists, createdNames);
      }
      if (looseSources !== undefined && looseSources.length > 0) {
        const report = await this.localAudio.importSources(looseSources);
        totalImported += report.importedTracks.length;
        totalSkipped += report.skippedDuplicates;
        totalFailed += report.failedCount;
      }
    } else {
      try {
        if (fileIo.accessSync(sessionDirPath)) {
          const topNames = fileIo.listFileSync(sessionDirPath);
          topNames.sort((a: string, b: string) => a.localeCompare(b));
          const looseFiles: string[] = [];

          for (let i = 0; i < topNames.length; i++) {
            const name = topNames[i];
            if (name.startsWith('.')) { continue; }
            const full = `${sessionDirPath}/${name}`;
            try {
              const st = fileIo.statSync(full);
              if (st.isDirectory()) {
                const folderName = name.trim();
                const report = await this.localAudio.importSources([full]);
                totalImported += report.importedTracks.length;
                totalSkipped += report.skippedDuplicates;
                totalFailed += report.failedCount;
                this.applyFolderPlaylist(folderName, report.resolvedTracks, autoCreatePlaylists, createdNames);
              } else if (st.isFile() && SUPPORTED_LOCAL_AUDIO_EXTS.has(extractFileExtension(name))) {
                looseFiles.push(full);
              }
            } catch {
              // ignore entry error
            }
          }

          if (looseFiles.length > 0) {
            const report = await this.localAudio.importSources(looseFiles);
            totalImported += report.importedTracks.length;
            totalSkipped += report.skippedDuplicates;
            totalFailed += report.failedCount;
          }
        }
      } finally {
        removePathRecursive(sessionDirPath);
      }
    }

    this.importedTrackCount += totalImported;
    if (totalImported > 0) {
      const summary = createdNames.length === 0
        ? `Wi-Fi 导入 ${totalImported} 首本地音乐`
        : `导入 ${totalImported} 首并生成歌单「${createdNames[0]}」`;
      if (this.onBanner !== undefined) {
        this.onBanner(summary);
      }
      this.appendEvent(
        '批次入库完成',
        `新增 ${totalImported} 首${totalSkipped > 0 ? ` · 去重 ${totalSkipped} 首` : ''}`,
        true
      );
    } else if (totalSkipped > 0) {
      this.appendEvent('所选文件已在本地曲库中', `自动跳过重复 ${totalSkipped} 首`, false);
    }

    return {
      importedCount: totalImported,
      skippedCount: totalSkipped,
      failedCount: totalFailed,
      createdPlaylists: createdNames
    };
  }

  private applyFolderPlaylist(
    folderName: string,
    resolvedTracks: TrackItem[],
    autoCreatePlaylists: boolean,
    createdNames: string[]
  ): void {
    const shouldBuild = autoCreatePlaylists && this.autoCreatePlaylistsByFolder;
    if (!shouldBuild || folderName.length === 0 || resolvedTracks.length === 0) {
      return;
    }
    const existing = this.playlists.playlists.find((p: UserPlaylist) => p.name === folderName);
    if (existing !== undefined) {
      const added = this.playlists.addTracks(resolvedTracks, existing.id, false);
      if (this.onPlaylistUpdated !== undefined) {
        this.onPlaylistUpdated(existing.id);
      }
      createdNames.push(existing.name);
      this.appendEvent(
        `已更新歌单「${existing.name}」`,
        `新增 ${added} 首 · 共 ${existing.tracks.length} 首`,
        true
      );
    } else {
      const created = this.playlists.createPlaylist(
        folderName,
        '由 Wi-Fi 文件夹导入自动生成',
        UserPlaylistKind.LOCAL,
        resolvedTracks
      );
      this.createdPlaylistCount += 1;
      createdNames.push(created.name);
      this.appendEvent(
        `已自动创建歌单「${created.name}」`,
        `共 ${created.tracks.length} 首本地音频`,
        true
      );
    }
  }

  private attachClient(client: socket.TCPSocketConnection): void {
    const cid = client.clientId;
    this.activeClients.set(cid, client);

    const hooks = new ServerConnectionHooks(
      (): StatusQueryResult => ({
        localCount: this.localAudio.tracks.length,
        autoCreatePlaylists: this.autoCreatePlaylistsByFolder
      }),
      (relPath: string, byteCount: number): void => {
        this.receivedFileCount += 1;
        const slash = relPath.lastIndexOf('/');
        const name = slash >= 0 ? relPath.substring(slash + 1) : relPath;
        this.appendEvent(`已接收 ${name}`, formatBytesCompact(byteCount), false);
      },
      async (sessionId: string, autoPl: boolean): Promise<WiFiFinalizeResponse> => {
        const safeSession = WiFiTransferServer.sanitizeSegment(sessionId);
        return this.finalizeSessionDirectory(`${this.stagingRoot}/${safeSession}`, autoPl);
      },
      (resp: HttpResponsePayload): void => {
        const raw = buildRawHttpResponseBytes(resp);
        const ab = raw.buffer.slice(raw.byteOffset, raw.byteOffset + raw.byteLength);
        void client.send({ data: ab }).finally(() => {
          this.detachClient(cid);
        });
      }
    );
    const stream = new WiFiHttpRequestStream(this.stagingRoot, hooks);
    this.activeStreams.set(cid, stream);

    client.on('message', (info: socket.SocketMessageInfo) => {
      const bytes = new Uint8Array(info.message);
      stream.consumeChunk(bytes);
    });
    client.on('close', () => {
      this.detachClient(cid);
    });
    client.on('error', () => {
      this.detachClient(cid);
    });
  }

  private detachClient(cid: number): void {
    const stream = this.activeStreams.get(cid);
    if (stream !== undefined) {
      this.activeStreams.delete(cid);
      stream.dispose();
    }
    const client = this.activeClients.get(cid);
    if (client !== undefined) {
      this.activeClients.delete(cid);
      try { client.off('message'); } catch { /* ignore */ }
      try { client.off('close'); } catch { /* ignore */ }
      try { client.off('error'); } catch { /* ignore */ }
      void client.close().catch(() => { /* ignore */ });
    }
  }

  private appendEvent(title: string, detail: string, isHighlight: boolean): void {
    this.eventSeq += 1;
    const ev: WiFiTransferEvent = {
      id: `wifi_ev_${this.eventSeq}`,
      timestampMs: Date.now(),
      title,
      detail,
      isHighlight
    };
    const next = [ev, ...this.recentEvents];
    this.recentEvents = next.length > 40 ? next.slice(0, 40) : next;
  }

  // MARK: - Path Security & Network Utilities

  static sanitizeSegment(raw: string): string {
    const cleaned = raw
      .replace(/\//g, '_')
      .replace(/\\/g, '_')
      .replace(/\.\./g, '_')
      .trim();
    return cleaned.length === 0 ? 'batch' : cleaned.substring(0, 80);
  }

  static sanitizeRelativePath(raw: string): string[] {
    const parts = raw.replace(/\\/g, '/').split('/');
    const out: string[] = [];
    for (let i = 0; i < parts.length; i++) {
      const seg = parts[i].trim();
      if (seg.length === 0 || seg === '.' || seg === '..') {
        continue;
      }
      out.push(seg);
    }
    return out;
  }

  static isAcceptedTransferExtension(ext: string): boolean {
    const lower = ext.toLowerCase();
    return SUPPORTED_LOCAL_AUDIO_EXTS.has(lower) || LYRIC_TRANSFER_EXTS.has(lower);
  }

  static ipv4FromInt(ipInt: number): string {
    const n = ipInt >>> 0;
    const a = (n >>> 24) & 0xff;
    const b = (n >>> 16) & 0xff;
    const c = (n >>> 8) & 0xff;
    const d = n & 0xff;
    return `${a}.${b}.${c}.${d}`;
  }

  static discoverLocalWiFiIPv4(): string | undefined {
    // 1. 优先通过 NetManager ConnectionProperties 直接读取系统已格式化的活跃网卡 IPv4
    try {
      const net = connection.getDefaultNetSync();
      const props = connection.getConnectionPropertiesSync(net);
      const links = props.linkAddresses ?? [];
      let fallback: string | undefined = undefined;
      for (let i = 0; i < links.length; i++) {
        const addr = (links[i].address?.address ?? '').trim();
        if (/^\d{1,3}(\.\d{1,3}){3}$/.test(addr) && !addr.startsWith('127.') && !addr.startsWith('169.254.')) {
          if (addr.startsWith('192.168.') || addr.startsWith('10.') || addr.startsWith('172.')) {
            return addr;
          }
          if (fallback === undefined) { fallback = addr; }
        }
      }
      if (fallback !== undefined) { return fallback; }
    } catch {
      // Fallback to wifiManager below
    }

    // 2. 备选通过 ConnectivityKit Wi-Fi IpInfo 获取局域网地址
    try {
      const info = wifiManager.getIpInfo();
      if (info.ipAddress !== 0) {
        const ip = WiFiTransferServer.ipv4FromInt(info.ipAddress);
        if (!ip.startsWith('0.') && !ip.startsWith('127.')) {
          return ip;
        }
      }
    } catch {
      // ignore if Wi-Fi info unavailable
    }
    return undefined;
  }
}

const WIFI_UPLOAD_PAGE_HTML: string = `<!DOCTYPE html>
<html lang="zh-CN">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Lumia · Wi-Fi 传歌</title>
<style>
  :root {
    --bg: #0b0b0e; --card: #16161c; --border: rgba(255,255,255,0.1);
    --accent: #fa2d48; --text: #f5f5f7; --sub: #9a9aa6; --ok: #30d158;
  }
  * { box-sizing: border-box; }
  body {
    margin: 0; font-family: -apple-system, BlinkMacSystemFont, "HarmonyOS Sans SC", "PingFang SC", sans-serif;
    background: radial-gradient(circle at top, #221118 0%, var(--bg) 52%);
    color: var(--text); min-height: 100vh; padding: 32px 18px 48px;
  }
  .wrap { max-width: 720px; margin: 0 auto; }
  header { display: flex; align-items: center; justify-content: space-between; gap: 12px; margin-bottom: 22px; }
  .brand { display: flex; align-items: center; gap: 12px; }
  .dot { width: 12px; height: 12px; border-radius: 50%; background: var(--ok); box-shadow: 0 0 12px var(--ok); }
  h1 { font-size: 22px; margin: 0; letter-spacing: -0.3px; }
  .badge { font-size: 13px; color: var(--sub); background: var(--card); border: 1px solid var(--border); padding: 6px 12px; border-radius: 999px; }
  .dropzone {
    border: 2px dashed rgba(250,45,72,0.45);
    background: linear-gradient(180deg, rgba(250,45,72,0.08), rgba(22,22,28,0.92));
    border-radius: 22px; padding: 40px 24px; text-align: center;
    transition: transform .18s ease, border-color .18s ease, background .18s ease; cursor: pointer;
  }
  .dropzone.dragover { transform: scale(1.01); border-color: var(--accent); background: rgba(250,45,72,0.18); }
  .drop-title { font-size: 18px; font-weight: 600; margin: 0 0 8px; }
  .drop-sub { font-size: 13px; color: var(--sub); margin: 0 0 22px; line-height: 1.6; }
  .actions { display: flex; flex-wrap: wrap; justify-content: center; gap: 12px; }
  button { border: none; border-radius: 999px; padding: 11px 20px; font-size: 14px; font-weight: 600; cursor: pointer; }
  button:disabled { opacity: 0.45; cursor: not-allowed; }
  .btn-primary { background: var(--accent); color: #fff; }
  .btn-secondary { background: rgba(255,255,255,0.1); color: var(--text); border: 1px solid var(--border); }
  .opts {
    margin-top: 16px; padding: 14px 18px; border-radius: 16px; background: var(--card);
    border: 1px solid var(--border); display: flex; align-items: center; justify-content: space-between; gap: 12px;
  }
  .opts label { display: flex; align-items: center; gap: 10px; font-size: 14px; cursor: pointer; }
  .opts input[type=checkbox] { width: 18px; height: 18px; accent-color: var(--accent); }
  .progress-card { margin-top: 18px; padding: 18px; border-radius: 18px; background: var(--card); border: 1px solid var(--border); display: none; }
  .bar-bg { height: 8px; border-radius: 999px; background: rgba(255,255,255,0.1); overflow: hidden; margin: 10px 0; }
  .bar-fill { height: 100%; width: 0%; background: var(--accent); transition: width .12s linear; }
  .status-line { display: flex; justify-content: space-between; font-size: 13px; color: var(--sub); }
  .log { margin-top: 18px; display: flex; flex-direction: column; gap: 8px; }
  .log-item { background: var(--card); border: 1px solid var(--border); border-radius: 14px; padding: 12px 14px; display: flex; justify-content: space-between; align-items: center; gap: 12px; font-size: 13px; }
  .log-item.ok { border-color: rgba(48,209,88,0.38); }
  .log-item .meta { color: var(--sub); font-size: 12px; white-space: nowrap; }
  input[type=file] { display: none; }
</style>
</head>
<body>
<div class="wrap">
  <header>
    <div class="brand"><div class="dot"></div><h1>Lumia · Wi-Fi 传歌</h1></div>
    <div class="badge" id="libCount">连接中...</div>
  </header>
  <div class="dropzone" id="dropzone">
    <p class="drop-title">将音频文件或整个文件夹拖到这里</p>
    <p class="drop-sub">支持 MP3 / FLAC / M4A / WAV / AIFF / AAC / OGG 与同名 .lrc / .ttml 外挂歌词<br>流式直写手机存储，大体积无损整专也可放心传输</p>
    <div class="actions">
      <button class="btn-primary" id="btnFolder">选择整个文件夹</button>
      <button class="btn-secondary" id="btnFiles">选择音频文件</button>
    </div>
    <input type="file" id="inputFolder" webkitdirectory directory multiple>
    <input type="file" id="inputFiles" multiple accept="audio/*,.flac,.lrc,.ttml,.qrc,.krc,.yrc">
  </div>
  <div class="opts">
    <label><input type="checkbox" id="chkAutoPlaylist" checked><span>按上传的文件夹名自动生成播放列表</span></label>
    <span style="font-size:12px;color:var(--sub)">同目录歌词自动匹配</span>
  </div>
  <div class="progress-card" id="progressCard">
    <div class="status-line"><span id="progressTitle">准备上传...</span><span id="progressPct">0%</span></div>
    <div class="bar-bg"><div class="bar-fill" id="barFill"></div></div>
    <div class="status-line"><span id="progressDetail"></span><span id="progressCount"></span></div>
  </div>
  <div class="log" id="log"></div>
</div>
<script>
const ACCEPT_EXT = new Set(['mp3','m4a','flac','wav','aiff','aif','aac','caf','alac','mp4','ogg','opus','lrc','ttml','qrc','krc','yrc','txt']);
const dropzone = document.getElementById('dropzone');
const inputFolder = document.getElementById('inputFolder');
const inputFiles = document.getElementById('inputFiles');
const chkAutoPlaylist = document.getElementById('chkAutoPlaylist');
const progressCard = document.getElementById('progressCard');
const progressTitle = document.getElementById('progressTitle');
const progressPct = document.getElementById('progressPct');
const barFill = document.getElementById('barFill');
const progressDetail = document.getElementById('progressDetail');
const progressCount = document.getElementById('progressCount');
const logBox = document.getElementById('log');
const libCount = document.getElementById('libCount');
let uploading = false;

async function refreshStatus() {
  try {
    const res = await fetch('/api/status');
    const data = await res.json();
    libCount.textContent = '本机曲库 ' + data.localCount + ' 首';
    if (typeof data.autoCreatePlaylists === 'boolean') chkAutoPlaylist.checked = data.autoCreatePlaylists;
  } catch (e) { libCount.textContent = '未连接'; }
}
refreshStatus();

document.getElementById('btnFolder').onclick = (e) => { e.stopPropagation(); inputFolder.click(); };
document.getElementById('btnFiles').onclick = (e) => { e.stopPropagation(); inputFiles.click(); };
inputFolder.onchange = () => {
  const entries = Array.from(inputFolder.files).map(f => ({ file: f, relPath: f.webkitRelativePath || f.name }));
  inputFolder.value = ''; startUpload(entries);
};
inputFiles.onchange = () => {
  const entries = Array.from(inputFiles.files).map(f => ({ file: f, relPath: f.name }));
  inputFiles.value = ''; startUpload(entries);
};
dropzone.addEventListener('dragover', e => { e.preventDefault(); dropzone.classList.add('dragover'); });
dropzone.addEventListener('dragleave', () => dropzone.classList.remove('dragover'));
dropzone.addEventListener('drop', async e => {
  e.preventDefault(); dropzone.classList.remove('dragover');
  if (uploading) return;
  const collected = [];
  const items = Array.from(e.dataTransfer.items || []);
  async function walkEntry(entry, prefix) {
    if (!entry) return;
    if (entry.isFile) {
      await new Promise(resolve => { entry.file(f => { collected.push({ file: f, relPath: prefix ? (prefix + '/' + f.name) : f.name }); resolve(); }, () => resolve()); });
    } else if (entry.isDirectory) {
      const reader = entry.createReader();
      const nextPrefix = prefix ? (prefix + '/' + entry.name) : entry.name;
      while (true) {
        const batch = await new Promise(resolve => reader.readEntries(resolve, () => resolve([])));
        if (!batch.length) break;
        for (const child of batch) await walkEntry(child, nextPrefix);
      }
    }
  }
  const webEntries = items.map(it => it.webkitGetAsEntry ? it.webkitGetAsEntry() : null).filter(Boolean);
  if (webEntries.length) { for (const ent of webEntries) await walkEntry(ent, ''); }
  else { for (const f of Array.from(e.dataTransfer.files || [])) collected.push({ file: f, relPath: f.name }); }
  startUpload(collected);
});

function addLog(title, meta, ok) {
  const div = document.createElement('div');
  div.className = 'log-item' + (ok ? ' ok' : '');
  div.innerHTML = '<span>' + title.replace(/</g,'&lt;') + '</span><span class="meta">' + meta.replace(/</g,'&lt;') + '</span>';
  logBox.prepend(div);
}
function uploadSingle(file, relPath, sessionId, onProgress) {
  return new Promise((resolve, reject) => {
    const xhr = new XMLHttpRequest();
    xhr.open('POST', '/api/upload', true);
    xhr.setRequestHeader('X-Session-Id', encodeURIComponent(sessionId));
    xhr.setRequestHeader('X-File-Name', encodeURIComponent(file.name));
    xhr.setRequestHeader('X-Relative-Path', encodeURIComponent(relPath));
    xhr.upload.onprogress = e => { if (e.lengthComputable) onProgress(e.loaded, e.total); };
    xhr.onload = () => { if (xhr.status >= 200 && xhr.status < 300) resolve(); else reject(new Error('HTTP ' + xhr.status)); };
    xhr.onerror = () => reject(new Error('网络中断'));
    xhr.send(file);
  });
}
async function startUpload(rawEntries) {
  if (uploading) return;
  const entries = rawEntries.filter(it => {
    const ext = (it.file.name.split('.').pop() || '').toLowerCase();
    return ACCEPT_EXT.has(ext) && !it.file.name.startsWith('.');
  });
  if (!entries.length) { addLog('未检测到受支持的音频或歌词文件', '已忽略', false); return; }
  uploading = true;
  document.getElementById('btnFolder').disabled = true;
  document.getElementById('btnFiles').disabled = true;
  progressCard.style.display = 'block';
  const sessionId = 's_' + Date.now() + '_' + Math.random().toString(36).slice(2, 8);
  const totalBytes = entries.reduce((s, it) => s + (it.file.size || 0), 0) || 1;
  let uploadedBase = 0, okFiles = 0;
  for (let i = 0; i < entries.length; i++) {
    const { file, relPath } = entries[i];
    progressTitle.textContent = '正在上传：' + file.name;
    progressCount.textContent = (i + 1) + ' / ' + entries.length;
    try {
      await uploadSingle(file, relPath, sessionId, (loaded) => {
        const pct = Math.min(99, Math.round(((uploadedBase + loaded) / totalBytes) * 100));
        barFill.style.width = pct + '%'; progressPct.textContent = pct + '%'; progressDetail.textContent = relPath;
      });
      uploadedBase += (file.size || 0); okFiles++;
    } catch (err) { addLog('上传失败：' + relPath, err.message, false); }
  }
  progressTitle.textContent = '正在手机端解析音频、封面与歌单...';
  barFill.style.width = '100%'; progressPct.textContent = '100%';
  try {
    const fin = await fetch('/api/finalize', {
      method: 'POST', headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ sessionId, autoCreatePlaylists: chkAutoPlaylist.checked })
    });
    const res = await fin.json();
    const plText = (res.createdPlaylists && res.createdPlaylists.length) ? ' · 歌单：' + res.createdPlaylists.join('、') : '';
    addLog('传输完成：入库 ' + res.importedCount + ' 首' + (res.skippedCount ? ('（去重 ' + res.skippedCount + ' 首）') : '') + plText, okFiles + ' 个文件', true);
    progressTitle.textContent = '已完成入库';
  } catch (err) { addLog('入库请求失败', err.message, false); }
  uploading = false;
  document.getElementById('btnFolder').disabled = false;
  document.getElementById('btnFiles').disabled = false;
  refreshStatus();
}
</script>
</body>
</html>`;
