import { systemDateTime } from '@kit.BasicServicesKit';

export interface DisplayTimeComponents {
  elapsedSec: number;
  remainingSec: number;
}

/**
 * 硬件单调时钟（秒），等价于 iOS `CACurrentMediaTime()`。
 */
export function monotonicTimeSec(): number {
  try {
    return systemDateTime.getUptime(systemDateTime.TimeType.STARTUP) / 1000.0;
  } catch {
    return Date.now() / 1000.0;
  }
}

/**
 * 播控进度条单调平滑锚点（1:1 移植自 iOS `PlaybackProgressAnchor`）：
 * - 播放中由单调时钟连续推算位置，彻底消除 AVPlayer 周期回调抖动；
 * - 140ms 防抖死区保持每秒严格稳定推进，不忽快忽慢；
 * - 140ms..650ms 轻微漂移柔和收敛 35%，且连续播放绝不跨整秒回跳；
 * - 超过 650ms、切歌、拖动、状态翻转或倍速变化立刻硬对齐。
 */
export class PlaybackProgressAnchor {
  readonly positionSec: number;
  readonly hostTimeSec: number;
  readonly durationSec: number;
  readonly isAdvancing: boolean;
  readonly playbackRate: number;
  readonly generation: number;

  constructor(
    positionSec: number,
    hostTimeSec: number,
    durationSec: number,
    isAdvancing: boolean,
    playbackRate: number = 1.0,
    generation: number = 0
  ) {
    this.positionSec = positionSec;
    this.hostTimeSec = hostTimeSec;
    this.durationSec = durationSec;
    this.isAdvancing = isAdvancing;
    this.playbackRate = Math.max(0.5, Math.min(2.5, Number.isFinite(playbackRate) ? playbackRate : 1.0));
    this.generation = generation;
  }

  static zero(): PlaybackProgressAnchor {
    return new PlaybackProgressAnchor(0, 0, 1, false, 1.0, 0);
  }

  interpolatedTime(hostNow: number): number {
    const dur = Math.max(1.0, Number.isFinite(this.durationSec) ? this.durationSec : 1.0);
    const base = Math.max(0.0, Math.min(dur, Number.isFinite(this.positionSec) ? this.positionSec : 0.0));
    if (!this.isAdvancing) {
      return base;
    }
    const elapsed = Math.max(0.0, hostNow - this.hostTimeSec) * this.playbackRate;
    return Math.max(0.0, Math.min(dur, base + elapsed));
  }

  /**
   * 以同一整数总时长同步切分「已播 / 剩余」秒数，保证 elapsed + remaining == total 且同帧翻转。
   */
  static displayTimeComponents(positionSec: number, durationSec: number): DisplayTimeComponents {
    const safeDur = Math.max(0.0, Number.isFinite(durationSec) ? durationSec : 0.0);
    const totalWhole = Math.floor(safeDur);
    const clampedPos = Math.max(0.0, Math.min(safeDur, Number.isFinite(positionSec) ? positionSec : 0.0));
    const elapsedWhole = Math.min(totalWhole, Math.max(0, Math.floor(clampedPos + 0.001)));
    const remainingWhole = Math.max(0, totalWhole - elapsedWhole);
    return {
      elapsedSec: elapsedWhole,
      remainingSec: remainingWhole
    };
  }

  reconciled(
    reportedPos: number,
    newDuration: number,
    newAdvancing: boolean,
    newRate: number,
    hostNow: number,
    discontinuity: boolean
  ): PlaybackProgressAnchor {
    const safeDur = Math.max(
      1.0,
      Number.isFinite(newDuration) && newDuration > 0 ? newDuration : this.durationSec
    );
    const clampedPos = Math.max(0.0, Math.min(safeDur, Number.isFinite(reportedPos) ? reportedPos : 0.0));
    const safeRate = Math.max(0.5, Math.min(2.5, Number.isFinite(newRate) ? newRate : 1.0));

    if (
      discontinuity ||
      this.generation === 0 ||
      newAdvancing !== this.isAdvancing ||
      Math.abs(safeRate - this.playbackRate) > 0.01
    ) {
      return new PlaybackProgressAnchor(
        clampedPos,
        hostNow,
        safeDur,
        newAdvancing,
        safeRate,
        this.generation + 1
      );
    }

    if (!newAdvancing) {
      if (Math.abs(clampedPos - this.positionSec) > 0.005 || Math.abs(safeDur - this.durationSec) > 0.05) {
        return new PlaybackProgressAnchor(
          clampedPos,
          hostNow,
          safeDur,
          false,
          safeRate,
          this.generation
        );
      }
      return this;
    }

    const predicted = this.interpolatedTime(hostNow);
    const drift = clampedPos - predicted;

    // 140ms 防抖死区：保持单调锚点纹丝不动
    if (Math.abs(drift) <= 0.14) {
      if (Math.abs(safeDur - this.durationSec) > 0.25) {
        return new PlaybackProgressAnchor(
          this.positionSec,
          this.hostTimeSec,
          safeDur,
          this.isAdvancing,
          this.playbackRate,
          this.generation
        );
      }
      return this;
    }

    // 超过 650ms：真实外部跳转或长缓冲恢复，立即硬对齐
    if (Math.abs(drift) > 0.65) {
      return new PlaybackProgressAnchor(
        clampedPos,
        hostNow,
        safeDur,
        true,
        safeRate,
        this.generation + 1
      );
    }

    // 140ms..650ms 轻微真实漂移：柔和收敛 35%，连续播放下绝不跨整秒回跳
    let blended = predicted + drift * 0.35;
    if (drift < 0) {
      const currentWholeFloor = Math.floor(predicted + 0.001);
      blended = Math.max(currentWholeFloor, blended);
    }
    blended = Math.max(0.0, Math.min(safeDur, blended));
    return new PlaybackProgressAnchor(
      blended,
      hostNow,
      safeDur,
      true,
      safeRate,
      this.generation
    );
  }
}
