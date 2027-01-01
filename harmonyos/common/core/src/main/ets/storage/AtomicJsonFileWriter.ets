import { fileIo } from '@kit.CoreFileKit';

export interface AtomicWriteResult {
  ok: boolean;
  errorMessage?: string;
}

export interface AtomicReadResult {
  text?: string;
  usedBackup: boolean;
  quarantinedCorruptedPath?: string;
  errorMessage?: string;
}

/**
 * 抽象文本持久层适配器：
 * - 生产环境走 `@kit.CoreFileKit` `fileIo`（原子 tmp -> fsync -> rename + .backup.json 容灾）
 * - 单元测试可注入 `InMemoryJsonStorageAdapter` 免磁盘依赖做冷重启与损坏隔离验收
 */
export interface JsonStorageAdapter {
  exists(path: string): boolean;
  readText(path: string): string | undefined;
  writeAtomic(path: string, backupPath: string, content: string, validator?: (raw: string) => boolean): AtomicWriteResult;
  quarantineCorrupted(path: string): string | undefined;
}

function getParentDirectory(filePath: string): string {
  const idx = filePath.lastIndexOf('/');
  if (idx <= 0) {
    return '';
  }
  return filePath.substring(0, idx);
}

function ensureDirectoryRecursive(dirPath: string): void {
  if (dirPath.length === 0) {
    return;
  }
  try {
    if (fileIo.accessSync(dirPath)) {
      return;
    }
  } catch {
    // Directory does not exist yet
  }
  const parent = getParentDirectory(dirPath);
  if (parent.length > 0 && parent !== dirPath) {
    ensureDirectoryRecursive(parent);
  }
  try {
    fileIo.mkdirSync(dirPath);
  } catch {
    // Concurrent creation or already exists
  }
}

/**
 * 基于 HarmonyOS `@kit.CoreFileKit` `fileIo` 的原子写盘适配器：
 * 写前校验并保留 `.backup.json` → 写 `.tmp` → `fsyncSync` 落盘 → `renameSync` 原子替换主文件。
 */
export class FileSystemJsonStorageAdapter implements JsonStorageAdapter {
  exists(path: string): boolean {
    try {
      return fileIo.accessSync(path);
    } catch {
      return false;
    }
  }

  readText(path: string): string | undefined {
    if (!this.exists(path)) {
      return undefined;
    }
    try {
      return fileIo.readTextSync(path);
    } catch {
      return undefined;
    }
  }

  writeAtomic(
    path: string,
    backupPath: string,
    content: string,
    validator?: (raw: string) => boolean
  ): AtomicWriteResult {
    try {
      const dir = getParentDirectory(path);
      ensureDirectoryRecursive(dir);

      // 若主文件已存在且内容有效，先保存一份灾难恢复副本
      if (this.exists(path)) {
        const existing = this.readText(path);
        if (existing !== undefined && existing.length > 0 && (!validator || validator(existing))) {
          this.writeTempAndRename(backupPath, existing);
        }
      }

      this.writeTempAndRename(path, content);
      return { ok: true };
    } catch (err) {
      const msg = err instanceof Error ? err.message : String(err);
      return { ok: false, errorMessage: msg };
    }
  }

  quarantineCorrupted(path: string): string | undefined {
    if (!this.exists(path)) {
      return undefined;
    }
    const stamp = Date.now();
    const quarantinedPath = `${path}.corrupted.${stamp}.json`;
    try {
      fileIo.renameSync(path, quarantinedPath);
      return quarantinedPath;
    } catch {
      return undefined;
    }
  }

  private writeTempAndRename(targetPath: string, content: string): void {
    const stamp = `${Date.now()}_${Math.floor(Math.random() * 100000)}`;
    const tmpPath = `${targetPath}.${stamp}.tmp`;
    let file: fileIo.File | undefined = undefined;
    try {
      file = fileIo.openSync(
        tmpPath,
        fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC | fileIo.OpenMode.WRITE_ONLY
      );
      fileIo.writeSync(file.fd, content);
      fileIo.fsyncSync(file.fd);
      fileIo.closeSync(file);
      file = undefined;
      fileIo.renameSync(tmpPath, targetPath);
    } catch (err) {
      if (file !== undefined) {
        try {
          fileIo.closeSync(file);
        } catch {
          // ignore
        }
      }
      try {
        if (fileIo.accessSync(tmpPath)) {
          fileIo.unlinkSync(tmpPath);
        }
      } catch {
        // ignore cleanup error
      }
      throw (err instanceof Error ? err : new Error(String(err)));
    }
  }
}

/**
 * 内存模拟存储适配器（专供 Hypium 单元测试模拟冷重启、备份恢复与主文件损坏隔离）
 */
export class InMemoryJsonStorageAdapter implements JsonStorageAdapter {
  private files: Map<string, string> = new Map<string, string>();

  exists(path: string): boolean {
    return this.files.has(path);
  }

  readText(path: string): string | undefined {
    return this.files.get(path);
  }

  setRaw(path: string, content: string): void {
    this.files.set(path, content);
  }

  writeAtomic(
    path: string,
    backupPath: string,
    content: string,
    validator?: (raw: string) => boolean
  ): AtomicWriteResult {
    const existing = this.files.get(path);
    if (existing !== undefined && existing.length > 0 && (!validator || validator(existing))) {
      this.files.set(backupPath, existing);
    }
    this.files.set(path, content);
    return { ok: true };
  }

  quarantineCorrupted(path: string): string | undefined {
    const existing = this.files.get(path);
    if (existing === undefined) {
      return undefined;
    }
    const quarantinedPath = `${path}.corrupted.${Date.now()}.json`;
    this.files.set(quarantinedPath, existing);
    this.files.delete(path);
    return quarantinedPath;
  }
}

/**
 * 防抖原子 JSON 写盘器：
 * - 播放期间高频断点保存走防抖合并，避免阻塞主线程
 * - 暂停、切歌、切换列表、退后台调用 `flushNow` 立即同步原子落盘
 */
export class AtomicJsonFileWriter {
  private readonly adapter: JsonStorageAdapter;
  private readonly mainPath: string;
  private readonly backupPath: string;
  private readonly validator?: (raw: string) => boolean;
  private debounceTimerId: number = -1;
  private pendingContent?: string;

  constructor(
    mainPath: string,
    backupPath: string,
    adapter: JsonStorageAdapter = new FileSystemJsonStorageAdapter(),
    validator?: (raw: string) => boolean
  ) {
    this.mainPath = mainPath;
    this.backupPath = backupPath;
    this.adapter = adapter;
    this.validator = validator;
  }

  readWithBackupFallback(): AtomicReadResult {
    const mainRaw = this.adapter.readText(this.mainPath);
    if (mainRaw !== undefined) {
      if (!this.validator || this.validator(mainRaw)) {
        return { text: mainRaw, usedBackup: false };
      }
      // 主文件损坏：绝不静默覆盖，先隔离主文件再尝试从备份文件恢复
      const quarantined = this.adapter.quarantineCorrupted(this.mainPath);
      const backupRaw = this.adapter.readText(this.backupPath);
      if (backupRaw !== undefined && (!this.validator || this.validator(backupRaw))) {
        return {
          text: backupRaw,
          usedBackup: true,
          quarantinedCorruptedPath: quarantined,
          errorMessage: '主文件已损坏，已隔离并从最近可用备份恢复'
        };
      }
      return {
        text: undefined,
        usedBackup: false,
        quarantinedCorruptedPath: quarantined,
        errorMessage: '主文件损坏且无可用备份，已隔离原文件以防数据覆盖'
      };
    }

    const backupRaw = this.adapter.readText(this.backupPath);
    if (backupRaw !== undefined && (!this.validator || this.validator(backupRaw))) {
      return { text: backupRaw, usedBackup: true };
    }
    return { text: undefined, usedBackup: false };
  }

  writeImmediate(content: string): AtomicWriteResult {
    this.cancelPendingDebounce();
    this.pendingContent = undefined;
    return this.adapter.writeAtomic(this.mainPath, this.backupPath, content, this.validator);
  }

  scheduleDebouncedWrite(content: string, delayMs: number = 900, onResult?: (res: AtomicWriteResult) => void): void {
    this.pendingContent = content;
    this.cancelPendingDebounce();
    this.debounceTimerId = setTimeout(() => {
      this.debounceTimerId = -1;
      const toWrite = this.pendingContent;
      this.pendingContent = undefined;
      if (toWrite !== undefined) {
        const res = this.adapter.writeAtomic(this.mainPath, this.backupPath, toWrite, this.validator);
        if (onResult) {
          onResult(res);
        }
      }
    }, Math.max(50, delayMs));
  }

  flushPending(): AtomicWriteResult | undefined {
    this.cancelPendingDebounce();
    const toWrite = this.pendingContent;
    this.pendingContent = undefined;
    if (toWrite === undefined) {
      return undefined;
    }
    return this.adapter.writeAtomic(this.mainPath, this.backupPath, toWrite, this.validator);
  }

  private cancelPendingDebounce(): void {
    if (this.debounceTimerId !== -1) {
      clearTimeout(this.debounceTimerId);
      this.debounceTimerId = -1;
    }
  }
}
