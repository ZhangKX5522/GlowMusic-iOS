import { LyricFormat, TrackItem } from './TrackModels';

export enum ZhTriggerMode {
  UNIT = 'unit',
  PHRASE = 'phrase',
  CHAR = 'char'
}

export function getZhTriggerModeLabel(mode: ZhTriggerMode): string {
  switch (mode) {
    case ZhTriggerMode.UNIT:
      return '整段连续';
    case ZhTriggerMode.PHRASE:
      return '语义词块';
    case ZhTriggerMode.CHAR:
      return '单字独立';
  }
}

function parseZhTriggerMode(raw: string | undefined): ZhTriggerMode {
  if (raw === ZhTriggerMode.PHRASE) { return ZhTriggerMode.PHRASE; }
  if (raw === ZhTriggerMode.CHAR) { return ZhTriggerMode.CHAR; }
  return ZhTriggerMode.UNIT;
}

export interface EngineConfigData {
  zhBaseDurationSec?: number;
  zhStepDurationSec?: number;
  enWordDurationSec?: number;
  zhTriggerMode?: string;
  longNoteScale?: number;
  longNoteRiseSec?: number;
  longNoteRecoverySec?: number;
  longNoteExpansionStrength?: number;
  longNoteLiftStrength?: number;
  longNoteShiftStrength?: number;
  lensSigma?: number;
  releaseTailSec?: number;
  unitReleaseSec?: number;
  bloomIntensity?: number;
  bloomRadius?: number;
  bloomTintMix?: number;
  springStiffness?: number;
  springDamping?: number;
  lineCascadeDelayMs?: number;
  maxDofBlurPx?: number;
  scrimStrength?: number;
  bgSaturation?: number;
  bgDepthContrast?: number;
  synthAudioEnabled?: boolean;
}

/**
 * 1:1 对齐 Apple Music (iOS 26.1) 与 Lumia iOS v4.5.0 歌词物理与光学 24 项参数
 */
export class EngineConfig {
  zhBaseDurationSec: number = 1.20;
  zhStepDurationSec: number = 0.60;
  enWordDurationSec: number = 1.00;
  zhTriggerMode: ZhTriggerMode = ZhTriggerMode.UNIT;

  longNoteScale: number = 1.14;
  longNoteRiseSec: number = 3.00;
  longNoteRecoverySec: number = 1.00;
  longNoteExpansionStrength: number = 1.00;
  longNoteLiftStrength: number = 1.70;
  longNoteShiftStrength: number = 1.00;

  lensSigma: number = 1.00;
  releaseTailSec: number = 2.00;
  unitReleaseSec: number = 1.00;

  bloomIntensity: number = 0.50;
  bloomRadius: number = 5.00;
  bloomTintMix: number = 0.00;

  springStiffness: number = 175.0;
  springDamping: number = 26.2;
  lineCascadeDelayMs: number = 50.0;

  maxDofBlurPx: number = 5.5;
  scrimStrength: number = 0.22;
  bgSaturation: number = 1.00;
  bgDepthContrast: number = 1.04;

  synthAudioEnabled: boolean = false;

  constructor(data?: EngineConfigData) {
    if (!data) {
      return;
    }
    this.zhBaseDurationSec = data.zhBaseDurationSec ?? this.zhBaseDurationSec;
    this.zhStepDurationSec = data.zhStepDurationSec ?? this.zhStepDurationSec;
    this.enWordDurationSec = data.enWordDurationSec ?? this.enWordDurationSec;
    this.zhTriggerMode = parseZhTriggerMode(data.zhTriggerMode);
    this.longNoteScale = data.longNoteScale ?? this.longNoteScale;
    this.longNoteRiseSec = data.longNoteRiseSec ?? this.longNoteRiseSec;
    this.longNoteRecoverySec = data.longNoteRecoverySec ?? this.longNoteRecoverySec;
    this.longNoteExpansionStrength = data.longNoteExpansionStrength ?? this.longNoteExpansionStrength;
    this.longNoteLiftStrength = data.longNoteLiftStrength ?? this.longNoteLiftStrength;
    this.longNoteShiftStrength = data.longNoteShiftStrength ?? this.longNoteShiftStrength;
    this.lensSigma = data.lensSigma ?? this.lensSigma;
    this.releaseTailSec = data.releaseTailSec ?? this.releaseTailSec;
    this.unitReleaseSec = data.unitReleaseSec ?? this.unitReleaseSec;
    this.bloomIntensity = data.bloomIntensity ?? this.bloomIntensity;
    this.bloomRadius = data.bloomRadius ?? this.bloomRadius;
    this.bloomTintMix = data.bloomTintMix ?? this.bloomTintMix;
    this.springStiffness = data.springStiffness ?? this.springStiffness;
    this.springDamping = data.springDamping ?? this.springDamping;
    this.lineCascadeDelayMs = data.lineCascadeDelayMs ?? this.lineCascadeDelayMs;
    this.maxDofBlurPx = data.maxDofBlurPx ?? this.maxDofBlurPx;
    this.scrimStrength = data.scrimStrength ?? this.scrimStrength;
    this.bgSaturation = data.bgSaturation ?? this.bgSaturation;
    this.bgDepthContrast = data.bgDepthContrast ?? this.bgDepthContrast;
    this.synthAudioEnabled = data.synthAudioEnabled ?? this.synthAudioEnabled;
  }

  static createDefault(): EngineConfig {
    return new EngineConfig();
  }

  get dampingRatioZeta(): number {
    return this.springDamping / (2.0 * Math.sqrt(Math.max(1.0, this.springStiffness)));
  }

  clone(): EngineConfig {
    return new EngineConfig(this.toJSON());
  }

  toJSON(): EngineConfigData {
    return {
      zhBaseDurationSec: this.zhBaseDurationSec,
      zhStepDurationSec: this.zhStepDurationSec,
      enWordDurationSec: this.enWordDurationSec,
      zhTriggerMode: this.zhTriggerMode,
      longNoteScale: this.longNoteScale,
      longNoteRiseSec: this.longNoteRiseSec,
      longNoteRecoverySec: this.longNoteRecoverySec,
      longNoteExpansionStrength: this.longNoteExpansionStrength,
      longNoteLiftStrength: this.longNoteLiftStrength,
      longNoteShiftStrength: this.longNoteShiftStrength,
      lensSigma: this.lensSigma,
      releaseTailSec: this.releaseTailSec,
      unitReleaseSec: this.unitReleaseSec,
      bloomIntensity: this.bloomIntensity,
      bloomRadius: this.bloomRadius,
      bloomTintMix: this.bloomTintMix,
      springStiffness: this.springStiffness,
      springDamping: this.springDamping,
      lineCascadeDelayMs: this.lineCascadeDelayMs,
      maxDofBlurPx: this.maxDofBlurPx,
      scrimStrength: this.scrimStrength,
      bgSaturation: this.bgSaturation,
      bgDepthContrast: this.bgDepthContrast,
      synthAudioEnabled: this.synthAudioEnabled
    };
  }
}

export interface FluidVelvetPreset {
  id: string;
  label: string;
  scrimStrength: number;
  bgSaturation: number;
  bgDepthContrast: number;
}

export const FLUID_VELVET_PRESETS: FluidVelvetPreset[] = [
  { id: 'velvet', label: '原版流光', scrimStrength: 0.22, bgSaturation: 1.00, bgDepthContrast: 1.04 },
  { id: 'vivid', label: '鲜活绚丽', scrimStrength: 0.06, bgSaturation: 1.22, bgDepthContrast: 0.94 },
  { id: 'midnight', label: '极夜暗丝绒', scrimStrength: 0.52, bgSaturation: 0.80, bgDepthContrast: 1.14 }
];

export interface ManualGlowMarkData {
  lineKey: string;
  phrase: string;
}

export class ManualGlowMark {
  lineKey: string;
  phrase: string;

  constructor(lineKey: string, phrase: string) {
    this.lineKey = lineKey;
    this.phrase = phrase;
  }

  get id(): string {
    return `${this.lineKey}||${this.phrase}`;
  }

  get displayLineText(): string {
    return this.lineKey.startsWith('text:') ? this.lineKey.substring(5) : this.lineKey;
  }

  toJSON(): ManualGlowMarkData {
    return { lineKey: this.lineKey, phrase: this.phrase };
  }
}

export const HANDOFF_TTML: string = `<?xml version="1.0" encoding="UTF-8"?>
<tt xmlns="http://www.w3.org/ns/ttml" xmlns:ttm="http://www.w3.org/ns/ttml#metadata">
  <body>
    <div>
      <p begin="00:01.000" end="00:05.500" ttm:agent="v1">
        <span begin="00:01.000" end="00:05.500">微光慢慢靠近</span>
      </p>
      <p begin="00:06.000" end="00:09.000" ttm:agent="v2">
        <span begin="00:06.000" end="00:06.600">听见远处回响</span>
        <span begin="00:06.600" end="00:07.300">To</span><span begin="00:07.300" end="00:09.000">night</span>
      </p>
      <p begin="00:15.000" end="00:17.000" ttm:agent="v1">
        <span begin="00:15.000" end="00:17.000">微光慢慢靠近</span>
      </p>
      <p begin="00:18.200" end="00:23.000" ttm:agent="v1">
        <span begin="00:18.200" end="00:18.800">星</span><span begin="00:18.800" end="00:19.500">海</span><span begin="00:19.500" end="00:21.200">在</span><span begin="00:21.200" end="00:23.000">呼吸</span>
      </p>
      <p begin="00:23.800" end="00:28.500" ttm:agent="v2">
        <span begin="00:23.800" end="00:25.200">Under</span><span begin="00:25.200" end="00:26.400"> the </span><span begin="00:26.400" end="00:28.500">silver</span>
      </p>
      <p begin="00:29.200" end="00:34.200" ttm:agent="v1">
        <span begin="00:29.200" end="00:29.900">这</span><span begin="00:29.900" end="00:30.600">夜</span><span begin="00:30.600" end="00:32.200">色</span><span begin="00:32.200" end="00:34.200">长鸣</span>
      </p>
    </div>
  </body>
</tt>`;

export const HANDOFF_TRANSLATION: string = `[00:01.00]6字4.5秒长音 · 自动发光验收
[00:06.00]右对齐对唱 + Tonight 跨段英文长音
[00:15.00]9~15秒间奏三点 · 重复句手动光效验收
[00:18.20]逐字扫光与连续膨胀曲线
[00:23.80]右对齐英文长音词浪过渡
[00:29.20]长音余韵与景深滚屏验收`;

export const BILINGUAL_SHOWCASE_TTML: string = `<?xml version="1.0" encoding="UTF-8"?>
<tt xmlns="http://www.w3.org/ns/ttml" xmlns:ttm="http://www.w3.org/ns/ttml#metadata">
  <body>
    <div>
      <p begin="00:00.800" end="00:04.200" ttm:agent="v1">
        <span begin="00:00.800" end="00:01.300">风</span><span begin="00:01.300" end="00:01.800">穿</span><span begin="00:01.800" end="00:02.300">过</span><span begin="00:02.300" end="00:02.800">玻</span><span begin="00:02.800" end="00:03.300">璃</span><span begin="00:03.300" end="00:03.800">窗</span><span begin="00:03.800" end="00:04.200">棂</span>
      </p>
      <p begin="00:04.800" end="00:09.200" ttm:agent="v1">
        <span begin="00:04.800" end="00:05.900">星</span><span begin="00:05.900" end="00:07.100">河</span><span begin="00:07.100" end="00:08.100">回</span><span begin="00:08.100" end="00:09.200">响</span>
      </p>
      <p begin="00:09.800" end="00:13.800" ttm:agent="v2">
        <span begin="00:09.800" end="00:10.700">Hold </span><span begin="00:10.700" end="00:11.600">me </span><span begin="00:11.600" end="00:13.800">Tonight</span>
      </p>
      <p begin="00:14.400" end="00:18.600" ttm:agent="v1">
        <span begin="00:14.400" end="00:16.800">Remember</span><span begin="00:16.800" end="00:17.600"> the </span><span begin="00:17.600" end="00:18.600">glow</span>
      </p>
      <p begin="00:24.200" end="00:28.800" ttm:agent="v1">
        <span begin="00:24.200" end="00:25.200">光</span><span begin="00:25.200" end="00:26.400">影</span><span begin="00:26.400" end="00:27.600">慢</span><span begin="00:27.600" end="00:28.800">慢</span>
      </p>
      <p begin="00:29.200" end="00:34.000" ttm:agent="v2">
        <span begin="00:29.200" end="00:30.600">night</span><span begin="00:30.600" end="00:32.200">ma</span><span begin="00:32.200" end="00:34.000">re</span>
      </p>
    </div>
  </body>
</tt>`;

export const BILINGUAL_TRANSLATION: string = `[00:00.80]7字超限行 · 仅流畅扫光微浮
[00:04.80]4字4.4秒 · 完整中文长音辉光
[00:09.80]Tonight 7字母长音词浪
[00:14.40]Remember 8字母自动不触发长音
[00:24.20]间奏三点展开与自动收回
[00:29.20]跨 span 英文整词换行测试`;

export class BuiltInDemoTracks {
  static all(): TrackItem[] {
    return [
      new TrackItem({
        id: 'local:handoff-ttml',
        rawId: 'handoff-ttml',
        backend: 'local',
        title: '微光靠近 · 引擎验收',
        artist: 'Lumia Lab',
        album: 'TTML 逐字交接验收辑',
        durationSec: 36.0,
        artworkUrl: 'demo://aurora',
        inlineLyricFormat: LyricFormat.TTML,
        inlineLyricContent: HANDOFF_TTML,
        inlineTranslationLrc: HANDOFF_TRANSLATION,
        manualGlowTrackKey: '["local","微光靠近 · 引擎验收","Glow Music Lab"]'
      }),
      new TrackItem({
        id: 'local:bilingual-wave',
        rawId: 'bilingual-wave',
        backend: 'local',
        title: '星河回响 · Beyond Seven',
        artist: 'Lumia Lab',
        album: 'Silk Wave 2.1 双语长音测试',
        durationSec: 36.0,
        artworkUrl: 'demo://crimson',
        inlineLyricFormat: LyricFormat.TTML,
        inlineLyricContent: BILINGUAL_SHOWCASE_TTML,
        inlineTranslationLrc: BILINGUAL_TRANSLATION,
        manualGlowTrackKey: '["local","星河回响 · Beyond Seven","Glow Music Lab"]'
      })
    ];
  }
}
