import { EngineConfig, ManualGlowMark, ZhTriggerMode } from '../models/EngineConfigModel';
import {
  LangTag,
  LongNoteConstants,
  LyricLine,
  LyricRole,
  LyricSyllable,
  LyricUnicode
} from '../lyrics/LyricModels';
import { ManualGlowMarkState, ManualGlowResolver } from '../lyrics/LyricParser';

// MARK: - 1. 连续扫光引擎（1:1 移植 iOS MetalLyricSweep）

export interface SweepSpan {
  rowIndex: number;
  startTime: number;
  endTime: number;
  startX: number;
  endX: number;
  wordLength: number;
  syllableTextCount: number;
  hasNextSyllableInWord: boolean;
  isWordEnd: boolean;
  glyphCount: number;
}

export interface SweepAnchor {
  time: number;
  x: number;
}

export class SweepRun {
  readonly rowIndex: number;
  readonly startTime: number;
  readonly anchors: SweepAnchor[];
  frontX: number;

  constructor(rowIndex: number, startTime: number, anchors: SweepAnchor[], frontX: number) {
    this.rowIndex = rowIndex;
    this.startTime = startTime;
    this.anchors = anchors;
    this.frontX = frontX;
  }
}

export class LyricSweep {
  readonly runs: SweepRun[];
  readonly spanRunIndices: number[];
  readonly feather: number;
  readonly startTime: number;

  private static readonly MAX_JOIN_GAP_SEC: number = 0.12;
  private static readonly MAX_JOIN_OVERLAP_SEC: number = 0.04;
  private static readonly HOLD_GAP_EPSILON_SEC: number = 0.015;
  private static readonly START_PAD_PT: number = 2.0;
  private static readonly END_PAD_PT: number = 2.0;

  constructor(runs: SweepRun[], spanRunIndices: number[], feather: number, startTime: number) {
    this.runs = runs;
    this.spanRunIndices = spanRunIndices;
    this.feather = feather;
    this.startTime = startTime;
  }

  /**
   * 1:1 对齐 Apple Music 四档动态羽化系数：
   * 1.0（视觉行尾/停顿尾）/ 0.5（短词 1..2 字）/ 0.25（长词短音节）/ 0.12（长音节/词尾）
   */
  static featherFactor(
    isRunOrRowEnd: boolean,
    wordLength: number,
    hasNextSyllableInWord: boolean,
    syllableTextCount: number
  ): number {
    if (isRunOrRowEnd) { return 1.0; }
    if (wordLength > 0 && wordLength < 3) { return 0.5; }
    if (hasNextSyllableInWord && syllableTextCount < 3) { return 0.25; }
    return 0.12;
  }

  static build(spans: SweepSpan[], feather: number = LongNoteConstants.LYRIC_SWEEP_FEATHER_PT): LyricSweep {
    const effFeather = Math.max(1.0, feather);
    if (spans.length === 0) {
      return new LyricSweep([], [], effFeather, Number.POSITIVE_INFINITY);
    }

    const rangeStarts: number[] = [0];
    const rangeEnds: number[] = [];
    for (let i = 1; i < spans.length; i++) {
      const prev = spans[i - 1];
      const cur = spans[i];
      const gap = cur.startTime - prev.endTime;
      const canJoin =
        cur.rowIndex === prev.rowIndex &&
        gap <= LyricSweep.MAX_JOIN_GAP_SEC &&
        gap >= -LyricSweep.MAX_JOIN_OVERLAP_SEC &&
        cur.startTime >= prev.startTime &&
        cur.endTime >= prev.endTime;
      if (!canJoin) {
        rangeEnds.push(i);
        rangeStarts.push(i);
      }
    }
    rangeEnds.push(spans.length);

    const runs: SweepRun[] = [];
    const spanRunIndices: number[] = [];
    let minStart = Number.POSITIVE_INFINITY;

    for (let r = 0; r < rangeStarts.length; r++) {
      const lo = rangeStarts[r];
      const hi = rangeEnds[r];
      const first = spans[lo];
      minStart = Math.min(minStart, first.startTime);
      const initialX = first.startX - LyricSweep.START_PAD_PT;
      const anchors: SweepAnchor[] = [{ time: first.startTime, x: initialX }];
      let prevEndTime = first.startTime;

      for (let idx = lo; idx < hi; idx++) {
        const span = spans[idx];
        const isLast = idx === hi - 1;
        const nextSpan: SweepSpan | undefined = isLast ? undefined : spans[idx + 1];

        if (idx > lo) {
          const gap = span.startTime - prevEndTime;
          if (gap > LyricSweep.HOLD_GAP_EPSILON_SEC) {
            anchors.push({ time: span.startTime, x: anchors[anchors.length - 1].x });
          } else if (gap < 0) {
            const midT = (prevEndTime + span.startTime) * 0.5;
            const prevPrevT = anchors.length >= 2 ? anchors[anchors.length - 2].time : Number.NEGATIVE_INFINITY;
            if (midT > prevPrevT) {
              anchors[anchors.length - 1] = { time: midT, x: anchors[anchors.length - 1].x };
            }
          }
        }

        const factor = LyricSweep.featherFactor(
          isLast,
          span.wordLength,
          span.hasNextSyllableInWord,
          span.syllableTextCount
        );
        const targetX = (nextSpan !== undefined && span.isWordEnd)
          ? Math.max(span.endX, nextSpan.startX)
          : span.endX;
        const rawEndX = targetX + effFeather * factor + (isLast ? LyricSweep.END_PAD_PT : 0.0);
        const lastA = anchors[anchors.length - 1];
        const safeEndX = Math.max(lastA.x, rawEndX);
        const safeEndT = span.endTime > lastA.time + 1e-6 ? span.endTime : lastA.time + 1e-4;
        anchors.push({ time: safeEndT, x: safeEndX });
        prevEndTime = safeEndT;
        spanRunIndices.push(runs.length);
      }

      runs.push(new SweepRun(first.rowIndex, first.startTime, anchors, initialX));
    }

    return new LyricSweep(runs, spanRunIndices, effFeather, minStart);
  }

  update(nowSec: number): void {
    for (let i = 0; i < this.runs.length; i++) {
      const run = this.runs[i];
      const anchors = run.anchors;
      if (anchors.length === 0) { continue; }
      let low = 0;
      let high = anchors.length - 1;
      if (nowSec <= anchors[low].time) {
        run.frontX = anchors[low].x;
      } else if (nowSec >= anchors[high].time) {
        run.frontX = anchors[high].x;
      } else {
        while (high - low > 1) {
          const mid = (low + high) >> 1;
          if (anchors[mid].time <= nowSec) { low = mid; } else { high = mid; }
        }
        const left = anchors[low];
        const right = anchors[high];
        const dt = right.time - left.time;
        const progress = Math.abs(dt) > 1e-9 ? (nowSec - left.time) / dt : 0;
        run.frontX = left.x + (right.x - left.x) * progress;
      }
    }
  }
}

// MARK: - 2. 普通逐字抬升解析弹簧 (mass=1, stiffness=14, damping=7)

export class OrdinaryLiftSpring {
  private static readonly GAMMA: number =
    LongNoteConstants.ORDINARY_LIFT_DAMPING / (2.0 * LongNoteConstants.ORDINARY_LIFT_MASS);
  private static readonly OMEGA_D: number = Math.sqrt(
    Math.max(
      1e-9,
      LongNoteConstants.ORDINARY_LIFT_STIFFNESS / LongNoteConstants.ORDINARY_LIFT_MASS -
        OrdinaryLiftSpring.GAMMA * OrdinaryLiftSpring.GAMMA
    )
  );
  private static readonly SETTLE_EPS: number = 1e-4;

  value: number = 0.0;
  velocity: number = 0.0;

  static stepResponse(elapsed: number): number {
    if (elapsed <= 0) { return 0.0; }
    const decay = Math.exp(-OrdinaryLiftSpring.GAMMA * elapsed);
    const phase = OrdinaryLiftSpring.OMEGA_D * elapsed;
    return 1.0 - decay * (Math.cos(phase) + (OrdinaryLiftSpring.GAMMA / OrdinaryLiftSpring.OMEGA_D) * Math.sin(phase));
  }

  step(target: number, dt: number): boolean {
    const e0 = this.value - target;
    if (Math.abs(e0) <= OrdinaryLiftSpring.SETTLE_EPS && Math.abs(this.velocity) <= OrdinaryLiftSpring.SETTLE_EPS) {
      this.value = target;
      this.velocity = 0.0;
      return false;
    }
    if (dt <= 0) { return true; }
    const decay = Math.exp(-OrdinaryLiftSpring.GAMMA * dt);
    const phase = OrdinaryLiftSpring.OMEGA_D * dt;
    const cosP = Math.cos(phase);
    const sinP = Math.sin(phase);
    const a = e0;
    const b = (this.velocity + OrdinaryLiftSpring.GAMMA * e0) / OrdinaryLiftSpring.OMEGA_D;
    const nextErr = decay * (a * cosP + b * sinP);
    const nextVel = decay * (
      (b * OrdinaryLiftSpring.OMEGA_D - a * OrdinaryLiftSpring.GAMMA) * cosP -
      (a * OrdinaryLiftSpring.OMEGA_D + b * OrdinaryLiftSpring.GAMMA) * sinP
    );
    if (Math.abs(nextErr) <= OrdinaryLiftSpring.SETTLE_EPS && Math.abs(nextVel) <= OrdinaryLiftSpring.SETTLE_EPS) {
      this.value = target;
      this.velocity = 0.0;
      return false;
    }
    this.value = target + nextErr;
    this.velocity = nextVel;
    return true;
  }

  reset(): void {
    this.value = 0.0;
    this.velocity = 0.0;
  }
}

// MARK: - 3. 长音判定与整词发光膨胀引擎 (1:1 移植 iOS MetalLongNoteEngine)

export interface LongNoteGroup {
  syllableIndices: number[];
  lang: LangTag;
  charCount: number;
  startTime: number;
  endTime: number;
  isLongNote: boolean;
  isManualGlow: boolean;
  emphasis: number;
}

export interface LongNoteEval {
  scale: number;
  liftPx: number;
  glowStrength: number;
}

export class LongNoteEngine {
  /**
   * 对整行音节按语言、空白、语义块规则分组并判定自动长音与手动高光。
   */
  static analyzeLine(
    line: LyricLine,
    config: EngineConfig,
    manualGlows: Map<string, ManualGlowMarkState>
  ): LongNoteGroup[] {
    const syls = line.syllables;
    if (syls.length === 0) { return []; }

    const groups: LongNoteGroup[] = [];
    let curIndices: number[] = [];
    let curLang: LangTag = syls[0].lang;

    const flush = (): void => {
      if (curIndices.length === 0) { return; }
      let chars = 0;
      let startT = Number.POSITIVE_INFINITY;
      let endT = Number.NEGATIVE_INFINITY;
      let hasManual = false;
      for (let i = 0; i < curIndices.length; i++) {
        const s = syls[curIndices[i]];
        const trimmed = s.text.trim();
        if (!LyricUnicode.isPunctuationOnly(trimmed)) {
          chars += trimmed.length;
        }
        startT = Math.min(startT, s.startTime);
        endT = Math.max(endT, s.endTime);
        if (manualGlows.has(s.id)) {
          hasManual = true;
        }
      }
      const dur = Math.max(0.05, endT - startT);
      const limit = LongNoteConstants.characterLimit(curLang);
      let isLong = false;
      let emphasis = 0.0;

      if (hasManual) {
        isLong = true;
        emphasis = 1.0;
      } else if (chars > 0 && chars <= limit) {
        if (curLang === LangTag.ZH) {
          const threshold = config.zhBaseDurationSec + Math.max(0, chars - 1) * config.zhStepDurationSec;
          if (dur >= threshold) {
            isLong = true;
            const ratio = Math.max(0, Math.min(1, (dur - config.zhBaseDurationSec) / LongNoteConstants.ZH_EMPHASIS_DURATION_RAMP_SEC));
            emphasis = LongNoteConstants.ZH_EMPHASIS_FLOOR + (1.0 - LongNoteConstants.ZH_EMPHASIS_FLOOR) * ratio;
          }
        } else if (curLang === LangTag.EN) {
          const threshold = Math.max(LongNoteConstants.MIN_EN_LONG_NOTE_SEC, config.enWordDurationSec);
          if (dur >= threshold) {
            isLong = true;
            const ratio = Math.max(0, Math.min(1, (dur - threshold) / LongNoteConstants.EMPHASIS_RAMP_SEC));
            emphasis = LongNoteConstants.EMPHASIS_FLOOR + (1.0 - LongNoteConstants.EMPHASIS_FLOOR) * ratio;
          }
        } else {
          const threshold = Math.max(0.95, config.enWordDurationSec);
          if (dur >= threshold) {
            isLong = true;
            const ratio = Math.max(0, Math.min(1, (dur - threshold) / LongNoteConstants.EMPHASIS_RAMP_SEC));
            emphasis = LongNoteConstants.EMPHASIS_FLOOR + (1.0 - LongNoteConstants.EMPHASIS_FLOOR) * ratio;
          }
        }
      }

      groups.push({
        syllableIndices: curIndices.slice(),
        lang: curLang,
        charCount: chars,
        startTime: startT,
        endTime: endT,
        isLongNote: isLong,
        isManualGlow: hasManual,
        emphasis
      });
      curIndices = [];
    };

    for (let i = 0; i < syls.length; i++) {
      const s = syls[i];
      if (curIndices.length === 0) {
        curIndices.push(i);
        curLang = s.lang;
        continue;
      }
      const prev = syls[curIndices[curIndices.length - 1]];
      const gap = s.startTime - prev.endTime;
      const isPunct = LyricUnicode.isPunctuationOnly(s.text.trim()) || LyricUnicode.isPunctuationOnly(prev.text.trim());
      let sameGroup = false;

      if (!isPunct && s.lang === curLang && gap <= 0.14 && !prev.hasTrailingSpace) {
        if (curLang === LangTag.EN || curLang === LangTag.OTHER) {
          // 跨 span 英文整词合并（例如 To + night -> Tonight）
          sameGroup = true;
        } else if (curLang === LangTag.ZH) {
          if (config.zhTriggerMode === ZhTriggerMode.UNIT) {
            sameGroup = curIndices.length < LongNoteConstants.characterLimit(LangTag.ZH);
          } else if (config.zhTriggerMode === ZhTriggerMode.PHRASE) {
            sameGroup = curIndices.length < 3;
          } else {
            sameGroup = false;
          }
        }
      }

      if (sameGroup) {
        curIndices.push(i);
      } else {
        flush();
        curIndices.push(i);
        curLang = s.lang;
      }
    }
    flush();

    return groups;
  }

  /**
   * 评估某一长音词块在 `nowSec` 时刻的膨胀缩放、上浮位移与光晕强度（含唱后退光余韵）。
   */
  static evaluate(group: LongNoteGroup, nowSec: number, config: EngineConfig): LongNoteEval {
    if (!group.isLongNote) {
      return { scale: 1.0, liftPx: 0.0, glowStrength: 0.0 };
    }
    const dur = Math.max(0.08, group.endTime - group.startTime);
    const tailSec = Math.max(0.35, Math.min(config.releaseTailSec, config.unitReleaseSec * 1.6));
    if (nowSec < group.startTime - 0.02 || nowSec > group.endTime + tailSec) {
      return { scale: 1.0, liftPx: 0.0, glowStrength: 0.0 };
    }

    let envelope = 0.0;
    if (nowSec <= group.endTime) {
      const elapsed = Math.max(0, nowSec - group.startTime);
      const riseT = Math.min(1.0, elapsed / Math.min(dur, Math.max(0.35, config.longNoteRiseSec * 0.55)));
      // 平滑 S-curve 蓄能爬升
      envelope = riseT * riseT * (3.0 - 2.0 * riseT);
    } else {
      const after = nowSec - group.endTime;
      const decayU = Math.min(1.0, after / Math.max(0.2, tailSec));
      // 对齐 Apple 退光弹簧阻尼衰减
      envelope = Math.exp(-3.4 * decayU) * (1.0 - decayU);
    }

    const eff = Math.max(0, Math.min(1.0, envelope * group.emphasis));
    const maxScaleDelta = Math.max(0, config.longNoteScale - 1.0) * config.longNoteExpansionStrength;
    const scale = 1.0 + maxScaleDelta * eff;
    const liftPx = LongNoteConstants.SETTLED_LIFT_PX * (1.0 + 1.35 * config.longNoteLiftStrength * eff);
    const glowStrength = Math.max(0, Math.min(1.0, eff * (group.isManualGlow ? 1.15 : 1.0)));
    return { scale, liftPx, glowStrength };
  }
}

// MARK: - 4. 级联波浪弹簧滚动引擎 + 景深 DoF + 间奏三点呼吸 (1:1 移植 iOS MetalScrollPhysics)

export interface AppleLineChangeSpring {
  stiffness: number;
  damping: number;
  response: number;
  dampingRatio: number;
  leadSec: number;
}

export interface LineSpringState {
  y: number;
  vy: number;
  targetY: number;
  delayedTargetY: number;
  activateAtSec: number;
  blur: number;
  opacity: number;
  scale: number;
  pressScale: number;
  pressScaleVel: number;
  pressFade: number;
}

export interface InterludeDotsState {
  visible: boolean;
  docY: number;
  progress: number;
  alpha: number;
  dotScales: [number, number, number];
  dotAlphas: [number, number, number];
}

interface FocusProfile {
  blurFraction: number;
  opacity: number;
}

const SUNG_FOCUS: FocusProfile[] = [
  { blurFraction: 0.75, opacity: 0.48 },
  { blurFraction: 0.75, opacity: 0.36 },
  { blurFraction: 0.75, opacity: 0.28 },
  { blurFraction: 0.75, opacity: 0.22 },
  { blurFraction: 0.75, opacity: 0.18 }
];

const UPCOMING_FOCUS: FocusProfile[] = [
  { blurFraction: 0.50, opacity: 0.54 },
  { blurFraction: 0.75, opacity: 0.42 },
  { blurFraction: 1.00, opacity: 0.33 },
  { blurFraction: 1.00, opacity: 0.26 },
  { blurFraction: 1.00, opacity: 0.20 }
];

export class CascadeSpringScrollEngine {
  states: LineSpringState[] = [];
  isBrowsing: boolean = false;
  isScrubbing: boolean = false;

  private activeLineIndex: number = 0;
  private lastAnchorLineIndex: number = -1;
  private lastFocusedScrollY: number = 0;
  private focusInitialized: boolean = false;
  private isTapTransition: boolean = false;
  private activeTransitionK: number = 171.34;
  private activeTransitionC: number = 23.56;

  private browseOffsetY: number = 0;
  private browseVelocityY: number = 0;
  private lastInteractionSec: number = 0;
  private pressedLineIndex: number = -1;
  private pressReleaseAtSec: number = 0;

  private viewportHeight: number = 700;
  private totalContentHeight: number = 1000;
  private firstLineDocY: number = 24;
  private actualContentBottom: number = 600;
  private anchorYRatio: number = 0.26;

  private static readonly BROWSE_AUTO_RESUME_SEC: number = 3.0;
  private static readonly INTERLUDE_MIN_GAP_SEC: number = 3.8;

  static appleLineChangeSpring(
    gapSec: number,
    isWordSynced: boolean,
    config: EngineConfig = EngineConfig.createDefault()
  ): AppleLineChangeSpring {
    const safeGap = Number.isFinite(gapSec) ? Math.max(0.0, gapSec) : 0.75;
    let baseK: number;
    let baseZeta: number;
    let baseLead: number;

    if (isWordSynced) {
      const u = safeGap < 0.20 ? 0.0 : Math.min(1.0, Math.max(0.0, (Math.min(safeGap, 0.75) - 0.20) / 0.55));
      baseZeta = 0.78 + (1.0 - u) * 0.12;
      const baseResp = 0.48 + u * 0.27;
      const omega = (2.0 * Math.PI) / baseResp;
      baseK = omega * omega;
      baseLead = 0.42 + u * 0.22;
    } else {
      baseK = 100.0;
      baseZeta = 0.90;
      baseLead = 0.48;
    }

    const defaultK = 175.0;
    const defaultZeta = 26.2 / (2.0 * Math.sqrt(defaultK));
    const userK = Math.max(1.0, config.springStiffness);
    const userZeta = Math.max(0.2, config.springDamping / (2.0 * Math.sqrt(userK)));
    const kScale = Math.min(2.2, Math.max(0.35, userK / defaultK));
    const zetaScale = Math.min(1.4, Math.max(0.55, userZeta / defaultZeta));

    const finalK = baseK * kScale;
    const finalZeta = Math.min(1.15, Math.max(0.55, baseZeta * zetaScale));
    const finalC = 2.0 * finalZeta * Math.sqrt(finalK);
    const finalResponse = (2.0 * Math.PI) / Math.sqrt(finalK);
    return {
      stiffness: finalK,
      damping: finalC,
      response: finalResponse,
      dampingRatio: finalZeta,
      leadSec: baseLead
    };
  }

  static maxAppleBlurPt(config: EngineConfig): number {
    return 4.0 * Math.max(0.0, config.maxDofBlurPx) / 5.5;
  }

  setAnchorYRatio(ratio: number): void {
    if (Number.isFinite(ratio)) {
      this.anchorYRatio = Math.max(0.12, Math.min(0.55, ratio));
    }
  }

  reset(
    lineLayoutYs: number[],
    viewportHeight: number,
    totalContentHeight: number,
    firstLineDocY: number = 24,
    actualContentBottom?: number
  ): void {
    this.viewportHeight = Math.max(200, viewportHeight);
    this.totalContentHeight = Math.max(this.viewportHeight, totalContentHeight);
    this.firstLineDocY = firstLineDocY;
    this.actualContentBottom = actualContentBottom ?? Math.max(firstLineDocY, this.totalContentHeight - this.viewportHeight * 0.45);
    this.activeLineIndex = 0;
    this.lastAnchorLineIndex = 0;
    this.focusInitialized = false;
    this.isTapTransition = false;
    this.isBrowsing = false;
    this.isScrubbing = false;
    this.browseVelocityY = 0;
    this.pressedLineIndex = -1;

    const anchorY = this.viewportHeight * this.anchorYRatio;
    const baseScroll = lineLayoutYs.length > 0 ? lineLayoutYs[0] - anchorY : 0;
    this.lastFocusedScrollY = baseScroll;
    this.browseOffsetY = baseScroll;

    this.states = [];
    for (let i = 0; i < lineLayoutYs.length; i++) {
      const y = lineLayoutYs[i] - baseScroll;
      this.states.push({
        y,
        vy: 0,
        targetY: y,
        delayedTargetY: y,
        activateAtSec: 0,
        blur: 0,
        opacity: 1,
        scale: 1,
        pressScale: 1.0,
        pressScaleVel: 0.0,
        pressFade: 0.0
      });
    }
  }

  snapToActiveLine(activeIdx: number, lineLayoutYs: number[], config: EngineConfig): void {
    const count = lineLayoutYs.length;
    if (count === 0) { return; }
    if (this.states.length !== count) {
      this.reset(lineLayoutYs, this.viewportHeight, this.totalContentHeight, this.firstLineDocY, this.actualContentBottom);
    }
    const safeActive = Math.max(0, Math.min(count - 1, activeIdx));
    const anchorY = this.viewportHeight * this.anchorYRatio;
    const focusScrollY = lineLayoutYs[safeActive] - anchorY;
    this.activeLineIndex = safeActive;
    this.lastAnchorLineIndex = safeActive;
    this.lastFocusedScrollY = focusScrollY;
    this.browseOffsetY = focusScrollY;
    this.focusInitialized = true;
    this.isTapTransition = false;

    const maxBlur = CascadeSpringScrollEngine.maxAppleBlurPt(config);
    for (let i = 0; i < count; i++) {
      const y = lineLayoutYs[i] - focusScrollY;
      const dist = Math.abs(i - safeActive);
      let blur = 0;
      let opacity = 1.0;
      let scale = 1.0;
      if (dist > 0) {
        const prof = i < safeActive ? SUNG_FOCUS : UPCOMING_FOCUS;
        const f = prof[Math.min(dist, prof.length) - 1];
        blur = maxBlur * f.blurFraction;
        opacity = f.opacity;
        scale = Math.max(0.955, 1.0 - dist * 0.011);
      }
      this.states[i].y = y;
      this.states[i].vy = 0;
      this.states[i].targetY = y;
      this.states[i].delayedTargetY = y;
      this.states[i].activateAtSec = 0;
      this.states[i].blur = blur;
      this.states[i].opacity = opacity;
      this.states[i].scale = scale;
    }
  }

  beginUserBrowse(nowPerfSec: number): void {
    if (!this.isBrowsing) {
      this.isBrowsing = true;
      this.browseOffsetY = this.lastFocusedScrollY;
    }
    this.browseVelocityY = 0;
    this.lastInteractionSec = nowPerfSec;
  }

  dragUserBrowse(deltaY: number, nowPerfSec: number): void {
    if (!this.isBrowsing) {
      this.beginUserBrowse(nowPerfSec);
    }
    const minScroll = this.firstLineDocY - this.viewportHeight * this.anchorYRatio;
    const maxScroll = Math.max(minScroll, this.actualContentBottom - this.viewportHeight * 0.58);
    let next = this.browseOffsetY - deltaY;
    // 软橡皮筋阻尼边界
    if (next < minScroll) {
      next = minScroll + (next - minScroll) * 0.35;
    } else if (next > maxScroll) {
      next = maxScroll + (next - maxScroll) * 0.35;
    }
    this.browseOffsetY = next;
    this.lastInteractionSec = nowPerfSec;
  }

  endUserBrowse(velocityY: number, nowPerfSec: number): void {
    this.browseVelocityY = -velocityY * 0.65;
    this.lastInteractionSec = nowPerfSec;
  }

  notifyLineTapped(lineIdx: number, nowPerfSec: number): void {
    this.isBrowsing = false;
    this.browseVelocityY = 0;
    this.isTapTransition = true;
    this.pressedLineIndex = lineIdx;
    this.pressReleaseAtSec = nowPerfSec + 0.16;
  }

  /**
   * 检测当前时刻是否处于前奏或长间奏空隙（>= 3.8s），返回 Apple 风格三点呼吸指示状态。
   */
  static computeInterlude(
    lines: LyricLine[],
    lineLayoutYs: number[],
    nowSec: number
  ): InterludeDotsState {
    const empty: InterludeDotsState = {
      visible: false,
      docY: 0,
      progress: 0,
      alpha: 0,
      dotScales: [0.6, 0.6, 0.6],
      dotAlphas: [0.3, 0.3, 0.3]
    };
    if (lines.length === 0 || lineLayoutYs.length !== lines.length) { return empty; }

    let gapStart = 0;
    let gapEnd = lines[0].startTime;
    let docY = Math.max(12, lineLayoutYs[0] - 44);
    let found = gapEnd >= CascadeSpringScrollEngine.INTERLUDE_MIN_GAP_SEC && nowSec >= 0 && nowSec < gapEnd - 0.18;

    if (!found) {
      for (let i = 0; i < lines.length - 1; i++) {
        const gStart = lines[i].endTime;
        const gEnd = lines[i + 1].startTime;
        if (gEnd - gStart >= CascadeSpringScrollEngine.INTERLUDE_MIN_GAP_SEC && nowSec >= gStart + 0.25 && nowSec < gEnd - 0.18) {
          gapStart = gStart;
          gapEnd = gEnd;
          docY = (lineLayoutYs[i] + lineLayoutYs[i + 1]) * 0.5;
          found = true;
          break;
        }
      }
    }
    if (!found) { return empty; }

    const total = Math.max(0.5, gapEnd - gapStart);
    const elapsed = Math.max(0, nowSec - gapStart);
    const remaining = Math.max(0, gapEnd - nowSec);
    const progress = Math.max(0, Math.min(1, elapsed / total));

    // 平滑淡入与开口前 0.55s 自动收缩淡出
    const fadeIn = Math.min(1.0, elapsed / 0.45);
    const fadeOut = Math.min(1.0, remaining / 0.55);
    const alpha = Math.max(0, Math.min(1, fadeIn * fadeOut));

    // 3 颗呼吸点按进度依次点亮并伴随轻柔正弦呼吸
    const scales: [number, number, number] = [0.78, 0.78, 0.78];
    const alphas: [number, number, number] = [0.28, 0.28, 0.28];
    for (let d = 0; d < 3; d++) {
      const segStart = d / 3.0;
      const segEnd = (d + 1) / 3.0;
      const localP = Math.max(0, Math.min(1, (progress - segStart) / (segEnd - segStart)));
      const breath = 0.08 * Math.sin(nowSec * 3.2 - d * 0.75);
      scales[d] = 0.80 + 0.34 * localP + breath;
      alphas[d] = 0.26 + 0.70 * localP;
    }

    return {
      visible: alpha > 0.02,
      docY,
      progress,
      alpha,
      dotScales: scales,
      dotAlphas: alphas
    };
  }

  /**
   * 每帧推进全部歌词行的级联弹簧、景深模糊、透明度与按压高亮。
   */
  step(
    activeIdx: number,
    lineLayoutYs: number[],
    gapSec: number,
    isWordSynced: boolean,
    dtSec: number,
    nowPerfSec: number,
    config: EngineConfig
  ): void {
    const count = lineLayoutYs.length;
    if (count === 0) { return; }
    if (this.states.length !== count) {
      this.reset(lineLayoutYs, this.viewportHeight, this.totalContentHeight, this.firstLineDocY, this.actualContentBottom);
    }

    const dt = Math.max(0.001, Math.min(0.05, dtSec));
    const safeActive = Math.max(0, Math.min(count - 1, activeIdx));
    const anchorY = this.viewportHeight * this.anchorYRatio;

    // 浏览模式 3 秒无交互后自动丝滑归位
    if (this.isBrowsing) {
      const minScroll = this.firstLineDocY - anchorY;
      const maxScroll = Math.max(minScroll, this.actualContentBottom - this.viewportHeight * 0.58);
      if (Math.abs(this.browseVelocityY) > 4.0) {
        this.browseOffsetY += this.browseVelocityY * dt;
        this.browseVelocityY *= Math.exp(-4.2 * dt);
      } else {
        this.browseVelocityY = 0;
      }
      if (this.browseOffsetY < minScroll) {
        this.browseOffsetY += (minScroll - this.browseOffsetY) * Math.min(1.0, dt * 12.0);
        this.browseVelocityY *= 0.5;
      } else if (this.browseOffsetY > maxScroll) {
        this.browseOffsetY += (maxScroll - this.browseOffsetY) * Math.min(1.0, dt * 12.0);
        this.browseVelocityY *= 0.5;
      }
      if (nowPerfSec - this.lastInteractionSec >= CascadeSpringScrollEngine.BROWSE_AUTO_RESUME_SEC) {
        this.isBrowsing = false;
        this.browseVelocityY = 0;
      }
    }

    const focusScrollY = this.isBrowsing ? this.browseOffsetY : (lineLayoutYs[safeActive] - anchorY);

    if (!this.focusInitialized) {
      this.snapToActiveLine(safeActive, lineLayoutYs, config);
      return;
    }

    const anchorChanged = !this.isBrowsing && safeActive !== this.lastAnchorLineIndex;
    if (anchorChanged) {
      const spring = CascadeSpringScrollEngine.appleLineChangeSpring(gapSec, isWordSynced, config);
      this.activeTransitionK = spring.stiffness;
      this.activeTransitionC = spring.damping;
      const cascadeStepSec = Math.max(0.0, config.lineCascadeDelayMs) * 0.001;
      const movingForward = safeActive >= this.lastAnchorLineIndex;

      for (let i = 0; i < count; i++) {
        const nextY = lineLayoutYs[i] - focusScrollY;
        this.states[i].delayedTargetY = nextY;
        if (this.isTapTransition || this.isScrubbing) {
          this.states[i].activateAtSec = nowPerfSec;
          this.states[i].targetY = nextY;
        } else {
          // 50ms 逐行级联波浪传播（向前从顶部向下方展开，回退从底部向上方展开）
          const waveRank = movingForward ? Math.max(0, i - safeActive + 2) : Math.max(0, safeActive - i + 2);
          const delay = Math.min(0.32, waveRank * cascadeStepSec);
          this.states[i].activateAtSec = nowPerfSec + delay;
        }
      }
      this.lastAnchorLineIndex = safeActive;
      this.activeLineIndex = safeActive;
    } else if (this.isBrowsing || this.isScrubbing) {
      for (let i = 0; i < count; i++) {
        const nextY = lineLayoutYs[i] - focusScrollY;
        this.states[i].targetY = nextY;
        this.states[i].delayedTargetY = nextY;
        this.states[i].activateAtSec = nowPerfSec;
      }
    }

    this.lastFocusedScrollY = focusScrollY;
    const maxBlur = CascadeSpringScrollEngine.maxAppleBlurPt(config);
    const k = this.isTapTransition ? 260.0 / 1.45 : this.activeTransitionK;
    const c = this.isTapTransition ? 40.5 / 1.45 : this.activeTransitionC;
    const smoothLerp = Math.min(1.0, dt * 11.0);

    let maxPosErr = 0;
    for (let i = 0; i < count; i++) {
      const st = this.states[i];
      if (nowPerfSec >= st.activateAtSec) {
        st.targetY = st.delayedTargetY;
      }

      if (this.isBrowsing) {
        st.y += (st.targetY - st.y) * Math.min(1.0, dt * 24.0);
        st.vy = 0;
      } else {
        // 临界阻尼弹簧半隐式欧拉积分（120Hz 下绝对稳定）
        const disp = st.y - st.targetY;
        const accel = -k * disp - c * st.vy;
        st.vy += accel * dt;
        st.y += st.vy * dt;
        maxPosErr = Math.max(maxPosErr, Math.abs(st.y - st.targetY));
      }

      // 景深模糊、透明度与微缩（浏览态全部清晰可读）
      let targetBlur = 0.0;
      let targetOpacity = 1.0;
      let targetScale = 1.0;
      if (this.isBrowsing) {
        targetBlur = 0.0;
        targetOpacity = i === safeActive ? 1.0 : 0.72;
        targetScale = 1.0;
      } else {
        const dist = Math.abs(i - safeActive);
        if (dist > 0) {
          const prof = i < safeActive ? SUNG_FOCUS : UPCOMING_FOCUS;
          const f = prof[Math.min(dist, prof.length) - 1];
          targetBlur = maxBlur * f.blurFraction;
          targetOpacity = f.opacity;
          targetScale = Math.max(0.955, 1.0 - dist * 0.011);
        }
      }

      st.blur += (targetBlur - st.blur) * smoothLerp;
      st.opacity += (targetOpacity - st.opacity) * smoothLerp;
      st.scale += (targetScale - st.scale) * smoothLerp;

      // 点按按压弹性反馈
      const isPressed = i === this.pressedLineIndex && nowPerfSec < this.pressReleaseAtSec;
      const pTargetScale = isPressed ? 0.95 : 1.0;
      const pTargetFade = isPressed ? 1.0 : 0.0;
      st.pressScale += (pTargetScale - st.pressScale) * Math.min(1.0, dt * 18.0);
      st.pressFade += (pTargetFade - st.pressFade) * Math.min(1.0, dt * 14.0);
    }

    if (this.pressedLineIndex >= 0 && nowPerfSec >= this.pressReleaseAtSec) {
      this.pressedLineIndex = -1;
    }
    if (this.isTapTransition && maxPosErr < 0.8) {
      this.isTapTransition = false;
    }
  }
}

/**
 * 将 `#RRGGBB` / `#AARRGGBB` 调色板字符串转换为 12 个归一化 RGB 浮点数组（供 NDK OpenGL ES 3.0 流体着色器使用）。
 */
export function paletteHexToRgb12(hexColors: string[]): number[] {
  const out: number[] = [];
  const defaults: number[][] = [
    [0.10, 0.14, 0.24],
    [0.16, 0.20, 0.34],
    [0.08, 0.10, 0.19],
    [0.18, 0.14, 0.28]
  ];
  for (let i = 0; i < 4; i++) {
    const raw = i < hexColors.length ? hexColors[i].trim() : '';
    let r = defaults[i][0];
    let g = defaults[i][1];
    let b = defaults[i][2];
    const clean = raw.startsWith('#') ? raw.substring(1) : raw;
    if (clean.length === 6) {
      r = parseInt(clean.substring(0, 2), 16) / 255.0;
      g = parseInt(clean.substring(2, 4), 16) / 255.0;
      b = parseInt(clean.substring(4, 6), 16) / 255.0;
    } else if (clean.length === 8) {
      r = parseInt(clean.substring(2, 4), 16) / 255.0;
      g = parseInt(clean.substring(4, 6), 16) / 255.0;
      b = parseInt(clean.substring(6, 8), 16) / 255.0;
    }
    out.push(Number.isFinite(r) ? r : defaults[i][0]);
    out.push(Number.isFinite(g) ? g : defaults[i][1]);
    out.push(Number.isFinite(b) ? b : defaults[i][2]);
  }
  return out;
}

export function resolveManualGlowsForLines(lines: LyricLine[], marks: ManualGlowMark[]): Map<string, ManualGlowMarkState> {
  return ManualGlowResolver.resolveSyllables(lines, marks);
}
