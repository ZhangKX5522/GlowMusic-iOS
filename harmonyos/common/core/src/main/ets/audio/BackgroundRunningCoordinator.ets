import { common, wantAgent } from '@kit.AbilityKit';
import { backgroundTaskManager } from '@kit.BackgroundTasksKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

const DOMAIN = 0x0000;
const TAG = 'LumiaBgTask';

/**
 * 基于 `@kit.BackgroundTasksKit` 的统一后台保活协调器：
 * - 同时管理 `AUDIO_PLAYBACK`（锁屏/退后台音频）与 `DATA_TRANSFER`（锁屏/退后台批量下载与 Wi-Fi 传歌）；
 * - 任一业务活跃即维持长时任务，两者皆空闲时延迟释放以降低系统功耗。
 */
export class BackgroundRunningCoordinator {
  private context?: common.UIAbilityContext;
  private isRunning: boolean = false;
  private audioRequested: boolean = false;
  private transferRequested: boolean = false;
  private releaseTimerId: number = -1;

  attachContext(context: common.UIAbilityContext): void {
    this.context = context;
  }

  get active(): boolean {
    return this.isRunning;
  }

  async ensureAudioPlaybackRunning(): Promise<void> {
    this.audioRequested = true;
    this.cancelDeferredRelease();
    await this.syncBackgroundModes();
  }

  async ensureDataTransferRunning(): Promise<void> {
    this.transferRequested = true;
    this.cancelDeferredRelease();
    await this.syncBackgroundModes();
  }

  releaseDataTransferRunning(): void {
    this.transferRequested = false;
    if (this.audioRequested) {
      // 仅保留 AUDIO_PLAYBACK 模式，及时释放不再使用的 DATA_TRANSFER 权限
      void this.syncBackgroundModes();
    } else {
      this.scheduleReleaseAfterIdle(4000);
    }
  }

  scheduleReleaseAfterIdle(delayMs: number = 25000): void {
    this.audioRequested = false;
    if (this.transferRequested) {
      // 后台下载仍在进行中，维持 DATA_TRANSFER 保活
      return;
    }
    this.cancelDeferredRelease();
    if (!this.isRunning) {
      return;
    }
    this.releaseTimerId = setTimeout(() => {
      this.releaseTimerId = -1;
      if (!this.audioRequested && !this.transferRequested) {
        void this.stopRunningNow();
      }
    }, Math.max(1000, delayMs));
  }

  async stopRunningNow(): Promise<void> {
    this.audioRequested = false;
    this.transferRequested = false;
    this.cancelDeferredRelease();
    if (!this.isRunning || this.context === undefined) {
      this.isRunning = false;
      return;
    }
    try {
      await backgroundTaskManager.stopBackgroundRunning(this.context);
      hilog.info(DOMAIN, TAG, 'Stopped background running task');
    } catch (err) {
      const msg = err instanceof Error ? err.message : String(err);
      hilog.warn(DOMAIN, TAG, 'stopBackgroundRunning failed: %{public}s', msg);
    } finally {
      this.isRunning = false;
    }
  }

  private async syncBackgroundModes(): Promise<void> {
    if (this.context === undefined) { return; }
    const modes: string[] = [];
    if (this.audioRequested) { modes.push('audioPlayback'); }
    if (this.transferRequested) { modes.push('dataTransfer'); }
    if (modes.length === 0) { return; }

    try {
      const info = this.context.abilityInfo;
      const agentInfo: wantAgent.WantAgentInfo = {
        wants: [
          {
            bundleName: info.bundleName,
            abilityName: info.name
          }
        ],
        actionType: wantAgent.OperationType.START_ABILITY,
        requestCode: 0,
        actionFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG]
      };
      const agent = await wantAgent.getWantAgent(agentInfo);
      if (modes.length > 1) {
        await backgroundTaskManager.startBackgroundRunning(this.context, modes, agent);
      } else if (this.audioRequested) {
        await backgroundTaskManager.startBackgroundRunning(
          this.context,
          backgroundTaskManager.BackgroundMode.AUDIO_PLAYBACK,
          agent
        );
      } else {
        await backgroundTaskManager.startBackgroundRunning(
          this.context,
          backgroundTaskManager.BackgroundMode.DATA_TRANSFER,
          agent
        );
      }
      this.isRunning = true;
      hilog.info(DOMAIN, TAG, 'Started background modes: %{public}s', modes.join(','));
    } catch (err) {
      const msg = err instanceof Error ? err.message : String(err);
      hilog.warn(DOMAIN, TAG, 'startBackgroundRunning skipped/failed: %{public}s', msg);
    }
  }

  private cancelDeferredRelease(): void {
    if (this.releaseTimerId !== -1) {
      clearTimeout(this.releaseTimerId);
      this.releaseTimerId = -1;
    }
  }
}
