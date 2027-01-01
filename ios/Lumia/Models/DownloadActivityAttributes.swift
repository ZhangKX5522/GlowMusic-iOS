#if os(iOS) && canImport(ActivityKit)
import ActivityKit
import Foundation

/// 灵动岛与锁屏实时下载进度 ActivityKit 模型（同时编入 GlowMusic 主 App 与 GlowMusicWidgets 扩展）
struct DownloadActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var currentTitle: String
        var completedCount: Int
        var totalCount: Int
        var activeCount: Int
        var overallProgress: Double
        var isPaused: Bool
        var isFinished: Bool
        var statusSubtitle: String
    }

    var batchTitle: String
}
#endif
