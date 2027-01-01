import { describe, expect, it } from '@ohos/hypium';
import {
  base64DecodeBytes,
  CascadeSpringScrollEngine,
  ChineseScriptMode,
  convertChineseScript,
  decodeKrcBase64,
  decodeQqQrcHex,
  detectDefaultChineseScript,
  DetectedChineseScript,
  encodeQqQrcBlocksForTest,
  EngineConfig,
  HANDOFF_TRANSLATION,
  HANDOFF_TTML,
  HttpRequestParams,
  HttpResponseResult,
  HttpTransport,
  inflateZlib,
  InMemoryJsonStorageAdapter,
  LongNoteEngine,
  LyricFormat,
  LyricMatcher,
  LyricParser,
  LyricRole,
  LyricSourcePref,
  LyricSweep,
  ManualGlowMark,
  ManualGlowResolver,
  NativeLyricsService,
  neteaseEapiEncryptHex,
  OrdinaryLiftSpring,
  paletteHexToRgb12,
  RawLyricPayload,
  SweepSpan
} from 'lumia_core';

const REAL_KRC_B64: string =
  'a3JjMTid6kGOA0J3Yb6EHB7jW1mQdtEM5F3pStlTN8x7pLRxWkX44T7cv/5aWr2tBKdiZIC7dox5QDFcUnNFoeLy6PHDgv66xl13JRBPapoVyvTpNN6h216of3NaniyF3Poj5UhQYZ1bdYo=';
const REAL_QRC_ZLIB_B64: string =
  'eNqLNtAxMjEwiH26ZI6GgY6ZgYHmi85NGkAazH45db+GoRGMs2OxhqEFlMMVbWQKZALlwHqBmoBqgSpwsbkAuPouHg==';

class RecordingLyricsTransport implements HttpTransport {
  requestedUrls: string[] = [];

  async request(params: HttpRequestParams): Promise<HttpResponseResult> {
    this.requestedUrls.push(params.url);

    // NetEase cloudsearch mock
    if (params.url.includes('cloudsearch/pc')) {
      return {
        statusCode: 200,
        bodyText:
          '{"code":200,"result":{"songs":[{"id":888001,"name":"夜色长鸣","ar":[{"name":"Lumia"}],"al":{"name":"微光"},"dt":210000}]}}',
        headers: {},
        setCookieLines: []
      };
    }

    // NetEase direct / eapi lyric mock (rich 6+ lines word-synced YRC + Chinese translation)
    if (params.url.includes('song/lyric')) {
      const yrcRows: string[] = [
        '[1000,3000](1000,600,0)微(1600,600,0)光(2200,800,0)慢(3000,1000,0)慢',
        '[4200,3000](4200,700,0)星(4900,700,0)海(5600,800,0)靠(6400,800,0)近',
        '[7500,3000](7500,700,0)夜(8200,700,0)色(8900,800,0)长(9700,800,0)鸣',
        '[11000,3000](11000,700,0)风(11700,700,0)穿(12400,800,0)过(13200,800,0)窗',
        '[14500,3000](14500,700,0)听(15200,700,0)见(15900,800,0)回(16700,800,0)响',
        '[18000,3000](18000,700,0)光(18700,700,0)影(19400,800,0)呼(20200,800,0)吸'
      ];
      const yrcJson = JSON.stringify(yrcRows.join('\n'));
      return {
        statusCode: 200,
        bodyText:
          `{"code":200,"yrc":{"lyric":${yrcJson}},"lrc":{"lyric":"[00:01.00]微光慢慢\\n[00:04.20]星海靠近"},"tlyric":{"lyric":"[00:01.00]微光译文"}}`,
        headers: {},
        setCookieLines: []
      };
    }

    return { statusCode: 404, bodyText: '{}', headers: {}, setCookieLines: [] };
  }
}

export default function lumiaPhase4Tests(): void {
  describe('LumiaPhase4Tests', () => {
    it('decodes_real_zlib_krc_and_qq_qrc_3des_and_eapi_aes128', 0, () => {
      // 1. Real dynamic-Huffman zlib + Kugou krc1 XOR
      const krc = decodeKrcBase64(REAL_KRC_B64);
      expect(krc !== undefined).assertTrue();
      expect((krc ?? '').includes('<0,500,0>微')).assertTrue();
      expect((krc ?? '').includes('微光靠近星海')).assertTrue();

      // 2. Real zlib + QQ QRC non-standard 3DES roundtrip
      const qrcZlib = base64DecodeBytes(REAL_QRC_ZLIB_B64);
      const plainInflated = inflateZlib(qrcZlib);
      expect(plainInflated !== undefined).assertTrue();
      const qrcHex = encodeQqQrcBlocksForTest(qrcZlib);
      const qrcDecoded = decodeQqQrcHex(qrcHex);
      expect(qrcDecoded !== undefined).assertTrue();
      expect((qrcDecoded ?? '').includes('夜(0,600)色(600,600)')).assertTrue();

      // 3. Convert QRC to YRC & LRC
      const yrc = NativeLyricsService.qrcToWordYrc(qrcDecoded ?? '');
      expect(yrc.includes('(0,600)夜(600,600)色')).assertTrue();
      const lineLrc = NativeLyricsService.qrcToLineLrc(qrcDecoded ?? '');
      expect(lineLrc.includes('[00:00.000]夜色长鸣')).assertTrue();

      // 4. NetEase EAPI AES-128-ECB deterministic uppercase hex (PKCS#7 block multiple of 32 hex chars)
      const cipherHex = neteaseEapiEncryptHex('/api/song/lyric/v1-test');
      expect(cipherHex.length % 32).assertEqual(0);
      expect(/^[0-9A-F]+$/.test(cipherHex)).assertTrue();
    });

    it('parses_ttml_duet_backing_yrc_krc_elrc_and_protects_japanese_kana', 0, () => {
      // TTML with v2 right-alignment, nested x-bg backing vocals, and translation LRC attach
      const ttml = `<?xml version="1.0" encoding="UTF-8"?>
<tt xmlns="http://www.w3.org/ns/ttml" xmlns:ttm="http://www.w3.org/ns/ttml#metadata">
  <body><div>
    <p begin="00:01.000" end="00:05.500" ttm:agent="v1">
      <span begin="00:01.000" end="00:05.500">微光慢慢靠近</span>
      <span ttm:role="x-bg" begin="00:03.000" end="00:05.000"><span begin="00:03.000" end="00:05.000">(和声微光)</span></span>
    </p>
    <p begin="00:06.000" end="00:09.000" ttm:agent="v2">
      <span begin="00:06.000" end="00:07.300">To</span><span begin="00:07.300" end="00:09.000">night</span>
      <span ttm:role="x-translation">今晚的微光</span>
    </p>
  </div></body>
</tt>`;
      const parsed = LyricParser.parseTtml(ttml);
      expect(parsed.length).assertEqual(3);
      expect(parsed[0].alignmentRight).assertFalse();
      expect(parsed[1].role).assertEqual(LyricRole.BACKING);
      expect(parsed[2].alignmentRight).assertTrue();
      expect(parsed[2].translation).assertEqual('今晚的微光');

      // Built-in handoff TTML + translation LRC attach
      const handoff = LyricParser.parseAuto(HANDOFF_TTML, LyricFormat.TTML);
      LyricParser.attachTranslationLrc(handoff, HANDOFF_TRANSLATION);
      expect(handoff.length).assertEqual(6);
      expect(handoff[0].translation.includes('长音')).assertTrue();

      // Enhanced LRC with [offset:-500]
      const elrc = '[offset:-500]\n[00:02.00]<00:02.00>Hel<00:02.50>lo <00:03.00>world\n';
      const elrcLines = LyricParser.parseLrc(elrc);
      expect(elrcLines.length).assertEqual(1);
      expect(elrcLines[0].startTime).assertClose(1.5, 0.01);
      expect(elrcLines[0].syllables.length).assertEqual(3);

      // Simplified <-> Traditional conversion & Japanese kana protection
      expect(convertChineseScript('微风听见梦想', ChineseScriptMode.TRADITIONAL)).assertEqual('微風聽見夢想');
      expect(convertChineseScript('微風聽見夢想', ChineseScriptMode.SIMPLIFIED)).assertEqual('微风听见梦想');
      expect(convertChineseScript('君の名は夢を見る', ChineseScriptMode.SIMPLIFIED, true)).assertEqual('君の名は夢を見る');
      expect(detectDefaultChineseScript('微風聽見夢想', LyricFormat.LRC)).assertEqual(DetectedChineseScript.TRADITIONAL);
    });

    it('enforces_edition_guard_monotonic_backfill_and_ttml_serialization', 0, () => {
      // Live vs Studio guard
      expect(LyricMatcher.hasMismatchedEditionTag('晴天', '叶惠美', '晴天 (Live)')).assertTrue();
      expect(LyricMatcher.hasMismatchedEditionTag('晴天 (Live)', '', '晴天 (Live)')).assertFalse();

      // Parse KRC -> serialize to TTML -> backfill O(L+T) monotonic Chinese translation
      const krcPayload: RawLyricPayload = {
        format: 'krc',
        content: '[1000,2500]<0,1200,0>Under <1200,1300,0>silver\n[4500,2500]<0,1200,0>Shining <1200,1300,0>night\n',
        translation: '',
        translationFormat: 'lrc',
        lineContent: '',
        romanization: '',
        language: 'en'
      };
      const parsed = LyricMatcher.parseFallbackLyrics(krcPayload, 30);
      expect(parsed !== undefined).assertTrue();
      expect(LyricMatcher.lyricsPrecision(parsed)).assertEqual(3);
      const ttml = LyricMatcher.structuredLyricsToTtml(parsed!);
      expect(LyricMatcher.ttmlIsSyllableSynced(ttml)).assertTrue();
      expect(LyricMatcher.ttmlHasTranslations(ttml)).assertFalse();

      const backfilled = LyricMatcher.backfillTtmlTranslationsFromLrc(
        ttml,
        '[00:01.10]在银光之下\n[00:04.40]闪耀的夜色\n'
      );
      expect(backfilled.attachedCount).assertEqual(2);
      expect(LyricMatcher.ttmlHasTranslations(backfilled.xml)).assertTrue();
    });

    it('races_only_allowed_lyric_providers_and_persists_disk_cache', 0, async () => {
      const transport = new RecordingLyricsTransport();
      const storage = new InMemoryJsonStorageAdapter();
      const service = new NativeLyricsService('/mem', transport, storage);

      // Only netease enabled: verify zero QQ/Kugou network calls
      const res1 = await service.resolveAutoLyrics(
        '夜色长鸣',
        'Lumia',
        '微光',
        210,
        'ne:888001',
        '',
        {
          sourcePref: LyricSourcePref.AUTO,
          lyricProviders: ['netease'],
          autoBackfillTranslation: false
        }
      );
      expect(res1.found).assertTrue();
      expect(res1.syllableSynced === true).assertTrue();
      expect(res1.fromCache === false).assertTrue();
      const touchedQqOrKg = transport.requestedUrls.some((u: string) => u.includes('qq.com') || u.includes('kugou.com'));
      expect(touchedQqOrKg).assertFalse();

      // Second lookup hits cache with zero extra network calls
      const prevCount = transport.requestedUrls.length;
      const res2 = await service.resolveAutoLyrics(
        '夜色长鸣',
        'Lumia',
        '微光',
        210,
        'ne:888001',
        '',
        {
          sourcePref: LyricSourcePref.AUTO,
          lyricProviders: ['netease'],
          autoBackfillTranslation: false
        }
      );
      expect(res2.found).assertTrue();
      expect(res2.fromCache === true).assertTrue();
      expect(transport.requestedUrls.length).assertEqual(prevCount);
    });

    it('evaluates_120hz_sweep_long_note_thresholds_manual_glow_and_cascade_spring', 0, () => {
      // 1. 4-tier Apple featherFactor
      expect(LyricSweep.featherFactor(true, 5, false, 5)).assertClose(1.0, 0.001);
      expect(LyricSweep.featherFactor(false, 2, false, 2)).assertClose(0.5, 0.001);
      expect(LyricSweep.featherFactor(false, 6, true, 2)).assertClose(0.25, 0.001);
      expect(LyricSweep.featherFactor(false, 6, false, 4)).assertClose(0.12, 0.001);

      const spans: SweepSpan[] = [
        {
          rowIndex: 0, startTime: 1.0, endTime: 2.0, startX: 24, endX: 124,
          wordLength: 4, syllableTextCount: 4, hasNextSyllableInWord: false, isWordEnd: true, glyphCount: 1
        }
      ];
      const sweep = LyricSweep.build(spans, 30.0);
      sweep.update(1.5);
      expect(sweep.runs[0].frontX > 24 && sweep.runs[0].frontX < 156).assertTrue();

      // 2. Ordinary lift spring monotonic convergence
      const liftSpring = new OrdinaryLiftSpring();
      for (let i = 0; i < 120; i++) {
        liftSpring.step(1.0, 1.0 / 120.0);
      }
      expect(liftSpring.value > 0.92).assertTrue();

      // 3. LongNoteEngine thresholds (6-char 4.5s ZH triggers; 8-letter EN "Remember" does not; manual glow overrides)
      const cfg = EngineConfig.createDefault();
      const handoff = LyricParser.parseAuto(HANDOFF_TTML, LyricFormat.TTML);
      const groups0 = LongNoteEngine.analyzeLine(handoff[0], cfg, new Map());
      expect(groups0.length > 0 && groups0[0].isLongNote).assertTrue();
      const evalActive = LongNoteEngine.evaluate(groups0[0], 3.5, cfg);
      expect(evalActive.scale > 1.02).assertTrue();
      expect(evalActive.glowStrength > 0.2).assertTrue();

      // Manual glow promotes short line
      const marks: ManualGlowMark[] = [new ManualGlowMark('text:微光慢慢靠近', '靠近')];
      const resolved = ManualGlowResolver.resolveSyllables(handoff, marks);
      expect(resolved.size >= 2).assertTrue();

      // 4. Cascade spring & interlude 3-dot detection (9s..15s gap in HANDOFF_TTML)
      const ys: number[] = [36, 120, 240, 330, 420, 510];
      const interlude = CascadeSpringScrollEngine.computeInterlude(handoff, ys, 12.0);
      expect(interlude.visible).assertTrue();
      expect(interlude.alpha > 0.5).assertTrue();

      const engine = new CascadeSpringScrollEngine();
      engine.reset(ys, 700, 1000, 36, 560);
      engine.step(2, ys, 0.5, true, 1.0 / 120.0, 1.0, cfg);
      expect(engine.states.length).assertEqual(6);

      // 5. Palette RGB12 helper for NDK GLES3 shader
      const rgb12 = paletteHexToRgb12(['#13203A', '#1F3A5C', '#1C254A', '#2E2352']);
      expect(rgb12.length).assertEqual(12);
    });
  });
}
