import { effectKit } from '@kit.ArkGraphics2D';
import { fileIo } from '@kit.CoreFileKit';
import { image } from '@kit.ImageKit';
import { AlbumPalette, TrackItem } from '../models/TrackModels';
import { sha256Hex } from '../network/CryptoUtil';
import { defaultHttpTransport, HttpTransport, upgradeHttpsUrl } from '../network/HttpClient';
import { MediaCacheConfig } from '../storage/MediaCacheConfig';

export interface ArtworkDiskFileEntry {
  name: string;
  fullPath: string;
  sizeBytes: number;
  mtimeMs: number;
}

export interface DecodedArtworkRgba {
  width: number;
  height: number;
  rgba: ArrayBuffer;
}

/**
 * 封面二进制磁盘读写适配器（生产走 `@kit.CoreFileKit` `fileIo`，单测可注入内存替身验证离线缓存与 LRU 淘汰）。
 */
export interface BinaryCacheAdapter {
  ensureDir(dirPath: string): void;
  exists(filePath: string): boolean;
  readBytes(filePath: string): Uint8Array | undefined;
  writeBytesAtomic(filePath: string, bytes: Uint8Array): boolean;
  touch(filePath: string): void;
  listFiles(dirPath: string): ArtworkDiskFileEntry[];
  remove(filePath: string): void;
}

export class FileSystemBinaryCacheAdapter implements BinaryCacheAdapter {
  ensureDir(dirPath: string): void {
    if (dirPath.length === 0) { return; }
    try {
      if (fileIo.accessSync(dirPath)) { return; }
    } catch {
      // create recursively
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

  exists(filePath: string): boolean {
    try {
      return fileIo.accessSync(filePath);
    } catch {
      return false;
    }
  }

  readBytes(filePath: string): Uint8Array | undefined {
    let f: fileIo.File | undefined = undefined;
    try {
      const st = fileIo.statSync(filePath);
      if (st.size <= 0 || st.size > 20 * 1024 * 1024) { return undefined; }
      f = fileIo.openSync(filePath, fileIo.OpenMode.READ_ONLY);
      const buf = new ArrayBuffer(st.size);
      const read = fileIo.readSync(f.fd, buf);
      return read > 0 ? new Uint8Array(buf, 0, read) : undefined;
    } catch {
      return undefined;
    } finally {
      if (f !== undefined) {
        try { fileIo.closeSync(f); } catch { /* ignore */ }
      }
    }
  }

  writeBytesAtomic(filePath: string, bytes: Uint8Array): boolean {
    const slash = filePath.lastIndexOf('/');
    if (slash > 0) {
      this.ensureDir(filePath.substring(0, slash));
    }
    const tmp = `${filePath}.${Date.now()}.tmp`;
    let f: fileIo.File | undefined = undefined;
    try {
      f = fileIo.openSync(tmp, fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC);
      const copy = new Uint8Array(bytes.byteLength);
      copy.set(bytes);
      fileIo.writeSync(f.fd, copy.buffer);
      fileIo.fsyncSync(f.fd);
      fileIo.closeSync(f);
      f = undefined;
      fileIo.renameSync(tmp, filePath);
      return true;
    } catch {
      if (f !== undefined) {
        try { fileIo.closeSync(f); } catch { /* ignore */ }
      }
      try { fileIo.unlinkSync(tmp); } catch { /* ignore */ }
      return false;
    }
  }

  touch(filePath: string): void {
    try {
      fileIo.utimes(filePath, Date.now());
    } catch {
      // utimes may be unavailable on some targets; ignore gracefully
    }
  }

  listFiles(dirPath: string): ArtworkDiskFileEntry[] {
    const out: ArtworkDiskFileEntry[] = [];
    try {
      if (!fileIo.accessSync(dirPath)) { return out; }
      const names = fileIo.listFileSync(dirPath);
      for (let i = 0; i < names.length; i++) {
        const name = names[i];
        const full = `${dirPath}/${name}`;
        try {
          const st = fileIo.statSync(full);
          if (st.isFile()) {
            out.push({
              name,
              fullPath: full,
              sizeBytes: st.size,
              mtimeMs: st.mtime * 1000
            });
          }
        } catch {
          // skip unreadable entry
        }
      }
    } catch {
      // ignore
    }
    return out;
  }

  remove(filePath: string): void {
    try {
      if (fileIo.accessSync(filePath)) {
        fileIo.unlinkSync(filePath);
      }
    } catch {
      // ignore
    }
  }
}

interface MemoryBlobRecord {
  bytes: Uint8Array;
  mtimeMs: number;
}

export class InMemoryBinaryCacheAdapter implements BinaryCacheAdapter {
  private readonly files: Map<string, MemoryBlobRecord> = new Map();
  private clockCounter: number = 1000;

  ensureDir(_dirPath: string): void {}

  exists(filePath: string): boolean {
    return this.files.has(filePath);
  }

  readBytes(filePath: string): Uint8Array | undefined {
    const entry = this.files.get(filePath);
    return entry !== undefined ? entry.bytes.slice() : undefined;
  }

  writeBytesAtomic(filePath: string, bytes: Uint8Array): boolean {
    this.clockCounter += 10;
    this.files.set(filePath, { bytes: bytes.slice(), mtimeMs: this.clockCounter });
    return true;
  }

  touch(filePath: string): void {
    const entry = this.files.get(filePath);
    if (entry !== undefined) {
      this.clockCounter += 10;
      entry.mtimeMs = this.clockCounter;
    }
  }

  listFiles(dirPath: string): ArtworkDiskFileEntry[] {
    const prefix = dirPath.endsWith('/') ? dirPath : `${dirPath}/`;
    const out: ArtworkDiskFileEntry[] = [];
    this.files.forEach((rec: MemoryBlobRecord, path: string) => {
      if (path.startsWith(prefix)) {
        const name = path.substring(prefix.length);
        if (!name.includes('/')) {
          out.push({ name, fullPath: path, sizeBytes: rec.bytes.byteLength, mtimeMs: rec.mtimeMs });
        }
      }
    });
    return out;
  }

  remove(filePath: string): void {
    this.files.delete(filePath);
  }
}

export interface RgbTriplet {
  r: number;
  g: number;
  b: number;
}

interface HslTriplet {
  h: number;
  s: number;
  l: number;
}

/**
 * 持久化离线封面缓存 + 6 色暗丝绒动态取色器（1:1 移植 iOS `ArtworkCacheActor`）：
 * - 远程封面首次加载后立即原子落盘至 `artwork-cache/remote-<sha256_16B>.img`，断网/飞行模式 0ms 秒出封面；
 * - 遵循 `MediaCacheConfig.artworkBudgetBytes` 预算上限，超限淘汰时优先保护资料库、播放列表与已下载曲目引用的封面；
 * - 结合 `@kit.ImageKit` 下采样与 `@kit.ArkGraphics2D` `effectKit.createColorPicker` 提取 6 色暗丝绒流光调色板；
 * - 同 URL 并发请求合并 + 自动注入 B 站防盗链 `Referer`。
 */
@ObservedV2
export class ArtworkCacheManager {
  private static activeSharedInstance?: ArtworkCacheManager;

  @Trace cacheRevision: number = 0;

  readonly artworkDir: string;
  private readonly cacheConfig: MediaCacheConfig;
  private readonly transport: HttpTransport;
  private readonly adapter: BinaryCacheAdapter;

  private readonly paletteCache: Map<string, AlbumPalette> = new Map();
  private readonly inFlightFetches: Map<string, Promise<Uint8Array | undefined>> = new Map();
  private readonly knownCachedPaths: Map<string, string> = new Map();
  private writeCounter: number = 0;
  private protectedUrlsProvider?: () => Set<string>;

  constructor(
    storageDir: string,
    cacheConfig: MediaCacheConfig,
    transport: HttpTransport = defaultHttpTransport,
    adapter: BinaryCacheAdapter = new FileSystemBinaryCacheAdapter()
  ) {
    this.artworkDir = `${storageDir}/artwork-cache`;
    this.cacheConfig = cacheConfig;
    this.transport = transport;
    this.adapter = adapter;
    this.adapter.ensureDir(this.artworkDir);
  }

  static setSharedInstance(instance: ArtworkCacheManager): void {
    ArtworkCacheManager.activeSharedInstance = instance;
  }

  static getSharedInstance(): ArtworkCacheManager | undefined {
    return ArtworkCacheManager.activeSharedInstance;
  }

  setProtectedUrlsProvider(provider: () => Set<string>): void {
    this.protectedUrlsProvider = provider;
  }

  static normalizeUrl(rawUrl: string): string {
    const trimmed = rawUrl.trim();
    if (trimmed.length === 0) { return ''; }
    if (trimmed.startsWith('demo://') || trimmed.startsWith('file://') || trimmed.startsWith('/')) {
      return trimmed;
    }
    return upgradeHttpsUrl(trimmed);
  }

  static cacheFileNameForUrl(rawUrl: string): string {
    const norm = ArtworkCacheManager.normalizeUrl(rawUrl);
    const digest = sha256Hex(norm).substring(0, 32);
    return `remote-${digest}.img`;
  }

  diskPathForUrl(rawUrl: string): string {
    return `${this.artworkDir}/${ArtworkCacheManager.cacheFileNameForUrl(rawUrl)}`;
  }

  /**
   * 同步返回已缓存封面的 `file://` 本地 URI；未命中则返回 `undefined`（供 UI 离线秒出图）。
   */
  resolveLocalCachedUri(rawUrl: string): string | undefined {
    const norm = ArtworkCacheManager.normalizeUrl(rawUrl);
    if (norm.length === 0) { return undefined; }
    if (norm.startsWith('file://')) { return norm; }
    if (norm.startsWith('/')) { return `file://${norm}`; }
    if (!norm.startsWith('http://') && !norm.startsWith('https://')) { return undefined; }

    const mem = this.knownCachedPaths.get(norm);
    if (mem !== undefined) {
      return `file://${mem}`;
    }
    const diskPath = this.diskPathForUrl(norm);
    if (this.adapter.exists(diskPath)) {
      this.knownCachedPaths.set(norm, diskPath);
      return `file://${diskPath}`;
    }
    return undefined;
  }

  /**
   * 登记本地音频内嵌封面字节到持久化缓存目录，返回可直接用于 `Image()` 与 NDK 纹理上传的 `file://` URI。
   */
  registerLocalArtworkBytes(key: string, bytes: Uint8Array): string | undefined {
    if (!ArtworkCacheManager.looksLikeImageBytes(bytes)) {
      return undefined;
    }
    const digest = sha256Hex(key.trim().length > 0 ? key : `${Date.now()}`).substring(0, 32);
    const diskPath = `${this.artworkDir}/local-${digest}.img`;
    if (this.adapter.writeBytesAtomic(diskPath, bytes)) {
      const fileUri = `file://${diskPath}`;
      this.knownCachedPaths.set(fileUri, diskPath);
      this.cacheRevision += 1;
      return fileUri;
    }
    return undefined;
  }

  /**
   * 加载远程或本地 `file://` 封面字节（优先读持久化磁盘缓存并刷新 LRU 时间戳；未命中则合并并发拉取并原子落盘）。
   */
  async loadOrFetchBytes(rawUrl: string): Promise<Uint8Array | undefined> {
    const norm = ArtworkCacheManager.normalizeUrl(rawUrl);
    if (norm.startsWith('file://') || norm.startsWith('/')) {
      const localPath = norm.startsWith('file://') ? norm.substring(7) : norm;
      const existing = this.adapter.readBytes(localPath);
      if (existing !== undefined && ArtworkCacheManager.looksLikeImageBytes(existing)) {
        return existing;
      }
      return undefined;
    }
    if (!norm.startsWith('http://') && !norm.startsWith('https://')) {
      return undefined;
    }

    const diskPath = this.diskPathForUrl(norm);
    if (this.adapter.exists(diskPath)) {
      const existing = this.adapter.readBytes(diskPath);
      if (existing !== undefined && ArtworkCacheManager.looksLikeImageBytes(existing)) {
        this.adapter.touch(diskPath);
        this.knownCachedPaths.set(norm, diskPath);
        return existing;
      }
    }

    const existingFlight = this.inFlightFetches.get(norm);
    if (existingFlight !== undefined) {
      return existingFlight;
    }

    const task = (async (): Promise<Uint8Array | undefined> => {
      try {
        const headers: Record<string, string> = {
          'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36'
        };
        if (norm.includes('hdslb.com') || norm.includes('bilibili.com')) {
          headers['Referer'] = 'https://www.bilibili.com/';
        }
        const resp = await this.transport.request({
          url: norm,
          method: 'GET',
          headers,
          timeoutMs: 9000
        });
        if (resp.statusCode < 200 || resp.statusCode >= 300 || resp.bodyBytes === undefined) {
          return undefined;
        }
        if (!ArtworkCacheManager.looksLikeImageBytes(resp.bodyBytes)) {
          return undefined;
        }
        if (this.adapter.writeBytesAtomic(diskPath, resp.bodyBytes)) {
          this.knownCachedPaths.set(norm, diskPath);
          this.cacheRevision += 1;
          this.writeCounter += 1;
          if (this.writeCounter % 8 === 0) {
            this.enforceDiskBudget();
          }
        }
        return resp.bodyBytes;
      } catch {
        return undefined;
      } finally {
        this.inFlightFetches.delete(norm);
      }
    })();

    this.inFlightFetches.set(norm, task);
    return task;
  }

  /**
   * 后台静默预缓存一组曲目的缺失封面（限制最大并发 2，低功耗不抢占播放带宽）。
   */
  async precacheTracks(tracks: TrackItem[], maxCount: number = 60): Promise<number> {
    const urls: string[] = [];
    const seen = new Set<string>();
    for (let i = 0; i < tracks.length && urls.length < maxCount; i++) {
      const norm = ArtworkCacheManager.normalizeUrl(tracks[i].artworkUrl);
      if (
        (norm.startsWith('http://') || norm.startsWith('https://')) &&
        !seen.has(norm) &&
        this.resolveLocalCachedUri(norm) === undefined
      ) {
        seen.add(norm);
        urls.push(norm);
      }
    }
    if (urls.length === 0) { return 0; }

    let fetched = 0;
    let cursor = 0;
    const worker = async (): Promise<void> => {
      while (cursor < urls.length) {
        const idx = cursor++;
        const bytes = await this.loadOrFetchBytes(urls[idx]);
        if (bytes !== undefined) { fetched += 1; }
      }
    };
    await Promise.all([worker(), worker()]);
    this.enforceDiskBudget();
    return fetched;
  }

  /**
   * 按 `MediaCacheConfig.artworkBudgetBytes` 执行磁盘 LRU 淘汰，优先保护资料库/播放列表/已下载曲目封面。
   */
  enforceDiskBudget(explicitProtectedUrls?: Set<string>, budgetOverrideBytes?: number): number {
    const budget = budgetOverrideBytes !== undefined ? budgetOverrideBytes : this.cacheConfig.artworkBudgetBytes;
    if (budget === Number.MAX_SAFE_INTEGER) { return 0; }

    const entries = this.adapter.listFiles(this.artworkDir);
    let totalBytes = 0;
    for (let i = 0; i < entries.length; i++) {
      totalBytes += entries[i].sizeBytes;
    }
    if (totalBytes <= budget) { return 0; }

    const protectedNames = new Set<string>();
    const rawProtected = explicitProtectedUrls ?? (this.protectedUrlsProvider !== undefined ? this.protectedUrlsProvider() : undefined);
    if (rawProtected !== undefined) {
      rawProtected.forEach((url: string) => {
        const norm = ArtworkCacheManager.normalizeUrl(url);
        if (norm.startsWith('http://') || norm.startsWith('https://')) {
          protectedNames.add(ArtworkCacheManager.cacheFileNameForUrl(norm));
        }
      });
    }

    // 未受保护的旧封面优先淘汰；若仍超限再按最老访问时间淘汰受保护封面
    const unprotected: ArtworkDiskFileEntry[] = [];
    const protectedList: ArtworkDiskFileEntry[] = [];
    for (let i = 0; i < entries.length; i++) {
      if (protectedNames.has(entries[i].name)) {
        protectedList.push(entries[i]);
      } else {
        unprotected.push(entries[i]);
      }
    }
    unprotected.sort((a: ArtworkDiskFileEntry, b: ArtworkDiskFileEntry) => a.mtimeMs - b.mtimeMs);
    protectedList.sort((a: ArtworkDiskFileEntry, b: ArtworkDiskFileEntry) => a.mtimeMs - b.mtimeMs);

    const victims: ArtworkDiskFileEntry[] = [...unprotected, ...protectedList];
    let evicted = 0;
    for (let i = 0; i < victims.length && totalBytes > budget; i++) {
      this.adapter.remove(victims[i].fullPath);
      totalBytes -= victims[i].sizeBytes;
      evicted += 1;
    }
    if (evicted > 0) {
      this.knownCachedPaths.clear();
      this.cacheRevision += 1;
    }
    return evicted;
  }

  clearMemoryIndex(): void {
    this.knownCachedPaths.clear();
    this.paletteCache.clear();
    this.cacheRevision += 1;
  }

  // MARK: - 6-Color Dark Velvet Dynamic Palette Extraction & RGBA Decode

  cachedPalette(rawUrl: string): AlbumPalette | undefined {
    const norm = ArtworkCacheManager.normalizeUrl(rawUrl);
    return this.paletteCache.get(norm);
  }

  async extractPalette(rawUrl: string): Promise<AlbumPalette> {
    const norm = ArtworkCacheManager.normalizeUrl(rawUrl);
    if (norm === 'demo://aurora') {
      return new AlbumPalette(
        ['#13203A', '#1F3A5C', '#1C254A', '#2E2352', '#101829', '#203C54'],
        '#4CD2FF'
      );
    }
    if (norm === 'demo://crimson') {
      return new AlbumPalette(
        ['#2D1626', '#4A1D35', '#261838', '#52222E', '#181020', '#3C2240'],
        '#FF4E6B'
      );
    }
    const cached = this.paletteCache.get(norm);
    if (cached !== undefined) { return cached; }

    const bytes = await this.loadOrFetchBytes(norm);
    if (bytes === undefined) {
      return AlbumPalette.defaultVelvet();
    }

    let source: image.ImageSource | undefined = undefined;
    let pm: image.PixelMap | undefined = undefined;
    try {
      const ab = bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength);
      source = image.createImageSource(ab);
      pm = await source.createPixelMap({
        desiredSize: { width: 96, height: 96 },
        desiredPixelFormat: image.PixelMapFormat.RGBA_8888
      });
      const picker = await effectKit.createColorPicker(pm);
      const topColors = picker.getTopProportionColors(6);
      const rgbSeeds: RgbTriplet[] = [];
      for (let i = 0; i < topColors.length; i++) {
        const c = topColors[i];
        if (c !== null && c !== undefined) {
          rgbSeeds.push({ r: c.red, g: c.green, b: c.blue });
        }
      }
      if (rgbSeeds.length === 0) {
        const main = picker.getMainColorSync();
        rgbSeeds.push({ r: main.red, g: main.green, b: main.blue });
      }
      const palette = ArtworkCacheManager.buildVelvetPaletteFromRgbSeeds(rgbSeeds);
      if (this.paletteCache.size >= 256) {
        this.paletteCache.clear();
      }
      this.paletteCache.set(norm, palette);
      return palette;
    } catch {
      return AlbumPalette.defaultVelvet();
    } finally {
      if (pm !== undefined) { void pm.release(); }
      if (source !== undefined) { void source.release(); }
    }
  }

  /**
   * 从离线缓存直接下采样解码 RGBA8 像素缓冲，供 NDK OpenGL ES 3.0 流体舞台零重复下载纹理上传。
   */
  async decodeArtworkRgba(rawUrl: string, targetSide: number = 128): Promise<DecodedArtworkRgba | undefined> {
    const bytes = await this.loadOrFetchBytes(rawUrl);
    if (bytes === undefined) { return undefined; }
    let source: image.ImageSource | undefined = undefined;
    let pm: image.PixelMap | undefined = undefined;
    try {
      const ab = bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength);
      source = image.createImageSource(ab);
      pm = await source.createPixelMap({
        desiredSize: { width: targetSide, height: targetSide },
        desiredPixelFormat: image.PixelMapFormat.RGBA_8888
      });
      const info = await pm.getImageInfo();
      const rgba = new ArrayBuffer(info.size.width * info.size.height * 4);
      await pm.readPixelsToBuffer(rgba);
      return { width: info.size.width, height: info.size.height, rgba };
    } catch {
      return undefined;
    } finally {
      if (pm !== undefined) { void pm.release(); }
      if (source !== undefined) { void source.release(); }
    }
  }

  /**
   * 将原始封面主色样本规范化为 6 色暗丝绒流光调色板 + 高饱和高光色（纯计算，可单测验收）。
   */
  static buildVelvetPaletteFromRgbSeeds(seeds: RgbTriplet[]): AlbumPalette {
    if (seeds.length === 0) {
      return AlbumPalette.defaultVelvet();
    }
    const hsls: HslTriplet[] = seeds.map((c: RgbTriplet) => ArtworkCacheManager.rgbToHsl(c.r, c.g, c.b));
    const sixHex: string[] = [];
    const targetLuminances: number[] = [0.22, 0.28, 0.18, 0.26, 0.13, 0.20];
    const hueOffsets: number[] = [0, 14, -18, 28, -8, 42];

    for (let i = 0; i < 6; i++) {
      const base = hsls[i % hsls.length];
      const h = (base.h + (i >= hsls.length ? hueOffsets[i] : 0) + 360) % 360;
      const s = Math.max(0.24, Math.min(0.72, base.s < 0.12 ? 0.28 : base.s * 1.12));
      const l = Math.max(0.11, Math.min(0.34, targetLuminances[i] * 0.72 + base.l * 0.28));
      sixHex.push(ArtworkCacheManager.hslToHex(h, s, l));
    }

    // 选择饱和度最高的种子生成歌词轮廓高光色
    let vivid = hsls[0];
    for (let i = 1; i < hsls.length; i++) {
      if (hsls[i].s > vivid.s) { vivid = hsls[i]; }
    }
    const accentHex = ArtworkCacheManager.hslToHex(
      vivid.h,
      Math.max(0.58, Math.min(0.92, vivid.s * 1.25)),
      0.66
    );
    return new AlbumPalette(sixHex, accentHex);
  }

  static looksLikeImageBytes(bytes: Uint8Array): boolean {
    if (bytes.byteLength < 64) { return false; }
    // JPEG: FF D8 FF
    if (bytes[0] === 0xff && bytes[1] === 0xd8 && bytes[2] === 0xff) { return true; }
    // PNG: 89 50 4E 47
    if (bytes[0] === 0x89 && bytes[1] === 0x50 && bytes[2] === 0x4e && bytes[3] === 0x47) { return true; }
    // GIF: 47 49 46 38
    if (bytes[0] === 0x47 && bytes[1] === 0x49 && bytes[2] === 0x46 && bytes[3] === 0x38) { return true; }
    // WebP: RIFF....WEBP
    if (
      bytes[0] === 0x52 && bytes[1] === 0x49 && bytes[2] === 0x46 && bytes[3] === 0x46 &&
      bytes[8] === 0x57 && bytes[9] === 0x45 && bytes[10] === 0x42 && bytes[11] === 0x50
    ) { return true; }
    // HEIF / AVIF: ....ftyp
    if (bytes[4] === 0x66 && bytes[5] === 0x74 && bytes[6] === 0x79 && bytes[7] === 0x70) { return true; }
    return false;
  }

  private static rgbToHsl(r255: number, g255: number, b255: number): HslTriplet {
    const r = Math.max(0, Math.min(255, r255)) / 255.0;
    const g = Math.max(0, Math.min(255, g255)) / 255.0;
    const b = Math.max(0, Math.min(255, b255)) / 255.0;
    const maxC = Math.max(r, g, b);
    const minC = Math.min(r, g, b);
    const l = (maxC + minC) * 0.5;
    let h = 0;
    let s = 0;
    if (maxC !== minC) {
      const d = maxC - minC;
      s = l > 0.5 ? d / (2.0 - maxC - minC) : d / (maxC + minC);
      if (maxC === r) {
        h = ((g - b) / d + (g < b ? 6 : 0)) * 60;
      } else if (maxC === g) {
        h = ((b - r) / d + 2) * 60;
      } else {
        h = ((r - g) / d + 4) * 60;
      }
    }
    return { h, s, l };
  }

  private static hslToHex(hDeg: number, s: number, l: number): string {
    const c = (1 - Math.abs(2 * l - 1)) * s;
    const x = c * (1 - Math.abs(((hDeg / 60) % 2) - 1));
    const m = l - c * 0.5;
    let r = 0;
    let g = 0;
    let b = 0;
    if (hDeg < 60) { r = c; g = x; b = 0; }
    else if (hDeg < 120) { r = x; g = c; b = 0; }
    else if (hDeg < 180) { r = 0; g = c; b = x; }
    else if (hDeg < 240) { r = 0; g = x; b = c; }
    else if (hDeg < 300) { r = x; g = 0; b = c; }
    else { r = c; g = 0; b = x; }
    const toHex = (v: number): string => {
      const n = Math.max(0, Math.min(255, Math.round((v + m) * 255)));
      return n < 16 ? `0${n.toString(16).toUpperCase()}` : n.toString(16).toUpperCase();
    };
    return `#${toHex(r)}${toHex(g)}${toHex(b)}`;
  }
}
