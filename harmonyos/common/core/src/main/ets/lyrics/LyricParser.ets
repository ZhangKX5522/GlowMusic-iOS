import { ManualGlowMark } from '../models/EngineConfigModel';
import { ChineseScriptMode, LyricFormat } from '../models/TrackModels';
import {
  containsJapaneseKana,
  convertChineseScript,
  decodeKrcBase64,
  decodeXmlEntities
} from './LyricCrypto';
import {
  LangTag,
  LyricLine,
  LyricRole,
  LyricSyllable,
  LyricUnicode
} from './LyricModels';

// MARK: - Lightweight Pure-ArkTS XML DOM Builder (Tolerant of Malformed TTML)

interface XmlChild {
  isElement: boolean;
  element?: XmlElement;
  text: string;
}

class XmlElement {
  readonly localName: string;
  readonly attrs: Map<string, string>;
  readonly children: XmlChild[] = [];

  constructor(localName: string, attrs: Map<string, string>) {
    this.localName = localName;
    this.attrs = attrs;
  }

  attr(localName: string): string | undefined {
    const direct = this.attrs.get(localName);
    if (direct !== undefined) { return direct; }
    const suffix = `:${localName}`;
    let found: string | undefined = undefined;
    this.attrs.forEach((v: string, k: string) => {
      if (found === undefined && k.endsWith(suffix)) {
        found = v;
      }
    });
    return found;
  }

  get textContent(): string {
    let out = '';
    for (let i = 0; i < this.children.length; i++) {
      const c = this.children[i];
      out += c.isElement && c.element !== undefined ? c.element.textContent : c.text;
    }
    return out;
  }

  get directTextContent(): string {
    let out = '';
    for (let i = 0; i < this.children.length; i++) {
      if (!this.children[i].isElement) {
        out += this.children[i].text;
      }
    }
    return out;
  }

  collectElements(target: string, into: XmlElement[]): void {
    if (this.localName === target) {
      into.push(this);
    }
    for (let i = 0; i < this.children.length; i++) {
      const c = this.children[i];
      if (c.isElement && c.element !== undefined) {
        c.element.collectElements(target, into);
      }
    }
  }
}

function parseXmlAttributes(rawAttrStr: string): Map<string, string> {
  const attrs = new Map<string, string>();
  const re = /([A-Za-z_][\w:.-]*)\s*=\s*(?:"([^"]*)"|'([^']*)')/g;
  let m: RegExpExecArray | null = re.exec(rawAttrStr);
  while (m !== null) {
    const name = m[1];
    const val = decodeXmlEntities(m[2] !== undefined ? m[2] : (m[3] ?? ''));
    attrs.set(name, val);
    m = re.exec(rawAttrStr);
  }
  return attrs;
}

function parseXmlDom(xml: string): XmlElement {
  const root = new XmlElement('#root', new Map<string, string>());
  const stack: XmlElement[] = [root];
  const len = xml.length;
  let pos = 0;

  while (pos < len) {
    const lt = xml.indexOf('<', pos);
    if (lt < 0) {
      const tail = decodeXmlEntities(xml.substring(pos));
      if (tail.length > 0) {
        stack[stack.length - 1].children.push({ isElement: false, text: tail });
      }
      break;
    }
    if (lt > pos) {
      const txt = decodeXmlEntities(xml.substring(pos, lt));
      if (txt.length > 0) {
        const parent = stack[stack.length - 1];
        if (parent.children.length > 0 && !parent.children[parent.children.length - 1].isElement) {
          parent.children[parent.children.length - 1].text += txt;
        } else {
          parent.children.push({ isElement: false, text: txt });
        }
      }
    }

    // XML comments <!-- ... -->
    if (xml.startsWith('<!--', lt)) {
      const end = xml.indexOf('-->', lt + 4);
      pos = end >= 0 ? end + 3 : len;
      continue;
    }
    // CDATA <![CDATA[ ... ]]>
    if (xml.startsWith('<![CDATA[', lt)) {
      const end = xml.indexOf(']]>', lt + 9);
      const cdata = end >= 0 ? xml.substring(lt + 9, end) : xml.substring(lt + 9);
      if (cdata.length > 0) {
        stack[stack.length - 1].children.push({ isElement: false, text: cdata });
      }
      pos = end >= 0 ? end + 3 : len;
      continue;
    }
    // Processing instruction <? ... ?> or <!DOCTYPE ...>
    if (xml.startsWith('<?', lt) || xml.startsWith('<!', lt)) {
      const end = xml.indexOf('>', lt + 2);
      pos = end >= 0 ? end + 1 : len;
      continue;
    }

    const gt = xml.indexOf('>', lt + 1);
    if (gt < 0) {
      // Malformed unclosed tag — treat rest as text
      const rem = decodeXmlEntities(xml.substring(lt));
      if (rem.length > 0) {
        stack[stack.length - 1].children.push({ isElement: false, text: rem });
      }
      break;
    }

    const inner = xml.substring(lt + 1, gt).trim();
    pos = gt + 1;
    if (inner.length === 0) { continue; }

    // Closing tag </tag>
    if (inner.startsWith('/')) {
      const closeRaw = inner.substring(1).trim();
      const colonIdx = closeRaw.lastIndexOf(':');
      const closeLocal = (colonIdx >= 0 ? closeRaw.substring(colonIdx + 1) : closeRaw).toLowerCase();
      for (let s = stack.length - 1; s >= 1; s--) {
        if (stack[s].localName === closeLocal) {
          stack.length = s;
          break;
        }
      }
      continue;
    }

    const selfClosing = inner.endsWith('/');
    const tagBody = selfClosing ? inner.substring(0, inner.length - 1).trim() : inner;
    const spaceIdx = tagBody.search(/\s/);
    const rawName = spaceIdx >= 0 ? tagBody.substring(0, spaceIdx) : tagBody;
    const rawAttrs = spaceIdx >= 0 ? tagBody.substring(spaceIdx + 1) : '';
    const colonIdx = rawName.lastIndexOf(':');
    const localName = (colonIdx >= 0 ? rawName.substring(colonIdx + 1) : rawName).toLowerCase();

    const elem = new XmlElement(localName, parseXmlAttributes(rawAttrs));
    stack[stack.length - 1].children.push({ isElement: true, element: elem, text: '' });
    if (!selfClosing) {
      stack.push(elem);
    }
  }

  return root;
}

// MARK: - Unified Multi-Format Lyric Parser (TTML / YRC / QRC / KRC / LRC / Enhanced LRC)

interface SplitToken {
  text: string;
  hasTrailingSpace: boolean;
  lang: LangTag;
}

interface RawLrcEntry {
  time: number;
  content: string;
}

interface MergedLrcEntry {
  time: number;
  primary: string;
  translation: string;
}

interface SpanChildPair {
  childIndex: number;
  element: XmlElement;
}

const LEADING_CREDIT_RE =
  /^(作词|作詞|作曲|编曲|編曲|制作人|製作人|混音|母带|和声|吉他|贝斯|鼓|录音|出品|统筹|监制|词|曲)\s*[:：]/;

export class LyricParser {
  private static preserveLeadingSpace(syllables: LyricSyllable[], text: string): void {
    if (syllables.length === 0) { return; }
    const prev = syllables[syllables.length - 1];
    if (
      (prev.lang === LangTag.EN || LyricUnicode.containsSpaceDelimitedOther(prev.text)) &&
      LyricUnicode.startsWithWhitespace(text)
    ) {
      prev.hasTrailingSpace = true;
    }
  }

  static parseClockTimeOptional(raw?: string): number | undefined {
    if (raw === undefined) { return undefined; }
    const s = raw.trim();
    if (s.length === 0) { return undefined; }
    const lower = s.toLowerCase();
    if (lower.endsWith('ms')) {
      const v = parseFloat(lower.substring(0, lower.length - 2));
      return Number.isFinite(v) ? v * 0.001 : undefined;
    }
    if (lower.endsWith('s')) {
      const v = parseFloat(lower.substring(0, lower.length - 1));
      return Number.isFinite(v) ? v : undefined;
    }
    const rawParts = s.split(':');
    const nums: number[] = [];
    for (let i = 0; i < rawParts.length; i++) {
      const n = parseFloat(rawParts[i]);
      if (!Number.isFinite(n)) { return undefined; }
      nums.push(n);
    }
    if (nums.length === 3) { return nums[0] * 3600 + nums[1] * 60 + nums[2]; }
    if (nums.length === 2) { return nums[0] * 60 + nums[1]; }
    if (nums.length === 1) { return nums[0]; }
    return undefined;
  }

  static parseClockTime(raw?: string): number {
    return LyricParser.parseClockTimeOptional(raw) ?? 0;
  }

  static splitLineEvenly(
    text: string,
    lineStart: number,
    lineEnd: number,
    lineId: string
  ): LyricSyllable[] {
    const dur = Math.max(0.25, lineEnd - lineStart);
    const re = /([\u3400-\u9FFF\uF900-\uFAFF])|([A-Za-z0-9'’-]+)|([^\s\u3400-\u9FFF\uF900-\uFAFFA-Za-z0-9'’-]+)|(\s+)/g;
    const tokens: SplitToken[] = [];
    let m: RegExpExecArray | null = re.exec(text);
    while (m !== null) {
      if (m[4] !== undefined) {
        if (tokens.length > 0) {
          tokens[tokens.length - 1].hasTrailingSpace = true;
        }
      } else {
        const tok = m[0];
        tokens.push({
          text: tok,
          hasTrailingSpace: false,
          lang: LyricUnicode.detectLang(tok)
        });
      }
      m = re.exec(text);
    }
    if (tokens.length === 0) { return []; }

    let totalWeight = 0;
    for (let i = 0; i < tokens.length; i++) {
      const t = tokens[i];
      totalWeight += t.lang === LangTag.ZH ? 1.0 : Math.max(0.9, t.text.length * 0.35);
    }
    let cursor = lineStart;
    const out: LyricSyllable[] = [];
    for (let i = 0; i < tokens.length; i++) {
      const t = tokens[i];
      const w = t.lang === LangTag.ZH ? 1.0 : Math.max(0.9, t.text.length * 0.35);
      const slice = (dur * w) / Math.max(0.0001, totalWeight);
      const st = cursor;
      const ed = i === tokens.length - 1 ? lineEnd : cursor + slice;
      cursor = ed;
      out.push(new LyricSyllable(`${lineId}-s${i}`, t.text, st, ed, t.lang, t.hasTrailingSpace));
    }
    return out;
  }

  private static hasFollowingWhitespace(children: XmlChild[], afterIndex: number): boolean {
    const nextIdx = afterIndex + 1;
    if (nextIdx >= children.length) { return false; }
    return !children[nextIdx].isElement && LyricUnicode.startsWithWhitespace(children[nextIdx].text);
  }

  // MARK: - TTML Parser (1:1 iOS MetalLyricParser.parseTTML)

  static parseTtml(xmlText: string): LyricLine[] {
    const root = parseXmlDom(xmlText);
    const transBlocks: XmlElement[] = [];
    root.collectElements('translation', transBlocks);
    const itunesTrans = new Map<string, string>();
    if (transBlocks.length > 0) {
      let preferred = transBlocks[0];
      for (let i = 0; i < transBlocks.length; i++) {
        const lang = (transBlocks[i].attr('lang') ?? '').toLowerCase();
        if (lang.startsWith('zh')) {
          preferred = transBlocks[i];
          break;
        }
      }
      const textNodes: XmlElement[] = [];
      preferred.collectElements('text', textNodes);
      for (let i = 0; i < textNodes.length; i++) {
        const fk = textNodes[i].attr('for');
        if (fk !== undefined && fk.length > 0) {
          const txt = textNodes[i].textContent.trim();
          if (txt.length > 0) { itunesTrans.set(fk, txt); }
        }
      }
    }

    const pNodes: XmlElement[] = [];
    root.collectElements('p', pNodes);
    const lines: LyricLine[] = [];

    for (let idx = 0; idx < pNodes.length; idx++) {
      const p = pNodes[idx];
      const beginOpt = LyricParser.parseClockTimeOptional(p.attr('begin'));
      const endOpt = LyricParser.parseClockTimeOptional(p.attr('end'));
      const begin = beginOpt ?? 0;
      const end = endOpt ?? 0;
      const itunesKey = p.attr('key') ?? '';
      const agent = (p.attr('agent') ?? '').toLowerCase();
      const roleAttr = (p.attr('role') ?? '').toLowerCase();
      const role = (roleAttr.includes('x-bg') || agent.includes('bg')) ? LyricRole.BACKING : LyricRole.LEAD;
      let translation = itunesKey.length > 0 ? (itunesTrans.get(itunesKey) ?? '') : '';

      const spanChildren: SpanChildPair[] = [];
      for (let cIdx = 0; cIdx < p.children.length; cIdx++) {
        const c = p.children[cIdx];
        if (c.isElement && c.element !== undefined && c.element.localName === 'span') {
          spanChildren.push({ childIndex: cIdx, element: c.element });
        }
      }

      const syllables: LyricSyllable[] = [];
      let bgSeq = 0;

      for (let sIdx = 0; sIdx < spanChildren.length; sIdx++) {
        const cIdx = spanChildren[sIdx].childIndex;
        const span = spanChildren[sIdx].element;
        const sRole = (span.attr('role') ?? '').toLowerCase();
        if (sRole === 'x-translation') {
          const t = span.textContent.trim();
          if (t.length > 0) { translation = t; }
          continue;
        }
        if (sRole === 'x-roman') { continue; }

        if (sRole === 'x-bg') {
          const curBgSeq = bgSeq++;
          const bgBegin = LyricParser.parseClockTimeOptional(span.attr('begin')) ?? begin;
          const bgEnd = LyricParser.parseClockTimeOptional(span.attr('end')) ?? end;
          const bgSpans: SpanChildPair[] = [];
          for (let bc = 0; bc < span.children.length; bc++) {
            const bChild = span.children[bc];
            if (bChild.isElement && bChild.element !== undefined && bChild.element.localName === 'span') {
              bgSpans.push({ childIndex: bc, element: bChild.element });
            }
          }
          const bgSyllables: LyricSyllable[] = [];
          let bgTrans = '';

          for (let bIdx = 0; bIdx < bgSpans.length; bIdx++) {
            const bcIdx = bgSpans[bIdx].childIndex;
            const bs = bgSpans[bIdx].element;
            const bsRole = (bs.attr('role') ?? '').toLowerCase();
            if (bsRole === 'x-translation') {
              const bt = bs.textContent.trim();
              if (bt.length > 0) { bgTrans = bt; }
              continue;
            }
            if (bsRole === 'x-roman') { continue; }
            const rawText = bs.textContent;
            LyricParser.preserveLeadingSpace(bgSyllables, rawText);
            const trimmed = rawText.trim();
            if (trimmed.length === 0) { continue; }
            const trailingSpace = LyricUnicode.endsWithWhitespace(rawText) ||
              LyricParser.hasFollowingWhitespace(span.children, bcIdx);
            const sb = LyricParser.parseClockTimeOptional(bs.attr('begin')) ?? bgBegin;
            const se = LyricParser.parseClockTimeOptional(bs.attr('end')) ?? bgEnd;
            bgSyllables.push(new LyricSyllable(
              `ttml-bg-${idx}-${curBgSeq}-${bIdx}`,
              trimmed,
              sb,
              Math.max(sb + 0.05, se),
              LyricUnicode.detectLang(trimmed),
              trailingSpace
            ));
          }

          if (bgSyllables.length === 0) {
            const raw = (bgSpans.length === 0 ? span.textContent : span.directTextContent).trim();
            if (raw.length > 0) {
              const split = LyricParser.splitLineEvenly(
                raw,
                bgBegin,
                Math.max(bgBegin + 0.4, bgEnd),
                `ttml-bg-${idx}-${curBgSeq}`
              );
              for (let k = 0; k < split.length; k++) { bgSyllables.push(split[k]); }
            }
          }

          if (bgSyllables.length > 0) {
            lines.push(new LyricLine(
              `ttml-line-bg-${idx}-${curBgSeq}`,
              lines.length,
              bgSyllables[0].startTime,
              bgSyllables[bgSyllables.length - 1].endTime,
              LyricRole.BACKING,
              agent === 'v2',
              bgTrans,
              bgSyllables
            ));
          }
          continue;
        }

        const rawText = span.textContent;
        LyricParser.preserveLeadingSpace(syllables, rawText);
        const trimmed = rawText.trim();
        if (trimmed.length === 0) { continue; }
        const trailingSpace = LyricUnicode.endsWithWhitespace(rawText) ||
          LyricParser.hasFollowingWhitespace(p.children, cIdx);
        const sb = LyricParser.parseClockTimeOptional(span.attr('begin')) ?? begin;
        const se = LyricParser.parseClockTimeOptional(span.attr('end')) ?? end;
        syllables.push(new LyricSyllable(
          `ttml-${idx}-${sIdx}`,
          trimmed,
          sb,
          Math.max(sb + 0.05, se),
          LyricUnicode.detectLang(trimmed),
          trailingSpace
        ));
      }

      // F03: 直接文本节点恢复原词正文
      if (syllables.length === 0) {
        const raw = (spanChildren.length === 0 ? p.textContent : p.directTextContent).trim();
        if (raw.length > 0) {
          const split = LyricParser.splitLineEvenly(
            raw,
            begin,
            Math.max(begin + 0.5, end),
            `ttml-${idx}`
          );
          for (let k = 0; k < split.length; k++) { syllables.push(split[k]); }
        }
      }

      if (syllables.length > 0) {
        lines.push(new LyricLine(
          `ttml-line-${idx}`,
          lines.length,
          beginOpt ?? syllables[0].startTime,
          endOpt ?? syllables[syllables.length - 1].endTime,
          role,
          agent === 'v2',
          translation,
          syllables
        ));
      }
    }

    lines.sort((a: LyricLine, b: LyricLine) => a.startTime - b.startTime);
    for (let i = 0; i < lines.length; i++) { lines[i].index = i; }
    return lines;
  }

  // MARK: - YRC Parser (NetEase & Converted QQ QRC)

  static parseYrc(text: string): LyricLine[] {
    const lines: LyricLine[] = [];
    const rawLines = text.replace(/\r\n/g, '\n').replace(/\r/g, '\n').split('\n');
    const lineRe = /^\[(\d+),(\d+)\](.*)$/;

    for (let i = 0; i < rawLines.length; i++) {
      const trimmed = rawLines[i].trim();
      if (trimmed.length === 0 || trimmed.startsWith('{')) { continue; }
      const lm = lineRe.exec(trimmed);
      if (lm === null) { continue; }

      const lineStart = (parseFloat(lm[1]) || 0) * 0.001;
      const lineDur = (parseFloat(lm[2]) || 0) * 0.001;
      const body = lm[3];

      const tagRe = /\((\d+),(\d+)(?:,\d+)?\)/g;
      const matches: RegExpExecArray[] = [];
      let tm: RegExpExecArray | null = tagRe.exec(body);
      while (tm !== null) {
        matches.push(tm);
        tm = tagRe.exec(body);
      }

      const syllables: LyricSyllable[] = [];
      let sIdx = 0;
      for (let tIdx = 0; tIdx < matches.length; tIdx++) {
        const m = matches[tIdx];
        const st = (parseFloat(m[1]) || 0) * 0.001;
        const dur = (parseFloat(m[2]) || 0) * 0.001;
        const chunkStart = m.index + m[0].length;
        const chunkEnd = tIdx + 1 < matches.length ? matches[tIdx + 1].index : body.length;
        if (chunkEnd <= chunkStart) { continue; }
        const chunk = body.substring(chunkStart, chunkEnd);
        if (chunk.length === 0) { continue; }

        LyricParser.preserveLeadingSpace(syllables, chunk);
        const hasTrailingSpace = LyricUnicode.endsWithWhitespace(chunk);
        const clean = chunk.trim();
        if (clean.length === 0) {
          if (syllables.length > 0) { syllables[syllables.length - 1].hasTrailingSpace = true; }
          continue;
        }
        syllables.push(new LyricSyllable(
          `yrc-${lines.length}-${sIdx++}`,
          clean,
          st,
          st + Math.max(0.05, dur),
          LyricUnicode.detectLang(clean),
          hasTrailingSpace
        ));
      }

      if (syllables.length > 0) {
        let plainLine = '';
        for (let k = 0; k < syllables.length; k++) { plainLine += syllables[k].text; }
        if (lineStart < 12 && LEADING_CREDIT_RE.test(plainLine.trim())) {
          continue;
        }
        lines.push(new LyricLine(
          `yrc-line-${lines.length}`,
          lines.length,
          lineStart,
          Math.max(lineStart + lineDur, syllables[syllables.length - 1].endTime),
          LyricRole.LEAD,
          false,
          '',
          syllables
        ));
      }
    }

    lines.sort((a: LyricLine, b: LyricLine) => a.startTime - b.startTime);
    for (let i = 0; i < lines.length; i++) { lines[i].index = i; }
    return lines;
  }

  // MARK: - KRC Parser (Kugou Word-by-Word + Embedded Base64 Language Axis)

  static parseKrc(text: string): LyricLine[] {
    let raw = text;
    if (!raw.includes('[') && /^[A-Za-z0-9+/=\s]{20,}$/.test(raw.trim())) {
      const dec = decodeKrcBase64(raw);
      if (dec !== undefined) { raw = dec; }
    }
    const rawLines = raw.replace(/\r\n/g, '\n').replace(/\r/g, '\n').split('\n');
    const lineRe = /^\[(\d+),(\d+)\](.*)$/;
    const langRe = /^\[language:([A-Za-z0-9+/=\s]+)\]$/i;
    let langB64 = '';
    const lines: LyricLine[] = [];

    for (let i = 0; i < rawLines.length; i++) {
      const trimmed = rawLines[i].trim();
      if (trimmed.length === 0) { continue; }
      const langM = langRe.exec(trimmed);
      if (langM !== null) {
        langB64 = langM[1];
        continue;
      }
      const lm = lineRe.exec(trimmed);
      if (lm === null) { continue; }

      const lineStart = (parseFloat(lm[1]) || 0) * 0.001;
      const lineDur = (parseFloat(lm[2]) || 0) * 0.001;
      const body = lm[3];
      const tagRe = /<(\d+),(\d+),\d+>/g;
      const matches: RegExpExecArray[] = [];
      let tm: RegExpExecArray | null = tagRe.exec(body);
      while (tm !== null) {
        matches.push(tm);
        tm = tagRe.exec(body);
      }

      const syllables: LyricSyllable[] = [];
      let sIdx = 0;
      for (let tIdx = 0; tIdx < matches.length; tIdx++) {
        const m = matches[tIdx];
        const relStart = (parseFloat(m[1]) || 0) * 0.001;
        const dur = (parseFloat(m[2]) || 0) * 0.001;
        const chunkStart = m.index + m[0].length;
        const chunkEnd = tIdx + 1 < matches.length ? matches[tIdx + 1].index : body.length;
        if (chunkEnd <= chunkStart) { continue; }
        const chunk = body.substring(chunkStart, chunkEnd);
        if (chunk.length === 0) { continue; }
        LyricParser.preserveLeadingSpace(syllables, chunk);
        const hasTrailingSpace = LyricUnicode.endsWithWhitespace(chunk);
        const clean = chunk.trim();
        if (clean.length === 0) {
          if (syllables.length > 0) { syllables[syllables.length - 1].hasTrailingSpace = true; }
          continue;
        }
        const st = lineStart + relStart;
        syllables.push(new LyricSyllable(
          `krc-${lines.length}-${sIdx++}`,
          clean,
          st,
          st + Math.max(0.05, dur),
          LyricUnicode.detectLang(clean),
          hasTrailingSpace
        ));
      }

      if (syllables.length > 0) {
        lines.push(new LyricLine(
          `krc-line-${lines.length}`,
          lines.length,
          lineStart,
          Math.max(lineStart + lineDur, syllables[syllables.length - 1].endTime),
          LyricRole.LEAD,
          false,
          '',
          syllables
        ));
      }
    }

    // 附加 KRC 内嵌翻译轴
    if (langB64.length > 0 && lines.length > 0) {
      const krcTrans = LyricParser.extractKrcEmbeddedTranslations(langB64);
      if (krcTrans.length === lines.length) {
        for (let i = 0; i < lines.length; i++) {
          if (krcTrans[i].length > 0) {
            lines[i].translation = krcTrans[i];
          }
        }
      }
    }

    lines.sort((a: LyricLine, b: LyricLine) => a.startTime - b.startTime);
    for (let i = 0; i < lines.length; i++) { lines[i].index = i; }
    return lines;
  }

  static extractKrcEmbeddedTranslations(langB64: string): string[] {
    try {
      const cleaned = langB64.replace(/\s+/g, '');
      const decoded = decodeKrcLanguageJson(cleaned);
      return decoded;
    } catch {
      return [];
    }
  }

  // MARK: - LRC & Enhanced LRC Parser

  private static parseFractionMs(fracStr: string): number {
    let padded = fracStr;
    while (padded.length < 3) { padded += '0'; }
    return (parseFloat(padded.substring(0, 3)) || 0) * 0.001;
  }

  static parseLrc(text: string): LyricLine[] {
    const rawLines = text.replace(/\r\n/g, '\n').replace(/\r/g, '\n').split('\n');
    const entries: RawLrcEntry[] = [];
    let offsetSec = 0;
    const offsetRe = /^\s*\[offset:\s*([+-]?\d+(?:\.\d+)?)\s*\]\s*$/i;

    for (let i = 0; i < rawLines.length; i++) {
      const raw = rawLines[i];
      const om = offsetRe.exec(raw);
      if (om !== null) {
        const ms = parseFloat(om[1]);
        if (Number.isFinite(ms) && Math.abs(ms) <= 24 * 3600 * 1000) {
          offsetSec = ms * 0.001;
        }
        continue;
      }

      const tagRe = /\[(\d{1,2}):(\d{2})(?:\.(\d{1,3}))?\]/g;
      const times: number[] = [];
      let lastEnd = 0;
      let m: RegExpExecArray | null = tagRe.exec(raw);
      while (m !== null) {
        const minVal = parseFloat(m[1]) || 0;
        const secVal = parseFloat(m[2]) || 0;
        const frac = m[3] !== undefined ? LyricParser.parseFractionMs(m[3]) : 0;
        times.push(minVal * 60 + secVal + frac);
        lastEnd = m.index + m[0].length;
        m = tagRe.exec(raw);
      }
      if (times.length === 0) { continue; }
      const content = raw.substring(lastEnd).trim();
      if (content.length === 0) { continue; }
      for (let t = 0; t < times.length; t++) {
        entries.push({ time: Math.max(0, times[t] + offsetSec), content });
      }
    }

    entries.sort((a: RawLrcEntry, b: RawLrcEntry) => a.time - b.time);

    const merged: MergedLrcEntry[] = [];
    for (let i = 0; i < entries.length; i++) {
      const e = entries[i];
      if (
        merged.length > 0 &&
        Math.abs(merged[merged.length - 1].time - e.time) < 0.02 &&
        merged[merged.length - 1].translation.length === 0
      ) {
        merged[merged.length - 1].translation = e.content;
      } else {
        merged.push({ time: e.time, primary: e.content, translation: '' });
      }
    }

    const lines: LyricLine[] = [];
    for (let i = 0; i < merged.length; i++) {
      const item = merged[i];
      const nextTime = i < merged.length - 1 ? merged[i + 1].time : item.time + 4.0;
      const lineEnd = Math.max(item.time + 0.5, Math.min(nextTime, item.time + 9.0));

      const enhRe = /<(\d{1,2}):(\d{2})(?:\.(\d{1,3}))?>([^<]*)/g;
      const enhMatches: RegExpExecArray[] = [];
      let em: RegExpExecArray | null = enhRe.exec(item.primary);
      while (em !== null) {
        enhMatches.push(em);
        em = enhRe.exec(item.primary);
      }

      let syllables: LyricSyllable[] = [];
      if (enhMatches.length > 0) {
        const firstM = enhMatches[0];
        const firstSt = Math.max(
          0,
          (parseFloat(firstM[1]) || 0) * 60 +
            (parseFloat(firstM[2]) || 0) +
            (firstM[3] !== undefined ? LyricParser.parseFractionMs(firstM[3]) : 0) +
            offsetSec
        );
        if (firstM.index > 0) {
          const prefixRaw = item.primary.substring(0, firstM.index);
          const prefixTrim = prefixRaw.trim();
          if (prefixTrim.length > 0) {
            const pre = LyricParser.splitLineEvenly(
              prefixTrim,
              item.time,
              Math.max(item.time + 0.06, firstSt),
              `elrc-${i}-pre`
            );
            if (pre.length > 0) {
              const lastPre = pre[pre.length - 1];
              if (
                LyricUnicode.endsWithWhitespace(prefixRaw) ||
                ((lastPre.lang === LangTag.EN || LyricUnicode.containsSpaceDelimitedOther(lastPre.text)) &&
                  LyricUnicode.startsWithWhitespace(firstM[4] ?? ''))
              ) {
                lastPre.hasTrailingSpace = true;
              }
            }
            for (let k = 0; k < pre.length; k++) { syllables.push(pre[k]); }
          }
        }

        for (let idx = 0; idx < enhMatches.length; idx++) {
          const cur = enhMatches[idx];
          const st = Math.max(
            0,
            (parseFloat(cur[1]) || 0) * 60 +
              (parseFloat(cur[2]) || 0) +
              (cur[3] !== undefined ? LyricParser.parseFractionMs(cur[3]) : 0) +
              offsetSec
          );
          let et = lineEnd;
          let nextRaw = '';
          if (idx + 1 < enhMatches.length) {
            const nxt = enhMatches[idx + 1];
            et = Math.max(
              0,
              (parseFloat(nxt[1]) || 0) * 60 +
                (parseFloat(nxt[2]) || 0) +
                (nxt[3] !== undefined ? LyricParser.parseFractionMs(nxt[3]) : 0) +
                offsetSec
            );
            nextRaw = nxt[4] ?? '';
          }
          const rawTxt = cur[4] ?? '';
          const clean = rawTxt.trim();
          if (clean.length === 0) { continue; }
          const lang = LyricUnicode.detectLang(clean);
          const trail = LyricUnicode.endsWithWhitespace(rawTxt) ||
            ((lang === LangTag.EN || LyricUnicode.containsSpaceDelimitedOther(clean)) &&
              LyricUnicode.startsWithWhitespace(nextRaw));
          syllables.push(new LyricSyllable(
            `elrc-${i}-${idx}`,
            clean,
            st,
            Math.max(st + 0.06, et),
            lang,
            trail
          ));
        }
      } else {
        syllables = LyricParser.splitLineEvenly(item.primary, item.time, lineEnd, `lrc-${i}`);
      }

      if (syllables.length > 0) {
        lines.push(new LyricLine(
          `lrc-line-${i}`,
          lines.length,
          item.time,
          Math.max(lineEnd, syllables[syllables.length - 1].endTime),
          LyricRole.LEAD,
          false,
          item.translation,
          syllables
        ));
      }
    }

    return lines;
  }

  static parseAuto(content: string, format: LyricFormat): LyricLine[] {
    const trimmed = content.trim();
    if (trimmed.length === 0) { return []; }

    if (format === LyricFormat.TTML || trimmed.startsWith('<?xml') || trimmed.includes('<tt')) {
      const parsed = LyricParser.parseTtml(trimmed);
      if (parsed.length > 0) { return parsed; }
    }
    if (/^\[\d+,\d+\].*?<\d+,\d+,\d+>/m.test(trimmed)) {
      const parsed = LyricParser.parseKrc(trimmed);
      if (parsed.length > 0) { return parsed; }
    }
    if (format === LyricFormat.YRC || /^\[\d+,\d+\]\(\d+,\d+(?:,\d+)?\)/m.test(trimmed)) {
      const parsed = LyricParser.parseYrc(trimmed);
      if (parsed.length > 0) { return parsed; }
    }
    return LyricParser.parseLrc(trimmed);
  }

  static attachTranslationLrc(lines: LyricLine[], translationLrc?: string): LyricLine[] {
    if (translationLrc === undefined || translationLrc.trim().length === 0 || lines.length === 0) {
      return lines;
    }
    const transLines = LyricParser.parseLrc(translationLrc);
    if (transLines.length === 0) { return lines; }

    const used = new Set<number>();
    for (let i = 0; i < lines.length; i++) {
      const line = lines[i];
      if (line.translation.length > 0) { continue; }
      let bestIdx = -1;
      let bestDiff = 0.42;
      for (let t = 0; t < transLines.length; t++) {
        if (used.has(t)) { continue; }
        const diff = Math.abs(transLines[t].startTime - line.startTime);
        if (diff < bestDiff) {
          bestDiff = diff;
          bestIdx = t;
        }
      }
      if (bestIdx >= 0) {
        used.add(bestIdx);
        const txt = transLines[bestIdx].plainText;
        if (txt.length > 0) { line.translation = txt; }
      }
    }
    return lines;
  }

  /**
   * 整行上下文繁简转换并按字位 1:1 回填逐字音节（保护日文假名原文）。
   */
  static applyChineseScript(lines: LyricLine[], mode: ChineseScriptMode): void {
    if (mode === ChineseScriptMode.ORIGINAL || lines.length === 0) { return; }

    let songHasKana = false;
    for (let i = 0; i < lines.length && !songHasKana; i++) {
      for (let j = 0; j < lines[i].syllables.length; j++) {
        if (containsJapaneseKana(lines[i].syllables[j].text)) {
          songHasKana = true;
          break;
        }
      }
    }

    for (let i = 0; i < lines.length; i++) {
      const line = lines[i];
      if (!songHasKana && line.syllables.length > 0) {
        let joined = '';
        for (let j = 0; j < line.syllables.length; j++) { joined += line.syllables[j].text; }
        const converted = convertChineseScript(joined, mode, false);
        if (converted.length === joined.length) {
          let cursor = 0;
          for (let j = 0; j < line.syllables.length; j++) {
            const len = line.syllables[j].text.length;
            line.syllables[j].text = converted.substring(cursor, cursor + len);
            cursor += len;
          }
        } else {
          for (let j = 0; j < line.syllables.length; j++) {
            line.syllables[j].text = convertChineseScript(line.syllables[j].text, mode, false);
          }
        }
      }
      if (line.translation.length > 0) {
        line.translation = convertChineseScript(line.translation, mode, true);
      }
    }
  }

  /**
   * 导出标准 LRC 字符串供 HarmonyOS `AVSession` 系统桌面歌词联动展示。
   */
  static toDesktopLrc(lines: LyricLine[], includeTranslation: boolean = false): string {
    const rows: string[] = [];
    for (let i = 0; i < lines.length; i++) {
      const l = lines[i];
      if (l.role === LyricRole.BACKING) { continue; }
      const text = l.plainText;
      if (text.length === 0) { continue; }
      const safeMs = Math.max(0, Math.round(l.startTime * 1000));
      const m = Math.floor(safeMs / 60000);
      const s = Math.floor((safeMs % 60000) / 1000);
      const cs = Math.floor((safeMs % 1000) / 10);
      const tag = `[${m < 10 ? '0' : ''}${m}:${s < 10 ? '0' : ''}${s}.${cs < 10 ? '0' : ''}${cs}]`;
      if (includeTranslation && l.translation.length > 0) {
        rows.push(`${tag}${text} / ${l.translation}`);
      } else {
        rows.push(`${tag}${text}`);
      }
    }
    return rows.join('\n');
  }
}

interface KrcLangAxis {
  type?: number;
  lyricContent?: string[][];
}

interface KrcLangFile {
  content?: KrcLangAxis[];
}

function decodeKrcLanguageJson(cleanedB64: string): string[] {
  try {
    const bytes = decodeBase64ForKrc(cleanedB64);
    if (bytes === undefined) { return []; }
    const parsed = JSON.parse(bytes) as KrcLangFile;
    const axes = parsed.content ?? [];
    for (let i = 0; i < axes.length; i++) {
      const axis = axes[i];
      if (axis.type === 1 && axis.lyricContent !== undefined) {
        const rows: string[] = [];
        for (let r = 0; r < axis.lyricContent.length; r++) {
          const cells = axis.lyricContent[r];
          rows.push(cells.length > 0 ? cells.join('').trim() : '');
        }
        return rows;
      }
    }
  } catch {
    // ignore malformed embedded language block
  }
  return [];
}

function decodeBase64ForKrc(b64: string): string | undefined {
  try {
    // Lazily use util via LyricCrypto helper without cyclic imports
    const chars = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
    const clean = b64.replace(/=+$/, '');
    const bytes: number[] = [];
    let buf = 0;
    let bits = 0;
    for (let i = 0; i < clean.length; i++) {
      const idx = chars.indexOf(clean.charAt(i));
      if (idx < 0) { continue; }
      buf = (buf << 6) | idx;
      bits += 6;
      if (bits >= 8) {
        bits -= 8;
        bytes.push((buf >>> bits) & 0xff);
      }
    }
    // Decode UTF-8 bytes
    let out = '';
    let p = 0;
    while (p < bytes.length) {
      const b0 = bytes[p++];
      if (b0 < 0x80) {
        out += String.fromCharCode(b0);
      } else if ((b0 & 0xe0) === 0xc0 && p < bytes.length) {
        const b1 = bytes[p++];
        out += String.fromCharCode(((b0 & 0x1f) << 6) | (b1 & 0x3f));
      } else if ((b0 & 0xf0) === 0xe0 && p + 1 < bytes.length) {
        const b1 = bytes[p++];
        const b2 = bytes[p++];
        out += String.fromCharCode(((b0 & 0x0f) << 12) | ((b1 & 0x3f) << 6) | (b2 & 0x3f));
      } else if ((b0 & 0xf8) === 0xf0 && p + 2 < bytes.length) {
        const b1 = bytes[p++];
        const b2 = bytes[p++];
        const b3 = bytes[p++];
        const cp = ((b0 & 0x07) << 18) | ((b1 & 0x3f) << 12) | ((b2 & 0x3f) << 6) | (b3 & 0x3f);
        out += String.fromCodePoint(cp);
      }
    }
    return out;
  } catch {
    return undefined;
  }
}

// MARK: - Manual Long-Note Glow Resolver (1:1 iOS MetalManualGlowResolver)

export interface ManualGlowOccurrence {
  line: LyricLine;
  text: string;
  index: number;
}

export interface ManualGlowLineChoice {
  key: string;
  text: string;
  occurrences: ManualGlowOccurrence[];
}

export class ManualGlowMarkState {
  readonly isAll: boolean;
  readonly indices: Set<number>;

  constructor(isAll: boolean, indices: Set<number> = new Set<number>()) {
    this.isAll = isAll;
    this.indices = indices;
  }

  contains(idx: number): boolean {
    return this.isAll || this.indices.has(idx);
  }
}

export class ManualGlowResolver {
  private static readonly TEXT_KEY_PREFIX: string = 'text:';

  static normalize(text: string, sourceOffsets?: number[]): string {
    let out = '';
    let i = 0;
    const len = text.length;
    while (i < len) {
      if (/\s/.test(text.charAt(i))) {
        const start = i;
        while (i < len && /\s/.test(text.charAt(i))) { i += 1; }
        const prevHan = start > 0 && LyricUnicode.containsHan(text.charAt(start - 1));
        const nextHan = i < len && LyricUnicode.containsHan(text.charAt(i));
        if (start === 0 || i === len || (prevHan && nextHan)) {
          continue;
        }
        out += ' ';
        if (sourceOffsets !== undefined) { sourceOffsets.push(start); }
      } else {
        out += text.charAt(i);
        if (sourceOffsets !== undefined) { sourceOffsets.push(i); }
        i += 1;
      }
    }
    return out;
  }

  static orderedLineChoices(lines: LyricLine[]): ManualGlowLineChoice[] {
    const order: string[] = [];
    const map = new Map<string, ManualGlowLineChoice>();
    for (let idx = 0; idx < lines.length; idx++) {
      const line = lines[idx];
      if (line.id.startsWith('placeholder-')) { continue; }
      let rawText = '';
      for (let s = 0; s < line.syllables.length; s++) {
        rawText += line.syllables[s].text + (line.syllables[s].hasTrailingSpace ? ' ' : '');
      }
      const norm = ManualGlowResolver.normalize(rawText);
      if (norm.length === 0) { continue; }
      const key = `${ManualGlowResolver.TEXT_KEY_PREFIX}${norm}`;
      const existing = map.get(key);
      if (existing !== undefined) {
        existing.occurrences.push({ line, text: rawText, index: idx });
      } else {
        order.push(key);
        map.set(key, {
          key,
          text: rawText.trim(),
          occurrences: [{ line, text: rawText, index: idx }]
        });
      }
    }
    const result: ManualGlowLineChoice[] = [];
    for (let i = 0; i < order.length; i++) {
      const item = map.get(order[i]);
      if (item !== undefined) { result.push(item); }
    }
    return result;
  }

  private static simplifiedKey(raw: string): string {
    const stripped = raw.startsWith(ManualGlowResolver.TEXT_KEY_PREFIX)
      ? raw.substring(ManualGlowResolver.TEXT_KEY_PREFIX.length)
      : raw;
    const sim = convertChineseScript(stripped, ChineseScriptMode.SIMPLIFIED, true);
    return `${ManualGlowResolver.TEXT_KEY_PREFIX}${ManualGlowResolver.normalize(sim).toLowerCase()}`;
  }

  /**
   * 返回 `syllable.id -> ManualGlowMarkState`，供 120Hz 舞台直接查询每个音节的手动高光状态。
   */
  static resolveSyllables(lines: LyricLine[], marks: ManualGlowMark[]): Map<string, ManualGlowMarkState> {
    const result = new Map<string, ManualGlowMarkState>();
    if (marks.length === 0 || lines.length === 0) { return result; }

    const ordered = ManualGlowResolver.orderedLineChoices(lines);
    const exactMap = new Map<string, ManualGlowLineChoice>();
    const simMap = new Map<string, ManualGlowLineChoice[]>();
    for (let i = 0; i < ordered.length; i++) {
      const c = ordered[i];
      exactMap.set(c.key, c);
      const sk = ManualGlowResolver.simplifiedKey(c.key);
      const bucket = simMap.get(sk) ?? [];
      bucket.push(c);
      simMap.set(sk, bucket);
    }

    for (let m = 0; m < marks.length; m++) {
      const mark = marks[m];
      const lineKey = mark.lineKey.startsWith(ManualGlowResolver.TEXT_KEY_PREFIX)
        ? mark.lineKey
        : `${ManualGlowResolver.TEXT_KEY_PREFIX}${ManualGlowResolver.normalize(mark.lineKey)}`;
      const exact = exactMap.get(lineKey);
      const matchedChoices: ManualGlowLineChoice[] =
        exact !== undefined ? [exact] : (simMap.get(ManualGlowResolver.simplifiedKey(lineKey)) ?? []);
      const normPhrase = ManualGlowResolver.normalize(mark.phrase);
      for (let c = 0; c < matchedChoices.length; c++) {
        const occs = matchedChoices[c].occurrences;
        for (let o = 0; o < occs.length; o++) {
          ManualGlowResolver.markOccurrence(result, occs[o], normPhrase);
        }
      }
    }
    return result;
  }

  private static markOccurrence(
    result: Map<string, ManualGlowMarkState>,
    occ: ManualGlowOccurrence,
    phrase: string
  ): void {
    if (phrase.length === 0) {
      for (let i = 0; i < occ.line.syllables.length; i++) {
        result.set(occ.line.syllables[i].id, new ManualGlowMarkState(true));
      }
      return;
    }

    const sourceOffsets: number[] = [];
    const normalized = ManualGlowResolver.normalize(occ.text, sourceOffsets);
    const simNorm = convertChineseScript(normalized, ChineseScriptMode.SIMPLIFIED, true).toLowerCase();
    const simPhrase = ManualGlowResolver.normalize(
      convertChineseScript(phrase, ChineseScriptMode.SIMPLIFIED, true)
    ).toLowerCase();
    if (simPhrase.length === 0 || simNorm.length < simPhrase.length) { return; }

    const charOffsets = new Set<number>();
    let searchFrom = 0;
    while (searchFrom <= simNorm.length - simPhrase.length) {
      const idx = simNorm.indexOf(simPhrase, searchFrom);
      if (idx < 0) { break; }
      for (let k = 0; k < simPhrase.length; k++) {
        if (idx + k < sourceOffsets.length) {
          charOffsets.add(sourceOffsets[idx + k]);
        }
      }
      searchFrom = idx + 1;
    }
    if (charOffsets.size === 0) { return; }

    let offset = 0;
    for (let s = 0; s < occ.line.syllables.length; s++) {
      const syl = occ.line.syllables[s];
      const existing = result.get(syl.id);
      if (existing === undefined || !existing.isAll) {
        const indices = existing !== undefined ? new Set<number>(existing.indices) : new Set<number>();
        for (let k = 0; k < syl.text.length; k++) {
          if (charOffsets.has(offset + k)) { indices.add(k); }
        }
        if (indices.size > 0) {
          result.set(syl.id, new ManualGlowMarkState(false, indices));
        }
      }
      offset += syl.text.length + (syl.hasTrailingSpace ? 1 : 0);
    }
  }
}
