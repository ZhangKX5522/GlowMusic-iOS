#if os(iOS) && canImport(ActivityKit)
import ActivityKit
#elseif canImport(AppKit)
import AppKit
#endif
import Foundation
import QuartzCore

/// 批量下载灵动岛 / 锁屏实时活动协调器（macOS 同步至 Dock 图标徽章）
@MainActor
final class DownloadLiveActivityCoordinator {
#if os(iOS) && canImport(ActivityKit)
    private var currentActivity: Activity<DownloadActivityAttributes>?
    private var batchRecordIds: Set<String> = []
    private var batchTitle: String = "离线下载"
    private var lastUpdateAt: CFTimeInterval = 0

    func noteBatchEnqueued(recordIds: [String], groupTitle: String?) {
        guard !recordIds.isEmpty else { return }
        if batchRecordIds.isEmpty {
            if let g = groupTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !g.isEmpty {
                batchTitle = g
            } else {
                batchTitle = "离线下载"
            }
        }
        batchRecordIds.formUnion(recordIds)
    }

    func sync(records: [DownloadedRecord], force: Bool = false) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }

        // 恢复已有活动引用（如后台唤醒或冷启后重连）
        if currentActivity == nil {
            currentActivity = Activity<DownloadActivityAttributes>.activities.first
        }

        let activeOrPaused = records.filter { $0.state.isActiveOrPending || $0.state == .paused }
        if batchRecordIds.isEmpty && !activeOrPaused.isEmpty {
            batchRecordIds = Set(activeOrPaused.map(\.id))
            batchTitle = activeOrPaused.first?.sourceGroupTitle ?? "离线下载"
        }

        // 若无进行中批次且无现有活动，无需操作
        if batchRecordIds.isEmpty && currentActivity == nil {
            return
        }

        // 过滤当前批次对应的记录（若全部被用户删除则立即结束）
        let tracked = records.filter { batchRecordIds.contains($0.id) }
        if tracked.isEmpty {
            endImmediately()
            return
        }

        let total = tracked.count
        let completed = tracked.filter { $0.state == .completed }.count
        let activeItems = tracked.filter { $0.state.isActiveOrPending }
        let pausedItems = tracked.filter { $0.state == .paused }
        let failedCount = tracked.filter { $0.state == .failed || $0.state == .restricted }.count

        let progressSum = tracked.reduce(0.0) { acc, r in
            if r.state == .completed { return acc + 1.0 }
            if r.state == .downloading || r.state == .paused {
                return acc + min(1.0, max(0.0, r.progress))
            }
            return acc
        }
        let overall = total > 0 ? min(1.0, max(0.0, progressSum / Double(total))) : 0

        let isAllDone = activeItems.isEmpty && pausedItems.isEmpty
        let isPaused = activeItems.isEmpty && !pausedItems.isEmpty

        let primaryTrack = activeItems.first(where: { $0.state == .downloading })
            ?? activeItems.first
            ?? pausedItems.first
            ?? tracked.last
        let currentTitle = primaryTrack?.track.title ?? batchTitle

        let pct = Int(round(overall * 100))
        let subtitle: String
        if isAllDone {
            if failedCount > 0 {
                subtitle = "完成 \(completed) 项 · \(failedCount) 项未下载"
            } else {
                subtitle = "全部 \(completed) 项已离线就绪"
            }
        } else if isPaused {
            subtitle = "已暂停 · \(completed)/\(total)"
        } else {
            subtitle = "\(activeItems.count) 项进行中 · \(pct)%"
        }

        let state = DownloadActivityAttributes.ContentState(
            currentTitle: currentTitle,
            completedCount: completed,
            totalCount: total,
            activeCount: activeItems.count,
            overallProgress: overall,
            isPaused: isPaused,
            isFinished: isAllDone,
            statusSubtitle: subtitle
        )

        let now = CACurrentMediaTime()
        if !force && !isAllDone && currentActivity != nil && (now - lastUpdateAt) < 0.65 {
            return
        }
        lastUpdateAt = now

        if isAllDone {
            let finalContent = ActivityContent(state: state, staleDate: nil)
            if let activity = currentActivity {
                currentActivity = nil
                batchRecordIds.removeAll()
                Task {
                    await activity.end(finalContent, dismissalPolicy: .after(Date().addingTimeInterval(10)))
                }
            } else {
                batchRecordIds.removeAll()
            }
            return
        }

        let content = ActivityContent(state: state, staleDate: Date().addingTimeInterval(3600))
        if let activity = currentActivity {
            Task {
                await activity.update(content)
            }
        } else {
            let attributes = DownloadActivityAttributes(batchTitle: batchTitle)
            do {
                currentActivity = try Activity.request(attributes: attributes, content: content, pushType: nil)
                #if DEBUG
                print("[LiveActivity] STARTED id=\(currentActivity?.id ?? "-") title=\(batchTitle)")
                #endif
            } catch {
                #if DEBUG
                print("[LiveActivity] REQUEST_ERROR: \(error)")
                #endif
            }
        }
    }

    func endImmediately() {
        batchRecordIds.removeAll()
        let activities = Activity<DownloadActivityAttributes>.activities
        currentActivity = nil
        guard !activities.isEmpty else { return }
        for act in activities {
            Task {
                await act.end(nil, dismissalPolicy: .immediate)
            }
        }
    }
#else
    func noteBatchEnqueued(recordIds: [String], groupTitle: String?) {}

    func sync(records: [DownloadedRecord], force: Bool = false) {
        #if os(macOS)
        let activeCount = records.filter { $0.state.isActiveOrPending }.count
        NSApp?.dockTile.badgeLabel = activeCount > 0 ? "\(activeCount)" : nil
        #endif
    }

    func endImmediately() {
        #if os(macOS)
        NSApp?.dockTile.badgeLabel = nil
        #endif
    }
#endif
}
