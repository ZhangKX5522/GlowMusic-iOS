import Foundation

/// 网易云播客节目（电台 Radio）元数据模型
struct PodcastShow: Codable, Identifiable, Hashable, Sendable {
    var id: String                  // radioId
    var name: String
    var hostName: String
    var hostAvatarUrl: String
    var coverUrl: String
    var category: String
    var description: String
    var programCount: Int
    var subCount: Int
    var feeScope: Int
    var isSubscribed: Bool
    var lastProgramName: String?

    var isPaidShow: Bool {
        feeScope > 0
    }

    var formattedSubCount: String {
        if subCount >= 100_000_000 { return String(format: "%.1f亿订阅", Double(subCount) / 100_000_000.0) }
        if subCount >= 10_000 { return String(format: "%.1f万订阅", Double(subCount) / 10_000.0) }
        if subCount > 0 { return "\(subCount) 订阅" }
        return ""
    }

    func toCatalogCard() -> CatalogCard {
        CatalogCard(
            id: id,
            kind: "ne-podcast",
            backend: "netease",
            title: name,
            subtitle: hostName.isEmpty ? "网易云播客" : hostName,
            description: description.isEmpty ? nil : description,
            badge: category.isEmpty ? "播客" : category,
            artworkUrl: coverUrl,
            trackCount: programCount > 0 ? programCount : nil,
            appleMusicUrl: nil
        )
    }
}

/// 播客剧集分页返回模型
struct PodcastEpisodePage: Sendable {
    var episodes: [TrackItem]
    var totalCount: Int
    var hasMore: Bool
}

/// 播客聚合搜索返回模型（同时包含播客节目与单集声音）
struct PodcastSearchResult: Sendable {
    var shows: [PodcastShow]
    var episodes: [TrackItem]
    var succeeded: Bool
    var errorMessage: String?

    static let empty = PodcastSearchResult(shows: [], episodes: [], succeeded: true, errorMessage: nil)
}

/// 播客主页发现分组
struct PodcastHomeSection: Identifiable, Sendable {
    var id: String
    var title: String
    var subtitle: String?
    var shows: [PodcastShow]
    var episodes: [TrackItem]
}
