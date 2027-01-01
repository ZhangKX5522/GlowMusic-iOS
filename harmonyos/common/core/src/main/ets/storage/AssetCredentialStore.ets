import { asset } from '@kit.AssetStoreKit';
import { util } from '@kit.ArkTS';

/**
 * 安全凭据存储后端接口（对应 iOS KeychainStore 抽象层，支持真机硬件 AssetStore 与单测内存替身）。
 */
export interface CredentialBackend {
  save(alias: string, secret: string): Promise<void>;
  load(alias: string): Promise<string | undefined>;
  remove(alias: string): Promise<void>;
}

function encodeUtf8(value: string): Uint8Array {
  const encoder = new util.TextEncoder();
  return encoder.encodeInto(value);
}

function decodeUtf8(bytes: Uint8Array): string {
  const decoder = util.TextDecoder.create('utf-8');
  return decoder.decodeToString(bytes);
}

/**
 * 生产后端：基于 HarmonyOS `@kit.AssetStoreKit` 硬件级安全资产存储。
 */
export class HarmonyAssetBackend implements CredentialBackend {
  async save(alias: string, secret: string): Promise<void> {
    const attr: asset.AssetMap = new Map();
    attr.set(asset.Tag.ALIAS, encodeUtf8(alias));
    attr.set(asset.Tag.SECRET, encodeUtf8(secret));
    attr.set(asset.Tag.ACCESSIBILITY, asset.Accessibility.DEVICE_FIRST_UNLOCKED);
    attr.set(asset.Tag.CONFLICT_RESOLUTION, asset.ConflictResolution.OVERWRITE);
    try {
      await asset.add(attr);
    } catch {
      try {
        const query: asset.AssetMap = new Map();
        query.set(asset.Tag.ALIAS, encodeUtf8(alias));
        const updateAttr: asset.AssetMap = new Map();
        updateAttr.set(asset.Tag.SECRET, encodeUtf8(secret));
        await asset.update(query, updateAttr);
      } catch {
        // Ignore non-fatal asset store update error on devices without hardware keystore
      }
    }
  }

  async load(alias: string): Promise<string | undefined> {
    const query: asset.AssetMap = new Map();
    query.set(asset.Tag.ALIAS, encodeUtf8(alias));
    query.set(asset.Tag.RETURN_TYPE, asset.ReturnType.ALL);
    try {
      const results: Array<asset.AssetMap> = await asset.query(query);
      if (results.length === 0) {
        return undefined;
      }
      const rawSecret = results[0].get(asset.Tag.SECRET);
      if (rawSecret instanceof Uint8Array) {
        return decodeUtf8(rawSecret);
      }
      return undefined;
    } catch {
      return undefined;
    }
  }

  async remove(alias: string): Promise<void> {
    const query: asset.AssetMap = new Map();
    query.set(asset.Tag.ALIAS, encodeUtf8(alias));
    try {
      await asset.remove(query);
    } catch {
      // Asset not found; treat remove as idempotent
    }
  }
}

/**
 * 单元测试内存凭据后端（零系统依赖，用于验证凭据读写/清理/隔离）。
 */
export class InMemoryCredentialBackend implements CredentialBackend {
  private readonly store: Map<string, string> = new Map<string, string>();

  async save(alias: string, secret: string): Promise<void> {
    this.store.set(alias, secret);
  }

  async load(alias: string): Promise<string | undefined> {
    return this.store.get(alias);
  }

  async remove(alias: string): Promise<void> {
    this.store.delete(alias);
  }
}

/**
 * Lumia 安全凭据存储（用于保存网易云 / B 站 / QQ / 酷狗 Cookie 与令牌）。
 */
export class AssetCredentialStore {
  private static readonly PREFIX: string = 'lumia.cred.';
  private readonly backend: CredentialBackend;

  constructor(backend: CredentialBackend = new HarmonyAssetBackend()) {
    this.backend = backend;
  }

  async setSecret(key: string, value: string): Promise<void> {
    const trimmed = value.trim();
    if (trimmed.length === 0) {
      await this.removeSecret(key);
      return;
    }
    await this.backend.save(`${AssetCredentialStore.PREFIX}${key}`, trimmed);
  }

  async getSecret(key: string): Promise<string | undefined> {
    return this.backend.load(`${AssetCredentialStore.PREFIX}${key}`);
  }

  async removeSecret(key: string): Promise<void> {
    await this.backend.remove(`${AssetCredentialStore.PREFIX}${key}`);
  }

  async hasSecret(key: string): Promise<boolean> {
    const value = await this.getSecret(key);
    return value !== undefined && value.length > 0;
  }
}
