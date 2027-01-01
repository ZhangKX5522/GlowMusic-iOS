import { rcp } from '@kit.RemoteCommunicationKit';
import { util } from '@kit.ArkTS';

export type JsonObj = Record<string, Object | null | undefined>;

export interface HttpQueryPair {
  key: string;
  value: string;
}

export interface HttpRequestParams {
  url: string;
  method?: 'GET' | 'POST';
  headers?: Record<string, string>;
  body?: string;
  timeoutMs?: number;
  autoRedirect?: boolean;
}

export interface HttpResponseResult {
  statusCode: number;
  bodyText: string;
  bodyBytes?: Uint8Array;
  headers: Record<string, string>;
  setCookieLines: string[];
  effectiveUrl?: string;
}

/**
 * 统一 HTTP 传输层抽象（生产走 `@kit.RemoteCommunicationKit` `rcp`，单测可注入内存替身）。
 */
export interface HttpTransport {
  request(params: HttpRequestParams): Promise<HttpResponseResult>;
}

/**
 * 基于 HarmonyOS `@kit.RemoteCommunicationKit`（`rcp`）的原生 C++ 高性能 HTTP 客户端：
 * - 支持独立请求级 Header（Cookie / Referer / Origin / UA），不污染全局会话 Cookie；
 * - 完整提取 `Set-Cookie` 与 `response.cookies` 供扫码登录凭证解析；
 * - 支持独立超时与 `autoRedirect` 开关（QQ 登录跳转拦截必需）。
 */
export class RcpHttpTransport implements HttpTransport {
  private static sharedSession?: rcp.Session;

  private static getSession(): rcp.Session {
    if (RcpHttpTransport.sharedSession === undefined) {
      try {
        RcpHttpTransport.sharedSession = rcp.createSession();
      } catch (err) {
        throw (err instanceof Error ? err : new Error(String(err)));
      }
    }
    return RcpHttpTransport.sharedSession;
  }

  async request(params: HttpRequestParams): Promise<HttpResponseResult> {
    const reqHeaders: rcp.RequestHeaders = {};
    if (params.headers !== undefined) {
      const keys = Object.keys(params.headers);
      for (let i = 0; i < keys.length; i++) {
        const k = keys[i];
        reqHeaders[k] = params.headers[k];
      }
    }

    const timeoutMs = params.timeoutMs ?? 10000;
    const config: rcp.Configuration = {
      transfer: {
        autoRedirect: params.autoRedirect ?? true,
        timeout: {
          connectMs: Math.min(timeoutMs, 8000),
          transferMs: timeoutMs
        }
      }
    };

    const req = new rcp.Request(
      params.url,
      params.method ?? 'GET',
      reqHeaders,
      params.body,
      undefined,
      undefined,
      config
    );

    const session = RcpHttpTransport.getSession();
    let resp: rcp.Response;
    try {
      resp = await session.fetch(req);
    } catch (err) {
      throw (err instanceof Error ? err : new Error(String(err)));
    }
    let bodyText = '';
    let bodyBytes: Uint8Array | undefined = undefined;
    if (resp.body !== undefined) {
      bodyBytes = new Uint8Array(resp.body);
      try {
        const decoder = util.TextDecoder.create('utf-8', { ignoreBOM: true });
        bodyText = decoder.decodeToString(bodyBytes);
      } catch {
        const str = resp.toString();
        bodyText = str !== null ? str : '';
      }
    } else {
      const str = resp.toString();
      bodyText = str !== null ? str : '';
    }

    const flatHeaders: Record<string, string> = {};
    const setCookieLines: string[] = [];
    const headerKeys = Object.keys(resp.headers);
    for (let i = 0; i < headerKeys.length; i++) {
      const hk = headerKeys[i];
      const lower = hk.toLowerCase();
      const rawVal = resp.headers[hk];
      if (rawVal === undefined) {
        continue;
      }
      if (Array.isArray(rawVal)) {
        if (lower === 'set-cookie') {
          for (let j = 0; j < rawVal.length; j++) {
            setCookieLines.push(rawVal[j]);
          }
        }
        flatHeaders[lower] = rawVal.join(', ');
      } else {
        if (lower === 'set-cookie') {
          setCookieLines.push(rawVal);
        }
        flatHeaders[lower] = rawVal;
      }
    }

    if (resp.cookies !== undefined) {
      for (let i = 0; i < resp.cookies.length; i++) {
        const c = resp.cookies[i];
        if (c.name.length > 0 && c.value !== undefined && c.value.length > 0) {
          setCookieLines.push(`${c.name}=${c.value}`);
        }
      }
    }

    return {
      statusCode: resp.statusCode,
      bodyText,
      bodyBytes,
      headers: flatHeaders,
      setCookieLines,
      effectiveUrl: resp.effectiveUrl !== undefined ? resp.effectiveUrl.href : undefined
    };
  }
}

export const defaultHttpTransport: HttpTransport = new RcpHttpTransport();

/**
 * 严格 RFC 3986 百分号编码（兼容 B 站 WBI 签名与网易云表单编码）。
 */
export function rfc3986Encode(value: string): string {
  return encodeURIComponent(value).replace(/[!'()*]/g, (ch: string) => {
    const code = ch.charCodeAt(0).toString(16).toUpperCase();
    return `%${code.length < 2 ? '0' + code : code}`;
  });
}

export function encodeFormPairs(pairs: HttpQueryPair[]): string {
  const parts: string[] = [];
  for (let i = 0; i < pairs.length; i++) {
    parts.push(`${rfc3986Encode(pairs[i].key)}=${rfc3986Encode(pairs[i].value)}`);
  }
  return parts.join('&');
}

export function buildUrlWithQuery(baseUrl: string, query: HttpQueryPair[]): string {
  if (query.length === 0) {
    return baseUrl;
  }
  const encoded = encodeFormPairs(query);
  const sep = baseUrl.includes('?') ? '&' : '?';
  return `${baseUrl}${sep}${encoded}`;
}

export function parseJsonObject(text: string): JsonObj | undefined {
  const trimmed = text.trim();
  if (trimmed.length === 0) {
    return undefined;
  }
  try {
    const parsed: Object = JSON.parse(trimmed);
    if (parsed !== null && typeof parsed === 'object' && !Array.isArray(parsed)) {
      return parsed as JsonObj;
    }
    return undefined;
  } catch {
    return undefined;
  }
}

export function asJsonObj(val: Object | null | undefined): JsonObj | undefined {
  if (val !== null && val !== undefined && typeof val === 'object' && !Array.isArray(val)) {
    return val as JsonObj;
  }
  return undefined;
}

export function asJsonObjArray(val: Object | null | undefined): JsonObj[] {
  if (!Array.isArray(val)) {
    return [];
  }
  const out: JsonObj[] = [];
  const rawArr = val as Object[];
  for (let i = 0; i < rawArr.length; i++) {
    const item = asJsonObj(rawArr[i]);
    if (item !== undefined) {
      out.push(item);
    }
  }
  return out;
}

export function asStringArray(val: Object | null | undefined): string[] {
  if (!Array.isArray(val)) {
    return [];
  }
  const out: string[] = [];
  const rawArr = val as Object[];
  for (let i = 0; i < rawArr.length; i++) {
    if (typeof rawArr[i] === 'string') {
      out.push(rawArr[i] as string);
    }
  }
  return out;
}

export function asRawArray(val: Object | null | undefined): Object[] {
  if (!Array.isArray(val)) {
    return [];
  }
  return val as Object[];
}

export function getObj(obj: JsonObj | undefined, key: string): JsonObj | undefined {
  if (obj === undefined) {
    return undefined;
  }
  return asJsonObj(obj[key]);
}

export function getObjArray(obj: JsonObj | undefined, key: string): JsonObj[] {
  if (obj === undefined) {
    return [];
  }
  return asJsonObjArray(obj[key]);
}

export function getStr(obj: JsonObj | undefined, key: string, fallback: string = ''): string {
  if (obj === undefined) {
    return fallback;
  }
  const v = obj[key];
  if (typeof v === 'string') {
    return v;
  }
  if (typeof v === 'number' && Number.isFinite(v)) {
    return `${v}`;
  }
  return fallback;
}

export function getNum(obj: JsonObj | undefined, key: string, fallback: number = 0): number {
  if (obj === undefined) {
    return fallback;
  }
  const v = obj[key];
  if (typeof v === 'number' && Number.isFinite(v)) {
    return v;
  }
  if (typeof v === 'string') {
    const parsed = Number(v.trim());
    if (Number.isFinite(parsed)) {
      return parsed;
    }
  }
  return fallback;
}

export function getInt(obj: JsonObj | undefined, key: string, fallback: number = 0): number {
  return Math.trunc(getNum(obj, key, fallback));
}

export function getBool(obj: JsonObj | undefined, key: string, fallback: boolean = false): boolean {
  if (obj === undefined) {
    return fallback;
  }
  const v = obj[key];
  if (typeof v === 'boolean') {
    return v;
  }
  if (typeof v === 'number') {
    return v !== 0;
  }
  return fallback;
}

export function hasNonNullField(obj: JsonObj | undefined, key: string): boolean {
  if (obj === undefined) {
    return false;
  }
  const v = obj[key];
  return v !== undefined && v !== null;
}

export function decodeHtmlEntities(raw: string): string {
  return raw
    .replace(/<[^>]+>/g, '')
    .replace(/&amp;/g, '&')
    .replace(/&lt;/g, '<')
    .replace(/&gt;/g, '>')
    .replace(/&quot;/g, '"')
    .replace(/&#39;/g, "'")
    .replace(/&apos;/g, "'")
    .replace(/&nbsp;/g, ' ')
    .trim();
}

export function upgradeHttpsUrl(raw: string): string {
  const t = raw.trim();
  if (t.length === 0) {
    return '';
  }
  if (t.startsWith('//')) {
    return `https:${t}`;
  }
  if (t.startsWith('http://')) {
    return `https://${t.substring(7)}`;
  }
  return t;
}
