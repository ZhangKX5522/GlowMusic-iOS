import { base64DecodeBytes } from '../network/CryptoUtil';
import {
  containsCjkHan,
  decodeKrcBase64,
  decodeTextUtf8OrGbk,
  escapeXml,
  toSimplifiedChinese
} from './LyricCrypto';
import {
  LyricSearchCandidate,
  LyricSearchPlan,
  LyricSongQuery,
  ParsedLyricLine,
  ParsedLyricsResult,
  ParsedLyricWord,
  RawLyricPayload
} from './LyricModels';

export interface NormalizedTrackQuery {
  title: string;
  artist: string;
  album: string;
}

export interface BackfillTtmlResult {
  xml: string;
  attachedCount: number;
}

interface TempWord {
  text: string;
  startMs: number;
  endMs?: number;
}

interface TempLine {
  text: string;
  startMs?: number;
  endMs?: number;
  words: TempWord[];
  explicitWords: boolean;
  translationText?: string;
}

interface ParsedTempOutput {
  lines: TempLine[];
  tags: Map<string, string>;
}

interface TimedTargetPair {
  index: number;
  startMs: number;
}

interface AuxMatchEntry {
  auxIndex: number;
  diff: number;
}

interface TransLrcEntry {
  timeSec: number;
  text: string;
}

interface KrcLangAxisJson {
  type?: number;
  lyricContent?: string[][];
}

interface KrcLangRootJson {
  content?: KrcLangAxisJson[];
}

const MIN_ACCEPTABLE_SCORE: number = 50;
const MAX_TIME_MS: number = 24 * 60 * 60 * 1000;
const AUX_WINDOW_MS: number = 1200;
const BRIDGE_WINDOW_MS: number = 12000;

const TIMING_SHIFT_EDITION_TAGS: string[] = [
  'live', '现场', '演唱会', '音乐节', 'concert', 'remix', '伴奏',
  'instrumental', 'karaoke', 'off vocal', 'less vocal', 'backing track',
  'cover', '翻唱', 'acoustic', 'unplugged', 'demo', 'radio edit',
  'extended', 'tv size', 'tv-size', 'tv ver', 'short ver', 'movie ver',
  'sped up', 'slowed', '加快', '慢速', 'dj版', 'dj ', 'nightcore',
  '1.2x', '0.8x', '片段', '串烧', '铃声', '纯享'
];

const CREDIT_PREFIXES: string[] = [
  '作词', '作詞', '作曲', '编曲', '編曲', '制作人', '製作人', '制作',
  '混音', '母带', '录音', '錄音', '监制', '出品', '统筹', '企划',
  '演唱', '原唱', '和声', '吉他', '贝斯', '弦乐', '鼓', '词', '曲', '编',
  'lyricist', 'lyrics by', 'composer', 'composed by', 'arranged by',
  'arranger', 'produced by', 'producer', 'written by', 'mixed by', 'mastered by'
];

const INSTRUMENTAL_MARKERS: string[] = [
  '纯音乐', '純音樂', '纯音乐，请欣赏', '纯音乐,请欣赏', '纯音乐请欣赏',
  '此歌曲为没有填词的纯音乐', '此歌曲为没有填词的纯音乐，请您欣赏',
  'instrumental', 'no lyrics', 'music only', '无歌词', '暂无歌词'
];

/**
 * 1:1 移植 iOS `NativeLyricsMatcher`：
 * - 歌名/艺人规范化、37 标签版本/时长守卫、候选评分与排序；
 * - 多格式解析（YRC / QRC / KRC / LRC / Enhanced LRC / Text）与标准 Apple TTML 序列化；
 * - O(L+T) 单调双指针跨源中文翻译补全。
 */
export class LyricMatcher {
  static normalizeTrackQuery(rawTitle: string, rawArtist: string, rawAlbum: string): NormalizedTrackQuery {
    const title = rawTitle.trim();
    let artist = rawArtist.trim();
    let album = rawAlbum.trim();

    const sepLong = artist.indexOf(' — ');
    const sepEn = sepLong >= 0 ? -1 : artist.indexOf(' – ');
    if (sepLong >= 0) {
      const left = artist.substring(0, sepLong).trim();
      const right = artist.substring(sepLong + 3).trim();
      artist = left;
      if (album.length === 0 && right.length > 0) { album = right; }
    } else if (sepEn >= 0) {
      const left = artist.substring(0, sepEn).trim();
      const right = artist.substring(sepEn + 3).trim();
      artist = left;
      if (album.length === 0 && right.length > 0) { album = right; }
    }
    return { title, artist, album };
  }

  static normalize(value: string): string {
    const simp = toSimplifiedChinese(value).normalize('NFKC').toLowerCase();
    const stripped = simp.replace(/[（(\[].*?(?:live|remaster|版|伴奏|纯音乐|翻唱).*?[）)\]]/gi, '');
    return stripped.replace(/[^a-z0-9\u3040-\u30ff\u3400-\u9fff\uac00-\ud7af]/g, '');
  }

  static normalizedParserKey(value: string): string {
    return value.normalize('NFKC').toLowerCase().replace(/[^a-z0-9\u3040-\u30ff\u3400-\u9fff\uac00-\ud7af]/g, '');
  }

  static titleIdentityKey(value: string): string {
    const alnum = LyricMatcher.normalize(value);
    if (alnum.length > 0) { return alnum; }
    return value.normalize('NFKC').toLowerCase().replace(/\s+/g, '');
  }

  static coreTitle(value: string): string {
    return value
      .replace(/\s*[（(][^）)]*[）)]\s*/g, ' ')
      .replace(/\s*[【\[].*?[】\]]\s*/g, ' ')
      .replace(/\s*(?:-|\/)?\s*(?:feat\.?|ft\.?|with)\s+.+$/i, '')
      .trim();
  }

  static containsCjk(value: string): boolean {
    for (let i = 0; i < value.length; i++) {
      const c = value.charCodeAt(i);
      if ((c >= 0x3040 && c <= 0x30ff) || (c >= 0x3400 && c <= 0x9fff) || (c >= 0xac00 && c <= 0xd7af)) {
        return true;
      }
    }
    return false;
  }

  static containsHan(value: string): boolean {
    return containsCjkHan(value);
  }

  private static isAsciiAlnumCode(c: number): boolean {
    return (c >= 48 && c <= 57) || (c >= 65 && c <= 90) || (c >= 97 && c <= 122);
  }

  static containsEditionKeyword(haystackLower: string, kw: string): boolean {
    if (haystackLower.length === 0 || kw.length === 0 || haystackLower.length < kw.length) {
      return false;
    }
    const checkLeft = LyricMatcher.isAsciiAlnumCode(kw.charCodeAt(0));
    const checkRight = LyricMatcher.isAsciiAlnumCode(kw.charCodeAt(kw.length - 1));

    let pos = 0;
    while (pos <= haystackLower.length - kw.length) {
      const idx = haystackLower.indexOf(kw, pos);
      if (idx < 0) { return false; }
      const end = idx + kw.length;
      const leftOk = !checkLeft || idx === 0 || !LyricMatcher.isAsciiAlnumCode(haystackLower.charCodeAt(idx - 1));
      if (leftOk) {
        let rightOk = !checkRight || end === haystackLower.length || !LyricMatcher.isAsciiAlnumCode(haystackLower.charCodeAt(end));
        if (!rightOk && kw === 'remaster' && haystackLower.startsWith('ed', end)) {
          rightOk = end + 2 === haystackLower.length || !LyricMatcher.isAsciiAlnumCode(haystackLower.charCodeAt(end + 2));
        } else if (!rightOk && kw.endsWith(' ver') && haystackLower.startsWith('sion', end)) {
          rightOk = end + 4 === haystackLower.length || !LyricMatcher.isAsciiAlnumCode(haystackLower.charCodeAt(end + 4));
        }
        if (rightOk) { return true; }
      }
      pos = idx + 1;
    }
    return false;
  }

  static hasMismatchedEditionTag(trackTitle: string, trackAlbum: string, candidateMeta: string): boolean {
    const refLow = toSimplifiedChinese(`${trackTitle} ${trackAlbum}`).normalize('NFKC').toLowerCase();
    const candLow = toSimplifiedChinese(candidateMeta).normalize('NFKC').toLowerCase();
    for (let i = 0; i < TIMING_SHIFT_EDITION_TAGS.length; i++) {
      const tag = TIMING_SHIFT_EDITION_TAGS[i];
      if (LyricMatcher.containsEditionKeyword(candLow, tag) && !LyricMatcher.containsEditionKeyword(refLow, tag)) {
        return true;
      }
    }
    return false;
  }

  static versionTags(value: string): Set<string> {
    const norm = toSimplifiedChinese(value).normalize('NFKC').toLowerCase();
    const tags = new Set<string>();
    if (LyricMatcher.containsEditionKeyword(norm, 'live') || LyricMatcher.containsEditionKeyword(norm, 'concert') ||
      /现场|演唱会|音乐节|ライヴ|ライブ/.test(norm)) {
      tags.add('live');
    }
    if (LyricMatcher.containsEditionKeyword(norm, 'instrumental') || LyricMatcher.containsEditionKeyword(norm, 'off vocal') ||
      LyricMatcher.containsEditionKeyword(norm, 'less vocal') || LyricMatcher.containsEditionKeyword(norm, 'backing track') ||
      /伴奏|纯音乐|純音楽|纯伴奏/.test(norm)) {
      tags.add('instrumental');
    }
    if (LyricMatcher.containsEditionKeyword(norm, 'remix') || /混音|リミックス/.test(norm)) {
      tags.add('remix');
    }
    if (LyricMatcher.containsEditionKeyword(norm, 'acoustic') || LyricMatcher.containsEditionKeyword(norm, 'unplugged') ||
      /不插电|アコースティック/.test(norm)) {
      tags.add('acoustic');
    }
    if (LyricMatcher.containsEditionKeyword(norm, 'karaoke') || norm.includes('カラオケ')) {
      tags.add('karaoke');
    }
    if (LyricMatcher.containsEditionKeyword(norm, 'cover') || /翻唱|翻奏/.test(norm)) {
      tags.add('cover');
    }
    if (LyricMatcher.containsEditionKeyword(norm, 'tv size') || LyricMatcher.containsEditionKeyword(norm, 'tv-size') ||
      LyricMatcher.containsEditionKeyword(norm, 'tv ver') || LyricMatcher.containsEditionKeyword(norm, 'short ver') ||
      LyricMatcher.containsEditionKeyword(norm, 'movie ver') || LyricMatcher.containsEditionKeyword(norm, 'radio edit') ||
      LyricMatcher.containsEditionKeyword(norm, 'extended') || LyricMatcher.containsEditionKeyword(norm, 'demo')) {
      tags.add('edit');
    }
    if (LyricMatcher.containsEditionKeyword(norm, 'sped up') || LyricMatcher.containsEditionKeyword(norm, 'slowed') ||
      LyricMatcher.containsEditionKeyword(norm, 'nightcore') || /加快|慢速|dj版/.test(norm)) {
      tags.add('speed');
    }
    return tags;
  }

  static setsEqual(a: Set<string>, b: Set<string>): boolean {
    if (a.size !== b.size) { return false; }
    let ok = true;
    a.forEach((item: string) => {
      if (!b.has(item)) { ok = false; }
    });
    return ok;
  }

  static textSimilarity(a: string, b: string): number {
    const na = LyricMatcher.normalize(a);
    const nb = LyricMatcher.normalize(b);
    if (na.length === 0 || nb.length === 0) { return 0; }
    if (na === nb) { return 1.0; }
    if (na.includes(nb) || nb.includes(na)) {
      const ratio = Math.min(na.length, nb.length) / Math.max(na.length, nb.length);
      return 0.72 + 0.25 * ratio;
    }
    if (na.length < 2 || nb.length < 2) { return 0; }
    const bigramsA = new Map<string, number>();
    for (let i = 0; i < na.length - 1; i++) {
      const bg = na.substring(i, i + 2);
      bigramsA.set(bg, (bigramsA.get(bg) ?? 0) + 1);
    }
    let overlap = 0;
    for (let i = 0; i < nb.length - 1; i++) {
      const bg = nb.substring(i, i + 2);
      const cnt = bigramsA.get(bg) ?? 0;
      if (cnt > 0) {
        overlap += 1;
        bigramsA.set(bg, cnt - 1);
      }
    }
    return (2.0 * overlap) / (na.length - 1 + nb.length - 1);
  }

  static splitArtists(raw: string): string[] {
    return raw
      .split(/[,/&、，+·×xX]|(?:\s+(?:feat\.?|ft\.?|with|and)\s+)/i)
      .map((s: string) => LyricMatcher.normalize(s))
      .filter((s: string) => s.length > 0);
  }

  static artistsCompatible(
    wantedArtist: string,
    foundArtist: string,
    rawWanted: string,
    rawFound: string
  ): boolean {
    if (wantedArtist.length === 0) { return true; }
    if (foundArtist.length === 0) { return false; }
    if (wantedArtist === foundArtist || foundArtist.includes(wantedArtist) || wantedArtist.includes(foundArtist)) {
      return true;
    }
    const wTokens = LyricMatcher.splitArtists(rawWanted);
    const fTokens = LyricMatcher.splitArtists(rawFound);
    for (let i = 0; i < wTokens.length; i++) {
      for (let j = 0; j < fTokens.length; j++) {
        if (wTokens[i] === fTokens[j] || fTokens[j].includes(wTokens[i]) || wTokens[i].includes(fTokens[j])) {
          return true;
        }
      }
    }
    return LyricMatcher.textSimilarity(rawWanted, rawFound) >= 0.58;
  }

  static durationScore(expectedMs: number, candidateMs: number): number {
    if (expectedMs <= 0 || candidateMs <= 0) { return 0; }
    const diff = Math.abs(expectedMs - candidateMs);
    if (diff <= 1500) { return 18; }
    if (diff <= 3500) { return 14; }
    if (diff <= 6000) { return 8; }
    if (diff <= 10000) { return 2; }
    if (diff <= 18000) { return -14; }
    return -35;
  }

  static tcrrrySearchPlans(song: LyricSongQuery): LyricSearchPlan[] {
    const title = song.title.trim();
    const artist = song.artist.trim();
    const core = LyricMatcher.coreTitle(title);
    const primaryArtist = artist.split(/[,/&、，]/)[0].trim();
    const seen = new Set<string>();
    const plans: LyricSearchPlan[] = [];

    const add = (q: string, t: string, incArt: boolean): void => {
      const cleaned = q.replace(/\s+/g, ' ').trim();
      if (cleaned.length === 0 || seen.has(cleaned.toLowerCase())) { return; }
      seen.add(cleaned.toLowerCase());
      plans.push({ query: cleaned, title: t, includesArtist: incArt });
    };

    if (primaryArtist.length > 0) {
      add(`${title} ${primaryArtist}`, title, true);
      if (core.length > 0 && core !== title) {
        add(`${core} ${primaryArtist}`, core, true);
      }
    }
    add(title, title, false);
    if (core.length > 0 && core !== title) {
      add(core, core, false);
    }
    return plans;
  }

  static scoreCatalogEntry(
    query: LyricSongQuery,
    entryTitle: string,
    entryArtists: string[],
    entryAlbums: string[]
  ): number {
    const qCore = LyricMatcher.coreTitle(query.title);
    const eCore = LyricMatcher.coreTitle(entryTitle);
    const tSim = Math.max(
      LyricMatcher.textSimilarity(query.title, entryTitle),
      qCore.length > 0 && eCore.length > 0 ? LyricMatcher.textSimilarity(qCore, eCore) : 0
    );
    if (tSim < 0.72) { return 0; }
    if (LyricMatcher.hasMismatchedEditionTag(query.title, query.album, entryTitle)) {
      return 0;
    }

    const wantedArtist = LyricMatcher.normalize(query.artist);
    let artScore = wantedArtist.length === 0 ? 0.75 : 0;
    const joinedEntryArtists = entryArtists.join(' ');
    if (wantedArtist.length > 0 && joinedEntryArtists.length > 0) {
      if (LyricMatcher.artistsCompatible(wantedArtist, LyricMatcher.normalize(joinedEntryArtists), query.artist, joinedEntryArtists)) {
        artScore = Math.max(0.85, LyricMatcher.textSimilarity(query.artist, joinedEntryArtists));
      } else {
        artScore = LyricMatcher.textSimilarity(query.artist, joinedEntryArtists);
      }
    }
    if (wantedArtist.length > 0 && artScore < 0.45) { return 0; }

    let albBonus = 0;
    if (query.album.length > 0 && entryAlbums.length > 0) {
      for (let i = 0; i < entryAlbums.length; i++) {
        albBonus = Math.max(albBonus, LyricMatcher.textSimilarity(query.album, entryAlbums[i]) * 12);
      }
    }
    return tSim * 64 + artScore * 32 + albBonus;
  }

  static rankTcrrryCandidates(
    song: LyricSongQuery,
    candidates: LyricSearchCandidate[],
    searchTitle?: string,
    allowRankFallback: boolean = true
  ): LyricSearchCandidate[] {
    const refTitle = (searchTitle !== undefined && searchTitle.length > 0) ? searchTitle : song.title;
    const refCore = LyricMatcher.coreTitle(refTitle);
    const expectedMs = song.duration > 0 ? song.duration * 1000 : 0;
    const wantedArtist = LyricMatcher.normalize(song.artist);
    const inputVersions = LyricMatcher.versionTags(`${song.title} ${song.album}`);

    const scored: LyricSearchCandidate[] = [];
    for (let i = 0; i < candidates.length; i++) {
      const c = candidates[i];
      if (LyricMatcher.hasMismatchedEditionTag(song.title, song.album, `${c.title} ${c.album}`)) {
        continue;
      }
      const cVersions = LyricMatcher.versionTags(`${c.title} ${c.album}`);
      if (!LyricMatcher.setsEqual(inputVersions, cVersions)) {
        continue;
      }
      const cMs = c.duration > 0 ? c.duration * 1000 : 0;
      if (expectedMs > 15000 && cMs > 15000 && Math.abs(expectedMs - cMs) > 22000) {
        continue;
      }

      const cCore = LyricMatcher.coreTitle(c.title);
      const tSim = Math.max(
        LyricMatcher.textSimilarity(refTitle, c.title),
        refCore.length > 0 && cCore.length > 0 ? LyricMatcher.textSimilarity(refCore, cCore) : 0
      );
      if (tSim < 0.48) { continue; }

      const foundArtist = LyricMatcher.normalize(c.artist);
      const artCompat = LyricMatcher.artistsCompatible(wantedArtist, foundArtist, song.artist, c.artist);
      const aSim = wantedArtist.length === 0 ? 0.72 : (artCompat ? Math.max(0.8, LyricMatcher.textSimilarity(song.artist, c.artist)) : LyricMatcher.textSimilarity(song.artist, c.artist));
      if (wantedArtist.length > 0 && !artCompat && aSim < 0.42) {
        if (!allowRankFallback || tSim < 0.92 || c.searchIndex > 2) {
          continue;
        }
      }

      const albSim = (song.album.length > 0 && c.album.length > 0)
        ? LyricMatcher.textSimilarity(song.album, c.album)
        : 0;
      const durBonus = LyricMatcher.durationScore(expectedMs, cMs);
      const rankBonus = Math.max(0, 8 - c.searchIndex);
      const score = tSim * 52 + aSim * 28 + albSim * 12 + durBonus + rankBonus;
      if (score >= MIN_ACCEPTABLE_SCORE) {
        scored.push({
          id: c.id,
          title: c.title,
          artist: c.artist,
          album: c.album,
          duration: c.duration,
          searchIndex: c.searchIndex,
          qqSongId: c.qqSongId,
          albumAudioId: c.albumAudioId,
          syncedLyrics: c.syncedLyrics,
          matchScore: score
        });
      }
    }

    scored.sort((a: LyricSearchCandidate, b: LyricSearchCandidate) => b.matchScore - a.matchScore);
    return scored;
  }

  static sameTcrrryRecording(a: LyricSearchCandidate, b: LyricSearchCandidate): boolean {
    const tSame = LyricMatcher.titleIdentityKey(a.title) === LyricMatcher.titleIdentityKey(b.title);
    const aSame = LyricMatcher.artistsCompatible(
      LyricMatcher.normalize(a.artist),
      LyricMatcher.normalize(b.artist),
      a.artist,
      b.artist
    );
    const durOk = a.duration <= 0 || b.duration <= 0 || Math.abs(a.duration - b.duration) <= 6.0;
    return tSame && aSame && durOk;
  }

  // MARK: - Credit / Instrumental Filters & Quality Scoring

  static isCreditOrMetaLine(line: string): boolean {
    const trimmed = line.trim();
    if (trimmed.length === 0) { return true; }
    const low = trimmed.toLowerCase();
    for (let i = 0; i < CREDIT_PREFIXES.length; i++) {
      const p = CREDIT_PREFIXES[i];
      if (low.startsWith(p)) {
        const rest = low.substring(p.length).trim();
        if (rest.startsWith(':') || rest.startsWith('：') || rest.length === 0) {
          return true;
        }
      }
    }
    return false;
  }

  static isInstrumentalMarkerLine(line: string): boolean {
    const low = toSimplifiedChinese(line).trim().toLowerCase();
    if (low.length === 0) { return false; }
    for (let i = 0; i < INSTRUMENTAL_MARKERS.length; i++) {
      if (low === INSTRUMENTAL_MARKERS[i] || low.includes(INSTRUMENTAL_MARKERS[i])) {
        return true;
      }
    }
    return false;
  }

  static tcrrryLyricBody(lines: string[]): string[] {
    const out: string[] = [];
    for (let i = 0; i < lines.length; i++) {
      const clean = lines[i].replace(/^(\[[^\]]+\])+/, '').trim();
      if (clean.length === 0 || clean === '//') { continue; }
      if (LyricMatcher.isCreditOrMetaLine(clean) || LyricMatcher.isInstrumentalMarkerLine(clean)) {
        continue;
      }
      out.push(clean);
    }
    return out;
  }

  static isEffectivelyInstrumentalOrEmpty(parsedLines: ParsedLyricLine[]): boolean {
    let realCount = 0;
    for (let i = 0; i < parsedLines.length; i++) {
      const t = parsedLines[i].text.trim();
      if (t.length === 0 || LyricMatcher.isCreditOrMetaLine(t) || LyricMatcher.isInstrumentalMarkerLine(t)) {
        continue;
      }
      realCount += 1;
    }
    return realCount === 0;
  }

  static lyricsPrecision(parsed?: ParsedLyricsResult): number {
    if (parsed === undefined || parsed.data.length === 0) { return 0; }
    const lines = parsed.data;
    for (let i = 0; i < lines.length; i++) {
      if (lines[i].explicitWords) {
        for (let j = 0; j < lines[i].syllabus.length; j++) {
          const w = lines[i].syllabus[j];
          if (w.text.trim().length > 0 && w.durationMs > 0) {
            return 3;
          }
        }
      }
    }
    for (let i = 0; i < lines.length; i++) {
      if (lines[i].startTimeSec > 0 || lines[i].endTimeSec > 0 || parsed.type === 'Line' || parsed.lineTiming) {
        return 2;
      }
    }
    return 1;
  }

  static isRichWordHit(parsed?: ParsedLyricsResult): boolean {
    if (parsed === undefined || LyricMatcher.lyricsPrecision(parsed) !== 3) { return false; }
    const lines = parsed.data;
    if (lines.length < 6) { return false; }
    let wordLines = 0;
    let totalWords = 0;
    for (let i = 0; i < lines.length; i++) {
      totalWords += lines[i].syllabus.length;
      for (let j = 0; j < lines[i].syllabus.length; j++) {
        if (lines[i].syllabus[j].text.trim().length > 0 && lines[i].syllabus[j].durationMs > 0) {
          wordLines += 1;
          break;
        }
      }
    }
    return (wordLines / lines.length) >= 0.55 && totalWords >= 20;
  }

  static candidateQuality(parsed: ParsedLyricsResult | undefined, matchScore: number): number {
    if (parsed === undefined) { return 0; }
    const precision = LyricMatcher.lyricsPrecision(parsed);
    const lines = parsed.data;
    let wordLines = 0;
    let transLines = 0;
    for (let i = 0; i < lines.length; i++) {
      if (lines[i].translationText !== undefined && (lines[i].translationText ?? '').length > 0) {
        transLines += 1;
      }
      for (let j = 0; j < lines[i].syllabus.length; j++) {
        if (lines[i].syllabus[j].text.trim().length > 0 && lines[i].syllabus[j].durationMs > 0) {
          wordLines += 1;
          break;
        }
      }
    }
    const wordCov = lines.length === 0 ? 0 : wordLines / lines.length;
    const transCov = lines.length === 0 ? 0 : transLines / lines.length;
    const bodyBonus = Math.min(lines.length, 40) * 50;
    const effPrecision = (precision === 3 && (lines.length < 6 || wordCov < 0.55)) ? 1.5 : precision;
    return effPrecision * 100000 + wordCov * 10000 + transCov * 1500 + bodyBonus + matchScore * 10;
  }

  // MARK: - Multi-Format Fallback Parser (YRC / KRC / KRC-Base64 / LRC / Text)

  private static splitSourceLines(content: string): string[] {
    const clean = content.startsWith('\uFEFF') ? content.substring(1) : content;
    return clean.replace(/\r\n/g, '\n').replace(/\r/g, '\n').split('\n');
  }

  private static parseTimestampMs(value: string, compact: boolean = false): number | undefined {
    const m = /^(\d{1,4}):(\d{1,2})(?:[.:](\d{1,9}))?$/.exec(value);
    if (m !== null) {
      const minVal = parseFloat(m[1]) || 0;
      const secVal = parseFloat(m[2]) || 0;
      if (secVal < 60) {
        const fracStr = m[3] ?? '0';
        const frac = (parseFloat(`0.${fracStr}`) || 0) * 1000.0;
        const ms = minVal * 60000.0 + secVal * 1000.0 + Math.floor(frac + 0.00001);
        return (ms >= 0 && ms <= MAX_TIME_MS) ? ms : undefined;
      }
    }
    if (compact) {
      const cm = /^(\d{1,4}):(\d{3,4})$/.exec(value);
      if (cm !== null) {
        const minVal = parseFloat(cm[1]) || 0;
        const packed = parseFloat(cm[2]) || 0;
        if (packed < 6000) {
          const ms = minVal * 60000.0 + packed * 10.0;
          return (ms >= 0 && ms <= MAX_TIME_MS) ? ms : undefined;
        }
      }
    }
    return undefined;
  }

  private static parseTempLrc(content: string, compact: boolean = false): ParsedTempOutput {
    const lines: TempLine[] = [];
    const tags = new Map<string, string>();
    const rawLines = LyricMatcher.splitSourceLines(content);
    const tagLineRe = /^\s*\[([a-zA-Z][\w-]*):([^\]]*)\]\s*$/;
    const leadRe = /^\[([\d:.]+)\]/;

    for (let i = 0; i < rawLines.length; i++) {
      const raw = rawLines[i];
      const tm = tagLineRe.exec(raw);
      if (tm !== null) {
        tags.set(tm[1].toLowerCase(), tm[2]);
        continue;
      }

      let body = raw.trim();
      const starts: number[] = [];
      while (true) {
        const lm = leadRe.exec(body);
        if (lm === null) { break; }
        const ts = LyricMatcher.parseTimestampMs(lm[1], compact);
        if (ts === undefined) { break; }
        starts.push(ts);
        body = body.substring(lm[0].length);
      }

      if (starts.length === 0) {
        if (body.length > 0 && !body.startsWith('[')) {
          lines.push({ text: raw, words: [], explicitWords: false });
        }
        continue;
      }

      let parsedText = body;
      let parsedWords: TempWord[] = [];
      const inlineRe = /<([\d:.]+)>|\[([\d:.]+)\]/g;
      const inlines: RegExpExecArray[] = [];
      let im: RegExpExecArray | null = inlineRe.exec(body);
      while (im !== null) {
        inlines.push(im);
        im = inlineRe.exec(body);
      }
      if (inlines.length > 0) {
        let valid = true;
        let cursor = 0;
        let prev = starts[0];
        const words: TempWord[] = [];
        for (let k = 0; k < inlines.length; k++) {
          const mm = inlines[k];
          const tsRaw = mm[1] !== undefined ? mm[1] : (mm[2] ?? '');
          const t = LyricMatcher.parseTimestampMs(tsRaw, compact);
          if (t === undefined) { valid = false; break; }
          if (t < prev) { valid = false; }
          const chunk = body.substring(cursor, mm.index);
          if (chunk.length > 0) {
            words.push({ text: chunk, startMs: prev, endMs: t });
          }
          prev = t;
          cursor = mm.index + mm[0].length;
        }
        if (cursor < body.length) {
          words.push({ text: body.substring(cursor), startMs: prev });
        }
        if (valid) {
          parsedText = words.map((w: TempWord) => w.text).join('');
          parsedWords = words;
        }
      }

      for (let s = 0; s < starts.length; s++) {
        const st = starts[s];
        const shift = st - starts[0];
        const shifted: TempWord[] = parsedWords.map((w: TempWord): TempWord => ({
          text: w.text,
          startMs: w.startMs + shift,
          endMs: w.endMs !== undefined ? w.endMs + shift : undefined
        }));
        lines.push({
          text: parsedText,
          startMs: st,
          words: shifted,
          explicitWords: shifted.length > 0
        });
      }
    }

    return LyricMatcher.applyOffset(lines, tags);
  }

  private static parseTempWordFormat(content: string, isKrc: boolean): ParsedTempOutput {
    const lines: TempLine[] = [];
    const tags = new Map<string, string>();
    const rawLines = LyricMatcher.splitSourceLines(content);
    const tagLineRe = /^\s*\[([a-zA-Z][\w-]*):([^\]]*)\]\s*$/;
    const wordLineRe = /^\s*\[(\d+),(\d+)\](.*)$/;

    for (let i = 0; i < rawLines.length; i++) {
      const raw = rawLines[i];
      const tm = tagLineRe.exec(raw);
      if (tm !== null) {
        tags.set(tm[1].toLowerCase(), tm[2]);
        continue;
      }
      const lm = wordLineRe.exec(raw);
      if (lm === null) { continue; }
      const start = parseFloat(lm[1]);
      const dur = parseFloat(lm[2]);
      if (!Number.isFinite(start) || !Number.isFinite(dur)) { continue; }
      const end = start + dur;
      if (start < 0 || end > MAX_TIME_MS) { continue; }

      const body = lm[3];
      const tokRe = isKrc ? /(?:\[\d+,\d+\])?<(\d+),(\d+),\d+>/g : /(?:\[\d+,\d+\])?\((\d+),(\d+)(?:,\d+)?\)/g;
      const tokens: RegExpExecArray[] = [];
      let m: RegExpExecArray | null = tokRe.exec(body);
      while (m !== null) {
        tokens.push(m);
        m = tokRe.exec(body);
      }

      const prefix = tokens.length === 0 ? body : body.substring(0, tokens[0].index);
      let valid = tokens.length > 0 && prefix.length === 0;
      const words: TempWord[] = [];
      for (let idx = 0; idx < tokens.length; idx++) {
        const tok = tokens[idx];
        const t0 = parseFloat(tok[1]) || 0;
        const td = parseFloat(tok[2]) || 0;
        const ws = t0 + (isKrc ? start : 0);
        const we = ws + td;
        if (ws < start || ws > MAX_TIME_MS || we > MAX_TIME_MS || (end > start && we > end + 2000)) {
          valid = false;
        }
        const textStart = tok.index + tok[0].length;
        const textEnd = idx + 1 < tokens.length ? tokens[idx + 1].index : body.length;
        const chunk = body.substring(textStart, Math.max(textStart, textEnd));
        words.push({ text: chunk, startMs: ws, endMs: we });
      }

      const lineText = prefix + words.map((w: TempWord) => w.text).join('');
      let hasExplicit = false;
      if (valid) {
        for (let w = 0; w < words.length; w++) {
          if (words[w].text.trim().length > 0 && (words[w].endMs ?? 0) > words[w].startMs) {
            hasExplicit = true;
            break;
          }
        }
      }
      lines.push({
        text: lineText,
        startMs: start,
        endMs: end,
        words: valid ? words : [],
        explicitWords: hasExplicit
      });
    }

    if (lines.length === 0 && /^\s*\[\d+:\d{1,2}(?:[.:]\d+)?\]/m.test(content)) {
      return LyricMatcher.parseTempLrc(content);
    }
    return LyricMatcher.applyOffset(lines, tags);
  }

  private static applyOffset(lines: TempLine[], tags: Map<string, string>): ParsedTempOutput {
    const offStr = tags.get('offset');
    if (offStr === undefined) { return { lines, tags }; }
    const offset = parseFloat(offStr);
    if (!Number.isFinite(offset) || Math.abs(offset) > MAX_TIME_MS || offset === 0) {
      return { lines, tags };
    }
    for (let i = 0; i < lines.length; i++) {
      const l = lines[i];
      if (l.startMs === undefined) { continue; }
      const ns = Math.max(0, l.startMs + offset);
      l.startMs = ns;
      if (l.endMs !== undefined) { l.endMs = Math.max(ns, l.endMs + offset); }
      for (let w = 0; w < l.words.length; w++) {
        const ws = Math.max(0, l.words[w].startMs + offset);
        l.words[w].startMs = ws;
        if (l.words[w].endMs !== undefined) {
          l.words[w].endMs = Math.max(ws, (l.words[w].endMs ?? ws) + offset);
        }
      }
    }
    return { lines, tags };
  }

  private static attachKrcLanguages(lines: TempLine[], tags: Map<string, string>): void {
    const langB64 = tags.get('language');
    if (langB64 === undefined || langB64.trim().length === 0) { return; }
    try {
      const bytes = base64DecodeBytes(langB64.replace(/\s+/g, ''));
      const jsonStr = decodeTextUtf8OrGbk(bytes);
      if (jsonStr === undefined) { return; }
      const parsed = JSON.parse(jsonStr) as KrcLangRootJson;
      const axes = parsed.content ?? [];
      for (let a = 0; a < axes.length; a++) {
        const axis = axes[a];
        if (axis.type === 1 && axis.lyricContent !== undefined && axis.lyricContent.length === lines.length) {
          for (let i = 0; i < lines.length; i++) {
            const row = axis.lyricContent[i];
            if (row.length > 0) {
              const tr = row.join('').trim();
              if (tr.length > 0) { lines[i].translationText = tr; }
            }
          }
        }
      }
    } catch {
      // ignore malformed language tag
    }
  }

  private static finalizeLines(lines: TempLine[], durationMs: number): TempLine[] {
    const ordered = lines.slice().sort((a: TempLine, b: TempLine) => (a.startMs ?? Number.POSITIVE_INFINITY) - (b.startMs ?? Number.POSITIVE_INFINITY));
    let nextStart: number | undefined = undefined;
    let lastStart: number | undefined = undefined;
    for (let i = ordered.length - 1; i >= 0; i--) {
      const st = ordered[i].startMs;
      if (st === undefined) { continue; }
      if (lastStart !== undefined && lastStart > st) { nextStart = lastStart; }
      let wordEnd = st;
      for (let w = 0; w < ordered[i].words.length; w++) {
        wordEnd = Math.max(wordEnd, ordered[i].words[w].endMs ?? ordered[i].words[w].startMs);
      }
      if (ordered[i].endMs === undefined) {
        if (nextStart !== undefined) {
          ordered[i].endMs = nextStart;
        } else if (durationMs > st && durationMs <= MAX_TIME_MS) {
          ordered[i].endMs = durationMs;
        } else {
          ordered[i].endMs = wordEnd;
        }
      }
      ordered[i].endMs = Math.max(ordered[i].endMs ?? st, wordEnd);
      const finalEnd = ordered[i].endMs ?? st;
      for (let w = 0; w < ordered[i].words.length; w++) {
        if (ordered[i].words[w].endMs === undefined) {
          ordered[i].words[w].endMs = Math.max(ordered[i].words[w].startMs, finalEnd);
        }
      }
      lastStart = st;
    }
    return ordered.filter((l: TempLine) => l.text.trim().length > 0);
  }

  private static timeMatches(targets: TempLine[], auxiliary: TempLine[]): Map<number, number> {
    const timed: TimedTargetPair[] = [];
    for (let i = 0; i < targets.length; i++) {
      if (targets[i].startMs !== undefined) {
        timed.push({ index: i, startMs: targets[i].startMs ?? 0 });
      }
    }
    const matched = new Map<number, AuxMatchEntry>();
    if (timed.length === 0) { return new Map<number, number>(); }

    for (let auxIdx = 0; auxIdx < auxiliary.length; auxIdx++) {
      const auxStart = auxiliary[auxIdx].startMs;
      if (auxStart === undefined) { continue; }
      let lo = 0;
      let hi = timed.length;
      while (lo < hi) {
        const mid = (lo + hi) >> 1;
        if (timed[mid].startMs < auxStart) { lo = mid + 1; } else { hi = mid; }
      }
      let bestTargetIdx = -1;
      let bestDiff = AUX_WINDOW_MS + 1;
      const positions = [lo - 1, lo];
      for (let p = 0; p < positions.length; p++) {
        const pos = positions[p];
        if (pos >= 0 && pos < timed.length) {
          const d = Math.abs(timed[pos].startMs - auxStart);
          if (d < bestDiff) {
            bestDiff = d;
            bestTargetIdx = timed[pos].index;
          }
        }
      }
      if (bestTargetIdx < 0 || bestDiff > AUX_WINDOW_MS) { continue; }
      const prev = matched.get(bestTargetIdx);
      if (prev !== undefined && prev.diff <= bestDiff) { continue; }
      matched.set(bestTargetIdx, { auxIndex: auxIdx, diff: bestDiff });
    }

    const out = new Map<number, number>();
    matched.forEach((v: AuxMatchEntry, k: number) => { out.set(k, v.auxIndex); });
    return out;
  }

  private static bridgeMatches(lines: TempLine[], bridge: TempLine[]): Map<number, number> {
    const buckets = new Map<string, number[]>();
    for (let i = 0; i < bridge.length; i++) {
      const key = LyricMatcher.normalizedParserKey(bridge[i].text);
      if (key.length > 0 && bridge[i].startMs !== undefined) {
        const arr = buckets.get(key) ?? [];
        arr.push(i);
        buckets.set(key, arr);
      }
    }
    const matched = new Map<number, number>();
    const used = new Set<number>();
    let last = -1;
    for (let i = 0; i < lines.length; i++) {
      const ls = lines[i].startMs;
      if (ls === undefined) { continue; }
      const candidates = buckets.get(LyricMatcher.normalizedParserKey(lines[i].text)) ?? [];
      let best = -1;
      let bestDiff = BRIDGE_WINDOW_MS + 1;
      for (let c = 0; c < candidates.length; c++) {
        const other = candidates[c];
        if (other <= last || used.has(other) || bridge[other].startMs === undefined) { continue; }
        const dist = Math.abs(ls - (bridge[other].startMs ?? 0));
        if (dist < bestDiff) {
          best = other;
          bestDiff = dist;
        }
      }
      if (best >= 0 && bestDiff <= BRIDGE_WINDOW_MS) {
        matched.set(i, best);
        used.add(best);
        last = best;
      }
    }
    return matched;
  }

  private static attachTranslationAxis(
    lines: TempLine[],
    translationRaw: string,
    bridge: TempLine[],
    compact: boolean,
    isYrc: boolean
  ): void {
    if (translationRaw.trim().length === 0) { return; }
    const parsed = isYrc ? LyricMatcher.parseTempWordFormat(translationRaw, false) : LyricMatcher.parseTempLrc(translationRaw, compact);
    const aux = LyricMatcher.finalizeLines(parsed.lines, 0).filter((l: TempLine) => l.startMs !== undefined);
    if (aux.length === 0) { return; }
    const direct = LyricMatcher.timeMatches(lines, aux);
    const viaBridge = bridge.length === 0 ? new Map<number, number>() : LyricMatcher.timeMatches(bridge, aux);
    const mainToBridge = bridge.length === 0 ? new Map<number, number>() : LyricMatcher.bridgeMatches(lines, bridge);
    for (let i = 0; i < lines.length; i++) {
      const bIdx = mainToBridge.get(i);
      const auxIdx = bIdx !== undefined ? viaBridge.get(bIdx) : direct.get(i);
      if (auxIdx !== undefined) {
        const tr = aux[auxIdx].text.trim();
        if (tr.length > 0) { lines[i].translationText = tr; }
      }
    }
  }

  static parseFallbackLyrics(payload: RawLyricPayload, songDurationSec: number): ParsedLyricsResult | undefined {
    const fmt = payload.format.toLowerCase();
    if (fmt !== 'krc' && fmt !== 'krc-base64' && fmt !== 'yrc' && fmt !== 'lrc' && fmt !== 'text') {
      return undefined;
    }
    if (payload.content.trim().length === 0) { return undefined; }

    let decodedContent = payload.content;
    if (fmt === 'krc-base64') {
      const krc = decodeKrcBase64(payload.content);
      if (krc === undefined) { return undefined; }
      decodedContent = krc;
    }

    let parsedOut: ParsedTempOutput;
    if (fmt === 'text') {
      const textLines: TempLine[] = LyricMatcher.splitSourceLines(decodedContent)
        .filter((s: string) => s.trim().length > 0)
        .map((s: string): TempLine => ({ text: s, words: [], explicitWords: false }));
      parsedOut = { lines: textLines, tags: new Map<string, string>() };
    } else if (fmt === 'lrc') {
      parsedOut = LyricMatcher.parseTempLrc(decodedContent);
    } else {
      parsedOut = LyricMatcher.parseTempWordFormat(decodedContent, fmt !== 'yrc');
    }

    let hasNonEmpty = false;
    for (let i = 0; i < parsedOut.lines.length; i++) {
      if (parsedOut.lines[i].text.trim().length > 0) { hasNonEmpty = true; break; }
    }
    if (!hasNonEmpty) { return undefined; }

    if (fmt === 'krc' || fmt === 'krc-base64') {
      LyricMatcher.attachKrcLanguages(parsedOut.lines, parsedOut.tags);
    }

    const durMs = Math.max(0, songDurationSec) * 1000.0;
    const finalized = LyricMatcher.finalizeLines(parsedOut.lines, durMs);
    const bridge = payload.lineContent.trim().length === 0
      ? []
      : LyricMatcher.finalizeLines(LyricMatcher.parseTempLrc(payload.lineContent).lines, durMs)
          .filter((l: TempLine) => l.startMs !== undefined);

    const transIsYrc = payload.translationFormat === 'yrc';
    LyricMatcher.attachTranslationAxis(
      finalized,
      payload.translation,
      transIsYrc ? [] : bridge,
      fmt === 'krc' || fmt === 'krc-base64',
      transIsYrc
    );

    const filtered: TempLine[] = [];
    for (let i = 0; i < finalized.length; i++) {
      if (i < 12 && LyricMatcher.isCreditOrMetaLine(finalized[i].text)) { continue; }
      filtered.push(finalized[i]);
    }

    const data: ParsedLyricLine[] = [];
    let hasLineTiming = false;
    let hasWordTiming = false;
    for (let i = 0; i < filtered.length; i++) {
      const l = filtered[i];
      if (l.startMs !== undefined) { hasLineTiming = true; }
      const st = (l.startMs ?? 0) / 1000.0;
      const ed = (l.endMs ?? 0) / 1000.0;
      const dur = l.startMs === undefined ? 0 : Math.max(0, ed - st);
      const words: ParsedLyricWord[] = [];
      for (let w = 0; w < l.words.length; w++) {
        const ww = l.words[w];
        if (ww.text.length === 0) { continue; }
        const wDur = Math.max(0, (ww.endMs ?? ww.startMs) - ww.startMs);
        if (l.explicitWords && ww.text.trim().length > 0 && wDur > 0) {
          hasWordTiming = true;
        }
        words.push({ text: ww.text, timeMs: ww.startMs, durationMs: wDur });
      }
      data.push({
        text: l.text,
        startTimeSec: st,
        endTimeSec: ed,
        durationSec: dur,
        syllabus: words,
        translationText: l.translationText,
        explicitWords: l.explicitWords
      });
    }

    const result: ParsedLyricsResult = {
      type: hasLineTiming ? 'Line' : 'None',
      data,
      wordTiming: hasWordTiming,
      lineTiming: hasLineTiming
    };
    const prec = LyricMatcher.lyricsPrecision(result);
    if (prec <= 0) { return undefined; }
    result.type = prec === 3 ? 'Word' : (prec === 2 ? 'Line' : 'None');
    return result;
  }

  // MARK: - Standard Apple TTML Serialization & O(L+T) Translation Backfill

  private static fmtSec(sec: number): string {
    return Math.max(0, sec).toFixed(3);
  }

  static structuredLyricsToTtml(parsed: ParsedLyricsResult): string {
    const isWord = LyricMatcher.lyricsPrecision(parsed) === 3;
    const rows: string[] = [];

    for (let idx = 0; idx < parsed.data.length; idx++) {
      const line = parsed.data[idx];
      const startSec = Math.max(0, line.startTimeSec);
      const endSec = Math.max(startSec + 0.15, line.endTimeSec > 0 ? line.endTimeSec : startSec + 1.5);
      const trTrim = (line.translationText ?? '').trim();
      const transXml = trTrim.length > 0
        ? `<span ttm:role="x-translation">${escapeXml(trTrim)}</span>`
        : '';

      if (isWord && line.syllabus.length > 0) {
        const spans: string[] = [];
        for (let w = 0; w < line.syllabus.length; w++) {
          const word = line.syllabus[w];
          const raw = word.text;
          if (raw.length === 0) { continue; }
          const trimmed = raw.trim();
          if (trimmed.length === 0) {
            spans.push(raw);
            continue;
          }
          const ws = Math.max(0, word.timeMs / 1000.0);
          const we = Math.max(ws + 0.04, (word.timeMs + word.durationMs) / 1000.0);
          const leadM = /^\s+/.exec(raw);
          const trailM = /\s+$/.exec(raw);
          const lead = leadM !== null ? leadM[0] : '';
          const trail = trailM !== null ? trailM[0] : '';
          spans.push(`${lead}<span begin="${LyricMatcher.fmtSec(ws)}" end="${LyricMatcher.fmtSec(we)}">${escapeXml(trimmed)}</span>${trail}`);
        }
        if (spans.length > 0) {
          rows.push(`      <p begin="${LyricMatcher.fmtSec(startSec)}" end="${LyricMatcher.fmtSec(endSec)}" itunes:key="L${idx + 1}" ttm:agent="v1">${spans.join('')}${transXml}</p>`);
          continue;
        }
      }
      rows.push(`      <p begin="${LyricMatcher.fmtSec(startSec)}" end="${LyricMatcher.fmtSec(endSec)}" itunes:key="L${idx + 1}" ttm:agent="v1">${escapeXml(line.text.trim())}${transXml}</p>`);
    }

    const timingMode = isWord ? 'Word' : 'Line';
    return [
      '<?xml version="1.0" encoding="UTF-8"?>',
      `<tt xmlns="http://www.w3.org/ns/ttml" xmlns:itunes="http://music.apple.com/lyric-ttml-internal" xmlns:ttm="http://www.w3.org/ns/ttml#metadata" itunes:timing="${timingMode}">`,
      '  <body>',
      '    <div>',
      ...rows,
      '    </div>',
      '  </body>',
      '</tt>'
    ].join('\n');
  }

  static ttmlIsSyllableSynced(xml: string): boolean {
    if (/itunes:timing=["']Word["']/i.test(xml)) { return true; }
    return /<span\b[^>]*\bbegin=["'][^"']+["'][^>]*>/i.test(xml);
  }

  static ttmlHasTranslations(xml: string): boolean {
    return /ttm:role=["']x-translation["']|<translations\b|<translation\b/i.test(xml);
  }

  static ttmlPlainLines(xml: string): string[] {
    const out: string[] = [];
    const re = /<p\b[^>]*>([\s\S]*?)<\/p>/gi;
    let m: RegExpExecArray | null = re.exec(xml);
    while (m !== null) {
      let inner = m[1];
      inner = inner.replace(/<span\b[^>]*ttm:role=["']x-translation["'][^>]*>[\s\S]*?<\/span>/gi, '');
      inner = inner.replace(/<[^>]+>/g, '').trim();
      if (inner.length > 0) { out.push(inner); }
      m = re.exec(xml);
    }
    return out;
  }

  static lyricsNeedChineseTranslation(rawText: string): boolean {
    const stripped = rawText.replace(/<[^>]+>/g, ' ').replace(/&[a-zA-Z#0-9]+;/g, ' ');
    let hanCount = 0;
    let foreignCount = 0;
    for (let i = 0; i < stripped.length; i++) {
      const c = stripped.charCodeAt(i);
      if (c >= 0x4e00 && c <= 0x9fff) {
        hanCount += 1;
      } else if (
        (c >= 65 && c <= 90) ||
        (c >= 97 && c <= 122) ||
        (c >= 0x3040 && c <= 0x30ff) ||
        (c >= 0xac00 && c <= 0xd7af)
      ) {
        foreignCount += 1;
      }
    }
    if (foreignCount < 24) { return false; }
    return hanCount / (hanCount + foreignCount) < 0.25;
  }

  private static parseTranslationLrcEntries(tlyric: string): TransLrcEntry[] {
    if (tlyric.trim().length === 0) { return []; }
    const parsed = LyricMatcher.parseTempLrc(tlyric);
    const out: TransLrcEntry[] = [];
    for (let i = 0; i < parsed.lines.length; i++) {
      const l = parsed.lines[i];
      if (l.startMs === undefined) { continue; }
      const body = l.text.trim();
      if (body.length === 0 || body === '//' || LyricMatcher.isCreditOrMetaLine(body) || LyricMatcher.isInstrumentalMarkerLine(body)) {
        continue;
      }
      out.push({ timeSec: l.startMs / 1000.0, text: body });
    }
    out.sort((a: TransLrcEntry, b: TransLrcEntry) => a.timeSec - b.timeSec);
    return out;
  }

  private static matchMonotonicTranslations(
    lineTimesSec: number[],
    entries: TransLrcEntry[],
    toleranceSec: number = 1.35
  ): string[] {
    const results: string[] = [];
    for (let i = 0; i < lineTimesSec.length; i++) { results.push(''); }
    if (lineTimesSec.length === 0 || entries.length === 0) { return results; }

    const used: boolean[] = [];
    for (let i = 0; i < entries.length; i++) { used.push(false); }
    let cursor = 0;
    let prevT = Number.NEGATIVE_INFINITY;

    for (let i = 0; i < lineTimesSec.length; i++) {
      const t = lineTimesSec[i];
      if (!Number.isFinite(t)) { continue; }
      const minT = t - toleranceSec;
      const maxT = t + toleranceSec;
      if (t < prevT) {
        let lo = 0;
        let hi = entries.length;
        while (lo < hi) {
          const mid = (lo + hi) >> 1;
          if (entries[mid].timeSec < minT) { lo = mid + 1; } else { hi = mid; }
        }
        cursor = lo;
      } else {
        while (cursor < entries.length && (used[cursor] || entries[cursor].timeSec < minT)) {
          cursor += 1;
        }
      }
      prevT = t;

      let bestIdx = -1;
      let bestDiff = toleranceSec + 1;
      let j = cursor;
      while (j < entries.length && entries[j].timeSec <= maxT) {
        if (!used[j]) {
          const diff = Math.abs(entries[j].timeSec - t);
          if (diff <= toleranceSec && diff < bestDiff) {
            bestDiff = diff;
            bestIdx = j;
          }
        }
        j += 1;
      }
      if (bestIdx >= 0) {
        used[bestIdx] = true;
        while (cursor < entries.length && used[cursor]) { cursor += 1; }
        results[i] = entries[bestIdx].text;
      }
    }
    return results;
  }

  static backfillParsedTranslationsFromLrc(
    parsed: ParsedLyricsResult,
    translationLrc: string,
    toleranceSec: number = 1.35
  ): number {
    if (parsed.data.length === 0) { return 0; }
    for (let i = 0; i < parsed.data.length; i++) {
      if ((parsed.data[i].translationText ?? '').length > 0) { return 0; }
    }
    const entries = LyricMatcher.parseTranslationLrcEntries(translationLrc);
    if (entries.length === 0) { return 0; }
    const times = parsed.data.map((l: ParsedLyricLine) => l.startTimeSec);
    const matched = LyricMatcher.matchMonotonicTranslations(times, entries, toleranceSec);
    let count = 0;
    for (let i = 0; i < parsed.data.length; i++) {
      const tr = matched[i];
      if (tr.length > 0 && tr !== parsed.data[i].text.trim()) {
        parsed.data[i].translationText = tr;
        count += 1;
      }
    }
    return count;
  }

  private static parseTtmlClockSec(raw: string): number {
    const s = raw.trim().toLowerCase();
    if (s.length === 0) { return Number.NaN; }
    if (s.endsWith('ms')) { return parseFloat(s.substring(0, s.length - 2)) * 0.001; }
    if (s.endsWith('s')) { return parseFloat(s.substring(0, s.length - 1)); }
    const parts = s.split(':').map((p: string) => parseFloat(p));
    if (parts.length === 3) { return parts[0] * 3600 + parts[1] * 60 + parts[2]; }
    if (parts.length === 2) { return parts[0] * 60 + parts[1]; }
    if (parts.length === 1) { return parts[0]; }
    return Number.NaN;
  }

  static backfillTtmlTranslationsFromLrc(
    xml: string,
    translationLrc: string,
    toleranceSec: number = 1.35
  ): BackfillTtmlResult {
    if (xml.length === 0 || LyricMatcher.ttmlHasTranslations(xml)) {
      return { xml, attachedCount: 0 };
    }
    const entries = LyricMatcher.parseTranslationLrcEntries(translationLrc);
    if (entries.length === 0) { return { xml, attachedCount: 0 }; }

    const pRe = /(<p\b[^>]*\bbegin=["']([^"']+)["'][^>]*>)([\s\S]*?)(<\/p>)/gi;
    const matches: RegExpExecArray[] = [];
    let m: RegExpExecArray | null = pRe.exec(xml);
    while (m !== null) {
      matches.push(m);
      m = pRe.exec(xml);
    }
    if (matches.length === 0) { return { xml, attachedCount: 0 }; }

    const times = matches.map((mm: RegExpExecArray) => LyricMatcher.parseTtmlClockSec(mm[2]));
    const matched = LyricMatcher.matchMonotonicTranslations(times, entries, toleranceSec);

    let attachedCount = 0;
    let out = '';
    let lastIdx = 0;
    for (let i = 0; i < matches.length; i++) {
      const mm = matches[i];
      if (mm.index > lastIdx) {
        out += xml.substring(lastIdx, mm.index);
      }
      const tr = matched[i];
      const inner = mm[3];
      const plainLine = inner.replace(/<[^>]+>/g, '').trim();
      if (tr.length > 0 && plainLine.length > 0 && tr !== plainLine && !LyricMatcher.isCreditOrMetaLine(plainLine)) {
        out += `${mm[1]}${inner}<span ttm:role="x-translation">${escapeXml(tr)}</span>${mm[4]}`;
        attachedCount += 1;
      } else {
        out += mm[0];
      }
      lastIdx = mm.index + mm[0].length;
    }
    if (lastIdx < xml.length) {
      out += xml.substring(lastIdx);
    }
    if (attachedCount > 0 && !/xmlns:ttm=/i.test(out)) {
      out = out.replace(/<tt\b/i, '<tt xmlns:ttm="http://www.w3.org/ns/ttml#metadata"');
    }
    return { xml: out, attachedCount };
  }
}
