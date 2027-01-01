import { common } from '@kit.AbilityKit';
import { avSession } from '@kit.AVSessionKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { RepeatMode, TrackItem } from '../models/TrackModels';

const DOMAIN = 0x0000;
const TAG = 'LumiaAVSession';

export interface AVSessionCommandCallbacks {
  onPlay: () => void;
  onPause: () => void;
  onPlayNext: () => void;
  onPlayPrevious: () => void;
  onSeek: (positionSec: number) => void;
  onSetSpeed: (speed: number) => void;
  onSetLoopMode: (repeatMode: RepeatMode, isShuffled: boolean) => void;
  onToggleFavorite: () => void;
}

/**
 * 基于 `@kit.AVSessionKit` 的鸿蒙系统播控中心、锁屏媒体卡、蓝牙耳机与原生桌面歌词协调器。
 */
export class AVSessionCoordinator {
  private session?: avSession.AVSession;
  private callbacks?: AVSessionCommandCallbacks;
  private desktopLyricEnabled: boolean = false;
  private lastAssetId: string = '';

  async initialize(
    context: common.Context,
    callbacks: AVSessionCommandCallbacks
  ): Promise<void> {
    this.callbacks = callbacks;
    if (this.session !== undefined) {
      return;
    }
    try {
      const created = await avSession.createAVSession(context, 'LumiaAudioSession', 'audio');
      this.session = created;
      this.bindRemoteCommands(created);
      await created.activate();
      hilog.info(DOMAIN, TAG, 'AVSession initialized and activated');
    } catch (err) {
      const msg = err instanceof Error ? err.message : String(err);
      hilog.warn(DOMAIN, TAG, 'AVSession create/activate failed: %{public}s', msg);
    }
  }

  async updateMetadata(track: TrackItem, durationSec: number, lyricText?: string): Promise<void> {
    if (this.session === undefined) {
      return;
    }
    const assetId = track.canonicalKey;
    const metadata: avSession.AVMetadata = {
      assetId,
      title: track.title,
      artist: track.artist.length > 0 ? track.artist : 'Lumia',
      album: track.album.length > 0 ? track.album : (track.podcastShowName ?? ''),
      duration: Math.max(0, Math.round(durationSec * 1000))
    };
    const art = track.artworkUrl.trim();
    if (art.startsWith('http://') || art.startsWith('https://')) {
      metadata.mediaImage = art;
    }
    if (lyricText !== undefined && lyricText.length > 0) {
      metadata.lyric = lyricText;
    }
    try {
      await this.session.setAVMetadata(metadata);
      this.lastAssetId = assetId;
    } catch (err) {
      const msg = err instanceof Error ? err.message : String(err);
      hilog.warn(DOMAIN, TAG, 'setAVMetadata failed: %{public}s', msg);
    }
  }

  async updatePlaybackState(
    isPlaying: boolean,
    isLoading: boolean,
    positionSec: number,
    durationSec: number,
    playbackRate: number,
    repeatMode: RepeatMode,
    isShuffled: boolean,
    isFavorite: boolean
  ): Promise<void> {
    if (this.session === undefined) {
      return;
    }
    let state = avSession.PlaybackState.PLAYBACK_STATE_PAUSE;
    if (isLoading) {
      state = avSession.PlaybackState.PLAYBACK_STATE_PREPARE;
    } else if (isPlaying) {
      state = avSession.PlaybackState.PLAYBACK_STATE_PLAY;
    }

    let loopMode = avSession.LoopMode.LOOP_MODE_SEQUENCE;
    if (isShuffled) {
      loopMode = avSession.LoopMode.LOOP_MODE_SHUFFLE;
    } else if (repeatMode === RepeatMode.ONE) {
      loopMode = avSession.LoopMode.LOOP_MODE_SINGLE;
    } else if (repeatMode === RepeatMode.ALL) {
      loopMode = avSession.LoopMode.LOOP_MODE_LIST;
    }

    const playbackState: avSession.AVPlaybackState = {
      state,
      speed: playbackRate,
      position: {
        elapsedTime: Math.max(0, Math.round(positionSec * 1000)),
        updateTime: Date.now()
      },
      duration: Math.max(0, Math.round(durationSec * 1000)),
      loopMode,
      isFavorite
    };
    try {
      await this.session.setAVPlaybackState(playbackState);
    } catch (err) {
      const msg = err instanceof Error ? err.message : String(err);
      hilog.warn(DOMAIN, TAG, 'setAVPlaybackState failed: %{public}s', msg);
    }
  }

  async setDesktopLyricEnabled(enable: boolean): Promise<boolean> {
    this.desktopLyricEnabled = enable;
    if (this.session === undefined) {
      return false;
    }
    try {
      await this.session.enableDesktopLyric(enable);
      await this.session.setDesktopLyricVisible(enable);
      return true;
    } catch (err) {
      const msg = err instanceof Error ? err.message : String(err);
      hilog.warn(DOMAIN, TAG, 'enableDesktopLyric failed: %{public}s', msg);
      return false;
    }
  }

  get isDesktopLyricEnabled(): boolean {
    return this.desktopLyricEnabled;
  }

  get currentAssetId(): string {
    return this.lastAssetId;
  }

  async destroy(): Promise<void> {
    if (this.session === undefined) {
      return;
    }
    const target = this.session;
    this.session = undefined;
    try {
      target.off('play');
      target.off('pause');
      target.off('playNext');
      target.off('playPrevious');
      target.off('seek');
      target.off('setSpeed');
      target.off('setLoopMode');
      target.off('toggleFavorite');
      await target.deactivate();
      await target.destroy();
    } catch {
      // Ignore teardown errors
    }
  }

  private bindRemoteCommands(session: avSession.AVSession): void {
    try {
      session.on('play', () => {
        if (this.callbacks) {
          this.callbacks.onPlay();
        }
      });
      session.on('pause', () => {
        if (this.callbacks) {
          this.callbacks.onPause();
        }
      });
      session.on('playNext', () => {
        if (this.callbacks) {
          this.callbacks.onPlayNext();
        }
      });
      session.on('playPrevious', () => {
        if (this.callbacks) {
          this.callbacks.onPlayPrevious();
        }
      });
      session.on('seek', (timeMs: number) => {
        if (this.callbacks) {
          this.callbacks.onSeek(Math.max(0, timeMs / 1000.0));
        }
      });
      session.on('setSpeed', (speed: number) => {
        if (this.callbacks) {
          this.callbacks.onSetSpeed(speed);
        }
      });
      session.on('setLoopMode', (mode: avSession.LoopMode) => {
        if (!this.callbacks) {
          return;
        }
        if (mode === avSession.LoopMode.LOOP_MODE_SHUFFLE) {
          this.callbacks.onSetLoopMode(RepeatMode.ALL, true);
        } else if (mode === avSession.LoopMode.LOOP_MODE_SINGLE) {
          this.callbacks.onSetLoopMode(RepeatMode.ONE, false);
        } else if (mode === avSession.LoopMode.LOOP_MODE_LIST) {
          this.callbacks.onSetLoopMode(RepeatMode.ALL, false);
        } else {
          this.callbacks.onSetLoopMode(RepeatMode.OFF, false);
        }
      });
      session.on('toggleFavorite', () => {
        if (this.callbacks) {
          this.callbacks.onToggleFavorite();
        }
      });
    } catch (err) {
      const msg = err instanceof Error ? err.message : String(err);
      hilog.warn(DOMAIN, TAG, 'bindRemoteCommands failed: %{public}s', msg);
    }
  }
}
