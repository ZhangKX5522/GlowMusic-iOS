import Foundation

/// 播放列表分类（兼容音乐、播客、本地导入与混合列表）
enum UserPlaylistKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case music
    case podcast
    case local
    case mixed

    var id: String { rawValue }

    var label: String {
        switch self {
        case .music: return "音乐"
        case .podcast: return "播客"
        case .local: return "本地"
        case .mixed: return "综合"
        }
    }

    var systemImage: String {
        switch self {
        case .music: return "music.note.list"
        case .podcast: return "waveform.circle.fill"
        case .local: return "folder.fill"
        case .mixed: return "square.stack.fill"
        }
    }
}

/// 曲目列表排序方式（同时适用于播放列表、本地音乐与下载管理）
enum TrackSortOrder: String, Codable, CaseIterable, Identifiable, Sendable {
    case manual
    case addedNewest
    case titleAscending
    case artistAscending
    case durationAscending
    case durationDescending

    var id: String { rawValue }

    var label: String {
        switch self {
        case .manual: return "手动顺序"
        case .addedNewest: return "最近添加"
        case .titleAscending: return "按标题"
        case .artistAscending: return "按艺人 / 主播"
        case .durationAscending: return "时长从短到长"
        case .durationDescending: return "时长从长到短"
        }
    }
}

/// 单个播放列表独立持久化的播放断点与播控状态：
/// 无论用户去播放其他播放列表、搜索单曲还是冷重启 App，本列表的曲目、秒数与播放/暂停态均完整保留，绝不清空。
struct PlaylistPlaybackSnapshot: Codable, Equatable, Sendable {
    var currentTrackKey: String?
    var currentTrackIndex: Int
    var positionSec: Double
    var wasPlaying: Bool
    var isShuffled: Bool
    var repeatMode: RepeatMode
    var playbackRate: Float
    var updatedAt: Double

    static let empty = PlaylistPlaybackSnapshot(
        currentTrackKey: nil,
        currentTrackIndex: 0,
        positionSec: 0,
        wasPlaying: false,
        isShuffled: false,
        repeatMode: .off,
        playbackRate: 1.0,
        updatedAt: 0
    )

    /// 是否已经保存过有效的播放进度或当前曲目
    var hasSavedBreakpoint: Bool {
        if let key = currentTrackKey, !key.isEmpty {
            return true
        }
        return positionSec > 0.5
    }

    init(
        currentTrackKey: String? = nil,
        currentTrackIndex: Int = 0,
        positionSec: Double = 0,
        wasPlaying: Bool = false,
        isShuffled: Bool = false,
        repeatMode: RepeatMode = .off,
        playbackRate: Float = 1.0,
        updatedAt: Double = 0
    ) {
        self.currentTrackKey = currentTrackKey
        self.currentTrackIndex = max(0, currentTrackIndex)
        self.positionSec = max(0, positionSec.isFinite ? positionSec : 0)
        self.wasPlaying = wasPlaying
        self.isShuffled = isShuffled
        self.repeatMode = repeatMode
        self.playbackRate = max(0.5, min(2.5, playbackRate.isFinite ? playbackRate : 1.0))
        self.updatedAt = updatedAt
    }

    enum CodingKeys: String, CodingKey {
        case currentTrackKey, currentTrackIndex, positionSec, wasPlaying
        case isShuffled, repeatMode, playbackRate, updatedAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        currentTrackKey = try c.decodeIfPresent(String.self, forKey: .currentTrackKey)
        currentTrackIndex = max(0, try c.decodeIfPresent(Int.self, forKey: .currentTrackIndex) ?? 0)
        let rawPos = try c.decodeIfPresent(Double.self, forKey: .positionSec) ?? 0
        positionSec = max(0, rawPos.isFinite ? rawPos : 0)
        wasPlaying = try c.decodeIfPresent(Bool.self, forKey: .wasPlaying) ?? false
        isShuffled = try c.decodeIfPresent(Bool.self, forKey: .isShuffled) ?? false
        repeatMode = (try? c.decode(RepeatMode.self, forKey: .repeatMode)) ?? .off
        let rawRate = try c.decodeIfPresent(Float.self, forKey: .playbackRate) ?? 1.0
        playbackRate = max(0.5, min(2.5, rawRate.isFinite ? rawRate : 1.0))
        updatedAt = try c.decodeIfPresent(Double.self, forKey: .updatedAt) ?? 0
    }
}

/// 用户受管播放列表实体：每个播放列表独立保存曲目序列、排序偏好与播放断点快照
struct UserPlaylist: Codable, Identifiable, Equatable, Sendable {
    var id: String
    var name: String
    var note: String
    var kind: UserPlaylistKind
    var tracks: [TrackItem]
    var sortOrder: TrackSortOrder
    var playbackState: PlaylistPlaybackSnapshot
    var createdAt: Double
    var updatedAt: Double

    init(
        id: String = UUID().uuidString,
        name: String,
        note: String = "",
        kind: UserPlaylistKind = .music,
        tracks: [TrackItem] = [],
        sortOrder: TrackSortOrder = .manual,
        playbackState: PlaylistPlaybackSnapshot = .empty,
        createdAt: Double = Date().timeIntervalSince1970,
        updatedAt: Double = Date().timeIntervalSince1970
    ) {
        self.id = id
        self.name = name
        self.note = note
        self.kind = kind
        self.tracks = tracks
        self.sortOrder = sortOrder
        self.playbackState = playbackState
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    /// 按当前播放列表排序策略输出的展示/播放序列
    var orderedTracks: [TrackItem] {
        switch sortOrder {
        case .manual:
            return tracks
        case .addedNewest:
            return tracks.sorted { ($0.addedAt ?? 0) > ($1.addedAt ?? 0) }
        case .titleAscending:
            return tracks.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        case .artistAscending:
            return tracks.sorted {
                let cmp = $0.artist.localizedStandardCompare($1.artist)
                return cmp == .orderedSame
                    ? ($0.title.localizedStandardCompare($1.title) == .orderedAscending)
                    : (cmp == .orderedAscending)
            }
        case .durationAscending:
            return tracks.sorted { $0.durationSec < $1.durationSec }
        case .durationDescending:
            return tracks.sorted { $0.durationSec > $1.durationSec }
        }
    }

    /// 解析当前已保存断点在 `orderedTracks` 中对应的准确索引与曲目
    func resolvedSavedTrack() -> (index: Int, track: TrackItem)? {
        let list = orderedTracks
        guard !list.isEmpty else { return nil }
        let idx = playbackState.currentTrackIndex
        if let savedKey = playbackState.currentTrackKey, !savedKey.isEmpty {
            if list.indices.contains(idx), list[idx].canonicalKey == savedKey {
                return (idx, list[idx])
            }
            if let matchedIdx = list.firstIndex(where: { $0.canonicalKey == savedKey }) {
                return (matchedIdx, list[matchedIdx])
            }
        }
        if list.indices.contains(idx) {
            return (idx, list[idx])
        }
        return (0, list[0])
    }

    /// 用于卡片封面的前 4 张非空封面 URL
    var coverArtworkUrls: [String] {
        var urls: [String] = []
        var seen = Set<String>()
        for t in tracks {
            let u = t.artworkUrl.trimmingCharacters(in: .whitespacesAndNewlines)
            if !u.isEmpty, seen.insert(u).inserted {
                urls.append(u)
                if urls.count >= 4 { break }
            }
        }
        return urls
    }

    var totalDurationSec: Double {
        tracks.reduce(0) { $0 + max(0, $1.durationSec) }
    }
}

/// 磁盘持久化容器（支持主文件 + 备份文件原子落盘）
struct PlaylistsPersistenceBundle: Codable, Sendable {
    var version: Int
    var activePlaylistId: String?
    var playlists: [UserPlaylist]
    var updatedAt: Double

    init(
        version: Int = 1,
        activePlaylistId: String? = nil,
        playlists: [UserPlaylist] = [],
        updatedAt: Double = Date().timeIntervalSince1970
    ) {
        self.version = version
        self.activePlaylistId = activePlaylistId
        self.playlists = playlists
        self.updatedAt = updatedAt
    }
}
