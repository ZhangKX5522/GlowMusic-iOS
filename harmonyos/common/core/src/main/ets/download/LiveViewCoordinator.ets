import { liveViewManager } from '@kit.LiveViewKit';
import { notificationManager } from '@kit.NotificationKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import {
  DownloadedRecord,
  DownloadTaskState,
  isDownloadStateActiveOrPending
} from '../models/DownloadModels';

const DOMAIN = 0x0000;
const TAG = 'LumiaLiveView';

export interface BatchDownloadLiveSnapshot {
  batchTitle: string;
  currentTitle: string;
  completedCount: number;
  totalCount: number;
  activeCount: number;
  failedCount: number;
  overallProgress: number;
  percent: number;
  isPaused: boolean;
  isAllDone: boolean;
  statusSubtitle: string;
}

/**
 * 鸿蒙「实况窗（LiveViewKit）」批量下载实时进度协调器（1:1 移植 iOS `DownloadLiveActivityCoordinator`）：
 * - 优先使用 `@kit.LiveViewKit` `liveViewManager` 在状态栏胶囊与锁屏卡片实时展示批量下载进度；
 * - 若设备未开通实况窗权益或处于调试自签环境，自动无感降级为 `@kit.NotificationKit` `downloadTemplate` 系统进度条通知；
 * - 内置 650ms 节流防限流，批次全部完成后切为完成摘要并自动归档收起。
 */
export class LiveViewCoordinator {
  private static readonly LIVE_VIEW_ID: number = 4501;
  private static readonly NOTIFICATION_ID: number = 4502;

  private readonly batchRecordIds: Set<string> = new Set();
  private batchTitle: string = '离线下载';
  private liveViewActive: boolean = false;
  private liveViewUnavailable: boolean = false;
  private notificationActive: boolean = false;
  private sequence: number = 0;
  private lastEmitMs: number = 0;
  private enabled: boolean;

  constructor(enabled: boolean = true) {
    this.enabled = enabled;
  }

  noteBatchEnqueued(recordIds: string[], groupTitle?: string): void {
    if (recordIds.length === 0) { return; }
    if (this.batchRecordIds.size === 0) {
      const cleaned = (groupTitle ?? '').trim();
      this.batchTitle = cleaned.length > 0 ? cleaned : '离线下载';
    }
    for (let i = 0; i < recordIds.length; i++) {
      this.batchRecordIds.add(recordIds[i]);
    }
  }

  /**
   * 纯计算当前批次的进度摘要（供 UI、实况窗与 Hypium 单测共用）。
   */
  computeSnapshot(records: DownloadedRecord[]): BatchDownloadLiveSnapshot | undefined {
    const activeOrPaused = records.filter(
      (r: DownloadedRecord) => isDownloadStateActiveOrPending(r.state) || r.state === DownloadTaskState.PAUSED
    );
    if (this.batchRecordIds.size === 0 && activeOrPaused.length > 0) {
      for (let i = 0; i < activeOrPaused.length; i++) {
        this.batchRecordIds.add(activeOrPaused[i].id);
      }
      this.batchTitle = activeOrPaused[0].sourceGroupTitle ?? '离线下载';
    }
    if (this.batchRecordIds.size === 0) { return undefined; }

    const tracked = records.filter((r: DownloadedRecord) => this.batchRecordIds.has(r.id));
    if (tracked.length === 0) { return undefined; }

    const total = tracked.length;
    let completed = 0;
    let activeCount = 0;
    let pausedCount = 0;
    let failedCount = 0;
    let progressSum = 0;
    let primaryDownloading: DownloadedRecord | undefined = undefined;
    let primaryActive: DownloadedRecord | undefined = undefined;
    let primaryPaused: DownloadedRecord | undefined = undefined;

    for (let i = 0; i < tracked.length; i++) {
      const r = tracked[i];
      if (r.state === DownloadTaskState.COMPLETED) {
        completed += 1;
        progressSum += 1.0;
      } else if (isDownloadStateActiveOrPending(r.state)) {
        activeCount += 1;
        if (r.state === DownloadTaskState.DOWNLOADING) {
          progressSum += Math.max(0, Math.min(1, r.progress));
          if (primaryDownloading === undefined) { primaryDownloading = r; }
        }
        if (primaryActive === undefined) { primaryActive = r; }
      } else if (r.state === DownloadTaskState.PAUSED) {
        pausedCount += 1;
        progressSum += Math.max(0, Math.min(1, r.progress));
        if (primaryPaused === undefined) { primaryPaused = r; }
      } else if (r.state === DownloadTaskState.FAILED || r.state === DownloadTaskState.RESTRICTED) {
        failedCount += 1;
      }
    }

    const overall = total > 0 ? Math.max(0, Math.min(1, progressSum / total)) : 0;
    const pct = Math.round(overall * 100);
    const isAllDone = activeCount === 0 && pausedCount === 0;
    const isPaused = activeCount === 0 && pausedCount > 0;
    const primary = primaryDownloading ?? primaryActive ?? primaryPaused ?? tracked[tracked.length - 1];
    const currentTitle = primary !== undefined ? primary.track.title : this.batchTitle;

    let subtitle: string;
    if (isAllDone) {
      subtitle = failedCount > 0
        ? `完成 ${completed} 项 · ${failedCount} 项未下载`
        : `全部 ${completed} 项已离线就绪`;
    } else if (isPaused) {
      subtitle = `已暂停 · ${completed}/${total}`;
    } else {
      subtitle = `${activeCount} 项进行中 · ${pct}%`;
    }

    return {
      batchTitle: this.batchTitle,
      currentTitle,
      completedCount: completed,
      totalCount: total,
      activeCount,
      failedCount,
      overallProgress: overall,
      percent: pct,
      isPaused,
      isAllDone,
      statusSubtitle: subtitle
    };
  }

  sync(records: DownloadedRecord[], force: boolean = false): void {
    const snap = this.computeSnapshot(records);
    if (snap === undefined) {
      if (this.liveViewActive || this.notificationActive) {
        void this.endImmediately();
      }
      return;
    }
    if (!this.enabled) {
      if (snap.isAllDone) { this.batchRecordIds.clear(); }
      return;
    }

    const nowMs = Date.now();
    if (!force && !snap.isAllDone && (this.liveViewActive || this.notificationActive) && nowMs - this.lastEmitMs < 650) {
      return;
    }
    this.lastEmitMs = nowMs;

    void this.dispatchSystemUpdate(snap);
  }

  async endImmediately(): Promise<void> {
    this.batchRecordIds.clear();
    if (this.liveViewActive) {
      this.liveViewActive = false;
      try {
        await liveViewManager.stopLiveView(this.buildLiveViewPayload({
          batchTitle: this.batchTitle,
          currentTitle: '离线下载已结束',
          completedCount: 0,
          totalCount: 0,
          activeCount: 0,
          failedCount: 0,
          overallProgress: 1,
          percent: 100,
          isPaused: false,
          isAllDone: true,
          statusSubtitle: '已取消'
        }));
      } catch {
        // ignore stop errors
      }
    }
    if (this.notificationActive) {
      this.notificationActive = false;
      try {
        await notificationManager.cancel(LiveViewCoordinator.NOTIFICATION_ID);
      } catch {
        // ignore cancel errors
      }
    }
  }

  private async dispatchSystemUpdate(snap: BatchDownloadLiveSnapshot): Promise<void> {
    // 1. 优先尝试鸿蒙原生实况窗（LiveViewKit）
    if (!this.liveViewUnavailable) {
      try {
        const canUse = await liveViewManager.isLiveViewEnabled();
        if (canUse) {
          const payload = this.buildLiveViewPayload(snap);
          if (snap.isAllDone) {
            this.batchRecordIds.clear();
            if (this.liveViewActive) {
              this.liveViewActive = false;
              await liveViewManager.stopLiveView(payload);
            }
            return;
          }
          if (this.liveViewActive) {
            await liveViewManager.updateLiveView(payload);
          } else {
            await liveViewManager.startLiveView(payload);
            this.liveViewActive = true;
          }
          return;
        }
        this.liveViewUnavailable = true;
      } catch (err) {
        this.liveViewUnavailable = true;
        const msg = err instanceof Error ? err.message : String(err);
        hilog.info(DOMAIN, TAG, 'LiveView unavailable, falling back to NotificationKit: %{public}s', msg);
      }
    }

    // 2. 自动优雅降级为系统进度条通知（NotificationKit downloadTemplate）
    try {
      const templateData: Record<string, Object> = {
        'title': snap.isAllDone ? `${snap.batchTitle}完成` : `${snap.batchTitle} (${snap.completedCount}/${snap.totalCount})`,
        'fileName': `${snap.currentTitle} · ${snap.statusSubtitle}`,
        'progressValue': snap.isAllDone ? 100 : snap.percent
      };
      const req: notificationManager.NotificationRequest = {
        id: LiveViewCoordinator.NOTIFICATION_ID,
        isOngoing: !snap.isAllDone,
        content: {
          notificationContentType: notificationManager.ContentType.NOTIFICATION_CONTENT_BASIC_TEXT,
          normal: {
            title: snap.batchTitle,
            text: `${snap.currentTitle} · ${snap.statusSubtitle}`
          }
        },
        template: {
          name: 'downloadTemplate',
          data: templateData
        }
      };
      await notificationManager.publish(req);
      this.notificationActive = !snap.isAllDone;
      if (snap.isAllDone) {
        this.batchRecordIds.clear();
      }
    } catch {
      if (snap.isAllDone) {
        this.batchRecordIds.clear();
      }
    }
  }

  private buildLiveViewPayload(snap: BatchDownloadLiveSnapshot): liveViewManager.LiveView {
    this.sequence += 1;
    const progressLayout: liveViewManager.ProgressLayout = {
      layoutType: liveViewManager.LayoutType.LAYOUT_TYPE_PROGRESS,
      progress: snap.percent,
      color: snap.isAllDone ? '#FF34C759' : '#FFFA233B',
      backgroundColor: '#26FFFFFF'
    };
    const capsule: liveViewManager.TextCapsule = {
      type: liveViewManager.CapsuleType.CAPSULE_TYPE_TEXT,
      status: 1,
      title: snap.isAllDone ? '已离线' : (snap.isPaused ? '已暂停' : `${snap.percent}%`),
      content: `${snap.completedCount}/${snap.totalCount}`,
      backgroundColor: snap.isAllDone ? '#FF248A3D' : '#FFFA233B'
    };
    return {
      id: LiveViewCoordinator.LIVE_VIEW_ID,
      event: 'DELIVERY',
      sequence: this.sequence,
      isMute: true,
      liveViewData: {
        primary: {
          title: snap.batchTitle,
          content: [
            { text: snap.currentTitle },
            { text: ` · ${snap.statusSubtitle}` }
          ],
          keepTime: snap.isAllDone ? 10 : 3600,
          layoutData: progressLayout
        },
        capsule
      }
    };
  }
}
