import Foundation

/// 音源与省流策略配置：
/// - 默认仅启用网易云音乐主源，彻底隐藏酷狗与 QQ 音乐的设置、展示与后台网络加载，降低流量与功耗。
/// - 用户可在「设置 -> 其他音源」中按需手动开启 QQ 音乐、酷狗概念版或 Apple Music 搜索。
/// - 逐字歌词默认保留全平台竞速（TTML / QQ / 酷狗 / 网易云），同时在设置中提供可选开关供用户按需收紧为仅已启用音源。
struct AudioSourcePolicy: Codable, Equatable, Sendable {
    var enableQQMusic: Bool = false
    var enableKugou: Bool = false
    var enableBilibili: Bool = false
    var enableAppleMusicSearch: Bool = false
    /// 是否保留全平台逐字歌词竞速（默认开启；关闭后仅使用本地/TTML + 已启用音源）
    var enableMultiPlatformLyricRacing: Bool = true

    static let `default` = AudioSourcePolicy()

    init(
        enableQQMusic: Bool = false,
        enableKugou: Bool = false,
        enableBilibili: Bool = false,
        enableAppleMusicSearch: Bool = false,
        enableMultiPlatformLyricRacing: Bool = true
    ) {
        self.enableQQMusic = enableQQMusic
        self.enableKugou = enableKugou
        self.enableBilibili = enableBilibili
        self.enableAppleMusicSearch = enableAppleMusicSearch
        self.enableMultiPlatformLyricRacing = enableMultiPlatformLyricRacing
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enableQQMusic = try c.decodeIfPresent(Bool.self, forKey: .enableQQMusic) ?? false
        enableKugou = try c.decodeIfPresent(Bool.self, forKey: .enableKugou) ?? false
        enableBilibili = try c.decodeIfPresent(Bool.self, forKey: .enableBilibili) ?? false
        enableAppleMusicSearch = try c.decodeIfPresent(Bool.self, forKey: .enableAppleMusicSearch) ?? false
        enableMultiPlatformLyricRacing = try c.decodeIfPresent(Bool.self, forKey: .enableMultiPlatformLyricRacing) ?? true
    }

    /// 当前在资料库 / 侧边栏 / 账号同步中生效的平台列表（顺序固定：网易云优先）
    var enabledSyncPlatforms: [SyncPlatform] {
        var list: [SyncPlatform] = [.netease]
        if enableQQMusic { list.append(.qq) }
        if enableKugou { list.append(.kugou) }
        if enableBilibili { list.append(.bilibili) }
        return list
    }

    /// 主页与浏览区允许展示和按需加载的曲库后端标识
    var enabledCatalogBackends: [String] {
        var list: [String] = ["netease"]
        if enableQQMusic { list.append("qq") }
        if enableKugou { list.append("kugou") }
        if enableBilibili { list.append("bilibili") }
        return list
    }

    /// 搜索页允许切换的具体单平台列表（始终以网易云为首位，默认单源搜索避免并发多平台）
    var enabledSearchFilters: [SearchSourceFilter] {
        var list: [SearchSourceFilter] = [.netease]
        if enableQQMusic { list.append(.qq) }
        if enableKugou { list.append(.kugou) }
        if enableBilibili { list.append(.bilibili) }
        if enableAppleMusicSearch { list.append(.itunes) }
        return list
    }

    /// 播放流解析与封面兜底允许访问的在线后端集合
    var enabledPlaybackBackends: Set<String> {
        var set: Set<String> = ["netease"]
        if enableQQMusic { set.insert("qq") }
        if enableKugou { set.insert("kugou") }
        if enableBilibili { set.insert("bilibili") }
        if enableAppleMusicSearch { set.insert("itunes") }
        return set
    }

    /// 逐字歌词直连竞速允许请求的国内平台列表
    var allowedLyricPlatformProviders: [String] {
        if enableMultiPlatformLyricRacing {
            return ["qq", "kugou", "netease"]
        }
        return enabledCatalogBackends.filter { $0 != "bilibili" }
    }

    var hasAnySecondaryAudioSource: Bool {
        enableQQMusic || enableKugou || enableBilibili || enableAppleMusicSearch
    }

    func isBackendEnabled(_ backend: String) -> Bool {
        switch backend.lowercased() {
        case "netease", "local":
            return true
        case "qq":
            return enableQQMusic
        case "kugou":
            return enableKugou
        case "bilibili":
            return enableBilibili
        case "itunes", "apple_music", "smtc":
            return enableAppleMusicSearch
        default:
            return false
        }
    }

    func isPlatformEnabled(_ platform: SyncPlatform) -> Bool {
        switch platform {
        case .netease: return true
        case .qq: return enableQQMusic
        case .kugou: return enableKugou
        case .bilibili: return enableBilibili
        }
    }
}
