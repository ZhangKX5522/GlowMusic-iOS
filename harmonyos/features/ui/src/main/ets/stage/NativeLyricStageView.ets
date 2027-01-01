import { displaySync } from '@kit.ArkGraphics2D';
import { image } from '@kit.ImageKit';
import lumiaStageNative from 'liblumia_stage.so';
import {
  CascadeSpringScrollEngine,
  defaultHttpTransport,
  getStageRenderMetrics,
  HapticsManager,
  LangTag,
  LongNoteConstants,
  LongNoteEngine,
  LongNoteGroup,
  LyricLine,
  LyricRole,
  LyricSweep,
  monotonicTimeSec,
  OrdinaryLiftSpring,
  paletteHexToRgb12,
  PlayerLayout,
  PlayerStore,
  resolveManualGlowsForLines,
  StageRendererBackend,
  SweepSpan
} from 'lumia_core';

interface PlacedSyllable {
  syllableIndex: number;
  text: string;
  rowIndex: number;
  x: number;
  yOffset: number;
  width: number;
  fontSize: number;
  groupIndex: number;
  spanIndex: number;
}

interface PlacedTranslationRow {
  text: string;
  yOffset: number;
}

interface LaidOutLyricLine {
  line: LyricLine;
  docY: number;
  height: number;
  fontSize: number;
  lineHeight: number;
  syllables: PlacedSyllable[];
  translationRows: PlacedTranslationRow[];
  groups: LongNoteGroup[];
  sweep: LyricSweep;
  liftSprings: OrdinaryLiftSpring[];
}

/**
 * 原生高刷 120Hz GPU 流体背景 + 逐字歌词舞台：
 * - 底层：`OH_NativeXComponent` + `liblumia_stage.so`（C++20 OpenGL ES 3.0 四层封面旋转流体 + Dual-Kawase 模糊 + Pinch 扭曲 + `OH_DisplaySoloist` 智能变频 120/60/30/10Hz）
 * - 顶层：`@kit.ArkGraphics2D` `displaySync` 120Hz 驱动的高刷 `Canvas` 逐字扫光舞台：
 *   - 30pt 线性羽化扫光 + 四档 `featherFactor` + Apple 5pt 紧致轮廓外光（Bloom）
 *   - 中文/英文长音整词弹簧膨胀（1.14×）与上浮 + 退光余韵 + 手动长音高光覆盖
 *   - 50ms 逐行级联波浪弹簧滚动 + 景深 DoF 梯度 + 对唱左右对齐 + 和声缩小排版 + 间奏三点呼吸
 *   - 触摸上下滑词（惯性 + 3s 自动归位）与点选任意行即时跳转起播。
 */
@ComponentV2
export struct NativeLyricStageView {
  @Param @Require store: PlayerStore;
  @Param isScrubbing: boolean = false;
  @Param scrubPosSec: number = 0;
  @Param topInsetVp: number = 96;
  @Param bottomInsetVp: number = 178;
  @Event onSeekToLine: (timeSec: number) => void = () => {};
  @Event onTapEmptyStage: () => void = () => {};

  private readonly surfaceId: string = 'lumia_main_fluid_stage';
  private readonly canvasSettings: RenderingContextSettings = new RenderingContextSettings(true);
  private readonly canvasCtx: CanvasRenderingContext2D = new CanvasRenderingContext2D(this.canvasSettings);

  private vsync?: displaySync.DisplaySync;
  private scrollEngine: CascadeSpringScrollEngine = new CascadeSpringScrollEngine();
  private laidOutLines: LaidOutLyricLine[] = [];
  private lineLayoutYs: number[] = [];

  private canvasWidthVp: number = 0;
  private canvasHeightVp: number = 0;
  private lastLayoutSig: string = '';
  private lastPaletteSig: string = '';
  private lastConfigSig: string = '';
  private lastArtworkUrl: string = '';
  private lastFpsKey: string = '';
  private lastFramePerfSec: number = 0;
  private panLastOffsetY: number = 0;

  aboutToAppear(): void {
    this.syncNativeConfigAndPalette();
    this.ensureArtworkUploaded();
    this.startDisplaySync();
  }

  aboutToDisappear(): void {
    this.stopDisplaySync();
  }

  private startDisplaySync(): void {
    this.stopDisplaySync();
    try {
      const ds = displaySync.create();
      const metrics = getStageRenderMetrics(this.store.stageRenderProfile);
      ds.setExpectedFrameRateRange({
        min: 30,
        max: metrics.activeFps,
        expected: metrics.activeFps
      });
      ds.on('frame', (_info: displaySync.IntervalInfo) => {
        this.onStageFrame();
      });
      ds.start();
      this.vsync = ds;
    } catch {
      // Previewer/ohosTest fallback — ignore
    }
  }

  private stopDisplaySync(): void {
    if (this.vsync !== undefined) {
      try {
        this.vsync.stop();
      } catch {
        // ignore
      }
      this.vsync = undefined;
    }
  }

  private syncNativeConfigAndPalette(): void {
    const cfg = this.store.engineConfig;
    const isLyrics = this.store.playerLayout === PlayerLayout.LYRICS;
    const cfgSig = `${cfg.scrimStrength.toFixed(2)}|${cfg.bgSaturation.toFixed(2)}|${cfg.bgDepthContrast.toFixed(2)}|${isLyrics ? 1 : 0}`;
    if (cfgSig !== this.lastConfigSig) {
      this.lastConfigSig = cfgSig;
      try {
        lumiaStageNative.updateStageConfig(
          this.surfaceId,
          cfg.scrimStrength,
          cfg.bgSaturation,
          cfg.bgDepthContrast,
          isLyrics ? 1.0 : 0.0
        );
      } catch {
        // native lib fallback
      }
    }

    const palSig = this.store.activePalette.colors.join(',');
    if (palSig !== this.lastPaletteSig) {
      this.lastPaletteSig = palSig;
      try {
        lumiaStageNative.updateStagePalette(this.surfaceId, paletteHexToRgb12(this.store.activePalette.colors));
      } catch {
        // ignore
      }
    }

    const metrics = getStageRenderMetrics(this.store.stageRenderProfile);
    const fpsKey = `${metrics.activeFps}|${metrics.idleFps}|${this.store.isPlaying ? 1 : 0}|${isLyrics ? 1 : 0}|${this.scrollEngine.isBrowsing ? 1 : 0}`;
    if (fpsKey !== this.lastFpsKey) {
      this.lastFpsKey = fpsKey;
      let targetFps = metrics.idleFps;
      let minFps = Math.max(8, metrics.idleFps);
      if (isLyrics && (this.store.isPlaying || this.scrollEngine.isBrowsing || this.isScrubbing)) {
        targetFps = metrics.activeFps;
        minFps = Math.min(60, targetFps);
      } else if (this.store.isPlaying) {
        targetFps = Math.min(30, metrics.activeFps);
        minFps = 20;
      }
      try {
        lumiaStageNative.setStageFrameRate(this.surfaceId, minFps, targetFps, targetFps);
        if (this.vsync !== undefined) {
          this.vsync.setExpectedFrameRateRange({ min: minFps, max: targetFps, expected: targetFps });
        }
      } catch {
        // ignore
      }
    }
  }

  private ensureArtworkUploaded(): void {
    const url = this.store.currentTrack?.artworkUrl ?? '';
    if (url === this.lastArtworkUrl) { return; }
    this.lastArtworkUrl = url;
    if (!url.startsWith('http://') && !url.startsWith('https://')) {
      return;
    }
    void this.fetchAndUploadArtworkTexture(url);
  }

  private async fetchAndUploadArtworkTexture(url: string): Promise<void> {
    try {
      const headers: Record<string, string> = {};
      if (url.includes('hdslb.com') || url.includes('bilibili.com')) {
        headers['Referer'] = 'https://www.bilibili.com/';
      }
      const resp = await defaultHttpTransport.request({
        url,
        method: 'GET',
        headers,
        timeoutMs: 8000
      });
      if (resp.statusCode < 200 || resp.statusCode >= 300 || resp.bodyBytes === undefined || resp.bodyBytes.byteLength === 0) {
        return;
      }
      const buf = resp.bodyBytes.buffer.slice(resp.bodyBytes.byteOffset, resp.bodyBytes.byteOffset + resp.bodyBytes.byteLength);
      const source = image.createImageSource(buf);
      const pm = await source.createPixelMap({
        desiredSize: { width: 128, height: 128 },
        desiredPixelFormat: image.PixelMapFormat.RGBA_8888
      });
      const info = await pm.getImageInfo();
      const rgbaBuf = new ArrayBuffer(info.size.width * info.size.height * 4);
      await pm.readPixelsToBuffer(rgbaBuf);
      void pm.release();
      void source.release();

      if (this.lastArtworkUrl === url) {
        lumiaStageNative.updateStageArtwork(this.surfaceId, info.size.width, info.size.height, rgbaBuf, false);
      }
    } catch {
      // Keep palette velvet fallback smoothly on artwork fetch error
    }
  }

  private ensureLayoutFresh(): void {
    if (this.canvasWidthVp <= 10 || this.canvasHeightVp <= 10) { return; }
    const lines = this.store.parsedLyrics;
    const cfg = this.store.engineConfig;
    const sig = `${this.store.lyricRevision}|${Math.round(this.canvasWidthVp)}x${Math.round(this.canvasHeightVp)}|${this.store.showTranslation ? 1 : 0}|${cfg.zhTriggerMode}|${cfg.zhBaseDurationSec.toFixed(2)}|${cfg.enWordDurationSec.toFixed(2)}|${this.store.manualGlowRevision}`;
    if (sig === this.lastLayoutSig) { return; }
    this.lastLayoutSig = sig;
    this.rebuildLineLayout(lines);
  }

  private rebuildLineLayout(lines: LyricLine[]): void {
    const ctx = this.canvasCtx;
    const padX = 24;
    const maxLineW = Math.max(160, this.canvasWidthVp - padX * 2);
    const manualGlows = resolveManualGlowsForLines(lines, this.store.currentTrackManualGlows());
    const cfg = this.store.engineConfig;

    const laidOut: LaidOutLyricLine[] = [];
    const ys: number[] = [];
    let cursorY = 36;

    for (let i = 0; i < lines.length; i++) {
      const line = lines[i];
      const isBg = line.role === LyricRole.BACKING;
      const fontSize = isBg ? 20 : (this.canvasWidthVp >= 520 ? 32 : 27);
      const lineHeight = Math.round(fontSize * 1.32);
      ctx.font = `700 ${fontSize}vp sans-serif`;

      const groups = LongNoteEngine.analyzeLine(line, cfg, manualGlows);
      const sylToGroup = new Map<number, number>();
      for (let g = 0; g < groups.length; g++) {
        for (let k = 0; k < groups[g].syllableIndices.length; k++) {
          sylToGroup.set(groups[g].syllableIndices[k], g);
        }
      }

      // 按词块整词换行（跨 span 英文单词绝不从中间断开）
      const placed: PlacedSyllable[] = [];
      const rowWidths: number[] = [];
      let rowIdx = 0;
      let curX = 0;

      for (let g = 0; g < groups.length; g++) {
        const grp = groups[g];
        let grpWidth = 0;
        const widths: number[] = [];
        for (let k = 0; k < grp.syllableIndices.length; k++) {
          const s = line.syllables[grp.syllableIndices[k]];
          const drawTxt = s.text + (s.hasTrailingSpace ? ' ' : '');
          const w = Math.max(4, ctx.measureText(drawTxt).width);
          widths.push(w);
          grpWidth += w;
        }

        if (curX > 0 && curX + grpWidth > maxLineW && grpWidth <= maxLineW) {
          rowWidths.push(curX);
          rowIdx += 1;
          curX = 0;
        }

        for (let k = 0; k < grp.syllableIndices.length; k++) {
          const sIdx = grp.syllableIndices[k];
          const s = line.syllables[sIdx];
          const drawTxt = s.text + (s.hasTrailingSpace ? ' ' : '');
          const w = widths[k];
          if (curX > 0 && curX + w > maxLineW) {
            rowWidths.push(curX);
            rowIdx += 1;
            curX = 0;
          }
          placed.push({
            syllableIndex: sIdx,
            text: drawTxt,
            rowIndex: rowIdx,
            x: curX,
            yOffset: rowIdx * lineHeight,
            width: w,
            fontSize,
            groupIndex: g,
            spanIndex: placed.length
          });
          curX += w;
        }
      }
      rowWidths.push(curX);

      // 右对齐对唱行（v2）逐视觉行对齐到右侧边缘
      if (line.alignmentRight) {
        for (let p = 0; p < placed.length; p++) {
          const rw = rowWidths[placed[p].rowIndex] ?? 0;
          placed[p].x = padX + Math.max(0, maxLineW - rw) + placed[p].x;
        }
      } else {
        for (let p = 0; p < placed.length; p++) {
          placed[p].x = padX + placed[p].x;
        }
      }

      // 构建 SweepSpans（1:1 对齐 Apple 四档羽化 + 词间桥接）
      const spans: SweepSpan[] = [];
      for (let p = 0; p < placed.length; p++) {
        const ps = placed[p];
        const syl = line.syllables[ps.syllableIndex];
        const grp = groups[ps.groupIndex];
        const nextSameGrp = p + 1 < placed.length && placed[p + 1].groupIndex === ps.groupIndex;
        spans.push({
          rowIndex: ps.rowIndex,
          startTime: syl.startTime,
          endTime: syl.endTime,
          startX: ps.x,
          endX: ps.x + ps.width,
          wordLength: Math.max(1, grp.charCount),
          syllableTextCount: Math.max(1, syl.text.trim().length),
          hasNextSyllableInWord: nextSameGrp,
          isWordEnd: !nextSameGrp,
          glyphCount: 1
        });
      }

      const bodyHeight = (rowIdx + 1) * lineHeight;
      const transRows: PlacedTranslationRow[] = [];
      let totalHeight = bodyHeight;

      if (this.store.showTranslation && line.translation.length > 0) {
        const trFontSize = isBg ? 13 : 15;
        const trLineH = Math.round(trFontSize * 1.38);
        ctx.font = `500 ${trFontSize}vp sans-serif`;
        const wrapped = this.wrapSimpleText(line.translation, maxLineW);
        let trY = bodyHeight + 6;
        for (let t = 0; t < wrapped.length; t++) {
          transRows.push({ text: wrapped[t], yOffset: trY });
          trY += trLineH;
        }
        totalHeight = trY;
      }

      const liftSprings: OrdinaryLiftSpring[] = [];
      for (let p = 0; p < placed.length; p++) {
        liftSprings.push(new OrdinaryLiftSpring());
      }

      ys.push(cursorY);
      laidOut.push({
        line,
        docY: cursorY,
        height: totalHeight,
        fontSize,
        lineHeight,
        syllables: placed,
        translationRows: transRows,
        groups,
        sweep: LyricSweep.build(spans, LongNoteConstants.LYRIC_SWEEP_FEATHER_PT),
        liftSprings
      });

      const nextLine = i + 1 < lines.length ? lines[i + 1] : undefined;
      const extraInterludeSpace = (nextLine !== undefined && nextLine.startTime - line.endTime >= 3.8) ? 38 : 0;
      cursorY += totalHeight + (isBg ? 18 : 28) + extraInterludeSpace;
    }

    this.laidOutLines = laidOut;
    this.lineLayoutYs = ys;
    const totalH = Math.max(this.canvasHeightVp, cursorY + this.canvasHeightVp * 0.55);
    this.scrollEngine.setAnchorYRatio(0.28);
    this.scrollEngine.reset(ys, this.canvasHeightVp, totalH, ys.length > 0 ? ys[0] : 36, cursorY);

    const activeIdx = this.findActiveLineIndex(this.currentClockSec());
    if (activeIdx >= 0) {
      this.scrollEngine.snapToActiveLine(activeIdx, ys, cfg);
    }
  }

  private wrapSimpleText(text: string, maxW: number): string[] {
    const out: string[] = [];
    let cur = '';
    for (let i = 0; i < text.length; i++) {
      const ch = text.charAt(i);
      const cand = cur + ch;
      if (cur.length > 0 && this.canvasCtx.measureText(cand).width > maxW) {
        out.push(cur);
        cur = ch;
      } else {
        cur = cand;
      }
    }
    if (cur.length > 0) { out.push(cur); }
    return out;
  }

  private currentClockSec(): number {
    if (this.isScrubbing) { return this.scrubPosSec; }
    return this.store.progressAnchor.interpolatedTime(monotonicTimeSec());
  }

  private findActiveLineIndex(nowSec: number): number {
    const lines = this.laidOutLines;
    if (lines.length === 0) { return -1; }
    // 提前预滚窗口，对齐 Apple 换行前导量
    const leadSec = 0.24;
    let active = 0;
    for (let i = 0; i < lines.length; i++) {
      if (nowSec + leadSec >= lines[i].line.startTime) {
        active = i;
      } else {
        break;
      }
    }
    return active;
  }

  private onStageFrame(): void {
    const nowPerf = monotonicTimeSec();
    const dt = this.lastFramePerfSec > 0 ? Math.max(0.001, Math.min(0.05, nowPerf - this.lastFramePerfSec)) : 1.0 / 60.0;
    this.lastFramePerfSec = nowPerf;

    this.syncNativeConfigAndPalette();
    this.ensureArtworkUploaded();

    // 温和呼吸包络推送给 NDK OpenGL ES 流体层（播放态律动、暂停平滑归零）
    try {
      if (this.store.isPlaying) {
        const bass = 0.26 + 0.20 * Math.sin(nowPerf * 2.1) * Math.sin(nowPerf * 2.1);
        const mid = 0.22 + 0.16 * Math.cos(nowPerf * 3.1 + 0.6) * Math.cos(nowPerf * 3.1 + 0.6);
        const hi = 0.16 + 0.14 * Math.sin(nowPerf * 4.7 + 1.2) * Math.sin(nowPerf * 4.7 + 1.2);
        lumiaStageNative.setStageAudioLevels(this.surfaceId, bass, mid, hi);
      } else {
        lumiaStageNative.setStageAudioLevels(this.surfaceId, 0.0, 0.0, 0.0);
      }
    } catch {
      // ignore
    }

    if (this.store.playerLayout !== PlayerLayout.LYRICS) {
      return;
    }

    this.ensureLayoutFresh();
    this.renderLyricsCanvas(dt, nowPerf);
  }

  private renderLyricsCanvas(dt: number, nowPerf: number): void {
    const ctx = this.canvasCtx;
    const w = this.canvasWidthVp;
    const h = this.canvasHeightVp;
    if (w <= 10 || h <= 10) { return; }

    ctx.clearRect(0, 0, w, h);

    const laidOut = this.laidOutLines;
    if (laidOut.length === 0) {
      this.drawEmptyStatus(ctx, w, h);
      return;
    }

    const nowSec = this.currentClockSec();
    const activeIdx = Math.max(0, this.findActiveLineIndex(nowSec));
    const prevEnd = activeIdx > 0 ? laidOut[activeIdx - 1].line.endTime : 0;
    const gapSec = Math.max(0, laidOut[activeIdx].line.startTime - prevEnd);
    const cfg = this.store.engineConfig;

    this.scrollEngine.isScrubbing = this.isScrubbing;
    this.scrollEngine.step(activeIdx, this.lineLayoutYs, gapSec, true, dt, nowPerf, cfg);

    // 计算间奏三点呼吸指示器
    const interlude = CascadeSpringScrollEngine.computeInterlude(
      this.store.parsedLyrics,
      this.lineLayoutYs,
      nowSec
    );

    const scrollDelta = this.scrollEngine.states.length > 0 && this.lineLayoutYs.length > 0
      ? this.lineLayoutYs[0] - this.scrollEngine.states[0].y
      : 0;

    if (interlude.visible) {
      const screenY = interlude.docY - scrollDelta;
      if (screenY > -30 && screenY < h + 30) {
        this.drawInterludeDots(ctx, 34, screenY, interlude.alpha, interlude.dotScales, interlude.dotAlphas);
      }
    }

    const highlightHex: string = this.store.activePalette.accentHex;
    const maxGlowBlur = Math.max(2, cfg.bloomRadius * 2.2);

    // 逐行绘制可视区内的歌词
    for (let i = 0; i < laidOut.length; i++) {
      const item = laidOut[i];
      const st = this.scrollEngine.states[i];
      if (st === undefined) { continue; }
      const screenY = st.y;
      if (screenY + item.height < -60 || screenY > h + 60) {
        continue;
      }

      const line = item.line;
      const isLineActive = nowSec >= line.startTime - 0.14 && nowSec <= line.endTime + 0.45;
      const isSungPast = nowSec > line.endTime + 0.45;
      const isActiveFocus = i === activeIdx && !this.scrollEngine.isBrowsing;

      // 推进该行扫光前缘
      item.sweep.update(nowSec);

      ctx.save();
      const pivotX = line.alignmentRight ? (w - 24) : 24;
      const pivotY = screenY + item.height * 0.5;
      const combinedScale = st.scale * st.pressScale;
      if (Math.abs(combinedScale - 1.0) > 0.001) {
        ctx.translate(pivotX, pivotY);
        ctx.scale(combinedScale, combinedScale);
        ctx.translate(-pivotX, -pivotY);
      }

      // 点按圆角高亮底板 (Apple highlightView 16pt 圆角 8% 白底)
      if (st.pressFade > 0.01) {
        ctx.fillStyle = `rgba(255, 255, 255, ${(0.10 * st.pressFade).toFixed(3)})`;
        this.fillRoundedRect(ctx, 14, screenY - 8, w - 28, item.height + 16, 16);
      }

      // 非当前行景深轻柔模糊（保护 120Hz 流畅度：仅在非极高负载且 blur > 0.6 时使用轻度 alpha + 阴影柔化）
      const baseAlpha = isActiveFocus ? 0.42 : Math.max(0.16, Math.min(0.68, st.opacity));
      const litAlpha = isActiveFocus ? 0.98 : Math.max(0.24, Math.min(0.85, st.opacity + 0.18));

      ctx.font = `700 ${item.fontSize}vp sans-serif`;
      ctx.textBaseline = 'top';

      // 逐音节绘制（30pt 线性羽化扫光 + 长音整词膨胀 + Apple 5pt 紧致 Bloom 外光）
      for (let p = 0; p < item.syllables.length; p++) {
        const ps = item.syllables[p];
        const syl = line.syllables[ps.syllableIndex];
        const grp = item.groups[ps.groupIndex];
        const runIdx = item.sweep.spanRunIndices[ps.spanIndex] ?? 0;
        const run = item.sweep.runs[runIdx];
        const frontX = run !== undefined ? run.frontX : ps.x - 40;

        // 普通音节物理抬升弹簧（与长音叠加）
        const sylStarted = isLineActive && nowSec >= syl.startTime;
        const liftTarget = sylStarted ? 1.0 : 0.0;
        item.liftSprings[p].step(liftTarget, dt);
        let liftPx = item.liftSprings[p].value * LongNoteConstants.SETTLED_LIFT_PX;

        let wordScale = 1.0;
        let glowStrength = 0.0;
        if (grp !== undefined && grp.isLongNote) {
          const evalLn = LongNoteEngine.evaluate(grp, nowSec, cfg);
          wordScale = evalLn.scale;
          liftPx = Math.max(liftPx, evalLn.liftPx);
          glowStrength = evalLn.glowStrength;
        }

        const drawX = ps.x;
        const drawY = screenY + ps.yOffset - liftPx;

        ctx.save();
        if (wordScale > 1.002) {
          const cx = drawX + ps.width * 0.5;
          const cy = drawY + item.fontSize * 0.55;
          ctx.translate(cx, cy);
          ctx.scale(wordScale, wordScale);
          ctx.translate(-cx, -cy);
        }

        // Apple 轮廓外光（Bloom）：仅在活跃长音或当前扫过词段触发，紧致 5pt 轮廓光晕
        if (glowStrength > 0.03 && cfg.bloomIntensity > 0.01) {
          ctx.shadowBlur = maxGlowBlur * (0.45 + 0.55 * glowStrength);
          const glowAlpha = Math.min(0.92, glowStrength * cfg.bloomIntensity * 1.45);
          ctx.shadowColor = cfg.bloomTintMix > 0.25
            ? this.hexWithAlpha(highlightHex, glowAlpha)
            : `rgba(255, 255, 255, ${glowAlpha.toFixed(3)})`;
        } else if (st.blur > 1.2 && !this.scrollEngine.isBrowsing) {
          // 柔和景深漫散射替代重度全屏滤镜，确保 120Hz 零掉帧
          ctx.shadowBlur = Math.min(8, st.blur * 1.4);
          ctx.shadowColor = `rgba(255, 255, 255, ${(baseAlpha * 0.45).toFixed(3)})`;
        } else {
          ctx.shadowBlur = 0;
          ctx.shadowColor = 'rgba(0,0,0,0)';
        }

        if (isLineActive || isActiveFocus) {
          const feather = item.sweep.feather;
          const leftEdge = frontX - feather;
          if (frontX <= drawX) {
            ctx.fillStyle = `rgba(255, 255, 255, ${baseAlpha.toFixed(3)})`;
          } else if (leftEdge >= drawX + ps.width) {
            ctx.fillStyle = `rgba(255, 255, 255, ${litAlpha.toFixed(3)})`;
          } else {
            const grad = ctx.createLinearGradient(leftEdge, drawY, frontX, drawY);
            grad.addColorStop(0.0, `rgba(255, 255, 255, ${litAlpha.toFixed(3)})`);
            grad.addColorStop(1.0, `rgba(255, 255, 255, ${baseAlpha.toFixed(3)})`);
            ctx.fillStyle = grad;
          }
        } else if (isSungPast) {
          ctx.fillStyle = `rgba(255, 255, 255, ${baseAlpha.toFixed(3)})`;
        } else {
          ctx.fillStyle = `rgba(255, 255, 255, ${baseAlpha.toFixed(3)})`;
        }

        ctx.fillText(ps.text, drawX, drawY);
        ctx.restore();
      }

      // 翻译子行
      if (item.translationRows.length > 0 && this.store.showTranslation) {
        const trFontSize = line.role === LyricRole.BACKING ? 13 : 15;
        ctx.font = `500 ${trFontSize}vp sans-serif`;
        ctx.shadowBlur = 0;
        ctx.shadowColor = 'rgba(0,0,0,0)';
        const trAlpha = isActiveFocus ? 0.78 : Math.max(0.14, st.opacity * 0.72);
        ctx.fillStyle = `rgba(255, 255, 255, ${trAlpha.toFixed(3)})`;
        ctx.textAlign = line.alignmentRight ? 'right' : 'left';
        const trX = line.alignmentRight ? (w - 24) : 24;
        for (let t = 0; t < item.translationRows.length; t++) {
          ctx.fillText(item.translationRows[t].text, trX, screenY + item.translationRows[t].yOffset);
        }
        ctx.textAlign = 'left';
      }

      ctx.restore();
    }

    // 上下边缘平滑透明渐隐蒙版（destination-in），让歌词丝滑融进顶栏与底控
    ctx.save();
    ctx.globalCompositeOperation = 'destination-in';
    const maskGrad = ctx.createLinearGradient(0, 0, 0, h);
    maskGrad.addColorStop(0.0, 'rgba(255, 255, 255, 0.0)');
    maskGrad.addColorStop(0.09, 'rgba(255, 255, 255, 1.0)');
    maskGrad.addColorStop(0.86, 'rgba(255, 255, 255, 1.0)');
    maskGrad.addColorStop(1.0, 'rgba(255, 255, 255, 0.0)');
    ctx.fillStyle = maskGrad;
    ctx.fillRect(0, 0, w, h);
    ctx.restore();
  }

  private drawEmptyStatus(ctx: CanvasRenderingContext2D, w: number, h: number): void {
    ctx.save();
    ctx.textAlign = 'center';
    ctx.textBaseline = 'middle';
    ctx.font = '600 17vp sans-serif';
    ctx.fillStyle = 'rgba(255, 255, 255, 0.72)';
    const status = this.store.lyricStatusText.length > 0 ? this.store.lyricStatusText : '暂无歌词';
    ctx.fillText(status, w * 0.5, h * 0.44);
    ctx.restore();
  }

  private drawInterludeDots(
    ctx: CanvasRenderingContext2D,
    startX: number,
    centerY: number,
    alpha: number,
    scales: [number, number, number],
    alphas: [number, number, number]
  ): void {
    ctx.save();
    for (let d = 0; d < 3; d++) {
      const cx = startX + d * 18;
      const r = 4.6 * scales[d];
      const a = Math.max(0, Math.min(1, alpha * alphas[d]));
      ctx.beginPath();
      ctx.arc(cx, centerY, r, 0, Math.PI * 2);
      ctx.fillStyle = `rgba(255, 255, 255, ${a.toFixed(3)})`;
      ctx.fill();
    }
    ctx.restore();
  }

  private fillRoundedRect(
    ctx: CanvasRenderingContext2D,
    x: number,
    y: number,
    w: number,
    h: number,
    r: number
  ): void {
    const rr = Math.min(r, w * 0.5, h * 0.5);
    ctx.beginPath();
    ctx.moveTo(x + rr, y);
    ctx.lineTo(x + w - rr, y);
    ctx.arcTo(x + w, y, x + w, y + rr, rr);
    ctx.lineTo(x + w, y + h - rr);
    ctx.arcTo(x + w, y + h, x + w - rr, y + h, rr);
    ctx.lineTo(x + rr, y + h);
    ctx.arcTo(x, y + h, x, y + h - rr, rr);
    ctx.lineTo(x, y + rr);
    ctx.arcTo(x, y, x + rr, y, rr);
    ctx.closePath();
    ctx.fill();
  }

  private hexWithAlpha(hex: string, alpha: number): string {
    const clean = hex.startsWith('#') ? hex.substring(1) : hex;
    let r = 255;
    let g = 255;
    let b = 255;
    if (clean.length === 6) {
      r = parseInt(clean.substring(0, 2), 16) || 255;
      g = parseInt(clean.substring(2, 4), 16) || 255;
      b = parseInt(clean.substring(4, 6), 16) || 255;
    } else if (clean.length === 8) {
      r = parseInt(clean.substring(2, 4), 16) || 255;
      g = parseInt(clean.substring(4, 6), 16) || 255;
      b = parseInt(clean.substring(6, 8), 16) || 255;
    }
    return `rgba(${r}, ${g}, ${b}, ${Math.max(0, Math.min(1, alpha)).toFixed(3)})`;
  }

  private handleTapAt(localY: number): void {
    const laidOut = this.laidOutLines;
    const states = this.scrollEngine.states;
    const nowPerf = monotonicTimeSec();
    for (let i = 0; i < laidOut.length && i < states.length; i++) {
      const top = states[i].y - 10;
      const bottom = states[i].y + laidOut[i].height + 10;
      if (localY >= top && localY <= bottom) {
        HapticsManager.tap();
        this.scrollEngine.notifyLineTapped(i, nowPerf);
        this.onSeekToLine(laidOut[i].line.startTime);
        return;
      }
    }
    this.onTapEmptyStage();
  }

  private fallbackGradientStops(): [ResourceColor, number][] {
    const cols = this.store.activePalette.colors;
    const c0 = cols.length > 0 ? cols[0] : '#1A1C30';
    const c1 = cols.length > 1 ? cols[1] : '#2C2144';
    const c2 = cols.length > 4 ? cols[4] : '#0E1018';
    return [[c0, 0.0], [c1, 0.48], [c2, 1.0]];
  }

  build() {
    Stack() {
      // 回退渐变底色（GPU Surface 未就绪瞬间或测试环境兜底）
      Column()
        .width('100%')
        .height('100%')
        .linearGradient({
          angle: 155,
          colors: this.fallbackGradientStops()
        })

      // 底层：C++20 NDK OpenGL ES 3.0 四层旋转流体 + Dual-Kawase + Pinch 舞台
      if (this.store.stageRendererBackend === StageRendererBackend.NATIVE_GLES) {
        XComponent({
          id: this.surfaceId,
          type: XComponentType.SURFACE,
          libraryname: 'lumia_stage'
        })
          .width('100%')
          .height('100%')
          .onLoad(() => {
            this.lastConfigSig = '';
            this.lastPaletteSig = '';
            this.lastFpsKey = '';
            this.syncNativeConfigAndPalette();
            this.ensureArtworkUploaded();
          })
      }

      // 顶层：120Hz displaySync 逐字扫光与级联弹簧歌词舞台
      if (this.store.playerLayout === PlayerLayout.LYRICS) {
        Column() {
          Canvas(this.canvasCtx)
            .width('100%')
            .height('100%')
            .onReady(() => {
              this.canvasWidthVp = this.canvasCtx.width;
              this.canvasHeightVp = this.canvasCtx.height;
              this.lastLayoutSig = '';
              this.ensureLayoutFresh();
            })
            .onAreaChange((_oldArea: Area, newArea: Area) => {
              const nw = Number(newArea.width);
              const nh = Number(newArea.height);
              if (nw > 10 && nh > 10) {
                this.canvasWidthVp = nw;
                this.canvasHeightVp = nh;
                this.lastLayoutSig = '';
              }
            })
            .gesture(
              GestureGroup(
                GestureMode.Exclusive,
                PanGesture({ direction: PanDirection.Vertical, distance: 6 })
                  .onActionStart((event: GestureEvent) => {
                    this.panLastOffsetY = event.offsetY;
                    this.scrollEngine.beginUserBrowse(monotonicTimeSec());
                  })
                  .onActionUpdate((event: GestureEvent) => {
                    const dy = event.offsetY - this.panLastOffsetY;
                    this.panLastOffsetY = event.offsetY;
                    this.scrollEngine.dragUserBrowse(dy, monotonicTimeSec());
                  })
                  .onActionEnd((event: GestureEvent) => {
                    this.scrollEngine.endUserBrowse(event.velocityY, monotonicTimeSec());
                  }),
                TapGesture({ count: 1 })
                  .onAction((event: GestureEvent) => {
                    const localY = event.fingerList.length > 0 ? event.fingerList[0].localY : -1;
                    if (localY >= 0) {
                      this.handleTapAt(localY);
                    } else {
                      this.onTapEmptyStage();
                    }
                  })
              )
            )
        }
        .width('100%')
        .height('100%')
        .padding({ top: this.topInsetVp, bottom: this.bottomInsetVp })
      }
    }
    .width('100%')
    .height('100%')
  }
}
