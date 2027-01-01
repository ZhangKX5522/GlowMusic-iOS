import { LyricFormat } from '../models/TrackModels';

export enum LyricRole {
  LEAD = 'lead',
  BACKING = 'backing'
}

export enum LangTag {
  ZH = 'zh',
  EN = 'en',
  OTHER = 'other'
}

export class LyricSyllable {
  readonly id: string;
  text: string;
  readonly startTime: number;
  readonly endTime: number;
  readonly lang: LangTag;
  hasTrailingSpace: boolean;

  constructor(
    id: string,
    text: string,
    startTime: number,
    endTime: number,
    lang: LangTag,
    hasTrailingSpace: boolean
  ) {
    this.id = id;
    this.text = text;
    this.startTime = startTime;
    this.endTime = endTime;
    this.lang = lang;
    this.hasTrailingSpace = hasTrailingSpace;
  }

  get duration(): number {
    return Math.max(0.02, this.endTime - this.startTime);
  }
}

export class LyricLine {
  readonly id: string;
  index: number;
  readonly startTime: number;
  readonly endTime: number;
  readonly role: LyricRole;
  readonly alignmentRight: boolean;
  translation: string;
  readonly syllables: LyricSyllable[];

  constructor(
    id: string,
    index: number,
    startTime: number,
    endTime: number,
    role: LyricRole,
    alignmentRight: boolean,
    translation: string,
    syllables: LyricSyllable[]
  ) {
    this.id = id;
    this.index = index;
    this.startTime = startTime;
    this.endTime = endTime;
    this.role = role;
    this.alignmentRight = alignmentRight;
    this.translation = translation;
    this.syllables = syllables;
  }

  get plainText(): string {
    let out = '';
    for (let i = 0; i < this.syllables.length; i++) {
      out += this.syllables[i].text + (this.syllables[i].hasTrailingSpace ? ' ' : '');
    }
    return out.trim();
  }
}

export interface LyricSongQuery {
  title: string;
  artist: string;
  album: string;
  duration: number;
}

export interface LyricSearchCandidate {
  id: string;
  title: string;
  artist: string;
  album: string;
  duration: number;
  searchIndex: number;
  qqSongId?: string;
  albumAudioId?: string;
  syncedLyrics?: string;
  matchScore: number;
}

export interface LyricSearchPlan {
  query: string;
  title: string;
  includesArtist: boolean;
}

export interface RawLyricPayload {
  format: string; // 'yrc' | 'krc' | 'krc-base64' | 'lrc' | 'text'
  content: string;
  translation: string;
  translationFormat: string;
  lineContent: string;
  romanization: string;
  language: string;
}

export interface ParsedLyricWord {
  text: string;
  timeMs: number;
  durationMs: number;
}

export interface ParsedLyricLine {
  text: string;
  startTimeSec: number;
  endTimeSec: number;
  durationSec: number;
  syllabus: ParsedLyricWord[];
  translationText?: string;
  explicitWords: boolean;
}

export interface ParsedLyricsResult {
  type: string; // 'Word' | 'Line' | 'None'
  data: ParsedLyricLine[];
  wordTiming: boolean;
  lineTiming: boolean;
}

export interface AutoLyricsResponse {
  found: boolean;
  fromCache?: boolean;
  source?: string;
  sourceId?: string;
  sourcePref?: string;
  format?: LyricFormat;
  syllableSynced?: boolean;
  translationBackfilled?: boolean;
  translationStatus?: string; // 'available' | 'failed' | 'unavailable'
  translationAttemptedAt?: number;
  translationRetryAfter?: number;
  instrumental?: boolean;
  content?: string;
  translationLrc?: string;
  matchedTitle?: string;
  matchedArtist?: string;
  reason?: string;
}

export class LongNoteConstants {
  static readonly EMPHASIS_FLOOR: number = 0.25;
  static readonly EMPHASIS_RAMP_SEC: number = 1.00;
  static readonly ZH_EMPHASIS_FLOOR: number = 0.35;
  static readonly ZH_EMPHASIS_DURATION_RAMP_SEC: number = 2.00;
  static readonly MIN_EN_LONG_NOTE_SEC: number = 0.50;
  static readonly LYRIC_SWEEP_FEATHER_PT: number = 30.0;
  static readonly ORDINARY_LIFT_MASS: number = 1.0;
  static readonly ORDINARY_LIFT_STIFFNESS: number = 14.0;
  static readonly ORDINARY_LIFT_DAMPING: number = 7.0;
  static readonly SETTLED_LIFT_PX: number = 2.0;

  static characterLimit(lang: LangTag): number {
    if (lang === LangTag.ZH || lang === LangTag.EN) { return 7; }
    return 7;
  }
}

export class LyricUnicode {
  static isHanCode(v: number): boolean {
    return (
      (v >= 0x3400 && v <= 0x4dbf) ||
      (v >= 0x4e00 && v <= 0x9fff) ||
      (v >= 0xf900 && v <= 0xfaff) ||
      (v >= 0x20000 && v <= 0x2ebef) ||
      (v >= 0x30000 && v <= 0x323af)
    );
  }

  static containsHan(s: string): boolean {
    for (let i = 0; i < s.length; i++) {
      const cp = s.codePointAt(i) ?? 0;
      if (LyricUnicode.isHanCode(cp)) { return true; }
      if (cp > 0xffff) { i += 1; }
    }
    return false;
  }

  static isLatinOrDigitCode(v: number): boolean {
    return (
      (v >= 0x30 && v <= 0x39) ||
      (v >= 0x41 && v <= 0x5a) ||
      (v >= 0x61 && v <= 0x7a) ||
      (v >= 0xc0 && v <= 0x024f) ||
      (v >= 0x1e00 && v <= 0x1eff)
    );
  }

  static containsLatinOrDigit(s: string): boolean {
    for (let i = 0; i < s.length; i++) {
      if (LyricUnicode.isLatinOrDigitCode(s.charCodeAt(i))) { return true; }
    }
    return false;
  }

  static isSpaceDelimitedOtherCode(v: number): boolean {
    return (
      (v >= 0xac00 && v <= 0xd7af) ||
      (v >= 0x1100 && v <= 0x11ff) ||
      (v >= 0x3130 && v <= 0x318f) ||
      (v >= 0x0400 && v <= 0x052f) ||
      (v >= 0x0370 && v <= 0x03ff) ||
      (v >= 0x0590 && v <= 0x06ff)
    );
  }

  static containsSpaceDelimitedOther(s: string): boolean {
    for (let i = 0; i < s.length; i++) {
      if (LyricUnicode.isSpaceDelimitedOtherCode(s.charCodeAt(i))) { return true; }
    }
    return false;
  }

  static startsWithWhitespace(s: string): boolean {
    return s.length > 0 && /^\s/.test(s);
  }

  static endsWithWhitespace(s: string): boolean {
    return s.length > 0 && /\s$/.test(s);
  }

  static isPunctuationOnly(s: string): boolean {
    if (s.length === 0) { return false; }
    return /^[\s.,!?;:'"()\[\]{}\-—–…·~`@#$%^&*+=|\\/<>，。！？；：（）【】《》、“”‘’·—…]+$/.test(s);
  }

  static detectLang(text: string): LangTag {
    const trimmed = text.trim();
    if (trimmed.length === 0) { return LangTag.OTHER; }
    if (LyricUnicode.containsHan(trimmed)) { return LangTag.ZH; }
    if (LyricUnicode.containsLatinOrDigit(trimmed)) { return LangTag.EN; }
    return LangTag.OTHER;
  }
}
