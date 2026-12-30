import Foundation

enum DownloadTaskState: String, Codable, Equatable, Sendable {
    case queued
    case resolving
    case downloading
    case paused
    case completed
    case failed
    case restricted

    var isActiveOrPending: Bool {
        self == .queued || self == .resolving || self == .downloading
    }

    var label: String {
        switch self {
        case .queued: return "等待下载"
        case .resolving: return "解析链接..."
        case .downloading: return "下载中"
        case .paused: return "已暂停"
        case .completed: return "已下载"
        case .failed: return "下载失败"
        case .restricted: return "版权/VIP 受限"
        }
    }
}

struct DownloadSettings: Codable, Equatable, Sendable {
    /// 歌曲批量下载首选音质（默认极高 320k，可选标准/无损/Hi-Res）
    var musicQuality: NetEaseQuality = .exhigh
    /// 播客下载首选音质（默认标准 128k，大幅节省长音频空间；可按需切 320k）
    var podcastQuality: NetEaseQuality = .standard
    /// 仅在 Wi-Fi 下执行下载
    var wifiOnly: Bool = false
    /// 同时下载任务数上限（1...3，避免触发接口频控）
    var maxConcurrentDownloads: Int = 2
    /// 下载歌曲时顺带离线缓存同步歌词与封面
    var cacheLyricsWithAudio: Bool = true

    static let `default` = DownloadSettings()
}

struct DownloadedRecord: Codable, Identifiable, Equatable, Sendable {
    var id: String                     // track.canonicalKey
    var track: TrackItem
    var sourceGroupTitle: String?
    var state: DownloadTaskState
    var progress: Double
    var bytesWritten: Int64
    var totalBytes: Int64
    var localRelativePath: String?     // 沙盒无关相对路径：audio/<hash>.<ext>
    var fileExtension: String?
    var qualityLabel: String?
    var errorMessage: String?
    var createdAt: Double
    var completedAt: Double?

    var isPodcast: Bool { track.isPodcastEpisode }
    var isCompleted: Bool { state == .completed && !(localRelativePath ?? "").isEmpty }

    init(
        id: String,
        track: TrackItem,
        sourceGroupTitle: String? = nil,
        state: DownloadTaskState = .queued,
        progress: Double = 0,
        bytesWritten: Int64 = 0,
        totalBytes: Int64 = 0,
        localRelativePath: String? = nil,
        fileExtension: String? = nil,
        qualityLabel: String? = nil,
        errorMessage: String? = nil,
        createdAt: Double = Date().timeIntervalSince1970,
        completedAt: Double? = nil
    ) {
        self.id = id
        self.track = track
        self.sourceGroupTitle = sourceGroupTitle
        self.state = state
        self.progress = max(0, min(1, progress.isFinite ? progress : 0))
        self.bytesWritten = max(0, bytesWritten)
        self.totalBytes = max(0, totalBytes)
        self.localRelativePath = localRelativePath
        self.fileExtension = fileExtension
        self.qualityLabel = qualityLabel
        self.errorMessage = errorMessage
        self.createdAt = createdAt
        self.completedAt = completedAt
    }
}

struct DownloadsPersistenceBundle: Codable, Sendable {
    var version: Int
    var records: [DownloadedRecord]
    var updatedAt: Double

    init(version: Int = 1, records: [DownloadedRecord] = [], updatedAt: Double = Date().timeIntervalSince1970) {
        self.version = version
        self.records = records
        self.updatedAt = updatedAt
    }
}
