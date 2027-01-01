import { audio } from '@kit.AudioKit';
import { fileIo } from '@kit.CoreFileKit';
import { media } from '@kit.MediaKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { monotonicTimeSec } from './PlaybackProgressAnchor';

const DOMAIN = 0x0000;
const TAG = 'LumiaAudioEngine';

export enum PlaybackSourceMode {
  DEMO_CLOCK = 'demoClock',
  AV_PLAYER = 'avPlayer'
}

export enum AudioPlaybackState {
  IDLE = 'idle',
  LOADING = 'loading',
  PLAYING = 'playing',
  PAUSED = 'paused',
  STALLED = 'stalled',
  FAILED = 'failed'
}

export interface StreamLoadRequest {
  url: string;
  headers?: Record<string, string>;
  backupUrls?: string[];
  expectedDurationSec?: number;
  initialPositionSec?: number;
  autoPlay?: boolean;
  playbackRate?: number;
}

export interface AudioEngineCallbacks {
  onTimeUpdate?: (positionSec: number, durationSec: number, userIsPlayingIntent: boolean) => void;
  onClockStateChanged?: (
    positionSec: number,
    durationSec: number,
    isClockAdvancing: boolean,
    discontinuity: boolean
  ) => void;
  onStatusChanged?: (status: AudioPlaybackState, errorMessage?: string) => void;
  onTrackEnded?: () => void;
  onPlaybackFailed?: (message: string) => void;
}

/**
 * Lumia HarmonyOS 原生音频引擎：
 * 1) `AVPlayer`（`@kit.MediaKit`）：
 *    - 离线优先：`fd://` 本地文件描述符播放，飞行模式零流量秒开；
 *    - 在线自定义流头：`media.createMediaSourceWithUrl(url, headers)` + `setMediaSource` 透传 B 站 Referer 与平台 Cookie；
 *    - 备用 CDN 容灾自动无缝重试；
 *    - 支持 0.5x–2.5x 倍速（API 20+ `setPlaybackRate` + 低版本 `setSpeed` 回退）；
 *    - 原生监听 `audioInterrupt`（来电暂停/恢复/Ducking）与 `audioOutputDeviceChangeWithInfo`（拔耳机自动暂停）。
 * 2) `DemoClock`：内置 TTML 验收演示高精度单调时钟，无真实音频文件亦可完整验证播放、进度条与断点恢复。
 */
export class AudioEngine {
  callbacks: AudioEngineCallbacks = {};

  private sourceMode: PlaybackSourceMode = PlaybackSourceMode.DEMO_CLOCK;
  private statusValue: AudioPlaybackState = AudioPlaybackState.IDLE;
  private isPlayingIntent: boolean = false;
  private clockAdvancing: boolean = false;
  private currentTimeValue: number = 0;
  private durationValue: number = 0;
  private playbackRateValue: number = 1.0;
  private volumeValue: number = 1.0;
  private lastErrorMessage?: string;

  private avPlayer?: media.AVPlayer;
  private creatingPlayerPromise?: Promise<media.AVPlayer>;
  private openLocalFile?: fileIo.File;
  private pendingInitialSeekSec?: number;
  private pendingAutoPlay: boolean = true;
  private pendingBackupUrls: string[] = [];
  private activeHeaders?: Record<string, string>;
  private loadGeneration: number = 0;
  private pausedByAudioInterrupt: boolean = false;

  // DemoClock 单调时钟状态
  private demoTimerId: number = -1;
  private demoAnchorHostSec: number = 0;
  private demoAnchorPosSec: number = 0;

  get mode(): PlaybackSourceMode {
    return this.sourceMode;
  }

  get status(): AudioPlaybackState {
    return this.statusValue;
  }

  get isPlaying(): boolean {
    return this.isPlayingIntent;
  }

  get isClockAdvancing(): boolean {
    return this.clockAdvancing;
  }

  get currentTimeSec(): number {
    return this.currentTimeValue;
  }

  get durationSec(): number {
    return this.durationValue;
  }

  get playbackRate(): number {
    return this.playbackRateValue;
  }

  get volume(): number {
    return this.volumeValue;
  }

  get lastError(): string | undefined {
    return this.lastErrorMessage;
  }

  livePlaybackTimeSec(): number {
    if (this.sourceMode === PlaybackSourceMode.DEMO_CLOCK) {
      if (this.clockAdvancing) {
        const elapsed = Math.max(0, monotonicTimeSec() - this.demoAnchorHostSec) * this.playbackRateValue;
        const dur = Math.max(1, this.durationValue);
        return Math.max(0, Math.min(dur, this.demoAnchorPosSec + elapsed));
      }
      return this.currentTimeValue;
    }
    return this.currentTimeValue;
  }

  /**
   * 启动内置演示时钟模式（用于离线验收内置 TTML 演示曲）。
   */
  async loadDemoClock(
    durationSec: number,
    initialPositionSec: number = 0,
    autoPlay: boolean = true,
    playbackRate: number = 1.0
  ): Promise<void> {
    this.loadGeneration += 1;
    await this.stopAVPlayerOnly();
    this.stopDemoTimer();

    this.sourceMode = PlaybackSourceMode.DEMO_CLOCK;
    this.durationValue = Math.max(1.0, Number.isFinite(durationSec) && durationSec > 0 ? durationSec : 36.0);
    const clampedPos = Math.max(0, Math.min(this.durationValue, initialPositionSec));
    this.playbackRateValue = this.clampRate(playbackRate);
    this.currentTimeValue = clampedPos;
    this.demoAnchorPosSec = clampedPos;
    this.demoAnchorHostSec = monotonicTimeSec();
    this.isPlayingIntent = autoPlay;
    this.clockAdvancing = autoPlay;
    this.lastErrorMessage = undefined;
    this.setStatus(autoPlay ? AudioPlaybackState.PLAYING : AudioPlaybackState.PAUSED);

    this.emitClockState(clampedPos, this.durationValue, autoPlay, true);
    this.emitTimeUpdate(clampedPos, this.durationValue, autoPlay);

    if (autoPlay) {
      this.startDemoTimer();
    }
  }

  /**
   * Priority 0 离线本地文件播放（直接通过 `fd://` 加载，飞行模式零流量秒开）。
   */
  async loadLocalFile(
    filePath: string,
    expectedDurationSec: number = 0,
    initialPositionSec: number = 0,
    autoPlay: boolean = true,
    playbackRate: number = 1.0
  ): Promise<void> {
    const gen = ++this.loadGeneration;
    this.stopDemoTimer();
    this.sourceMode = PlaybackSourceMode.AV_PLAYER;
    this.pendingBackupUrls = [];
    this.activeHeaders = undefined;
    this.pendingInitialSeekSec = initialPositionSec > 0.2 ? initialPositionSec : undefined;
    this.pendingAutoPlay = autoPlay;
    this.playbackRateValue = this.clampRate(playbackRate);
    this.durationValue = Math.max(0, expectedDurationSec);
    this.currentTimeValue = Math.max(0, initialPositionSec);
    this.isPlayingIntent = autoPlay;
    this.clockAdvancing = false;
    this.lastErrorMessage = undefined;
    this.setStatus(AudioPlaybackState.LOADING);
    this.emitClockState(this.currentTimeValue, Math.max(1, this.durationValue), false, true);

    try {
      const player = await this.ensureAVPlayer();
      if (gen !== this.loadGeneration) {
        return;
      }
      await this.resetPlayerSafely(player);
      this.closeOpenLocalFile();
      const opened = fileIo.openSync(filePath, fileIo.OpenMode.READ_ONLY);
      this.openLocalFile = opened;
      try {
        const st = fileIo.statSync(filePath);
        if (st.size > 0) {
          player.fdSrc = { fd: opened.fd, offset: 0, length: st.size };
        } else {
          player.url = `fd://${opened.fd}`;
        }
      } catch {
        player.url = `fd://${opened.fd}`;
      }
    } catch (err) {
      if (gen !== this.loadGeneration) {
        return;
      }
      const msg = err instanceof Error ? err.message : String(err);
      this.handleFatalFailure(`无法打开本地音频文件：${msg}`);
    }
  }

  /**
   * 在线流媒体播放（自动支持自定义 Referer / Cookie / User-Agent 头与备用 CDN 容灾）。
   */
  async loadStreamUrl(request: StreamLoadRequest): Promise<void> {
    const gen = ++this.loadGeneration;
    this.stopDemoTimer();
    this.sourceMode = PlaybackSourceMode.AV_PLAYER;
    this.pendingBackupUrls = request.backupUrls ? request.backupUrls.slice() : [];
    this.activeHeaders = request.headers;
    this.pendingInitialSeekSec =
      request.initialPositionSec !== undefined && request.initialPositionSec > 0.2
        ? request.initialPositionSec
        : undefined;
    this.pendingAutoPlay = request.autoPlay ?? true;
    this.playbackRateValue = this.clampRate(request.playbackRate ?? 1.0);
    this.durationValue = Math.max(0, request.expectedDurationSec ?? 0);
    this.currentTimeValue = Math.max(0, request.initialPositionSec ?? 0);
    this.isPlayingIntent = this.pendingAutoPlay;
    this.clockAdvancing = false;
    this.lastErrorMessage = undefined;
    this.setStatus(AudioPlaybackState.LOADING);
    this.emitClockState(this.currentTimeValue, Math.max(1, this.durationValue), false, true);

    await this.applyStreamUrlToAVPlayer(request.url, request.headers, gen);
  }

  play(): void {
    if (this.sourceMode === PlaybackSourceMode.DEMO_CLOCK) {
      if (this.durationValue <= 0) {
        return;
      }
      if (this.currentTimeValue >= this.durationValue - 0.05) {
        this.currentTimeValue = 0;
      }
      this.demoAnchorPosSec = this.currentTimeValue;
      this.demoAnchorHostSec = monotonicTimeSec();
      this.isPlayingIntent = true;
      this.clockAdvancing = true;
      this.setStatus(AudioPlaybackState.PLAYING);
      this.startDemoTimer();
      this.emitClockState(this.currentTimeValue, this.durationValue, true, true);
      this.emitTimeUpdate(this.currentTimeValue, this.durationValue, true);
      return;
    }

    this.isPlayingIntent = true;
    this.pendingAutoPlay = true;
    if (this.avPlayer !== undefined) {
      const state = this.avPlayer.state;
      if (state === 'prepared' || state === 'paused' || state === 'completed') {
        void this.avPlayer.play().catch((err: Error) => {
          hilog.warn(DOMAIN, TAG, 'avPlayer.play failed: %{public}s', err.message);
        });
      }
    }
  }

  pause(): void {
    this.pausedByAudioInterrupt = false;
    if (this.sourceMode === PlaybackSourceMode.DEMO_CLOCK) {
      this.currentTimeValue = this.livePlaybackTimeSec();
      this.demoAnchorPosSec = this.currentTimeValue;
      this.demoAnchorHostSec = monotonicTimeSec();
      this.stopDemoTimer();
      this.isPlayingIntent = false;
      this.clockAdvancing = false;
      this.setStatus(AudioPlaybackState.PAUSED);
      this.emitClockState(this.currentTimeValue, this.durationValue, false, true);
      this.emitTimeUpdate(this.currentTimeValue, this.durationValue, false);
      return;
    }

    this.isPlayingIntent = false;
    this.pendingAutoPlay = false;
    this.clockAdvancing = false;
    if (this.avPlayer !== undefined && this.avPlayer.state === 'playing') {
      void this.avPlayer.pause().catch((err: Error) => {
        hilog.warn(DOMAIN, TAG, 'avPlayer.pause failed: %{public}s', err.message);
      });
    } else {
      this.setStatus(AudioPlaybackState.PAUSED);
      this.emitClockState(this.currentTimeValue, Math.max(1, this.durationValue), false, true);
    }
  }

  seek(positionSec: number): void {
    const dur = Math.max(1, this.durationValue);
    const clamped = Math.max(0, Math.min(dur, Number.isFinite(positionSec) ? positionSec : 0));
    this.currentTimeValue = clamped;

    if (this.sourceMode === PlaybackSourceMode.DEMO_CLOCK) {
      this.demoAnchorPosSec = clamped;
      this.demoAnchorHostSec = monotonicTimeSec();
      this.emitClockState(clamped, dur, this.clockAdvancing, true);
      this.emitTimeUpdate(clamped, dur, this.isPlayingIntent);
      return;
    }

    if (this.avPlayer !== undefined) {
      const state = this.avPlayer.state;
      if (state === 'prepared' || state === 'playing' || state === 'paused' || state === 'completed') {
        try {
          this.avPlayer.seek(Math.round(clamped * 1000), media.SeekMode.SEEK_CLOSEST);
        } catch {
          try {
            this.avPlayer.seek(Math.round(clamped * 1000));
          } catch (err) {
            const msg = err instanceof Error ? err.message : String(err);
            hilog.warn(DOMAIN, TAG, 'seek failed: %{public}s', msg);
          }
        }
      } else {
        this.pendingInitialSeekSec = clamped;
      }
    }
    this.emitClockState(clamped, dur, this.clockAdvancing, true);
    this.emitTimeUpdate(clamped, dur, this.isPlayingIntent);
  }

  setPlaybackRate(rate: number): void {
    const clamped = this.clampRate(rate);
    if (this.sourceMode === PlaybackSourceMode.DEMO_CLOCK && this.clockAdvancing) {
      this.currentTimeValue = this.livePlaybackTimeSec();
      this.demoAnchorPosSec = this.currentTimeValue;
      this.demoAnchorHostSec = monotonicTimeSec();
    }
    this.playbackRateValue = clamped;

    if (this.sourceMode === PlaybackSourceMode.AV_PLAYER && this.avPlayer !== undefined) {
      this.applyPlaybackRateToAVPlayer(this.avPlayer, clamped);
    }
    this.emitClockState(this.currentTimeValue, Math.max(1, this.durationValue), this.clockAdvancing, true);
  }

  setVolume(volume: number): void {
    const clamped = Math.max(0, Math.min(1, Number.isFinite(volume) ? volume : 1.0));
    this.volumeValue = clamped;
    if (this.avPlayer !== undefined) {
      const state = this.avPlayer.state;
      if (state === 'prepared' || state === 'playing' || state === 'paused' || state === 'completed') {
        try {
          this.avPlayer.setVolume(clamped);
        } catch {
          // ignore
        }
      }
    }
  }

  async stop(): Promise<void> {
    this.loadGeneration += 1;
    this.stopDemoTimer();
    await this.stopAVPlayerOnly();
    this.isPlayingIntent = false;
    this.clockAdvancing = false;
    this.currentTimeValue = 0;
    this.setStatus(AudioPlaybackState.IDLE);
    this.emitClockState(0, Math.max(1, this.durationValue), false, true);
  }

  async release(): Promise<void> {
    this.loadGeneration += 1;
    this.stopDemoTimer();
    this.closeOpenLocalFile();
    if (this.avPlayer !== undefined) {
      const target = this.avPlayer;
      this.avPlayer = undefined;
      try {
        await target.release();
      } catch {
        // ignore
      }
    }
    this.isPlayingIntent = false;
    this.clockAdvancing = false;
    this.setStatus(AudioPlaybackState.IDLE);
  }

  private async ensureAVPlayer(): Promise<media.AVPlayer> {
    if (this.avPlayer !== undefined) {
      return this.avPlayer;
    }
    if (this.creatingPlayerPromise !== undefined) {
      return this.creatingPlayerPromise;
    }
    const task = (async (): Promise<media.AVPlayer> => {
      try {
        const created = await media.createAVPlayer();
        this.avPlayer = created;
        this.bindAVPlayerEvents(created);
        return created;
      } catch (err) {
        throw (err instanceof Error ? err : new Error(String(err)));
      } finally {
        this.creatingPlayerPromise = undefined;
      }
    })();
    this.creatingPlayerPromise = task;
    return task;
  }

  private bindAVPlayerEvents(player: media.AVPlayer): void {
    player.on('stateChange', (state: string) => {
      if (this.sourceMode !== PlaybackSourceMode.AV_PLAYER) {
        return;
      }
      if (state === 'initialized') {
        player.audioRendererInfo = {
          usage: audio.StreamUsage.STREAM_USAGE_MUSIC,
          rendererFlags: 0
        };
        void player.prepare().catch((err: Error) => {
          this.handleStreamError(err.message);
        });
      } else if (state === 'prepared') {
        if (player.duration > 0) {
          this.durationValue = player.duration / 1000.0;
        }
        try {
          player.setVolume(this.volumeValue);
        } catch {
          // ignore
        }
        this.applyPlaybackRateToAVPlayer(player, this.playbackRateValue);
        if (this.pendingInitialSeekSec !== undefined && this.pendingInitialSeekSec > 0.2) {
          const targetSec = Math.min(Math.max(0, this.durationValue - 0.5), this.pendingInitialSeekSec);
          this.pendingInitialSeekSec = undefined;
          this.currentTimeValue = targetSec;
          try {
            player.seek(Math.round(targetSec * 1000), media.SeekMode.SEEK_CLOSEST);
          } catch {
            // ignore
          }
        }
        if (this.pendingAutoPlay) {
          void player.play().catch((err: Error) => {
            this.handleStreamError(err.message);
          });
        } else {
          this.isPlayingIntent = false;
          this.clockAdvancing = false;
          this.setStatus(AudioPlaybackState.PAUSED);
          this.emitClockState(this.currentTimeValue, Math.max(1, this.durationValue), false, true);
          this.emitTimeUpdate(this.currentTimeValue, Math.max(1, this.durationValue), false);
        }
      } else if (state === 'playing') {
        this.isPlayingIntent = true;
        this.clockAdvancing = true;
        this.setStatus(AudioPlaybackState.PLAYING);
        this.emitClockState(this.currentTimeValue, Math.max(1, this.durationValue), true, true);
        this.emitTimeUpdate(this.currentTimeValue, Math.max(1, this.durationValue), true);
      } else if (state === 'paused') {
        this.clockAdvancing = false;
        this.setStatus(AudioPlaybackState.PAUSED);
        this.emitClockState(this.currentTimeValue, Math.max(1, this.durationValue), false, true);
        this.emitTimeUpdate(this.currentTimeValue, Math.max(1, this.durationValue), this.isPlayingIntent);
      } else if (state === 'completed') {
        this.isPlayingIntent = false;
        this.clockAdvancing = false;
        this.currentTimeValue = this.durationValue;
        this.setStatus(AudioPlaybackState.PAUSED);
        this.emitClockState(this.durationValue, Math.max(1, this.durationValue), false, true);
        if (this.callbacks.onTrackEnded) {
          this.callbacks.onTrackEnded();
        }
      }
    });

    player.on('durationUpdate', (durationMs: number) => {
      if (this.sourceMode !== PlaybackSourceMode.AV_PLAYER || durationMs <= 0) {
        return;
      }
      this.durationValue = durationMs / 1000.0;
    });

    player.on('timeUpdate', (timeMs: number) => {
      if (this.sourceMode !== PlaybackSourceMode.AV_PLAYER) {
        return;
      }
      const posSec = Math.max(0, timeMs / 1000.0);
      this.currentTimeValue = posSec;
      const dur = Math.max(1, this.durationValue);
      this.emitClockState(posSec, dur, this.clockAdvancing, false);
      this.emitTimeUpdate(posSec, dur, this.isPlayingIntent);
    });

    player.on('bufferingUpdate', (infoType: media.BufferingInfoType) => {
      if (this.sourceMode !== PlaybackSourceMode.AV_PLAYER) {
        return;
      }
      if (infoType === media.BufferingInfoType.BUFFERING_START) {
        this.clockAdvancing = false;
        this.setStatus(AudioPlaybackState.STALLED);
        this.emitClockState(this.currentTimeValue, Math.max(1, this.durationValue), false, true);
      } else if (infoType === media.BufferingInfoType.BUFFERING_END) {
        if (player.state === 'playing') {
          this.clockAdvancing = true;
          this.setStatus(AudioPlaybackState.PLAYING);
          this.emitClockState(this.currentTimeValue, Math.max(1, this.durationValue), true, true);
        }
      }
    });

    player.on('audioInterrupt', (event: audio.InterruptEvent) => {
      if (this.sourceMode !== PlaybackSourceMode.AV_PLAYER) {
        return;
      }
      if (event.forceType === audio.InterruptForceType.INTERRUPT_FORCE) {
        if (
          event.hintType === audio.InterruptHint.INTERRUPT_HINT_PAUSE ||
          event.hintType === audio.InterruptHint.INTERRUPT_HINT_STOP
        ) {
          this.pausedByAudioInterrupt = this.isPlayingIntent;
          this.isPlayingIntent = false;
          this.clockAdvancing = false;
          this.setStatus(AudioPlaybackState.PAUSED);
          this.emitClockState(this.currentTimeValue, Math.max(1, this.durationValue), false, true);
          this.emitTimeUpdate(this.currentTimeValue, Math.max(1, this.durationValue), false);
        } else if (event.hintType === audio.InterruptHint.INTERRUPT_HINT_DUCK) {
          try {
            player.setVolume(Math.max(0.15, this.volumeValue * 0.28));
          } catch {
            // ignore
          }
        } else if (event.hintType === audio.InterruptHint.INTERRUPT_HINT_UNDUCK) {
          try {
            player.setVolume(this.volumeValue);
          } catch {
            // ignore
          }
        }
      } else if (
        event.hintType === audio.InterruptHint.INTERRUPT_HINT_RESUME &&
        this.pausedByAudioInterrupt
      ) {
        this.pausedByAudioInterrupt = false;
        this.play();
      }
    });

    player.on('audioOutputDeviceChangeWithInfo', (info: audio.AudioStreamDeviceChangeInfo) => {
      if (
        info.changeReason === audio.AudioStreamDeviceChangeReason.REASON_OLD_DEVICE_UNAVAILABLE &&
        this.isPlayingIntent
      ) {
        hilog.info(DOMAIN, TAG, 'Output device disconnected; pausing playback automatically');
        this.pause();
      }
    });

    player.on('error', (err) => {
      if (this.sourceMode !== PlaybackSourceMode.AV_PLAYER) {
        return;
      }
      this.handleStreamError(err.message ?? `AVPlayer error ${err.code}`);
    });
  }

  private async applyStreamUrlToAVPlayer(
    url: string,
    headers: Record<string, string> | undefined,
    gen: number
  ): Promise<void> {
    try {
      const player = await this.ensureAVPlayer();
      if (gen !== this.loadGeneration) {
        return;
      }
      await this.resetPlayerSafely(player);
      this.closeOpenLocalFile();
      if (headers !== undefined && Object.keys(headers).length > 0) {
        const mediaSource = media.createMediaSourceWithUrl(url, headers);
        const strategy: media.PlaybackStrategy = {
          preferredBufferDuration: 20
        };
        await player.setMediaSource(mediaSource, strategy);
      } else {
        player.url = url;
      }
    } catch (err) {
      if (gen !== this.loadGeneration) {
        return;
      }
      const msg = err instanceof Error ? err.message : String(err);
      this.handleStreamError(msg);
    }
  }

  private handleStreamError(message: string): void {
    if (this.pendingBackupUrls.length > 0) {
      const nextUrl = this.pendingBackupUrls.shift();
      if (nextUrl !== undefined && nextUrl.length > 0) {
        hilog.warn(DOMAIN, TAG, 'Primary stream failed (%{public}s), switching to backup CDN', message);
        const gen = this.loadGeneration;
        void this.applyStreamUrlToAVPlayer(nextUrl, this.activeHeaders, gen);
        return;
      }
    }
    this.handleFatalFailure(message);
  }

  private handleFatalFailure(message: string): void {
    this.isPlayingIntent = false;
    this.clockAdvancing = false;
    this.lastErrorMessage = message;
    this.setStatus(AudioPlaybackState.FAILED, message);
    this.emitClockState(this.currentTimeValue, Math.max(1, this.durationValue), false, true);
    this.emitTimeUpdate(this.currentTimeValue, Math.max(1, this.durationValue), false);
    if (this.callbacks.onPlaybackFailed) {
      this.callbacks.onPlaybackFailed(message);
    }
  }

  private applyPlaybackRateToAVPlayer(player: media.AVPlayer, rate: number): void {
    const state = player.state;
    if (state !== 'prepared' && state !== 'playing' && state !== 'paused' && state !== 'completed') {
      return;
    }
    try {
      player.setPlaybackRate(rate);
      return;
    } catch {
      // Fall back to discrete PlaybackSpeed enum on older systems
    }
    try {
      player.setSpeed(this.mapRateToLegacySpeed(rate));
    } catch {
      // ignore
    }
  }

  private mapRateToLegacySpeed(rate: number): media.PlaybackSpeed {
    if (rate <= 0.62) { return media.PlaybackSpeed.SPEED_FORWARD_0_50_X; }
    if (rate <= 0.87) { return media.PlaybackSpeed.SPEED_FORWARD_0_75_X; }
    if (rate <= 1.12) { return media.PlaybackSpeed.SPEED_FORWARD_1_00_X; }
    if (rate <= 1.37) { return media.PlaybackSpeed.SPEED_FORWARD_1_25_X; }
    if (rate <= 1.62) { return media.PlaybackSpeed.SPEED_FORWARD_1_50_X; }
    if (rate <= 1.87) { return media.PlaybackSpeed.SPEED_FORWARD_1_75_X; }
    return media.PlaybackSpeed.SPEED_FORWARD_2_00_X;
  }

  private async resetPlayerSafely(player: media.AVPlayer): Promise<void> {
    if (player.state === 'idle') {
      return;
    }
    try {
      await player.reset();
    } catch {
      // ignore reset errors on released/error players
    }
  }

  private async stopAVPlayerOnly(): Promise<void> {
    this.closeOpenLocalFile();
    if (this.avPlayer !== undefined) {
      await this.resetPlayerSafely(this.avPlayer);
    }
  }

  private closeOpenLocalFile(): void {
    if (this.openLocalFile !== undefined) {
      try {
        fileIo.closeSync(this.openLocalFile);
      } catch {
        // ignore
      }
      this.openLocalFile = undefined;
    }
  }

  private startDemoTimer(): void {
    this.stopDemoTimer();
    this.demoTimerId = setInterval(() => {
      if (this.sourceMode !== PlaybackSourceMode.DEMO_CLOCK || !this.clockAdvancing) {
        return;
      }
      const pos = this.livePlaybackTimeSec();
      this.currentTimeValue = pos;
      if (pos >= this.durationValue - 0.02) {
        this.stopDemoTimer();
        this.currentTimeValue = this.durationValue;
        this.isPlayingIntent = false;
        this.clockAdvancing = false;
        this.setStatus(AudioPlaybackState.PAUSED);
        this.emitClockState(this.durationValue, this.durationValue, false, true);
        this.emitTimeUpdate(this.durationValue, this.durationValue, false);
        if (this.callbacks.onTrackEnded) {
          this.callbacks.onTrackEnded();
        }
        return;
      }
      this.emitClockState(pos, this.durationValue, true, false);
      this.emitTimeUpdate(pos, this.durationValue, true);
    }, 80);
  }

  private stopDemoTimer(): void {
    if (this.demoTimerId !== -1) {
      clearInterval(this.demoTimerId);
      this.demoTimerId = -1;
    }
  }

  private clampRate(rate: number): number {
    return Math.max(0.5, Math.min(2.5, Number.isFinite(rate) ? rate : 1.0));
  }

  private setStatus(status: AudioPlaybackState, errorMessage?: string): void {
    this.statusValue = status;
    if (this.callbacks.onStatusChanged) {
      this.callbacks.onStatusChanged(status, errorMessage);
    }
  }

  private emitTimeUpdate(pos: number, dur: number, playingIntent: boolean): void {
    if (this.callbacks.onTimeUpdate) {
      this.callbacks.onTimeUpdate(pos, dur, playingIntent);
    }
  }

  private emitClockState(pos: number, dur: number, advancing: boolean, discontinuity: boolean): void {
    if (this.callbacks.onClockStateChanged) {
      this.callbacks.onClockStateChanged(pos, dur, advancing, discontinuity);
    }
  }
}
