import { common, wantAgent } from '@kit.AbilityKit';
import { backgroundTaskManager } from '@kit.BackgroundTasksKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

const DOMAIN = 0x0000;
const TAG = 'LumiaBgTask';

/**
 * 基于 `@kit.BackgroundTasksKit` 的后台音频保活协调器：
 * - 起播时申请 `BackgroundMode.AUDIO_PLAYBACK` 长时任务，保证息屏与退后台播放不断链；
 * - 暂停闲置后自动释放长时任务以降低系统功耗。
 */
export class BackgroundRunningCoordinator {
  private context?: common.UIAbilityContext;
  private isRunning: boolean = false;
  private releaseTimerId: number = -1;

  attachContext(context: common.UIAbilityContext): void {
    this.context = context;
  }

  get active(): boolean {
    return this.isRunning;
  }

  async ensureAudioPlaybackRunning(): Promise<void> {
    this.cancelDeferredRelease();
    if (this.isRunning || this.context === undefined) {
      return;
    }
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
      await backgroundTaskManager.startBackgroundRunning(
        this.context,
        backgroundTaskManager.BackgroundMode.AUDIO_PLAYBACK,
        agent
      );
      this.isRunning = true;
      hilog.info(DOMAIN, TAG, 'Started AUDIO_PLAYBACK background running task');
    } catch (err) {
      const msg = err instanceof Error ? err.message : String(err);
      hilog.warn(DOMAIN, TAG, 'startBackgroundRunning skipped/failed: %{public}s', msg);
    }
  }

  scheduleReleaseAfterIdle(delayMs: number = 25000): void {
    this.cancelDeferredRelease();
    if (!this.isRunning) {
      return;
    }
    this.releaseTimerId = setTimeout(() => {
      this.releaseTimerId = -1;
      void this.stopRunningNow();
    }, Math.max(1000, delayMs));
  }

  async stopRunningNow(): Promise<void> {
    this.cancelDeferredRelease();
    if (!this.isRunning || this.context === undefined) {
      this.isRunning = false;
      return;
    }
    try {
      await backgroundTaskManager.stopBackgroundRunning(this.context);
      hilog.info(DOMAIN, TAG, 'Stopped AUDIO_PLAYBACK background running task');
    } catch (err) {
      const msg = err instanceof Error ? err.message : String(err);
      hilog.warn(DOMAIN, TAG, 'stopBackgroundRunning failed: %{public}s', msg);
    } finally {
      this.isRunning = false;
    }
  }

  private cancelDeferredRelease(): void {
    if (this.releaseTimerId !== -1) {
      clearTimeout(this.releaseTimerId);
      this.releaseTimerId = -1;
    }
  }
}
