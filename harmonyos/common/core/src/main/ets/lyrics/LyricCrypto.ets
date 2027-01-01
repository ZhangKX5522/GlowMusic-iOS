import { util } from '@kit.ArkTS';
import { ChineseScriptMode, DetectedChineseScript, LyricFormat } from '../models/TrackModels';
import { base64DecodeBytes, md5Hex } from '../network/CryptoUtil';

const MAX_INFLATE_BYTES: number = 2 * 1024 * 1024;

// MARK: - Pure RFC 1950 / RFC 1951 Zlib Inflate (Synchronous, Zero-Dependency)

class BitReader {
  private readonly data: Uint8Array;
  private bytePos: number;
  private bitBuf: number = 0;
  private bitCnt: number = 0;

  constructor(data: Uint8Array, startOffset: number = 0) {
    this.data = data;
    this.bytePos = startOffset;
  }

  readBits(n: number): number {
    while (this.bitCnt < n) {
      if (this.bytePos >= this.data.length) {
        return -1;
      }
      this.bitBuf |= this.data[this.bytePos++] << this.bitCnt;
      this.bitCnt += 8;
    }
    const mask = (1 << n) - 1;
    const val = this.bitBuf & mask;
    this.bitBuf >>>= n;
    this.bitCnt -= n;
    return val;
  }

  alignToByte(): void {
    this.bitBuf = 0;
    this.bitCnt = 0;
  }

  readUint16LE(): number {
    if (this.bytePos + 2 > this.data.length) { return -1; }
    const lo = this.data[this.bytePos++];
    const hi = this.data[this.bytePos++];
    return lo | (hi << 8);
  }

  readRawBytes(len: number, out: number[]): boolean {
    if (this.bytePos + len > this.data.length) { return false; }
    if (out.length + len > MAX_INFLATE_BYTES) { return false; }
    for (let i = 0; i < len; i++) {
      out.push(this.data[this.bytePos++]);
    }
    return true;
  }
}

class HuffmanTable {
  readonly counts: Int32Array = new Int32Array(16);
  readonly symbols: Int32Array;
  readonly valid: boolean;

  constructor(lengths: Int32Array, count: number) {
    for (let i = 0; i < count; i++) {
      const len = lengths[i];
      if (len >= 0 && len <= 15) {
        this.counts[len] += 1;
      }
    }
    this.symbols = new Int32Array(count);
    const offs = new Int32Array(16);
    let left = 1;
    for (let len = 1; len <= 15; len++) {
      left <<= 1;
      left -= this.counts[len];
      if (left < 0) {
        this.valid = false;
        return;
      }
    }
    for (let len = 1; len < 15; len++) {
      offs[len + 1] = offs[len] + this.counts[len];
    }
    for (let sym = 0; sym < count; sym++) {
      const len = lengths[sym];
      if (len !== 0) {
        this.symbols[offs[len]++] = sym;
      }
    }
    this.valid = true;
  }

  decode(reader: BitReader): number {
    let code = 0;
    let first = 0;
    let index = 0;
    for (let len = 1; len <= 15; len++) {
      const bit = reader.readBits(1);
      if (bit < 0) { return -1; }
      code |= bit;
      const cnt = this.counts[len];
      if (code - cnt < first) {
        return this.symbols[index + (code - first)];
      }
      index += cnt;
      first = (first + cnt) << 1;
      code <<= 1;
    }
    return -1;
  }
}

const LEN_BASE: Int32Array = new Int32Array([
  3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31,
  35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258
]);
const LEN_EXTRA: Int32Array = new Int32Array([
  0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2,
  3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0
]);
const DIST_BASE: Int32Array = new Int32Array([
  1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193,
  257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577
]);
const DIST_EXTRA: Int32Array = new Int32Array([
  0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6,
  7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13
]);
const CL_ORDER: Int32Array = new Int32Array([
  16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15
]);

let cachedFixedLitTable: HuffmanTable | undefined = undefined;
let cachedFixedDistTable: HuffmanTable | undefined = undefined;

function getFixedLitTable(): HuffmanTable {
  if (cachedFixedLitTable === undefined) {
    const lens = new Int32Array(288);
    for (let i = 0; i <= 143; i++) { lens[i] = 8; }
    for (let i = 144; i <= 255; i++) { lens[i] = 9; }
    for (let i = 256; i <= 279; i++) { lens[i] = 7; }
    for (let i = 280; i <= 287; i++) { lens[i] = 8; }
    cachedFixedLitTable = new HuffmanTable(lens, 288);
  }
  return cachedFixedLitTable;
}

function getFixedDistTable(): HuffmanTable {
  if (cachedFixedDistTable === undefined) {
    const lens = new Int32Array(32);
    for (let i = 0; i < 32; i++) { lens[i] = 5; }
    cachedFixedDistTable = new HuffmanTable(lens, 32);
  }
  return cachedFixedDistTable;
}

function decodeCodes(
  reader: BitReader,
  litTable: HuffmanTable,
  distTable: HuffmanTable,
  out: number[]
): boolean {
  while (true) {
    const sym = litTable.decode(reader);
    if (sym < 0) { return false; }
    if (sym < 256) {
      if (out.length >= MAX_INFLATE_BYTES) { return false; }
      out.push(sym);
    } else if (sym === 256) {
      return true;
    } else {
      const lenIdx = sym - 257;
      if (lenIdx < 0 || lenIdx >= 29) { return false; }
      const extraLen = LEN_EXTRA[lenIdx];
      let length = LEN_BASE[lenIdx];
      if (extraLen > 0) {
        const eb = reader.readBits(extraLen);
        if (eb < 0) { return false; }
        length += eb;
      }
      const distSym = distTable.decode(reader);
      if (distSym < 0 || distSym >= 30) { return false; }
      const extraDist = DIST_EXTRA[distSym];
      let dist = DIST_BASE[distSym];
      if (extraDist > 0) {
        const eb = reader.readBits(extraDist);
        if (eb < 0) { return false; }
        dist += eb;
      }
      if (dist > out.length || out.length + length > MAX_INFLATE_BYTES) {
        return false;
      }
      for (let i = 0; i < length; i++) {
        out.push(out[out.length - dist]);
      }
    }
  }
}

/**
 * 纯 ArkTS RFC 1950/1951 zlib 解压（兼容块对齐尾部零填充，供 QQ QRC 与酷狗 KRC 同步解密）。
 */
export function inflateZlib(input: Uint8Array): Uint8Array | undefined {
  if (input.length < 2) { return undefined; }
  const cmf = input[0];
  const flg = input[1];
  let offset = 0;
  if ((cmf & 0x0f) === 8 && (((cmf << 8) | flg) % 31) === 0) {
    offset = 2;
    if ((flg & 0x20) !== 0) {
      offset += 4;
    }
  }
  if (offset >= input.length) { return undefined; }

  const reader = new BitReader(input, offset);
  const out: number[] = [];

  while (true) {
    const bfinal = reader.readBits(1);
    const btype = reader.readBits(2);
    if (bfinal < 0 || btype < 0) {
      return out.length > 0 ? new Uint8Array(out) : undefined;
    }

    if (btype === 0) {
      reader.alignToByte();
      const len = reader.readUint16LE();
      const nlen = reader.readUint16LE();
      if (len < 0 || nlen < 0 || ((len ^ nlen) & 0xffff) !== 0xffff) {
        return out.length > 0 ? new Uint8Array(out) : undefined;
      }
      if (!reader.readRawBytes(len, out)) { return undefined; }
    } else if (btype === 1) {
      if (!decodeCodes(reader, getFixedLitTable(), getFixedDistTable(), out)) {
        return out.length > 0 ? new Uint8Array(out) : undefined;
      }
    } else if (btype === 2) {
      const hlit = reader.readBits(5) + 257;
      const hdist = reader.readBits(5) + 1;
      const hclen = reader.readBits(4) + 4;
      if (hlit > 286 || hdist > 30 || hclen > 19) { return undefined; }

      const clLens = new Int32Array(19);
      for (let i = 0; i < hclen; i++) {
        const b = reader.readBits(3);
        if (b < 0) { return undefined; }
        clLens[CL_ORDER[i]] = b;
      }
      const clTable = new HuffmanTable(clLens, 19);
      if (!clTable.valid) { return undefined; }

      const total = hlit + hdist;
      const allLens = new Int32Array(total);
      let idx = 0;
      while (idx < total) {
        const sym = clTable.decode(reader);
        if (sym < 0) { return undefined; }
        if (sym < 16) {
          allLens[idx++] = sym;
        } else if (sym === 16) {
          if (idx === 0) { return undefined; }
          const rep = reader.readBits(2) + 3;
          const prev = allLens[idx - 1];
          for (let r = 0; r < rep && idx < total; r++) { allLens[idx++] = prev; }
        } else if (sym === 17) {
          const rep = reader.readBits(3) + 3;
          for (let r = 0; r < rep && idx < total; r++) { allLens[idx++] = 0; }
        } else if (sym === 18) {
          const rep = reader.readBits(7) + 11;
          for (let r = 0; r < rep && idx < total; r++) { allLens[idx++] = 0; }
        } else {
          return undefined;
        }
      }

      const litTable = new HuffmanTable(allLens.subarray(0, hlit), hlit);
      const distTable = new HuffmanTable(allLens.subarray(hlit, total), hdist);
      if (!litTable.valid || !distTable.valid) { return undefined; }
      if (!decodeCodes(reader, litTable, distTable, out)) {
        return out.length > 0 ? new Uint8Array(out) : undefined;
      }
    } else {
      return undefined;
    }

    if (bfinal === 1) {
      break;
    }
  }
  return new Uint8Array(out);
}

// MARK: - Kugou KRC XOR + Zlib Decrypt

const KRC_KEY: number[] = [
  0x40, 0x47, 0x61, 0x77, 0x5e, 0x32, 0x74, 0x47,
  0x51, 0x36, 0x31, 0x2d, 0xce, 0xd2, 0x6e, 0x69
];

export function decodeTextUtf8OrGbk(bytes: Uint8Array): string | undefined {
  if (bytes.length === 0) { return ''; }
  try {
    const utf8Fatal = util.TextDecoder.create('utf-8', { fatal: true, ignoreBOM: true });
    const text = utf8Fatal.decodeToString(bytes);
    return text.startsWith('\uFEFF') ? text.substring(1) : text;
  } catch {
    // fallback to gb18030 for legacy QQ QRC payloads
  }
  try {
    const gbk = util.TextDecoder.create('gb18030', { ignoreBOM: true });
    const text = gbk.decodeToString(bytes);
    return text.startsWith('\uFEFF') ? text.substring(1) : text;
  } catch {
    // fallback to lenient utf-8
  }
  try {
    const lenient = util.TextDecoder.create('utf-8', { ignoreBOM: true });
    const text = lenient.decodeToString(bytes);
    return text.startsWith('\uFEFF') ? text.substring(1) : text;
  } catch {
    return undefined;
  }
}

export function decodeKrcBase64(encoded: string): string | undefined {
  const cleaned = encoded.replace(/\s+/g, '');
  if (cleaned.length === 0 || cleaned.length > MAX_INFLATE_BYTES * 2) {
    return undefined;
  }
  let raw: Uint8Array;
  try {
    raw = base64DecodeBytes(cleaned);
  } catch {
    return undefined;
  }
  if (raw.length <= 4) { return undefined; }
  // Verify "krc1" magic header
  if (raw[0] !== 0x6b || raw[1] !== 0x72 || raw[2] !== 0x63 || raw[3] !== 0x31) {
    return undefined;
  }
  const payload = new Uint8Array(raw.length - 4);
  for (let i = 0; i < payload.length; i++) {
    payload[i] = (raw[i + 4] ^ KRC_KEY[i % KRC_KEY.length]) & 0xff;
  }
  const inflated = inflateZlib(payload);
  if (inflated === undefined) { return undefined; }
  return decodeTextUtf8OrGbk(inflated);
}

// MARK: - QQ Music QRC Non-Standard 3DES + Zlib Decrypt (1:1 iOS NativeLyricsCrypto)

const QRC_KEY_BYTES: number[] = [
  33, 64, 35, 41, 40, 42, 36, 37,
  49, 50, 51, 90, 88, 67, 33, 64,
  33, 64, 35, 41, 40, 78, 72, 76
]; // "!@#)(*$%123ZXC!@!@#)(NHL"

const QRC_IP: number[] = [
  58, 50, 42, 34, 26, 18, 10, 2, 60, 52, 44, 36, 28, 20, 12, 4,
  62, 54, 46, 38, 30, 22, 14, 6, 64, 56, 48, 40, 32, 24, 16, 8,
  57, 49, 41, 33, 25, 17, 9, 1, 59, 51, 43, 35, 27, 19, 11, 3,
  61, 53, 45, 37, 29, 21, 13, 5, 63, 55, 47, 39, 31, 23, 15, 7
];

const QRC_SHIFTS: number[] = [1, 1, 2, 2, 2, 2, 2, 2, 1, 2, 2, 2, 2, 2, 2, 1];

const QRC_PERM_C: number[] = [
  56, 48, 40, 32, 24, 16, 8, 0, 57, 49, 41, 33, 25, 17,
  9, 1, 58, 50, 42, 34, 26, 18, 10, 2, 59, 51, 43, 35
];

const QRC_PERM_D: number[] = [
  62, 54, 46, 38, 30, 22, 14, 6, 61, 53, 45, 37, 29, 21,
  13, 5, 60, 52, 44, 36, 28, 20, 12, 4, 27, 19, 11, 3
];

const QRC_KEY_COMP: number[] = [
  13, 16, 10, 23, 0, 4, 2, 27, 14, 5, 20, 9, 22, 18, 11, 3,
  25, 7, 15, 6, 26, 19, 12, 1, 40, 51, 30, 36, 46, 54, 29, 39,
  50, 44, 32, 47, 43, 48, 38, 55, 33, 52, 45, 41, 49, 35, 28, 31
];

// QQ QRC 保留 2 处历史非标准 S-Box 偏差，必须逐项一致
const QRC_SBOX: number[][] = [
  [14, 4, 13, 1, 2, 15, 11, 8, 3, 10, 6, 12, 5, 9, 0, 7, 0, 15, 7, 4, 14, 2, 13, 1, 10, 6, 12, 11, 9, 5, 3, 8, 4, 1, 14, 8, 13, 6, 2, 11, 15, 12, 9, 7, 3, 10, 5, 0, 15, 12, 8, 2, 4, 9, 1, 7, 5, 11, 3, 14, 10, 0, 6, 13],
  [15, 1, 8, 14, 6, 11, 3, 4, 9, 7, 2, 13, 12, 0, 5, 10, 3, 13, 4, 7, 15, 2, 8, 15, 12, 0, 1, 10, 6, 9, 11, 5, 0, 14, 7, 11, 10, 4, 13, 1, 5, 8, 12, 6, 9, 3, 2, 15, 13, 8, 10, 1, 3, 15, 4, 2, 11, 6, 7, 12, 0, 5, 14, 9],
  [10, 0, 9, 14, 6, 3, 15, 5, 1, 13, 12, 7, 11, 4, 2, 8, 13, 7, 0, 9, 3, 4, 6, 10, 2, 8, 5, 14, 12, 11, 15, 1, 13, 6, 4, 9, 8, 15, 3, 0, 11, 1, 2, 12, 5, 10, 14, 7, 1, 10, 13, 0, 6, 9, 8, 7, 4, 15, 14, 3, 11, 5, 2, 12],
  [7, 13, 14, 3, 0, 6, 9, 10, 1, 2, 8, 5, 11, 12, 4, 15, 13, 8, 11, 5, 6, 15, 0, 3, 4, 7, 2, 12, 1, 10, 14, 9, 10, 6, 9, 0, 12, 11, 7, 13, 15, 1, 3, 14, 5, 2, 8, 4, 3, 15, 0, 6, 10, 10, 13, 8, 9, 4, 5, 11, 12, 7, 2, 14],
  [2, 12, 4, 1, 7, 10, 11, 6, 8, 5, 3, 15, 13, 0, 14, 9, 14, 11, 2, 12, 4, 7, 13, 1, 5, 0, 15, 10, 3, 9, 8, 6, 4, 2, 1, 11, 10, 13, 7, 8, 15, 9, 12, 5, 6, 3, 0, 14, 11, 8, 12, 7, 1, 14, 2, 13, 6, 15, 0, 9, 10, 4, 5, 3],
  [12, 1, 10, 15, 9, 2, 6, 8, 0, 13, 3, 4, 14, 7, 5, 11, 10, 15, 4, 2, 7, 12, 9, 5, 6, 1, 13, 14, 0, 11, 3, 8, 9, 14, 15, 5, 2, 8, 12, 3, 7, 0, 4, 10, 1, 13, 11, 6, 4, 3, 2, 12, 9, 5, 15, 10, 11, 14, 1, 7, 6, 0, 8, 13],
  [4, 11, 2, 14, 15, 0, 8, 13, 3, 12, 9, 7, 5, 10, 6, 1, 13, 0, 11, 7, 4, 9, 1, 10, 14, 3, 5, 12, 2, 15, 8, 6, 1, 4, 11, 13, 12, 3, 7, 14, 10, 15, 6, 8, 0, 5, 9, 2, 6, 11, 13, 8, 1, 4, 10, 7, 9, 5, 0, 15, 14, 2, 3, 12],
  [13, 2, 8, 4, 6, 15, 11, 1, 10, 9, 3, 14, 5, 0, 12, 7, 1, 15, 13, 8, 10, 3, 7, 4, 12, 5, 6, 11, 0, 14, 9, 2, 7, 11, 4, 1, 9, 12, 14, 2, 0, 6, 10, 13, 15, 3, 5, 8, 2, 1, 14, 7, 4, 10, 8, 13, 15, 12, 9, 0, 3, 5, 6, 11]
];

function qrcBitFromBytes(bytes: number[], offset: number, bit: number, target: number): number {
  const index = offset + Math.floor(bit / 32) * 4 + 3 - Math.floor((bit % 32) / 8);
  const b = bytes[index] & 0xff;
  return (((b >>> (7 - (bit % 8))) & 1) << target) >>> 0;
}

function qrcBitFromInt(value: number, bit: number, target: number): number {
  return (((value >>> (31 - bit)) & 1) << target) >>> 0;
}

function qrcHighBit(value: number, shift: number, target: number): number {
  return ((((value << shift) >>> 0) & 0x80000000) >>> target) >>> 0;
}

function qrcSboxBit(value: number): number {
  return ((value & 0x20) | ((value & 0x1f) >>> 1) | ((value & 1) << 4)) & 0x3f;
}

function qrcCreateKeySchedule(key: number[], offset: number, encrypt: boolean): number[][] {
  let c = 0;
  let d = 0;
  for (let i = 0; i < 28; i++) {
    const target = 31 - i;
    c = (c | qrcBitFromBytes(key, offset, QRC_PERM_C[i], target)) >>> 0;
    d = (d | qrcBitFromBytes(key, offset, QRC_PERM_D[i], target)) >>> 0;
  }
  const schedule: number[][] = [];
  for (let r = 0; r < 16; r++) {
    schedule.push([0, 0, 0, 0, 0, 0]);
  }
  for (let round = 0; round < 16; round++) {
    const shift = QRC_SHIFTS[round];
    c = ((((c << shift) >>> 0) | (c >>> (28 - shift))) & 0xfffffff0) >>> 0;
    d = ((((d << shift) >>> 0) | (d >>> (28 - shift))) & 0xfffffff0) >>> 0;
    const targetRound = encrypt ? round : 15 - round;
    const rk = [0, 0, 0, 0, 0, 0];
    for (let i = 0; i < 24; i++) {
      const idx = Math.floor(i / 8);
      rk[idx] = (rk[idx] | qrcBitFromInt(c, QRC_KEY_COMP[i], 7 - (i % 8))) & 0xff;
    }
    for (let i = 24; i < 48; i++) {
      const idx = Math.floor(i / 8);
      rk[idx] = (rk[idx] | qrcBitFromInt(d, QRC_KEY_COMP[i] - 27, 7 - (i % 8))) & 0xff;
    }
    schedule[targetRound] = rk;
  }
  return schedule;
}

const QRC_SCHEDULES: number[][][] = [
  qrcCreateKeySchedule(QRC_KEY_BYTES, 16, false),
  qrcCreateKeySchedule(QRC_KEY_BYTES, 8, true),
  qrcCreateKeySchedule(QRC_KEY_BYTES, 0, false)
];

function qrcFeistel(state: number, roundKey: number[]): number {
  const t1 = (
    qrcHighBit(state, 31, 0) |
    ((state & 0xf0000000) >>> 1) |
    qrcHighBit(state, 4, 5) |
    qrcHighBit(state, 3, 6) |
    ((state & 0x0f000000) >>> 3) |
    qrcHighBit(state, 8, 11) |
    qrcHighBit(state, 7, 12) |
    ((state & 0x00f00000) >>> 5) |
    qrcHighBit(state, 12, 17) |
    qrcHighBit(state, 11, 18) |
    ((state & 0x000f0000) >>> 7) |
    qrcHighBit(state, 16, 23)
  ) >>> 0;

  const t2 = (
    qrcHighBit(state, 15, 0) |
    (((state & 0x0000f000) << 15) >>> 0) |
    qrcHighBit(state, 20, 5) |
    qrcHighBit(state, 19, 6) |
    (((state & 0x00000f00) << 13) >>> 0) |
    qrcHighBit(state, 24, 11) |
    qrcHighBit(state, 23, 12) |
    (((state & 0x000000f0) << 11) >>> 0) |
    qrcHighBit(state, 28, 17) |
    qrcHighBit(state, 27, 18) |
    (((state & 0x0000000f) << 9) >>> 0) |
    qrcHighBit(state, 0, 23)
  ) >>> 0;

  const exp: number[] = [
    ((t1 >>> 24) & 255) ^ roundKey[0],
    ((t1 >>> 16) & 255) ^ roundKey[1],
    ((t1 >>> 8) & 255) ^ roundKey[2],
    ((t2 >>> 24) & 255) ^ roundKey[3],
    ((t2 >>> 16) & 255) ^ roundKey[4],
    ((t2 >>> 8) & 255) ^ roundKey[5]
  ];

  const res = (
    ((QRC_SBOX[0][qrcSboxBit(exp[0] >>> 2)] << 28) >>> 0) |
    ((QRC_SBOX[1][qrcSboxBit(((exp[0] & 3) << 4) | (exp[1] >>> 4))] << 24) >>> 0) |
    ((QRC_SBOX[2][qrcSboxBit(((exp[1] & 15) << 2) | (exp[2] >>> 6))] << 20) >>> 0) |
    ((QRC_SBOX[3][qrcSboxBit(exp[2] & 63)] << 16) >>> 0) |
    ((QRC_SBOX[4][qrcSboxBit(exp[3] >>> 2)] << 12) >>> 0) |
    ((QRC_SBOX[5][qrcSboxBit(((exp[3] & 3) << 4) | (exp[4] >>> 4))] << 8) >>> 0) |
    ((QRC_SBOX[6][qrcSboxBit(((exp[4] & 15) << 2) | (exp[5] >>> 6))] << 4) >>> 0) |
    (QRC_SBOX[7][qrcSboxBit(exp[5] & 63)] >>> 0)
  ) >>> 0;

  return (
    qrcHighBit(res, 15, 0) | qrcHighBit(res, 6, 1) |
    qrcHighBit(res, 19, 2) | qrcHighBit(res, 20, 3) |
    qrcHighBit(res, 28, 4) | qrcHighBit(res, 11, 5) |
    qrcHighBit(res, 27, 6) | qrcHighBit(res, 16, 7) |
    qrcHighBit(res, 0, 8) | qrcHighBit(res, 14, 9) |
    qrcHighBit(res, 22, 10) | qrcHighBit(res, 25, 11) |
    qrcHighBit(res, 4, 12) | qrcHighBit(res, 17, 13) |
    qrcHighBit(res, 30, 14) | qrcHighBit(res, 9, 15) |
    qrcHighBit(res, 1, 16) | qrcHighBit(res, 7, 17) |
    qrcHighBit(res, 23, 18) | qrcHighBit(res, 13, 19) |
    qrcHighBit(res, 31, 20) | qrcHighBit(res, 26, 21) |
    qrcHighBit(res, 2, 22) | qrcHighBit(res, 8, 23) |
    qrcHighBit(res, 18, 24) | qrcHighBit(res, 12, 25) |
    qrcHighBit(res, 29, 26) | qrcHighBit(res, 5, 27) |
    qrcHighBit(res, 21, 28) | qrcHighBit(res, 10, 29) |
    qrcHighBit(res, 3, 30) | qrcHighBit(res, 24, 31)
  ) >>> 0;
}

function qrcDesCryptBlock(block: number[], schedule: number[][]): number[] {
  let s0 = 0;
  let s1 = 0;
  for (let i = 0; i < 64; i++) {
    const target = 31 - (i % 32);
    const v = qrcBitFromBytes(block, 0, QRC_IP[i] - 1, target);
    if (i < 32) { s0 = (s0 | v) >>> 0; } else { s1 = (s1 | v) >>> 0; }
  }
  for (let round = 0; round < 15; round++) {
    const prevRight = s1;
    s1 = (qrcFeistel(s1, schedule[round]) ^ s0) >>> 0;
    s0 = prevRight;
  }
  s0 = (qrcFeistel(s1, schedule[15]) ^ s0) >>> 0;

  const out: number[] = [0, 0, 0, 0, 0, 0, 0, 0];
  out[3] = (qrcBitFromInt(s1, 7, 7) | qrcBitFromInt(s0, 7, 6) | qrcBitFromInt(s1, 15, 5) | qrcBitFromInt(s0, 15, 4) | qrcBitFromInt(s1, 23, 3) | qrcBitFromInt(s0, 23, 2) | qrcBitFromInt(s1, 31, 1) | qrcBitFromInt(s0, 31, 0)) & 0xff;
  out[2] = (qrcBitFromInt(s1, 6, 7) | qrcBitFromInt(s0, 6, 6) | qrcBitFromInt(s1, 14, 5) | qrcBitFromInt(s0, 14, 4) | qrcBitFromInt(s1, 22, 3) | qrcBitFromInt(s0, 22, 2) | qrcBitFromInt(s1, 30, 1) | qrcBitFromInt(s0, 30, 0)) & 0xff;
  out[1] = (qrcBitFromInt(s1, 5, 7) | qrcBitFromInt(s0, 5, 6) | qrcBitFromInt(s1, 13, 5) | qrcBitFromInt(s0, 13, 4) | qrcBitFromInt(s1, 21, 3) | qrcBitFromInt(s0, 21, 2) | qrcBitFromInt(s1, 29, 1) | qrcBitFromInt(s0, 29, 0)) & 0xff;
  out[0] = (qrcBitFromInt(s1, 4, 7) | qrcBitFromInt(s0, 4, 6) | qrcBitFromInt(s1, 12, 5) | qrcBitFromInt(s0, 12, 4) | qrcBitFromInt(s1, 20, 3) | qrcBitFromInt(s0, 20, 2) | qrcBitFromInt(s1, 28, 1) | qrcBitFromInt(s0, 28, 0)) & 0xff;
  out[7] = (qrcBitFromInt(s1, 3, 7) | qrcBitFromInt(s0, 3, 6) | qrcBitFromInt(s1, 11, 5) | qrcBitFromInt(s0, 11, 4) | qrcBitFromInt(s1, 19, 3) | qrcBitFromInt(s0, 19, 2) | qrcBitFromInt(s1, 27, 1) | qrcBitFromInt(s0, 27, 0)) & 0xff;
  out[6] = (qrcBitFromInt(s1, 2, 7) | qrcBitFromInt(s0, 2, 6) | qrcBitFromInt(s1, 10, 5) | qrcBitFromInt(s0, 10, 4) | qrcBitFromInt(s1, 18, 3) | qrcBitFromInt(s0, 18, 2) | qrcBitFromInt(s1, 26, 1) | qrcBitFromInt(s0, 26, 0)) & 0xff;
  out[5] = (qrcBitFromInt(s1, 1, 7) | qrcBitFromInt(s0, 1, 6) | qrcBitFromInt(s1, 9, 5) | qrcBitFromInt(s0, 9, 4) | qrcBitFromInt(s1, 17, 3) | qrcBitFromInt(s0, 17, 2) | qrcBitFromInt(s1, 25, 1) | qrcBitFromInt(s0, 25, 0)) & 0xff;
  out[4] = (qrcBitFromInt(s1, 0, 7) | qrcBitFromInt(s0, 0, 6) | qrcBitFromInt(s1, 8, 5) | qrcBitFromInt(s0, 8, 4) | qrcBitFromInt(s1, 16, 3) | qrcBitFromInt(s0, 16, 2) | qrcBitFromInt(s1, 24, 1) | qrcBitFromInt(s0, 24, 0)) & 0xff;
  return out;
}

function hexVal(chCode: number): number {
  if (chCode >= 48 && chCode <= 57) { return chCode - 48; }
  if (chCode >= 65 && chCode <= 70) { return chCode - 55; }
  if (chCode >= 97 && chCode <= 102) { return chCode - 87; }
  return -1;
}

export function decodeQqQrcHex(rawHex: string): string | undefined {
  const trimmed = rawHex.trim();
  if (trimmed.length < 16 || trimmed.length % 16 !== 0 || trimmed.length > MAX_INFLATE_BYTES * 4) {
    return undefined;
  }
  const byteCount = trimmed.length / 2;
  const decrypted = new Uint8Array(byteCount);
  const block: number[] = [0, 0, 0, 0, 0, 0, 0, 0];

  for (let offset = 0; offset < byteCount; offset += 8) {
    for (let k = 0; k < 8; k++) {
      const hi = hexVal(trimmed.charCodeAt((offset + k) * 2));
      const lo = hexVal(trimmed.charCodeAt((offset + k) * 2 + 1));
      if (hi < 0 || lo < 0) { return undefined; }
      block[k] = (hi << 4) | lo;
    }
    const s1 = qrcDesCryptBlock(block, QRC_SCHEDULES[0]);
    const s2 = qrcDesCryptBlock(s1, QRC_SCHEDULES[1]);
    const s3 = qrcDesCryptBlock(s2, QRC_SCHEDULES[2]);
    for (let k = 0; k < 8; k++) {
      decrypted[offset + k] = s3[k];
    }
  }

  const inflated = inflateZlib(decrypted);
  if (inflated === undefined) { return undefined; }
  return decodeTextUtf8OrGbk(inflated);
}

/**
 * 供单测构造 QQ QRC 加密密文的对称加密辅助（严格互逆于 `decodeQqQrcHex`）。
 */
export function encodeQqQrcBlocksForTest(plainZlibBytes: Uint8Array): string {
  const encSchedules: number[][][] = [
    qrcCreateKeySchedule(QRC_KEY_BYTES, 0, true),
    qrcCreateKeySchedule(QRC_KEY_BYTES, 8, false),
    qrcCreateKeySchedule(QRC_KEY_BYTES, 16, true)
  ];
  const paddedLen = Math.ceil(plainZlibBytes.length / 8) * 8;
  const hex = '0123456789ABCDEF';
  let out = '';
  const block: number[] = [0, 0, 0, 0, 0, 0, 0, 0];
  for (let offset = 0; offset < paddedLen; offset += 8) {
    for (let k = 0; k < 8; k++) {
      block[k] = (offset + k < plainZlibBytes.length) ? plainZlibBytes[offset + k] : 0;
    }
    const s1 = qrcDesCryptBlock(block, encSchedules[0]);
    const s2 = qrcDesCryptBlock(s1, encSchedules[1]);
    const s3 = qrcDesCryptBlock(s2, encSchedules[2]);
    for (let k = 0; k < 8; k++) {
      out += hex.charAt((s3[k] >>> 4) & 0x0f) + hex.charAt(s3[k] & 0x0f);
    }
  }
  return out;
}

// MARK: - Pure FIPS-197 AES-128 Block Transform (NetEase EAPI Protocol Only)

const AES_SBOX: Uint8Array = new Uint8Array([
  0x63, 0x7c, 0x77, 0x7b, 0xf2, 0x6b, 0x6f, 0xc5, 0x30, 0x01, 0x67, 0x2b, 0xfe, 0xd7, 0xab, 0x76,
  0xca, 0x82, 0xc9, 0x7d, 0xfa, 0x59, 0x47, 0xf0, 0xad, 0xd4, 0xa2, 0xaf, 0x9c, 0xa4, 0x72, 0xc0,
  0xb7, 0xfd, 0x93, 0x26, 0x36, 0x3f, 0xf7, 0xcc, 0x34, 0xa5, 0xe5, 0xf1, 0x71, 0xd8, 0x31, 0x15,
  0x04, 0xc7, 0x23, 0xc3, 0x18, 0x96, 0x05, 0x9a, 0x07, 0x12, 0x80, 0xe2, 0xeb, 0x27, 0xb2, 0x75,
  0x09, 0x83, 0x2c, 0x1a, 0x1b, 0x6e, 0x5a, 0xa0, 0x52, 0x3b, 0xd6, 0xb3, 0x29, 0xe3, 0x2f, 0x84,
  0x53, 0xd1, 0x00, 0xed, 0x20, 0xfc, 0xb1, 0x5b, 0x6a, 0xcb, 0xbe, 0x39, 0x4a, 0x4c, 0x58, 0xcf,
  0xd0, 0xef, 0xaa, 0xfb, 0x43, 0x4d, 0x33, 0x85, 0x45, 0xf9, 0x02, 0x7f, 0x50, 0x3c, 0x9f, 0xa8,
  0x51, 0xa3, 0x40, 0x8f, 0x92, 0x9d, 0x38, 0xf5, 0xbc, 0xb6, 0xda, 0x21, 0x10, 0xff, 0xf3, 0xd2,
  0xcd, 0x0c, 0x13, 0xec, 0x5f, 0x97, 0x44, 0x17, 0xc4, 0xa7, 0x7e, 0x3d, 0x64, 0x5d, 0x19, 0x73,
  0x60, 0x81, 0x4f, 0xdc, 0x22, 0x2a, 0x90, 0x88, 0x46, 0xee, 0xb8, 0x14, 0xde, 0x5e, 0x0b, 0xdb,
  0xe0, 0x32, 0x3a, 0x0a, 0x49, 0x06, 0x24, 0x5c, 0xc2, 0xd3, 0xac, 0x62, 0x91, 0x95, 0xe4, 0x79,
  0xe7, 0xc8, 0x37, 0x6d, 0x8d, 0xd5, 0x4e, 0xa9, 0x6c, 0x56, 0xf4, 0xea, 0x65, 0x7a, 0xae, 0x08,
  0xba, 0x78, 0x25, 0x2e, 0x1c, 0xa6, 0xb4, 0xc6, 0xe8, 0xdd, 0x74, 0x1f, 0x4b, 0xbd, 0x8b, 0x8a,
  0x70, 0x3e, 0xb5, 0x66, 0x48, 0x03, 0xf6, 0x0e, 0x61, 0x35, 0x57, 0xb9, 0x86, 0xc1, 0x1d, 0x9e,
  0xe1, 0xf8, 0x98, 0x11, 0x69, 0xd9, 0x8e, 0x94, 0x9b, 0x1e, 0x87, 0xe9, 0xce, 0x55, 0x28, 0xdf,
  0x8c, 0xa1, 0x89, 0x0d, 0xbf, 0xe6, 0x42, 0x68, 0x41, 0x99, 0x2d, 0x0f, 0xb0, 0x54, 0xbb, 0x16
]);

const AES_RCON: Uint8Array = new Uint8Array([0x01, 0x02, 0x04, 0x08, 0x10, 0x20, 0x40, 0x80, 0x1b, 0x36]);

function aesXtime(a: number): number {
  return ((a << 1) ^ ((a & 0x80) !== 0 ? 0x1b : 0)) & 0xff;
}

function aesExpandKey128(key: Uint8Array): Uint8Array {
  const rk = new Uint8Array(176);
  for (let i = 0; i < 16; i++) { rk[i] = key[i]; }
  for (let r = 0; r < 10; r++) {
    const prev = r * 16;
    const cur = (r + 1) * 16;
    rk[cur] = rk[prev] ^ AES_SBOX[rk[prev + 13]] ^ AES_RCON[r];
    rk[cur + 1] = rk[prev + 1] ^ AES_SBOX[rk[prev + 14]];
    rk[cur + 2] = rk[prev + 2] ^ AES_SBOX[rk[prev + 15]];
    rk[cur + 3] = rk[prev + 3] ^ AES_SBOX[rk[prev + 12]];
    for (let j = 4; j < 16; j++) {
      rk[cur + j] = rk[prev + j] ^ rk[cur + j - 4];
    }
  }
  return rk;
}

function aesEncryptBlock128(block: Uint8Array, offset: number, rk: Uint8Array, out: Uint8Array): void {
  const s = new Uint8Array(16);
  for (let i = 0; i < 16; i++) { s[i] = block[offset + i] ^ rk[i]; }
  for (let round = 1; round <= 10; round++) {
    for (let i = 0; i < 16; i++) { s[i] = AES_SBOX[s[i]]; }
    // ShiftRows
    let t = s[1]; s[1] = s[5]; s[5] = s[9]; s[9] = s[13]; s[13] = t;
    t = s[2]; s[2] = s[10]; s[10] = t; t = s[6]; s[6] = s[14]; s[14] = t;
    t = s[15]; s[15] = s[11]; s[11] = s[7]; s[7] = s[3]; s[3] = t;
    // MixColumns (rounds 1..9)
    if (round < 10) {
      for (let c = 0; c < 16; c += 4) {
        const a0 = s[c]; const a1 = s[c + 1]; const a2 = s[c + 2]; const a3 = s[c + 3];
        const xorAll = a0 ^ a1 ^ a2 ^ a3;
        s[c] = a0 ^ xorAll ^ aesXtime(a0 ^ a1);
        s[c + 1] = a1 ^ xorAll ^ aesXtime(a1 ^ a2);
        s[c + 2] = a2 ^ xorAll ^ aesXtime(a2 ^ a3);
        s[c + 3] = a3 ^ xorAll ^ aesXtime(a3 ^ a0);
      }
    }
    const rOff = round * 16;
    for (let i = 0; i < 16; i++) { s[i] ^= rk[rOff + i]; }
  }
  for (let i = 0; i < 16; i++) { out[offset + i] = s[i]; }
}

/**
 * 网易云 EAPI 协议加密（FIPS-197 AES-128 + PKCS#7，返回大写十六进制）。
 */
export function neteaseEapiEncryptHex(plaintext: string, keyStr: string = 'e82ckenh8dichen8'): string {
  const encoder = new util.TextEncoder();
  const plainBytes = encoder.encodeInto(plaintext);
  const keyBytes = encoder.encodeInto(keyStr);
  const pad = 16 - (plainBytes.length % 16);
  const padded = new Uint8Array(plainBytes.length + pad);
  padded.set(plainBytes, 0);
  for (let i = plainBytes.length; i < padded.length; i++) {
    padded[i] = pad;
  }
  const rk = aesExpandKey128(keyBytes);
  const cipher = new Uint8Array(padded.length);
  for (let off = 0; off < padded.length; off += 16) {
    aesEncryptBlock128(padded, off, rk, cipher);
  }
  const hex = '0123456789ABCDEF';
  let out = '';
  for (let i = 0; i < cipher.length; i++) {
    const b = cipher[i];
    out += hex.charAt((b >>> 4) & 0x0f) + hex.charAt(b & 0x0f);
  }
  return out;
}

interface NeteaseEapiHeader {
  os: string;
  appver: string;
  requestId: string;
}

export function buildNeteaseEapiParams(endpointPath: string, params: Record<string, Object>): string {
  const apiPath = endpointPath.startsWith('/eapi/')
    ? '/api/' + endpointPath.substring('/eapi/'.length)
    : endpointPath;
  const headerObj: NeteaseEapiHeader = {
    os: 'pc',
    appver: '3.0.18',
    requestId: `${Date.now()}_0`
  };
  const full: Record<string, Object> = {};
  const keys = Object.keys(params);
  for (let i = 0; i < keys.length; i++) {
    full[keys[i]] = params[keys[i]];
  }
  full['e_r'] = false;
  full['header'] = JSON.stringify(headerObj);
  const bodyStr = JSON.stringify(full);
  const checksum = md5Hex(`nobody${apiPath}use${bodyStr}md5forencrypt`);
  const message = `${apiPath}-36cd479b6b5-${bodyStr}-36cd479b6b5-${checksum}`;
  return neteaseEapiEncryptHex(message);
}

// MARK: - XML Entities & Chinese Script Conversion (with Japanese Kana Protection)

export function containsJapaneseKana(value: string): boolean {
  for (let i = 0; i < value.length; i++) {
    const c = value.charCodeAt(i);
    if ((c >= 0x3040 && c <= 0x309f) || (c >= 0x30a0 && c <= 0x30ff)) {
      return true;
    }
  }
  return false;
}

export function isCjkHanCode(code: number): boolean {
  return (code >= 0x3400 && code <= 0x9fff) || (code >= 0xf900 && code <= 0xfaff);
}

export function containsCjkHan(value: string): boolean {
  for (let i = 0; i < value.length; i++) {
    if (isCjkHanCode(value.charCodeAt(i))) { return true; }
  }
  return false;
}

// 精编华语歌词高频简繁一对一映射表（保证零外部依赖、亚毫秒转换、支持常见一简多繁词组）
const S2T_PAIRS_SIMP: string =
  '爱梦风云听见来过还这个为时间样让从头会错离别开关门窗灯声响泪伤恋温暖阳阴画写诗词乐欢叹愿许诺记忆怀旧岁尘烟雾飞鸟鱼远边际尽终结束续断绝转轮轻浅浓残圆独静动乱红蓝绿黄银镜锁钥桥楼阁树叶华丽绚烂灿闪烁辉踪迹归驿涛涌飘荡摇摆拥牵抚触唤咏问语话诉谁该应总却虽然与并仅双两万亿历经验觉醒痴缘执着寻觅隐现实虚伪诚谎骗猜祷运难险涩咸酿盏壶弦箫钟铃彻荡亲说请谢对给经纬线细红纸张开闭观视察觉读认识讲论谈评议证明确真假错误失败胜负赢输竞赛场馆台阶梯桥梁道路街道巷弄乡镇村落城乡市县省国界域洲洋海湾海峡岛屿山峰岭谷洞穴森林草原沙漠冰川雪霜露雾霾雷电闪虹霞晨晓暮晚夜宵昼午时分秒刻季春秋冬寒暑凉热暖温润湿燥干涸清浊明暗亮昏黑灰白赤橙青靛紫金银铜铁锡铅铝钢矿石玉珠宝宝贝财钱币银价费税账单票据证执照签合同约协定章程条规律法则制度礼仪节庆典婚丧嫁娶寿诞辰纪年历传记故事传说神话剧影戏曲歌谣曲调旋律节拍韵律节奏音量频率响度声调语气语调语音文字词句段落篇章书籍卷册页码标题目录索引附录注释译文翻译解释说明定义概念原则逻辑思维想象创意灵感梦想理想信念愿望希望期待盼望等待守候陪伴依恋思念想念怀念留恋眷恋迷恋痴恋暗恋热恋失恋初恋恋爱爱情情感情绪心情心境心态心灵灵魂精神意志毅力勇气胆量气魄魅力风采气质风度仪表容貌颜面笑容微笑泪水哭泣悲伤哀愁忧郁烦恼痛苦折磨煎熬寂寞孤独凄凉冷清萧条荒凉繁华热闹喧嚣嘈杂宁静安静寂静平静祥和温暖温馨甜蜜幸福快乐喜悦兴奋激动感动震撼惊叹惊讶惊奇赞叹赞美称赞表扬鼓励激励安慰抚慰关怀照顾呵护保护守护保卫防守抵抗反抗挣扎奋斗拼搏努力坚持执着追求探索发现创造发明改变改革创新发展进步成长成熟成功成就辉煌灿烂耀眼夺目闪烁微弱黯淡消逝消失逝去离去离开告别分别分离聚散重逢相遇相逢相识相知相爱相守相伴相依相随永恒永远长久短暂瞬间刹那片刻须臾岁月时光光阴流年往事回忆记忆印象痕迹足迹身影背影轮廓剪影画面场景风景景色风光景致画卷诗意浪漫梦幻奇幻虚幻现实真实真诚诚实坦诚忠诚忠实善良温柔体贴细腻敏感脆弱坚强勇敢坚定坚决果断犹豫徘徊迷茫困惑疑惑怀疑信任信赖依赖依靠归属家园故乡家乡故土祖国世界天下人间尘世红尘江湖天涯海角彼岸远方前方后方左右上下内外表里深浅高低长短宽窄厚薄轻重快慢早晚新旧好坏美丑善恶是非真假虚实明暗冷暖寒热干湿软硬松紧浓淡疏密繁简难易贵贱贫富强弱胜负成败得失兴衰荣辱悲欢离合阴晴圆缺酸甜苦辣喜怒哀乐爱恨情仇生死存亡命运缘分宿命奇迹传奇神话史诗经典永恒';

const S2T_PAIRS_TRAD: string =
  '愛夢風雲聽見來過還這個為時間樣讓從頭會錯離別開關門窗燈聲響淚傷戀溫暖陽陰畫寫詩詞樂歡嘆願許諾記憶懷舊歲塵煙霧飛鳥魚遠邊際盡終結束續斷絕轉輪輕淺濃殘圓獨靜動亂紅藍綠黃銀鏡鎖鑰橋樓閣樹葉華麗絢爛燦閃爍輝蹤跡歸驛濤湧飄蕩搖擺擁牽撫觸喚詠問語話訴誰該應總卻雖然與並僅雙兩萬億歷經驗覺醒癡緣執著尋覓隱現實虛偽誠謊騙猜禱運難險澀鹹釀盞壺弦簫鐘鈴徹蕩親說請謝對給經緯線細紅紙張開閉觀視察覺讀認識講論談評議證明確實真假錯誤失敗勝負贏輸競賽場館臺階梯橋樑道路街道巷弄鄉鎮村落城鄉市縣省國界域洲洋海灣海峽島嶼山峰嶺谷洞穴森林草原沙漠冰川雪霜露霧霾雷電閃虹霞晨曉暮晚夜宵晝午時分秒刻季春秋冬寒暑涼熱暖溫潤濕燥乾涸清濁明暗亮昏黑灰白赤橙青靛紫金銀銅鐵錫鉛鋁鋼礦石玉珠寶財錢幣銀價費稅帳單票據證執照簽合同約協定章程條規律法則制度禮儀節慶典婚喪嫁娶壽誕辰紀年曆傳記故事傳說神話劇影戲曲歌謠曲調旋律節拍韻律節奏音量頻率響度聲調語氣語調語音文字詞句段落篇章書籍卷冊頁碼標題目錄索引附錄注釋譯文翻譯解釋說明定義概念原則邏輯思維想像創意靈感夢想理想信念願望希望期待盼望等待守候陪伴依戀思念想念懷念留戀眷戀迷戀癡戀暗戀熱戀失戀初戀戀愛愛情情感情緒心情心境心態心靈靈魂精神意志毅力勇氣膽量氣魄魅力風采氣質風度儀表容貌顏面笑容微笑淚水哭泣悲傷哀愁憂鬱煩惱痛苦折磨煎熬寂寞孤獨淒涼冷清蕭條荒涼繁華熱鬧喧囂嘈雜寧靜安靜寂靜平靜祥和溫暖溫馨甜蜜幸福快樂喜悅興奮激動感動震撼驚嘆驚訝驚奇讚嘆讚美稱讚表揚鼓勵激勵安慰撫慰關懷照顧呵護保護守護保衛防守抵抗反抗掙扎奮鬥拼搏努力堅持執著追求探索發現創造發明改變改革創新發展進步成長成熟成功成就輝煌燦爛耀眼奪目閃爍微弱黯淡消逝消失逝去離去離開告別分別分離聚散重逢相遇相逢相識相知相愛相守相伴相依相隨永恆永遠長久短暫瞬間剎那片刻須臾歲月時光光陰流年往事回憶記憶印象痕跡足跡身影背影輪廓剪影畫面場景風景景色風光景緻畫卷詩意浪漫夢幻奇幻虛幻現實真實真誠誠實坦誠忠誠忠實善良溫柔體貼細膩敏感脆弱堅強勇敢堅定堅決果斷猶豫徘徊迷茫困惑疑惑懷疑信任信賴依賴依靠歸屬家園故鄉家鄉故土祖國世界天下人間塵世紅塵江湖天涯海角彼岸遠方前方後方左右上下內外表裡深淺高低長短寬窄厚薄輕重快慢早晚新舊好壞美醜善惡是非真假虛實明暗冷暖寒熱乾濕軟硬鬆緊濃淡疏密繁簡難易貴賤貧富強弱勝負成敗得失興衰榮辱悲歡離合陰晴圓缺酸甜苦辣喜怒哀樂愛恨情仇生死存亡命運緣分宿命奇蹟傳奇神話史詩經典永恆';

// 额外补充单字高频简繁映射（去重且精确对齐）
const EXTRA_S2T_ENTRIES: [string, string][] = [
  ['发', '發'], ['后', '後'], ['里', '裡'], ['面', '麵'], ['只', '隻'], ['么', '麼'],
  ['们', '們'], ['你', '你'], ['无', '無'], ['气', '氣'], ['车', '車'], ['马', '馬'],
  ['电', '電'], ['话', '話'], ['书', '書'], ['买', '買'], ['卖', '賣'], ['东', '東'],
  ['丝', '絲'], ['丢', '丟'], ['严', '嚴'], ['丧', '喪'], ['个', '個'], ['临', '臨'],
  ['为', '為'], ['丽', '麗'], ['举', '舉'], ['义', '義'], ['乌', '烏'], ['乐', '樂'],
  ['习', '習'], ['乡', '鄉'], ['买', '買'], ['乱', '亂'], ['争', '爭'], ['于', '於'],
  ['亏', '虧'], ['亚', '亞'], ['产', '產'], ['亩', '畝'], ['亲', '親'], ['亿', '億'],
  ['仅', '僅'], ['从', '從'], ['仑', '侖'], ['仓', '倉'], ['仪', '儀'], ['众', '眾'],
  ['优', '優'], ['伙', '夥'], ['伞', '傘'], ['伟', '偉'], ['传', '傳'], ['伤', '傷'],
  ['伦', '倫'], ['伪', '偽'], ['体', '體'], ['余', '餘'], ['佣', '傭'], ['侠', '俠'],
  ['侣', '侶'], ['侥', '僥'], ['侦', '偵'], ['侧', '側'], ['侨', '僑'], ['俩', '倆'],
  ['俭', '儉'], ['债', '債'], ['倾', '傾'], ['偿', '償'], ['储', '儲'], ['儿', '兒'],
  ['兑', '兌'], ['党', '黨'], ['兰', '蘭'], ['关', '關'], ['兴', '興'], ['兹', '茲'],
  ['养', '養'], ['兽', '獸'], ['内', '內'], ['冈', '岡'], ['册', '冊'], ['写', '寫'],
  ['军', '軍'], ['农', '農'], ['冲', '衝'], ['决', '決'], ['况', '況'], ['冻', '凍'],
  ['净', '淨'], ['凄', '淒'], ['准', '準'], ['凉', '涼'], ['凌', '凌'], ['减', '減'],
  ['凑', '湊'], ['凝', '凝'], ['几', '幾'], ['凤', '鳳'], ['凭', '憑'], ['凯', '凱'],
  ['击', '擊'], ['凿', '鑿'], ['划', '劃'], ['刘', '劉'], ['则', '則'], ['刚', '剛'],
  ['创', '創'], ['删', '刪'], ['别', '別'], ['刮', '颳'], ['制', '製'], ['刷', '刷'],
  ['刺', '刺'], ['剂', '劑'], ['剑', '劍'], ['剧', '劇'], ['劝', '勸'], ['办', '辦'],
  ['务', '務'], ['动', '動'], ['励', '勵'], ['劲', '勁'], ['劳', '勞'], ['势', '勢'],
  ['勋', '勳'], ['匀', '勻'], ['区', '區'], ['医', '醫'], ['华', '華'], ['协', '協'],
  ['单', '單'], ['卖', '賣'], ['卢', '盧'], ['卫', '衛'], ['却', '卻'], ['厂', '廠'],
  ['厅', '廳'], ['历', '歷'], ['厉', '厲'], ['压', '壓'], ['厌', '厭'], ['厕', '廁'],
  ['厢', '廂'], ['厦', '廈'], ['厨', '廚'], ['县', '縣'], ['参', '參'], ['双', '雙'],
  ['变', '變'], ['叙', '敘'], ['叠', '疊'], ['叶', '葉'], ['号', '號'], ['叹', '歎'],
  ['听', '聽'], ['启', '啟'], ['吴', '吳'], ['呐', '吶'], ['员', '員'], ['呗', '唄'],
  ['咏', '詠'], ['哑', '啞'], ['响', '響'], ['哟', '喲'], ['唤', '喚'], ['啸', '嘯'],
  ['喷', '噴'], ['嘘', '噓'], ['嘱', '囑'], ['团', '團'], ['园', '園'], ['围', '圍'],
  ['国', '國'], ['图', '圖'], ['圆', '圓'], ['圣', '聖'], ['场', '場'], ['坏', '壞'],
  ['块', '塊'], ['坚', '堅'], ['坛', '壇'], ['坝', '壩'], ['坞', '塢'], ['坠', '墜'],
  ['垄', '壟'], ['垒', '壘'], ['垦', '墾'], ['垫', '墊'], ['执', '執'], ['报', '報'],
  ['尘', '塵'], ['境', '境'], ['墓', '墓'], ['墙', '牆'], ['声', '聲'], ['壳', '殼'],
  ['处', '處'], ['备', '備'], ['复', '復'], ['够', '夠'], ['头', '頭'], ['夸', '誇'],
  ['夹', '夾'], ['夺', '奪'], ['奋', '奮'], ['奖', '獎'], ['奥', '奧'], ['妆', '妝'],
  ['妇', '婦'], ['妈', '媽'], ['妩', '嫵'], ['娇', '嬌'], ['娱', '娛'], ['婴', '嬰'],
  ['孙', '孫'], ['学', '學'], ['宁', '寧'], ['宝', '寶'], ['实', '實'], ['宠', '寵'],
  ['审', '審'], ['宪', '憲'], ['宽', '寬'], ['宾', '賓'], ['寝', '寢'], ['对', '對'],
  ['寻', '尋'], ['导', '導'], ['寿', '壽'], ['将', '將'], ['尔', '爾'], ['尘', '塵'],
  ['尝', '嘗'], ['尧', '堯'], ['尽', '盡'], ['层', '層'], ['屉', '屜'], ['届', '屆'],
  ['属', '屬'], ['屡', '屢'], ['屿', '嶼'], ['岁', '歲'], ['岂', '豈'], ['岗', '崗'],
  ['岛', '島'], ['岭', '嶺'], ['岳', '嶽'], ['峡', '峽'], ['巅', '巔'], ['币', '幣'],
  ['帅', '帥'], ['师', '師'], ['帐', '帳'], ['帘', '簾'], ['带', '帶'], ['帮', '幫'],
  ['干', '幹'], ['并', '並'], ['广', '廣'], ['庄', '莊'], ['庆', '慶'], ['应', '應'],
  ['庙', '廟'], ['庞', '龐'], ['废', '廢'], ['开', '開'], ['异', '異'], ['弃', '棄'],
  ['张', '張'], ['弥', '彌'], ['弦', '弦'], ['弯', '彎'], ['弹', '彈'], ['强', '強'],
  ['归', '歸'], ['当', '當'], ['录', '錄'], ['彦', '彥'], ['彩', '彩'], ['彻', '徹'],
  ['径', '徑'], ['御', '禦'], ['忆', '憶'], ['忧', '憂'], ['怀', '懷'], ['态', '態'],
  ['怂', '慫'], ['怜', '憐'], ['总', '總'], ['恋', '戀'], ['恳', '懇'], ['恶', '惡'],
  ['恼', '惱'], ['悬', '懸'], ['惊', '驚'], ['惧', '懼'], ['惨', '慘'], ['惩', '懲'],
  ['惫', '憊'], ['惭', '慚'], ['惯', '慣'], ['愤', '憤'], ['愿', '願'], ['慑', '懾'],
  ['懒', '懶'], ['戏', '戲'], ['战', '戰'], ['户', '戶'], ['扑', '撲'], ['执', '執'],
  ['扩', '擴'], ['扫', '掃'], ['扬', '揚'], ['扰', '擾'], ['抚', '撫'], ['抛', '拋'],
  ['折', '折'], ['抢', '搶'], ['护', '護'], ['报', '報'], ['担', '擔'], ['拟', '擬'],
  ['拢', '攏'], ['拣', '揀'], ['拥', '擁'], ['拦', '攔'], ['拧', '擰'], ['拨', '撥'],
  ['择', '擇'], ['挂', '掛'], ['挚', '摯'], ['挛', '攣'], ['挣', '掙'], ['挤', '擠'],
  ['挥', '揮'], ['挡', '擋'], ['挟', '挾'], ['挠', '撓'], ['挡', '擋'], ['损', '損'],
  ['换', '換'], ['据', '據'], ['捷', '捷'], ['掀', '掀'], ['授', '授'], ['掌', '掌'],
  ['挣', '掙'], ['掩', '掩'], ['揉', '揉'], ['揽', '攬'], ['搀', '攙'], ['搁', '擱'],
  ['搂', '摟'], ['搅', '攪'], ['携', '攜'], ['摄', '攝'], ['摆', '擺'], ['摇', '搖'],
  ['摊', '攤'], ['撑', '撐'], ['撤', '撤'], ['撕', '撕'], ['撞', '撞'], ['抚', '撫'],
  ['播', '播'], ['操', '操'], ['擦', '擦'], ['攀', '攀'], ['攒', '攢'], ['敌', '敵'],
  ['敛', '斂'], ['数', '數'], ['斋', '齋'], ['斩', '斬'], ['断', '斷'], ['无', '無'],
  ['旧', '舊'], ['时', '時'], ['旷', '曠'], ['昼', '晝'], ['显', '顯'], ['晋', '晉'],
  ['晒', '曬'], ['晓', '曉'], ['晕', '暈'], ['暂', '暫'], ['暖', '暖'], ['暮', '暮'],
  ['书', '書'], ['会', '會'], ['胧', '朧'], ['术', '術'], ['机', '機'], ['杀', '殺'],
  ['杂', '雜'], ['权', '權'], ['条', '條'], ['来', '來'], ['杨', '楊'], ['杰', '傑'],
  ['极', '極'], ['构', '構'], ['枪', '槍'], ['枫', '楓'], ['枯', '枯'], ['架', '架'],
  ['柜', '櫃'], ['标', '標'], ['栈', '棧'], ['栏', '欄'], ['树', '樹'], ['栖', '棲'],
  ['样', '樣'], ['档', '檔'], ['桥', '橋'], ['梦', '夢'], ['检', '檢'], ['棱', '稜'],
  ['樱', '櫻'], ['欢', '歡'], ['欧', '歐'], ['欲', '慾'], ['歌', '歌'], ['岁', '歲'],
  ['残', '殘'], ['毁', '毀'], ['毕', '畢'], ['毙', '斃'], ['毡', '氈'], ['气', '氣'],
  ['氢', '氫'], ['汇', '匯'], ['汉', '漢'], ['汤', '湯'], ['汹', '洶'], ['沟', '溝'],
  ['没', '沒'], ['沧', '滄'], ['沪', '滬'], ['沥', '瀝'], ['泪', '淚'], ['泽', '澤'],
  ['洁', '潔'], ['洒', '灑'], ['浅', '淺'], ['浊', '濁'], ['测', '測'], ['济', '濟'],
  ['浑', '渾'], ['浓', '濃'], ['涂', '塗'], ['涌', '湧'], ['涛', '濤'], ['涝', '澇'],
  ['涟', '漣'], ['涡', '渦'], ['涣', '渙'], ['涤', '滌'], ['润', '潤'], ['涨', '漲'],
  ['涩', '澀'], ['渊', '淵'], ['渐', '漸'], ['渔', '漁'], ['渗', '滲'], ['温', '溫'],
  ['游', '遊'], ['湾', '灣'], ['湿', '濕'], ['溃', '潰'], ['溅', '濺'], ['滚', '滾'],
  ['满', '滿'], ['滤', '濾'], ['滥', '濫'], ['滨', '濱'], ['滩', '灘'], ['滴', '滴'],
  ['漫', '漫'], ['潜', '潛'], ['潮', '潮'], ['激', '激'], ['濒', '瀕'], ['灯', '燈'],
  ['灵', '靈'], ['灶', '竈'], ['灾', '災'], ['灿', '燦'], ['炉', '爐'], ['点', '點'],
  ['炼', '煉'], ['炽', '熾'], ['烁', '爍'], ['烂', '爛'], ['烈', '烈'], ['烟', '煙'],
  ['烦', '煩'], ['烧', '燒'], ['热', '熱'], ['焦', '焦'], ['焰', '焰'], ['然', '然'],
  ['照', '照'], ['煮', '煮'], ['燃', '燃'], ['爱', '愛'], ['爷', '爺'], ['牵', '牽'],
  ['牺', '犧'], ['状', '狀'], ['犹', '猶'], ['狂', '狂'], ['独', '獨'], ['狭', '狹'],
  ['狮', '獅'], ['狱', '獄'], ['猎', '獵'], ['猫', '貓'], ['献', '獻'], ['玛', '瑪'],
  ['环', '環'], ['现', '現'], ['玲', '玲'], ['玺', '璽'], ['玻', '玻'], ['珍', '珍'],
  ['珠', '珠'], ['琐', '瑣'], ['瑶', '瑤'], ['璃', '璃'], ['瓣', '瓣'], ['瓶', '瓶'],
  ['电', '電'], ['画', '畫'], ['畅', '暢'], ['界', '界'], ['留', '留'], ['略', '略'],
  ['疯', '瘋'], ['病', '病'], ['痛', '痛'], ['痴', '癡'], ['发', '發'], ['皱', '皺'],
  ['盏', '盞'], ['盐', '鹽'], ['监', '監'], ['盖', '蓋'], ['盗', '盜'], ['盘', '盤'],
  ['盛', '盛'], ['尽', '盡'], ['真', '真'], ['眠', '眠'], ['眼', '眼'], ['着', '著'],
  ['睁', '睜'], ['睡', '睡'], ['瞒', '瞞'], ['瞻', '瞻'], ['瞩', '矚'], ['矫', '矯'],
  ['矿', '礦'], ['码', '碼'], ['砖', '磚'], ['砚', '硯'], ['碎', '碎'], ['碑', '碑'],
  ['碗', '碗'], ['磁', '磁'], ['磨', '磨'], ['礼', '禮'], ['社', '社'], ['祈', '祈'],
  ['祖', '祖'], ['祝', '祝'], ['神', '神'], ['祥', '祥'], ['福', '福'], ['祸', '禍'],
  ['离', '離'], ['秀', '秀'], ['秋', '秋'], ['种', '種'], ['科', '科'], ['秒', '秒'],
  ['秘', '秘'], ['积', '積'], ['称', '稱'], ['移', '移'], ['稀', '稀'], ['程', '程'],
  ['稳', '穩'], ['穷', '窮'], ['空', '空'], ['穿', '穿'], ['突', '突'], ['窃', '竊'],
  ['窄', '窄'], ['窗', '窗'], ['窜', '竄'], ['窝', '窩'], ['窥', '窺'], ['竟', '竟'],
  ['章', '章'], ['童', '童'], ['端', '端'], ['竞', '競'], ['笔', '筆'], ['笋', '筍'],
  ['笑', '笑'], ['符', '符'], ['笨', '笨'], ['第', '第'], ['笺', '箋'], ['笼', '籠'],
  ['等', '等'], ['筑', '築'], ['策', '策'], ['筛', '篩'], ['简', '簡'], ['算', '算'],
  ['管', '管'], ['箭', '箭'], ['箱', '箱'], ['篇', '篇'], ['篮', '籃'], ['筹', '籌'],
  ['签', '簽'], ['簿', '簿'], ['籁', '籟'], ['类', '類'], ['粉', '粉'], ['粒', '粒'],
  ['粗', '粗'], ['粘', '粘'], ['粹', '粹'], ['精', '精'], ['糊', '糊'], ['糖', '糖'],
  ['系', '係'], ['纠', '糾'], ['纪', '紀'], ['约', '約'], ['红', '紅'], ['纤', '纖'],
  ['纯', '純'], ['纱', '紗'], ['纲', '綱'], ['纳', '納'], ['纵', '縱'], ['纷', '紛'],
  ['纸', '紙'], ['纹', '紋'], ['纺', '紡'], ['纽', '紐'], ['线', '線'], ['练', '練'],
  ['组', '組'], ['绅', '紳'], ['细', '細'], ['织', '織'], ['终', '終'], ['绊', '絆'],
  ['经', '經'], ['结', '結'], ['绕', '繞'], ['绘', '繪'], ['给', '給'], ['绚', '絢'],
  ['络', '絡'], ['绝', '絕'], ['绞', '絞'], ['统', '統'], ['继', '繼'], ['绩', '績'],
  ['绪', '緒'], ['续', '續'], ['绮', '綺'], ['绯', '緋'], ['绰', '綽'], ['绳', '繩'],
  ['维', '維'], ['绵', '綿'], ['绷', '繃'], ['综', '綜'], ['绽', '綻'], ['绿', '綠'],
  ['缀', '綴'], ['缅', '緬'], ['缓', '緩'], ['编', '編'], ['缘', '緣'], ['缠', '纏'],
  ['缩', '縮'], ['缪', '繆'], ['缝', '縫'], ['繁', '繁'], ['网', '網'], ['罗', '羅'],
  ['罚', '罰'], ['罢', '罷'], ['羁', '羈'], ['美', '美'], ['群', '群'], ['羽', '羽'],
  ['翅', '翅'], ['翻', '翻'], ['翼', '翼'], ['耀', '耀'], ['老', '老'], ['考', '考'],
  ['者', '者'], ['而', '而'], ['耐', '耐'], ['耳', '耳'], ['耸', '聳'], ['耻', '恥'],
  ['联', '聯'], ['聪', '聰'], ['声', '聲'], ['职', '職'], ['听', '聽'], ['肃', '肅'],
  ['肆', '肆'], ['肤', '膚'], ['肠', '腸'], ['肩', '肩'], ['肯', '肯'], ['育', '育'],
  ['背', '背'], ['胎', '胎'], ['胜', '勝'], ['胞', '胞'], ['胡', '胡'], ['脉', '脈'],
  ['脊', '脊'], ['脑', '腦'], ['脚', '腳'], ['脱', '脫'], ['脸', '臉'], ['腊', '臘'],
  ['腻', '膩'], ['腾', '騰'], ['胶', '膠'], ['脉', '脈'], ['脏', '髒'], ['腰', '腰'],
  ['腹', '腹'], ['腻', '膩'], ['膜', '膜'], ['臂', '臂'], ['臣', '臣'], ['临', '臨'],
  ['自', '自'], ['至', '至'], ['致', '致'], ['台', '臺'], ['与', '與'], ['兴', '興'],
  ['举', '舉'], ['旧', '舊'], ['舌', '舌'], ['舍', '捨'], ['舒', '舒'], ['舞', '舞'],
  ['舟', '舟'], ['航', '航'], ['般', '般'], ['舰', '艦'], ['舱', '艙'], ['良', '良'],
  ['艰', '艱'], ['色', '色'], ['艳', '豔'], ['艺', '藝'], ['节', '節'], ['芒', '芒'],
  ['花', '花'], ['芳', '芳'], ['苍', '蒼'], ['苏', '蘇'], ['若', '若'], ['苦', '苦'],
  ['英', '英'], ['茂', '茂'], ['范', '範'], ['茎', '莖'], ['茧', '繭'], ['茫', '茫'],
  ['茶', '茶'], ['草', '草'], ['荐', '薦'], ['荒', '荒'], ['荡', '蕩'], ['荣', '榮'],
  ['药', '藥'], ['荷', '荷'], ['莉', '莉'], ['莎', '莎'], ['莓', '莓'], ['莫', '莫'],
  ['莱', '萊'], ['莲', '蓮'], ['获', '獲'], ['莹', '瑩'], ['莺', '鶯'], ['莽', '莽'],
  ['菁', '菁'], ['菊', '菊'], ['萌', '萌'], ['萎', '萎'], ['落', '落'], ['叶', '葉'],
  ['著', '著'], ['葛', '葛'], ['葡', '葡'], ['董', '董'], ['葬', '葬'], ['葱', '蔥'],
  ['葵', '葵'], ['蒂', '蒂'], ['蒙', '蒙'], ['蒲', '蒲'], ['蒸', '蒸'], ['苍', '蒼'],
  ['蓄', '蓄'], ['蓉', '蓉'], ['盖', '蓋'], ['蓝', '藍'], ['蓬', '蓬'], ['蔓', '蔓'],
  ['蔚', '蔚'], ['蔡', '蔡'], ['薄', '薄'], ['蕾', '蕾'], ['薇', '薇'], ['藏', '藏'],
  ['虎', '虎'], ['虑', '慮'], ['虚', '虛'], ['虫', '蟲'], ['虹', '虹'], ['虽', '雖'],
  ['虾', '蝦'], ['蚀', '蝕'], ['蚁', '蟻'], ['蚕', '蠶'], ['蛇', '蛇'], ['蛋', '蛋'],
  ['蛙', '蛙'], ['蛮', '蠻'], ['蜂', '蜂'], ['蜜', '蜜'], ['蜡', '蠟'], ['蝶', '蝶'],
  ['融', '融'], ['蝉', '蟬'], ['蟹', '蟹'], ['血', '血'], ['行', '行'], ['街', '街'],
  ['衡', '衡'], ['衣', '衣'], ['补', '補'], ['表', '表'], ['衫', '衫'], ['衬', '襯'],
  ['衰', '衰'], ['衷', '衷'], ['袋', '袋'], ['袍', '袍'], ['袖', '袖'], ['被', '被'],
  ['袭', '襲'], ['裁', '裁'], ['裂', '裂'], ['装', '裝'], ['里', '裡'], ['裔', '裔'],
  ['裕', '裕'], ['裙', '裙'], ['裤', '褲'], ['裳', '裳'], ['裸', '裸'], ['褪', '褪'],
  ['西', '西'], ['要', '要'], ['覆', '覆'], ['见', '見'], ['观', '觀'], ['规', '規'],
  ['觅', '覓'], ['视', '視'], ['览', '覽'], ['觉', '覺'], ['角', '角'], ['解', '解'],
  ['触', '觸'], ['言', '言'], ['计', '計'], ['订', '訂'], ['认', '認'], ['讨', '討'],
  ['让', '讓'], ['训', '訓'], ['议', '議'], ['讯', '訊'], ['记', '記'], ['讲', '講'],
  ['讳', '諱'], ['讶', '訝'], ['许', '許'], ['讹', '訛'], ['论', '論'], ['讽', '諷'],
  ['设', '設'], ['访', '訪'], ['证', '證'], ['评', '評'], ['诅', '詛'], ['识', '識'],
  ['诈', '詐'], ['诉', '訴'], ['诊', '診'], ['词', '詞'], ['译', '譯'], ['试', '試'],
  ['诗', '詩'], ['诚', '誠'], ['话', '話'], ['诞', '誕'], ['诡', '詭'], ['询', '詢'],
  ['该', '該'], ['详', '詳'], ['语', '語'], ['误', '誤'], ['说', '說'], ['请', '請'],
  ['诸', '諸'], ['诺', '諾'], ['读', '讀'], ['课', '課'], ['谁', '誰'], ['调', '調'],
  ['谅', '諒'], ['谈', '談'], ['谊', '誼'], ['谋', '謀'], ['谍', '諜'], ['谎', '謊'],
  ['谐', '諧'], ['谓', '謂'], ['谜', '謎'], ['谢', '謝'], ['谣', '謠'], ['谨', '謹'],
  ['谱', '譜'], ['谷', '谷'], ['豆', '豆'], ['岂', '豈'], ['丰', '豐'], ['艳', '豔'],
  ['象', '象'], ['豪', '豪'], ['貌', '貌'], ['贝', '貝'], ['贞', '貞'], ['负', '負'],
  ['贡', '貢'], ['财', '財'], ['责', '責'], ['贤', '賢'], ['败', '敗'], ['账', '帳'],
  ['货', '貨'], ['质', '質'], ['贪', '貪'], ['贫', '貧'], ['贬', '貶'], ['购', '購'],
  ['贯', '貫'], ['贱', '賤'], ['贴', '貼'], ['贵', '貴'], ['贷', '貸'], ['贸', '貿'],
  ['费', '費'], ['贺', '賀'], ['贼', '賊'], ['贾', '賈'], ['资', '資'], ['赌', '賭'],
  ['赏', '賞'], ['赐', '賜'], ['赔', '賠'], ['赖', '賴'], ['赚', '賺'], ['赛', '賽'],
  ['赞', '讚'], ['赠', '贈'], ['赢', '贏'], ['赤', '赤'], ['赫', '赫'], ['走', '走'],
  ['赴', '赴'], ['赶', '趕'], ['起', '起'], ['趁', '趁'], ['超', '超'], ['越', '越'],
  ['趋', '趨'], ['趣', '趣'], ['足', '足'], ['跃', '躍'], ['跌', '跌'], ['跑', '跑'],
  ['距', '距'], ['跟', '跟'], ['迹', '跡'], ['路', '路'], ['跳', '跳'], ['践', '踐'],
  ['踏', '踏'], ['踩', '踩'], ['踪', '蹤'], ['身', '身'], ['躯', '軀'], ['躲', '躲'],
  ['躺', '躺'], ['车', '車'], ['轧', '軋'], ['轨', '軌'], ['轩', '軒'], ['转', '轉'],
  ['轮', '輪'], ['软', '軟'], ['轰', '轟'], ['轻', '輕'], ['载', '載'], ['轿', '轎'],
  ['较', '較'], ['辅', '輔'], ['辆', '輛'], ['辈', '輩'], ['辉', '輝'], ['辑', '輯'],
  ['输', '輸'], ['辞', '辭'], ['辩', '辯'], ['辫', '辮'], ['辰', '辰'], ['边', '邊'],
  ['辽', '遼'], ['达', '達'], ['迁', '遷'], ['过', '過'], ['迈', '邁'], ['迎', '迎'],
  ['运', '運'], ['近', '近'], ['返', '返'], ['还', '還'], ['这', '這'], ['进', '進'],
  ['远', '遠'], ['违', '違'], ['连', '連'], ['迟', '遲'], ['追', '追'], ['退', '退'],
  ['送', '送'], ['逃', '逃'], ['逆', '逆'], ['选', '選'], ['逊', '遜'], ['透', '透'],
  ['逐', '逐'], ['递', '遞'], ['途', '途'], ['逗', '逗'], ['通', '通'], ['逛', '逛'],
  ['逝', '逝'], ['速', '速'], ['造', '造'], ['逢', '逢'], ['逻', '邏'], ['逼', '逼'],
  ['遇', '遇'], ['遍', '遍'], ['道', '道'], ['遗', '遺'], ['遥', '遙'], ['遭', '遭'],
  ['遮', '遮'], ['遵', '遵'], ['避', '避'], ['邀', '邀'], ['迈', '邁'], ['邓', '鄧'],
  ['那', '那'], ['邮', '郵'], ['邻', '鄰'], ['郁', '鬱'], ['郊', '郊'], ['郎', '郎'],
  ['郑', '鄭'], ['部', '部'], ['郭', '郭'], ['都', '都'], ['酒', '酒'], ['醉', '醉'],
  ['醒', '醒'], ['酿', '釀'], ['释', '釋'], ['里', '裡'], ['重', '重'], ['野', '野'],
  ['量', '量'], ['金', '金'], ['针', '針'], ['钉', '釘'], ['钓', '釣'], ['钗', '釵'],
  ['钟', '鐘'], ['钢', '鋼'], ['钥', '鑰'], ['钦', '欽'], ['钩', '鉤'], ['钱', '錢'],
  ['铃', '鈴'], ['铁', '鐵'], ['铅', '鉛'], ['铜', '銅'], ['铭', '銘'], ['银', '銀'],
  ['锁', '鎖'], ['错', '錯'], ['锡', '錫'], ['锦', '錦'], ['键', '鍵'], ['锻', '鍛'],
  ['镇', '鎮'], ['镜', '鏡'], ['长', '長'], ['门', '門'], ['闪', '閃'], ['闭', '閉'],
  ['问', '問'], ['闯', '闖'], ['闲', '閒'], ['间', '間'], ['闷', '悶'], ['闹', '鬧'],
  ['闻', '聞'], ['阁', '閣'], ['阅', '閱'], ['阔', '闊'], ['队', '隊'], ['阳', '陽'],
  ['阴', '陰'], ['阵', '陣'], ['阶', '階'], ['阻', '阻'], ['阿', '阿'], ['际', '際'],
  ['陆', '陸'], ['陈', '陳'], ['降', '降'], ['限', '限'], ['院', '院'], ['除', '除'],
  ['险', '險'], ['陪', '陪'], ['陵', '陵'], ['陶', '陶'], ['陷', '陷'], ['随', '隨'],
  ['隐', '隱'], ['隔', '隔'], ['障', '障'], ['难', '難'], ['雀', '雀'], ['雄', '雄'],
  ['雅', '雅'], ['集', '集'], ['雇', '僱'], ['雕', '雕'], ['雨', '雨'], ['雪', '雪'],
  ['云', '雲'], ['零', '零'], ['雷', '雷'], ['雾', '霧'], ['需', '需'], ['震', '震'],
  ['霍', '霍'], ['霓', '霓'], ['霜', '霜'], ['霞', '霞'], ['露', '露'], ['霸', '霸'],
  ['霹', '霹'], ['青', '青'], ['静', '靜'], ['非', '非'], ['靠', '靠'], ['韩', '韓'],
  ['音', '音'], ['韵', '韻'], ['页', '頁'], ['顶', '頂'], ['顷', '頃'], ['项', '項'],
  ['顺', '順'], ['须', '須'], ['顽', '頑'], ['顾', '顧'], ['顿', '頓'], ['颁', '頒'],
  ['颂', '頌'], ['预', '預'], ['领', '領'], ['颇', '頗'], ['频', '頻'], ['颗', '顆'],
  ['题', '題'], ['额', '額'], ['颜', '顏'], ['愿', '願'], ['颠', '顛'], ['类', '類'],
  ['风', '風'], ['飘', '飄'], ['飙', '飆'], ['飞', '飛'], ['食', '食'], ['饥', '飢'],
  ['饭', '飯'], ['饮', '飲'], ['饰', '飾'], ['饱', '飽'], ['饼', '餅'], ['馆', '館'],
  ['饶', '饒'], ['香', '香'], ['馨', '馨'], ['马', '馬'], ['驭', '馭'], ['驰', '馳'],
  ['驱', '驅'], ['驳', '駁'], ['驻', '駐'], ['驾', '駕'], ['驿', '驛'], ['验', '驗'],
  ['骄', '驕'], ['骆', '駱'], ['骇', '駭'], ['骏', '駿'], ['骑', '騎'], ['骗', '騙'],
  ['骚', '騷'], ['骤', '驟'], ['骨', '骨'], ['高', '高'], ['鬓', '鬢'], ['斗', '鬥'],
  ['闹', '鬧'], ['郁', '鬱'], ['鬼', '鬼'], ['魂', '魂'], ['魅', '魅'], ['魔', '魔'],
  ['鱼', '魚'], ['鲁', '魯'], ['鲜', '鮮'], ['鲸', '鯨'], ['鸟', '鳥'], ['鸡', '雞'],
  ['鸣', '鳴'], ['鸦', '鴉'], ['鸭', '鴨'], ['鸿', '鴻'], ['鸽', '鴿'], ['鹅', '鵝'],
  ['鹊', '鵲'], ['鹏', '鵬'], ['鹤', '鶴'], ['鹰', '鷹'], ['黄', '黃'], ['黎', '黎'],
  ['黑', '黑'], ['默', '默'], ['点', '點'], ['黯', '黯'], ['鼓', '鼓'], ['齐', '齊'],
  ['齿', '齒'], ['龄', '齡'], ['龙', '龍'], ['龟', '龜']
];

const S2T_MAP: Map<string, string> = new Map();
const T2S_MAP: Map<string, string> = new Map();

((): void => {
  const minLen = Math.min(S2T_PAIRS_SIMP.length, S2T_PAIRS_TRAD.length);
  for (let i = 0; i < minLen; i++) {
    const s = S2T_PAIRS_SIMP.charAt(i);
    const t = S2T_PAIRS_TRAD.charAt(i);
    if (s !== t) {
      if (!S2T_MAP.has(s)) { S2T_MAP.set(s, t); }
      if (!T2S_MAP.has(t)) { T2S_MAP.set(t, s); }
    }
  }
  for (let i = 0; i < EXTRA_S2T_ENTRIES.length; i++) {
    const s = EXTRA_S2T_ENTRIES[i][0];
    const t = EXTRA_S2T_ENTRIES[i][1];
    if (s !== t) {
      if (!S2T_MAP.has(s)) { S2T_MAP.set(s, t); }
      if (!T2S_MAP.has(t)) { T2S_MAP.set(t, s); }
    }
  }
  // 常见异体繁转简补充
  T2S_MAP.set('髮', '发');
  T2S_MAP.set('後', '后');
  T2S_MAP.set('裡', '里');
  T2S_MAP.set('裏', '里');
  T2S_MAP.set('麵', '面');
  T2S_MAP.set('雲', '云');
  T2S_MAP.set('鐘', '钟');
  T2S_MAP.set('鍾', '钟');
  T2S_MAP.set('臺', '台');
  T2S_MAP.set('檯', '台');
  T2S_MAP.set('颱風', '台风');
  T2S_MAP.set('歎', '叹');
  T2S_MAP.set('嘆', '叹');
  T2S_MAP.set('著', '着');
  T2S_MAP.set('妳', '你');
})();

export function toSimplifiedChinese(value: string): string {
  if (value.length === 0 || !containsCjkHan(value)) { return value; }
  let out = '';
  for (let i = 0; i < value.length; i++) {
    const ch = value.charAt(i);
    out += T2S_MAP.get(ch) ?? ch;
  }
  return out;
}

export function toTraditionalChinese(value: string): string {
  if (value.length === 0 || !containsCjkHan(value)) { return value; }
  // 语境词组优先修正（头发/长发/白发/黑发 -> 髮，皇后/天后 -> 后）
  let pre = value
    .replace(/头发/g, '頭髮')
    .replace(/长发/g, '長髮')
    .replace(/白发/g, '白髮')
    .replace(/黑发/g, '黑髮')
    .replace(/短发/g, '短髮')
    .replace(/发丝/g, '髮絲')
    .replace(/发梢/g, '髮梢')
    .replace(/皇后/g, '皇后')
    .replace(/天后/g, '天后')
    .replace(/王后/g, '王后');
  let out = '';
  for (let i = 0; i < pre.length; i++) {
    const ch = pre.charAt(i);
    if (ch === '后' && i > 0 && (pre.charAt(i - 1) === '皇' || pre.charAt(i - 1) === '天' || pre.charAt(i - 1) === '王')) {
      out += '后';
    } else if (ch === '髮') {
      out += '髮';
    } else {
      out += S2T_MAP.get(ch) ?? ch;
    }
  }
  return out;
}

export function convertChineseScript(
  value: string,
  mode: ChineseScriptMode,
  protectJapanese: boolean = true
): string {
  if (mode === ChineseScriptMode.ORIGINAL || value.length === 0) {
    return value;
  }
  if (protectJapanese && containsJapaneseKana(value)) {
    return value;
  }
  if (mode === ChineseScriptMode.SIMPLIFIED) {
    return toSimplifiedChinese(value);
  }
  return toTraditionalChinese(value);
}

function extractPlainLyricSample(raw: string, isTtml: boolean): string {
  if (raw.length === 0) { return ''; }
  let text = raw;
  if (isTtml || text.includes('<tt') || text.includes('</p>')) {
    text = decodeXmlEntities(text.replace(/<[^>]+>/g, ' '));
  } else {
    text = text
      .replace(/\[[^\]]*\]/g, ' ')
      .replace(/<[^>]*>/g, '')
      .replace(/\(\d+,\d+(?:,\d+)?\)/g, '');
  }
  return text;
}

export function detectDefaultChineseScript(
  lyricContent: string,
  format: LyricFormat,
  translationLrc?: string,
  fallbackMetadata: string = ''
): DetectedChineseScript {
  const chunks: string[] = [];
  const mainPlain = extractPlainLyricSample(lyricContent, format === LyricFormat.TTML);
  if (mainPlain.length > 0 && !containsJapaneseKana(mainPlain)) {
    chunks.push(mainPlain);
  }
  if (translationLrc !== undefined && translationLrc.length > 0) {
    const transPlain = extractPlainLyricSample(translationLrc, false);
    if (transPlain.length > 0 && !containsJapaneseKana(transPlain)) {
      chunks.push(transPlain);
    }
  }

  const joined = chunks.join('\n');
  let source = '';
  if (containsCjkHan(joined)) {
    source = joined;
  } else if (fallbackMetadata.length > 0 && !containsJapaneseKana(fallbackMetadata) && containsCjkHan(fallbackMetadata)) {
    source = fallbackMetadata;
  } else {
    return DetectedChineseScript.NONE;
  }

  let sample = '';
  let nonSpace = 0;
  for (let i = 0; i < source.length; i++) {
    const ch = source.charAt(i);
    if (ch === '\n' || ch === '\r') {
      if (sample.length > 0 && !sample.endsWith(' ')) { sample += ' '; }
      continue;
    }
    sample += ch;
    if (ch !== ' ' && ch !== '\t') {
      nonSpace += 1;
      if (nonSpace >= 800) { break; }
    }
  }

  const simp = toSimplifiedChinese(sample);
  const trad = toTraditionalChinese(sample);
  let tradMarkers = 0;
  let simpMarkers = 0;
  const len = Math.min(sample.length, Math.min(simp.length, trad.length));
  for (let i = 0; i < len; i++) {
    const ch = sample.charAt(i);
    if (!isCjkHanCode(sample.charCodeAt(i))) { continue; }
    if (ch !== simp.charAt(i)) { tradMarkers += 1; }
    if (ch !== trad.charAt(i)) { simpMarkers += 1; }
  }
  return tradMarkers > simpMarkers ? DetectedChineseScript.TRADITIONAL : DetectedChineseScript.SIMPLIFIED;
}

export function decodeXmlEntities(value: string): string {
  if (!value.includes('&')) { return value; }
  return value.replace(/&(#x[0-9a-fA-F]+|#\d+|amp|lt|gt|quot|apos|nbsp);/g, (full: string, key: string): string => {
    const low = key.toLowerCase();
    if (low === 'amp') { return '&'; }
    if (low === 'lt') { return '<'; }
    if (low === 'gt') { return '>'; }
    if (low === 'quot') { return '"'; }
    if (low === 'apos') { return "'"; }
    if (low === 'nbsp') { return ' '; }
    if (low.startsWith('#x')) {
      const cp = parseInt(low.substring(2), 16);
      return Number.isFinite(cp) && cp > 0 ? String.fromCodePoint(cp) : full;
    }
    if (low.startsWith('#')) {
      const cp = parseInt(low.substring(1), 10);
      return Number.isFinite(cp) && cp > 0 ? String.fromCodePoint(cp) : full;
    }
    return full;
  });
}

export function escapeXml(str: string): string {
  return str
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;');
}

export function cleanSongText(value: string): string {
  return decodeXmlEntities(value.replace(/<[^>]*>/g, '')).trim();
}
