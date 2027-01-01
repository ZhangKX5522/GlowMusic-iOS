import ActivityKit
import SwiftUI
import WidgetKit

/// 批量离线下载实时活动：覆盖灵动岛（紧凑 / 展开 / 最小态）与锁屏横幅
struct DownloadLiveActivityWidget: Widget {
    private let brandRed = Color(red: 0.98, green: 0.18, blue: 0.28)

    var body: some WidgetConfiguration {
        ActivityConfiguration(for: DownloadActivityAttributes.self) { context in
            lockScreenBanner(context: context)
                .activityBackgroundTint(Color(red: 0.09, green: 0.09, blue: 0.11).opacity(0.92))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    HStack(spacing: 6) {
                        Image(systemName: statusIcon(context.state))
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(context.state.isFinished ? .green : brandRed)
                        Text("\(context.state.completedCount)/\(context.state.totalCount)")
                            .font(.caption.monospacedDigit().weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.leading, 4)
                }

                DynamicIslandExpandedRegion(.trailing) {
                    Text(context.state.isFinished ? "完成" : "\(Int(round(context.state.overallProgress * 100)))%")
                        .font(.subheadline.monospacedDigit().bold())
                        .foregroundStyle(context.state.isFinished ? .green : brandRed)
                        .padding(.trailing, 4)
                }

                DynamicIslandExpandedRegion(.center) {
                    Text(context.state.currentTitle)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                }

                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 6) {
                        ProgressView(value: context.state.overallProgress)
                            .tint(context.state.isFinished ? .green : brandRed)
                        HStack {
                            Text(context.attributes.batchTitle)
                                .lineLimit(1)
                            Spacer()
                            Text(context.state.statusSubtitle)
                                .lineLimit(1)
                        }
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 4)
                    .padding(.bottom, 2)
                }
            } compactLeading: {
                Image(systemName: statusIcon(context.state))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(context.state.isFinished ? .green : brandRed)
            } compactTrailing: {
                if context.state.isFinished {
                    Text("完成")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.green)
                } else {
                    Text("\(Int(round(context.state.overallProgress * 100)))%")
                        .font(.caption2.monospacedDigit().weight(.bold))
                        .foregroundStyle(.white)
                }
            } minimal: {
                if context.state.isFinished {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                } else {
                    Gauge(value: context.state.overallProgress) {
                        Image(systemName: "arrow.down")
                    }
                    .gaugeStyle(.accessoryCircularCapacity)
                    .tint(brandRed)
                }
            }
            .keylineTint(brandRed)
        }
    }

    @ViewBuilder
    private func lockScreenBanner(context: ActivityViewContext<DownloadActivityAttributes>) -> some View {
        let state = context.state
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                ZStack {
                    Circle()
                        .fill((state.isFinished ? Color.green : brandRed).opacity(0.18))
                        .frame(width: 36, height: 36)
                    Image(systemName: statusIcon(state))
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(state.isFinished ? .green : brandRed)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(state.currentTitle)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text("\(context.attributes.batchTitle) · \(state.statusSubtitle)")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.68))
                        .lineLimit(1)
                }

                Spacer(minLength: 6)

                VStack(alignment: .trailing, spacing: 1) {
                    Text(state.isFinished ? "完成" : "\(Int(round(state.overallProgress * 100)))%")
                        .font(.subheadline.monospacedDigit().bold())
                        .foregroundStyle(state.isFinished ? .green : brandRed)
                    Text("\(state.completedCount)/\(state.totalCount)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.6))
                }
            }

            ProgressView(value: state.overallProgress)
                .tint(state.isFinished ? .green : brandRed)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
    }

    private func statusIcon(_ state: DownloadActivityAttributes.ContentState) -> String {
        if state.isFinished { return "checkmark.circle.fill" }
        if state.isPaused { return "pause.circle.fill" }
        return "arrow.down.circle.fill"
    }
}
