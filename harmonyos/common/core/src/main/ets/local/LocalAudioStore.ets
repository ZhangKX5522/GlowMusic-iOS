import { fileIo, hash } from '@kit.CoreFileKit';
import { image } from '@kit.ImageKit';
import { media } from '@kit.MediaKit';
import { decodeTextUtf8OrGbk } from '../lyrics/LyricCrypto';
import { ArtworkCacheManager } from '../media/ArtworkCacheManager';
import {
  LyricFormat,
  TrackItem,
  TrackItemData,
  TrackMediaKind,
  TrackOrigin
} from '../models/TrackModels';
import { sha256Hex } from '../network/CryptoUtil';
import {
  AtomicJsonFileWriter,
  FileSystemJsonStorageAdapter,
  JsonStorageAdapter
} from '../storage/AtomicJsonFileWriter';

export enum LocalTrackSortOrder {
  MANUAL = 'manual',
  IMPORTED_NEWEST = 'importedNewest',
  TITLE_ASCENDING = 'titleAscending',
  ARTIST_ASCENDING = 'artistAscending',
  ALBUM_ASCENDING = 'albumAscending',
  DURATION_ASCENDING = 'durationAscending',
  DURATION_DESCENDING = 'durationDescending',
  SIZE_DESCENDING = 'sizeDescending'
}

export const ALL_LOCAL_TRACK_SORT_ORDERS: LocalTrackSortOrder[] = [
  LocalTrackSortOrder.IMPORTED_NEWEST,
  LocalTrackSortOrder.MANUAL,
  LocalTrackSortOrder.TITLE_ASCENDING,
  LocalTrackSortOrder.ARTIST_ASCENDING,
  LocalTrackSortOrder.ALBUM_ASCENDING,
  LocalTrackSortOrder.DURATION_ASCENDING,
  LocalTrackSortOrder.DURATION_DESCENDING,
  LocalTrackSortOrder.SIZE_DESCENDING
];

export function getLocalTrackSortOrderLabel(order: LocalTrackSortOrder): string {
  switch (order) {
    case LocalTrackSortOrder.MANUAL:
      return '手动顺序';
    case LocalTrackSortOrder.IMPORTED_NEWEST:
      return '最近导入';
    case LocalTrackSortOrder.TITLE_ASCENDING:
      return '按标题';
    case LocalTrackSortOrder.ARTIST_ASCENDING:
      return '按艺人';
    case LocalTrackSortOrder.ALBUM_ASCENDING:
      return '按专辑';
    case LocalTrackSortOrder.DURATION_ASCENDING:
      return '时长从短到长';
    case LocalTrackSortOrder.DURATION_DESCENDING:
      return '时长从长到短';
    case LocalTrackSortOrder.SIZE_DESCENDING:
      return '体积从大到小';
  }
}

export interface LocalImportReport {
  importedTracks: TrackItem[];
  resolvedTracks: TrackItem[];
  skippedDuplicates: number;
  failedCount: number;
  summaryText: string;
}

export interface LocalAudioMetadata {
  title: string;
  artist: string;
  album: string;
  durationSec: number;
  coverBytes?: Uint8Array;
}

interface LocalAudioPersistenceBundleData {
  version: number;
  tracks: TrackItemData[];
  hashesByKey: Record<string, string>;
  updatedAt: number;
}

interface SidecarLyricHit {
  format: LyricFormat;
  content: string;
}

/**
 * 本地音频导入 I/O 抽象（生产使用 HarmonyOS `fileIo` / `hash` / `AVMetadataExtractor`，单测可注入内存适配器）。
 */
export interface LocalAudioIoAdapter {
  ensureDir(dirPath: string): void;
  exists(filePath: string): boolean;
  isDirectory(path: string): boolean;
  listAudioFilesRecursive(dirPath: string): string[];
  copySourceToFile(sourcePathOrUri: string, destPath: string): Promise<boolean>;
  sha256File(filePath: string): Promise<string>;
  fileSizeBytes(filePath: string): number;
  readSmallBytes(filePath: string, maxBytes: number): Uint8Array | undefined;
  extractMetadata(filePath: string, fallbackBaseName: string): Promise<LocalAudioMetadata>;
  removeFile(filePath: string): void;
}

export const SUPPORTED_LOCAL_AUDIO_EXTS: Set<string> = new Set<string>([
  'mp3', 'm4a', 'flac', 'wav', 'aiff', 'aif', 'aac', 'caf', 'alac', 'mp4', 'ogg', 'opus'
]);

export function parseFallbackFilenameMeta(baseName: string): [string, string] {
  const clean = baseName.trim();
  const sepIdx = clean.indexOf(' - ');
  if (sepIdx > 0 && sepIdx + 3 < clean.length) {
    const artist = clean.substring(0, sepIdx).trim();
    const title = clean.substring(sepIdx + 3).trim();
    if (artist.length > 0 && title.length > 0) {
      return [title, artist];
    }
  }
  return [clean.length > 0 ? clean : '未命名音频', '本地音频'];
}

export function extractFileExtension(pathOrUri: string): string {
  const decoded = safeDecodePathSegment(pathOrUri);
  const qIdx = decoded.indexOf('?');
  const bare = qIdx >= 0 ? decoded.substring(0, qIdx) : decoded;
  const slash = bare.lastIndexOf('/');
  const fileName = slash >= 0 ? bare.substring(slash + 1) : bare;
  const dot = fileName.lastIndexOf('.');
  return dot > 0 && dot + 1 < fileName.length ? fileName.substring(dot + 1).toLowerCase() : '';
}

export function extractBaseFileName(pathOrUri: string): string {
  const decoded = safeDecodePathSegment(pathOrUri);
  const qIdx = decoded.indexOf('?');
  const bare = qIdx >= 0 ? decoded.substring(0, qIdx) : decoded;
  const slash = bare.lastIndexOf('/');
  const fileName = slash >= 0 ? bare.substring(slash + 1) : bare;
  const dot = fileName.lastIndexOf('.');
  return dot > 0 ? fileName.substring(0, dot) : fileName;
}

function safeDecodePathSegment(raw: string): string {
  try {
    return decodeURIComponent(raw);
  } catch {
    return raw;
  }
}

export class HarmonyLocalAudioIoAdapter implements LocalAudioIoAdapter {
  ensureDir(dirPath: string): void {
    if (dirPath.length === 0) { return; }
    try {
      if (fileIo.accessSync(dirPath)) { return; }
    } catch {
      // recursively create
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

  isDirectory(path: string): boolean {
    try {
      const st = fileIo.statSync(path);
      return st.isDirectory();
    } catch {
      return false;
    }
  }

  listAudioFilesRecursive(dirPath: string): string[] {
    const out: string[] = [];
    const walk = (dir: string): void => {
      try {
        if (!fileIo.accessSync(dir)) { return; }
        const names = fileIo.listFileSync(dir);
        names.sort((a: string, b: string) => a.localeCompare(b));
        for (let i = 0; i < names.length; i++) {
          const name = names[i];
          if (name.startsWith('.')) { continue; }
          const full = `${dir}/${name}`;
          try {
            const st = fileIo.statSync(full);
            if (st.isDirectory()) {
              walk(full);
            } else if (st.isFile() && SUPPORTED_LOCAL_AUDIO_EXTS.has(extractFileExtension(name))) {
              out.push(full);
            }
          } catch {
            // skip unreadable entry
          }
        }
      } catch {
        // ignore unreadable dir
      }
    };
    walk(dirPath);
    return out;
  }

  async copySourceToFile(sourcePathOrUri: string, destPath: string): Promise<boolean> {
    const slash = destPath.lastIndexOf('/');
    if (slash > 0) {
      this.ensureDir(destPath.substring(0, slash));
    }
    const tmpPath = `${destPath}.${Date.now()}.tmp`;
    let srcFile: fileIo.File | undefined = undefined;
    let dstFile: fileIo.File | undefined = undefined;
    try {
      srcFile = fileIo.openSync(sourcePathOrUri, fileIo.OpenMode.READ_ONLY);
      dstFile = fileIo.openSync(
        tmpPath,
        fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC
      );
      const chunk = new ArrayBuffer(256 * 1024);
      let readLen = fileIo.readSync(srcFile.fd, chunk);
      while (readLen > 0) {
        fileIo.writeSync(dstFile.fd, chunk, { length: readLen });
        readLen = fileIo.readSync(srcFile.fd, chunk);
      }
      fileIo.fsyncSync(dstFile.fd);
      fileIo.closeSync(dstFile);
      dstFile = undefined;
      fileIo.closeSync(srcFile);
      srcFile = undefined;
      if (this.exists(destPath)) {
        try { fileIo.unlinkSync(destPath); } catch { /* ignore */ }
      }
      fileIo.renameSync(tmpPath, destPath);
      return true;
    } catch {
      if (dstFile !== undefined) {
        try { fileIo.closeSync(dstFile); } catch { /* ignore */ }
      }
      if (srcFile !== undefined) {
        try { fileIo.closeSync(srcFile); } catch { /* ignore */ }
      }
      try { fileIo.unlinkSync(tmpPath); } catch { /* ignore */ }
      return false;
    }
  }

  async sha256File(filePath: string): Promise<string> {
    try {
      const digest = await hash.hash(filePath, 'sha256');
      if (digest.length === 64) {
        return digest.toLowerCase();
      }
    } catch {
      // fallback to reading head/size hash below
    }
    const head = this.readSmallBytes(filePath, 1024 * 1024);
    const size = this.fileSizeBytes(filePath);
    let seed = `len:${size}:`;
    if (head !== undefined) {
      const step = Math.max(1, Math.floor(head.byteLength / 512));
      for (let i = 0; i < head.byteLength; i += step) {
        seed += head[i].toString(16);
      }
    }
    return sha256Hex(seed);
  }

  fileSizeBytes(filePath: string): number {
    try {
      return fileIo.statSync(filePath).size;
    } catch {
      return 0;
    }
  }

  readSmallBytes(filePath: string, maxBytes: number): Uint8Array | undefined {
    let f: fileIo.File | undefined = undefined;
    try {
      const st = fileIo.statSync(filePath);
      if (st.size <= 0 || st.size > maxBytes) { return undefined; }
      f = fileIo.openSync(filePath, fileIo.OpenMode.READ_ONLY);
      const buf = new ArrayBuffer(st.size);
      const n = fileIo.readSync(f.fd, buf);
      return n > 0 ? new Uint8Array(buf, 0, n) : undefined;
    } catch {
      return undefined;
    } finally {
      if (f !== undefined) {
        try { fileIo.closeSync(f); } catch { /* ignore */ }
      }
    }
  }

  async extractMetadata(filePath: string, fallbackBaseName: string): Promise<LocalAudioMetadata> {
    const fallbackPair = parseFallbackFilenameMeta(fallbackBaseName);
    let title = '';
    let artist = '';
    let album = '';
    let durationSec = 0;
    let coverBytes: Uint8Array | undefined = undefined;

    let f: fileIo.File | undefined = undefined;
    let extractor: media.AVMetadataExtractor | undefined = undefined;
    let pixelMap: image.PixelMap | undefined = undefined;
    let packer: image.ImagePacker | undefined = undefined;
    try {
      const size = this.fileSizeBytes(filePath);
      if (size > 0) {
        f = fileIo.openSync(filePath, fileIo.OpenMode.READ_ONLY);
        extractor = await media.createAVMetadataExtractor();
        extractor.fdSrc = { fd: f.fd, offset: 0, length: size };
        const meta = await extractor.fetchMetadata();
        title = (meta.title ?? '').trim();
        artist = (meta.artist ?? meta.albumArtist ?? meta.author ?? '').trim();
        album = (meta.album ?? '').trim();
        const durMs = Number(meta.duration ?? '0');
        if (Number.isFinite(durMs) && durMs > 0) {
          durationSec = Math.round(durMs / 1000);
        }
        try {
          pixelMap = await extractor.fetchAlbumCover();
          if (pixelMap !== undefined) {
            packer = image.createImagePacker();
            const packed = await packer.packToData(pixelMap, { format: 'image/jpeg', quality: 88 });
            if (packed.byteLength >= 64) {
              coverBytes = new Uint8Array(packed);
            }
          }
        } catch {
          // Many audio files have no embedded cover; ignore gracefully
        }
      }
    } catch {
      // Fallback to filename metadata
    } finally {
      if (packer !== undefined) {
        try { await packer.release(); } catch { /* ignore */ }
      }
      if (pixelMap !== undefined) {
        try { await pixelMap.release(); } catch { /* ignore */ }
      }
      if (extractor !== undefined) {
        try { await extractor.release(); } catch { /* ignore */ }
      }
      if (f !== undefined) {
        try { fileIo.closeSync(f); } catch { /* ignore */ }
      }
    }

    if (title.length === 0) {
      title = fallbackPair[0];
      if (artist.length === 0) {
        artist = fallbackPair[1];
      }
    }
    if (artist.length === 0) {
      artist = '本地音频';
    }
    return { title, artist, album, durationSec, coverBytes };
  }

  removeFile(filePath: string): void {
    try {
      if (fileIo.accessSync(filePath)) {
        fileIo.unlinkSync(filePath);
      }
    } catch {
      // ignore
    }
  }
}

interface MemoryFileEntry {
  bytes: Uint8Array;
  meta?: LocalAudioMetadata;
}

/**
 * 内存模拟音频 I/O 适配器（供 Hypium 自动化单元测试验收去重、封面登记、外挂歌词、排序与冷启恢复）。
 */
export class InMemoryLocalAudioIoAdapter implements LocalAudioIoAdapter {
  private readonly files: Map<string, MemoryFileEntry> = new Map();
  private readonly dirs: Set<string> = new Set();

  seedFile(path: string, bytes: Uint8Array, meta?: LocalAudioMetadata): void {
    this.files.set(path, { bytes: bytes.slice(), meta });
    let cur = path;
    while (cur.includes('/')) {
      const idx = cur.lastIndexOf('/');
      if (idx <= 0) { break; }
      cur = cur.substring(0, idx);
      this.dirs.add(cur);
    }
  }

  ensureDir(dirPath: string): void {
    this.dirs.add(dirPath);
  }

  exists(filePath: string): boolean {
    return this.files.has(filePath);
  }

  isDirectory(path: string): boolean {
    return this.dirs.has(path) && !this.files.has(path);
  }

  listAudioFilesRecursive(dirPath: string): string[] {
    const prefix = dirPath.endsWith('/') ? dirPath : `${dirPath}/`;
    const out: string[] = [];
    this.files.forEach((_v: MemoryFileEntry, p: string) => {
      if (p.startsWith(prefix)) {
        const name = p.substring(p.lastIndexOf('/') + 1);
        if (!name.startsWith('.') && SUPPORTED_LOCAL_AUDIO_EXTS.has(extractFileExtension(name))) {
          out.push(p);
        }
      }
    });
    out.sort((a: string, b: string) => a.localeCompare(b));
    return out;
  }

  async copySourceToFile(sourcePathOrUri: string, destPath: string): Promise<boolean> {
    const key = sourcePathOrUri.startsWith('file://') ? sourcePathOrUri.substring(7) : sourcePathOrUri;
    const src = this.files.get(key);
    if (src === undefined) { return false; }
    this.seedFile(destPath, src.bytes, src.meta);
    return true;
  }

  async sha256File(filePath: string): Promise<string> {
    const entry = this.files.get(filePath);
    if (entry === undefined) { return sha256Hex(filePath); }
    let raw = '';
    for (let i = 0; i < entry.bytes.byteLength; i++) {
      raw += String.fromCharCode(entry.bytes[i]);
    }
    return sha256Hex(raw);
  }

  fileSizeBytes(filePath: string): number {
    return this.files.get(filePath)?.bytes.byteLength ?? 0;
  }

  readSmallBytes(filePath: string, maxBytes: number): Uint8Array | undefined {
    const entry = this.files.get(filePath);
    if (entry === undefined || entry.bytes.byteLength > maxBytes) { return undefined; }
    return entry.bytes.slice();
  }

  async extractMetadata(filePath: string, fallbackBaseName: string): Promise<LocalAudioMetadata> {
    const entry = this.files.get(filePath);
    if (entry?.meta !== undefined) {
      return entry.meta;
    }
    const pair = parseFallbackFilenameMeta(fallbackBaseName);
    return { title: pair[0], artist: pair[1], album: '', durationSec: 180 };
  }

  removeFile(filePath: string): void {
    this.files.delete(filePath);
  }
}

/**
 * 本地音乐核心曲库与导入引擎（1:1 移植 iOS `LocalAudioStore`）：
 * - 支持从系统文件选择器、文件夹、系统「用其他应用打开」及局域网 Wi-Fi 传歌导入 MP3/M4A/FLAC/WAV/AIFF/AAC/OGG/OPUS；
 * - 流式拷贝至应用私有沙盒 `LocalAudio/`（彻底免疫外部 URI 权限失效），基于 SHA-256 自动去重；
 * - 使用 `@kit.MediaKit` `AVMetadataExtractor` 提取标题、艺人、专辑、时长与内嵌封面（持久化进 `ArtworkCacheManager`），自动配对同目录同名 `.ttml`/`.lrc` 外挂歌词；
 * - 支持多维排序、实时检索、元数据编辑、拖拽重排、批量删除与原子索引持久化。
 */
@ObservedV2
export class LocalAudioStore {
  @Trace tracks: TrackItem[] = [];
  @Trace isImporting: boolean = false;
  @Trace importProgressText: string = '';
  @Trace revision: number = 0;

  readonly baseDirectory: string;
  readonly audioDirectory: string;
  private readonly indexWriter: AtomicJsonFileWriter;
  private readonly io: LocalAudioIoAdapter;
  private readonly artworkCache?: ArtworkCacheManager;
  private hashesByKey: Map<string, string> = new Map();

  constructor(
    storageDir: string,
    artworkCache?: ArtworkCacheManager,
    storageAdapter: JsonStorageAdapter = new FileSystemJsonStorageAdapter(),
    ioAdapter: LocalAudioIoAdapter = new HarmonyLocalAudioIoAdapter()
  ) {
    this.baseDirectory = storageDir;
    this.audioDirectory = `${storageDir}/LocalAudio`;
    this.artworkCache = artworkCache;
    this.io = ioAdapter;
    this.indexWriter = new AtomicJsonFileWriter(
      `${storageDir}/local-audio-index.json`,
      `${storageDir}/local-audio-index.backup.json`,
      storageAdapter
    );
    this.io.ensureDir(this.audioDirectory);
    this.loadFromDisk();
  }

  get totalBytes(): number {
    let sum = 0;
    for (let i = 0; i < this.tracks.length; i++) {
      sum += Math.max(0, this.tracks[i].fileSizeBytes ?? 0);
    }
    return sum;
  }

  filePathForTrack(track: TrackItem): string | undefined {
    const rel = track.localFileRelativePath;
    if (rel === undefined || rel.trim().length === 0) { return undefined; }
    const full = rel.startsWith('/') ? rel : `${this.baseDirectory}/${rel}`;
    return this.io.exists(full) ? full : undefined;
  }

  // MARK: - Import Pipeline (Picker / Folders / Open-In / Wi-Fi Staging)

  async importSources(sources: string[]): Promise<LocalImportReport> {
    if (sources.length === 0) {
      return {
        importedTracks: [],
        resolvedTracks: [],
        skippedDuplicates: 0,
        failedCount: 0,
        summaryText: '未选择任何音频文件'
      };
    }

    this.isImporting = true;
    this.importProgressText = '正在扫描音频文件…';
    try {
      const expanded: string[] = [];
      for (let i = 0; i < sources.length; i++) {
        const raw = sources[i].trim();
        if (raw.length === 0) { continue; }
        const plain = raw.startsWith('file://') ? raw.substring(7) : raw;
        if (this.io.isDirectory(plain)) {
          const nested = this.io.listAudioFilesRecursive(plain);
          for (let j = 0; j < nested.length; j++) {
            expanded.push(nested[j]);
          }
        } else {
          const ext = extractFileExtension(raw);
          if (SUPPORTED_LOCAL_AUDIO_EXTS.has(ext) || raw.startsWith('file://')) {
            expanded.push(raw);
          }
        }
      }

      const existingByHash = new Map<string, TrackItem>();
      for (let i = 0; i < this.tracks.length; i++) {
        const t = this.tracks[i];
        const h = this.hashesByKey.get(t.canonicalKey);
        if (h !== undefined) {
          existingByHash.set(h, t);
        }
      }

      const imported: TrackItem[] = [];
      const resolved: TrackItem[] = [];
      let skipped = 0;
      let failed = 0;
      const total = expanded.length;
      const nextTracks = this.tracks.slice();

      for (let i = 0; i < total; i++) {
        const src = expanded[i];
        this.importProgressText = `正在导入 ${i + 1}/${total}…`;

        const extRaw = extractFileExtension(src);
        const ext = SUPPORTED_LOCAL_AUDIO_EXTS.has(extRaw) ? extRaw : 'mp3';
        const baseName = extractBaseFileName(src);
        const stagingPath = `${this.audioDirectory}/.import-${Date.now()}-${i}.${ext}`;

        const copied = await this.io.copySourceToFile(src, stagingPath);
        if (!copied) {
          failed += 1;
          continue;
        }

        const sizeBytes = this.io.fileSizeBytes(stagingPath);
        if (sizeBytes <= 0) {
          this.io.removeFile(stagingPath);
          failed += 1;
          continue;
        }

        const digest = await this.io.sha256File(stagingPath);
        const existingHit = existingByHash.get(digest);
        if (existingHit !== undefined) {
          this.io.removeFile(stagingPath);
          skipped += 1;
          resolved.push(existingHit);
          continue;
        }

        const fileName = `${digest.substring(0, 20)}.${ext}`;
        const relPath = `LocalAudio/${fileName}`;
        const finalPath = `${this.baseDirectory}/${relPath}`;
        const moved = await this.io.copySourceToFile(stagingPath, finalPath);
        this.io.removeFile(stagingPath);
        if (!moved) {
          failed += 1;
          continue;
        }

        const meta = await this.io.extractMetadata(finalPath, baseName);
        const sidecar = this.loadSidecarLyrics(src);

        const trackId = `local-audio:${digest.substring(0, 16)}`;
        let artworkUrl = '';
        if (meta.coverBytes !== undefined && this.artworkCache !== undefined) {
          artworkUrl = this.artworkCache.registerLocalArtworkBytes(trackId, meta.coverBytes) ?? '';
        }

        const lossless = ext === 'flac' || ext === 'wav' || ext === 'aiff' || ext === 'aif' || ext === 'alac';
        const track = new TrackItem({
          id: trackId,
          rawId: digest.substring(0, 16),
          backend: 'local',
          title: meta.title,
          artist: meta.artist,
          album: meta.album,
          durationSec: meta.durationSec,
          artworkUrl,
          traits: lossless ? ['lossless'] : undefined,
          key: trackId,
          addedAt: Date.now(),
          origin: new TrackOrigin('local', 'local', trackId).toJSON(),
          inlineLyricFormat: sidecar?.format,
          inlineLyricContent: sidecar?.content,
          mediaKind: TrackMediaKind.LOCAL_AUDIO,
          localFileRelativePath: relPath,
          fileSizeBytes: sizeBytes,
          downloadedQuality: ext.toUpperCase()
        });

        existingByHash.set(digest, track);
        this.hashesByKey.set(track.canonicalKey, digest);
        nextTracks.unshift(track);
        imported.push(track);
        resolved.push(track);
      }

      if (imported.length > 0) {
        this.tracks = nextTracks;
        this.revision += 1;
        this.saveNow();
      }

      return {
        importedTracks: imported,
        resolvedTracks: resolved,
        skippedDuplicates: skipped,
        failedCount: failed,
        summaryText: LocalAudioStore.buildSummaryText(imported.length, skipped, failed)
      };
    } finally {
      this.isImporting = false;
      this.importProgressText = '';
    }
  }

  private static buildSummaryText(importedCount: number, skipped: number, failed: number): string {
    if (importedCount === 0 && skipped > 0) {
      return `所选 ${skipped} 首本地音频已在曲库中，已自动去重`;
    }
    const parts: string[] = [`成功导入 ${importedCount} 首本地音频`];
    if (skipped > 0) { parts.push(`跳过重复 ${skipped} 首`); }
    if (failed > 0) { parts.push(`失败 ${failed} 个`); }
    return parts.join(' · ');
  }

  // MARK: - Manage, Edit, Sort & Delete

  updateMetadata(trackKey: string, title: string, artist: string, album: string): boolean {
    const idx = this.tracks.findIndex((t: TrackItem) => t.canonicalKey === trackKey);
    if (idx < 0) { return false; }
    const next = this.tracks.slice();
    const cloned = next[idx].clone();
    const cleanTitle = title.trim();
    const cleanArtist = artist.trim();
    const cleanAlbum = album.trim();
    if (cleanTitle.length > 0) { cloned.title = cleanTitle; }
    cloned.artist = cleanArtist.length > 0 ? cleanArtist : '未知艺人';
    cloned.album = cleanAlbum;
    next[idx] = cloned;
    this.tracks = next;
    this.revision += 1;
    this.saveNow();
    return true;
  }

  moveTrack(fromIndex: number, toIndex: number): void {
    if (
      fromIndex < 0 || fromIndex >= this.tracks.length ||
      toIndex < 0 || toIndex >= this.tracks.length ||
      fromIndex === toIndex
    ) {
      return;
    }
    const next = this.tracks.slice();
    const moved = next.splice(fromIndex, 1)[0];
    next.splice(toIndex, 0, moved);
    this.tracks = next;
    this.revision += 1;
    this.saveNow();
  }

  deleteTracks(keys: Set<string>): number {
    if (keys.size === 0) { return 0; }
    let removed = 0;
    const kept: TrackItem[] = [];
    for (let i = 0; i < this.tracks.length; i++) {
      const t = this.tracks[i];
      if (keys.has(t.canonicalKey)) {
        const full = this.filePathForTrack(t);
        if (full !== undefined) {
          this.io.removeFile(full);
        }
        this.hashesByKey.delete(t.canonicalKey);
        removed += 1;
      } else {
        kept.push(t);
      }
    }
    if (removed > 0) {
      this.tracks = kept;
      this.revision += 1;
      this.saveNow();
    }
    return removed;
  }

  sortedTracks(order: LocalTrackSortOrder, query: string = ''): TrackItem[] {
    const q = query.trim().toLowerCase();
    const base = q.length === 0
      ? this.tracks.slice()
      : this.tracks.filter((t: TrackItem) =>
          t.title.toLowerCase().includes(q) ||
          t.artist.toLowerCase().includes(q) ||
          t.album.toLowerCase().includes(q)
        );
    switch (order) {
      case LocalTrackSortOrder.MANUAL:
        return base;
      case LocalTrackSortOrder.IMPORTED_NEWEST:
        return base.sort((a: TrackItem, b: TrackItem) => (b.addedAt ?? 0) - (a.addedAt ?? 0));
      case LocalTrackSortOrder.TITLE_ASCENDING:
        return base.sort((a: TrackItem, b: TrackItem) => a.title.localeCompare(b.title));
      case LocalTrackSortOrder.ARTIST_ASCENDING:
        return base.sort((a: TrackItem, b: TrackItem) => a.artist.localeCompare(b.artist));
      case LocalTrackSortOrder.ALBUM_ASCENDING:
        return base.sort((a: TrackItem, b: TrackItem) => a.album.localeCompare(b.album));
      case LocalTrackSortOrder.DURATION_ASCENDING:
        return base.sort((a: TrackItem, b: TrackItem) => a.durationSec - b.durationSec);
      case LocalTrackSortOrder.DURATION_DESCENDING:
        return base.sort((a: TrackItem, b: TrackItem) => b.durationSec - a.durationSec);
      case LocalTrackSortOrder.SIZE_DESCENDING:
        return base.sort((a: TrackItem, b: TrackItem) => (b.fileSizeBytes ?? 0) - (a.fileSizeBytes ?? 0));
    }
  }

  flushPendingWrites(): void {
    this.saveNow();
  }

  // MARK: - Sidecar Lyrics & Persistence

  private loadSidecarLyrics(sourcePathOrUri: string): SidecarLyricHit | undefined {
    const plain = sourcePathOrUri.startsWith('file://') ? sourcePathOrUri.substring(7) : sourcePathOrUri;
    const dot = plain.lastIndexOf('.');
    if (dot <= 0) { return undefined; }
    const stem = plain.substring(0, dot);
    const candidates: [string, LyricFormat][] = [
      [`${stem}.ttml`, LyricFormat.TTML],
      [`${stem}.lrc`, LyricFormat.LRC]
    ];
    for (let i = 0; i < candidates.length; i++) {
      const path = candidates[i][0];
      const fmt = candidates[i][1];
      if (!this.io.exists(path)) { continue; }
      const bytes = this.io.readSmallBytes(path, 4 * 1024 * 1024);
      if (bytes === undefined) { continue; }
      const decoded = decodeTextUtf8OrGbk(bytes);
      const text = (decoded ?? '').trim();
      if (text.length > 0) {
        return { format: fmt, content: text };
      }
    }
    return undefined;
  }

  private loadFromDisk(): void {
    const read = this.indexWriter.readWithBackupFallback();
    if (read.text === undefined) {
      this.tracks = [];
      this.hashesByKey.clear();
      return;
    }
    try {
      const parsed = JSON.parse(read.text) as LocalAudioPersistenceBundleData;
      const valid: TrackItem[] = [];
      const validKeys = new Set<string>();
      const rawTracks = parsed.tracks ?? [];
      for (let i = 0; i < rawTracks.length; i++) {
        const t = TrackItem.fromJSON(rawTracks[i]);
        if (this.filePathForTrack(t) !== undefined) {
          valid.push(t);
          validKeys.add(t.canonicalKey);
        }
      }
      this.tracks = valid;
      this.hashesByKey.clear();
      const rawHashes = parsed.hashesByKey ?? {};
      const keys = Object.keys(rawHashes);
      for (let i = 0; i < keys.length; i++) {
        if (validKeys.has(keys[i])) {
          this.hashesByKey.set(keys[i], rawHashes[keys[i]]);
        }
      }
      this.revision += 1;
    } catch {
      this.tracks = [];
      this.hashesByKey.clear();
    }
  }

  private saveNow(): void {
    const hashesObj: Record<string, string> = {};
    this.hashesByKey.forEach((v: string, k: string) => { hashesObj[k] = v; });
    const bundle: LocalAudioPersistenceBundleData = {
      version: 1,
      tracks: this.tracks.map((t: TrackItem): TrackItemData => t.toJSON()),
      hashesByKey: hashesObj,
      updatedAt: Date.now() / 1000
    };
    this.indexWriter.writeImmediate(JSON.stringify(bundle, null, 2));
  }
}
