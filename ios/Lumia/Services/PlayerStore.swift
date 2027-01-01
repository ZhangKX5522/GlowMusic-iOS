import Foundation
import Observation
import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Glow Music 全局核心状态协调器：
/// 统筹播放队列、AVPlayer/演示时钟/Apple Music 联动、Codex 歌词舞台同步、专辑封面取色、调参与手动特效、Bridge 曲库与设置
@Observable
@MainActor
final class PlayerStore {
    let library: LibraryStore
    let playlists: PlaylistStore
    let downloads: DownloadManager
    let mirrorStore: LibraryMirrorStore
    let favoriteCoordinator: FavoriteCoordinator
    let systemVolume: SystemVolumeController
    let audio = AudioEngine()
    let stage = LyricStageController()

    /// 跨 Tab / 播放页「前往艺人 / 前往专辑」待执行的路由目标
    var pendingRouteTarget: CatalogRouteTarget? = nil
    /// 播放页收起动画完成后立即交付给前台 NavigationStack 的路由目标（避免被 fullScreen 遮盖时 push 卡黑）
    var deferredRouteAfterDismiss: CatalogRouteTarget? = nil

    // MARK: - Playback State
    var currentTrack: TrackItem?
    var queue: [TrackItem] = []
    var queueIndex: Int = 0
    var isPlaying: Bool = false {
        didSet {
            if isPlaying != oldValue {
                refreshIdleTimerState()
            }
        }
    }
    var currentTimeSec: Double = 0
    var durationSec: Double = 0
    /// 播控进度条单调平滑锚点（仅在状态变化、跳转或真实大漂移时更新，杜绝轮询跳帧与秒数忽快忽慢）
    var progressAnchor: PlaybackProgressAnchor = .zero
    /// 与 iOS 系统真实输出音量实时双向同步（[0..1]）
    var volume: Float = 1.0
    /// 当前音频输出路由名称（如 AirPods Pro / iPhone / iPad），随系统路由实时刷新
    var audioRouteName: String = SystemVolumeController.readCurrentAudioRouteName()
    var isShuffled: Bool = false
    var repeatMode: RepeatMode = .off
    var playbackRate: Float = 1.0
    var qualityBadge: String = "无损"

    var activePlaylistId: String? { playlists.activePlaylistId }
    var activePlaylist: UserPlaylist? { playlists.activePlaylist }

    // MARK: - UI & Sheet Presentation
    var isPlayerExpanded: Bool = false {
        didSet {
            if isPlayerExpanded != oldValue {
                refreshIdleTimerState()
            }
        }
    }
    var showLyrics: Bool = false {
        didSet {
            if showLyrics != oldValue {
                stage.setLyricsLayerVisible(showLyrics)
                refreshIdleTimerState()
            }
        }
    }
    var showTranslation: Bool = true
    var isBrowsingLyrics: Bool = false
    var lyricStatusText: String = "等待歌词"
    var lyricSourceLabel: String = ""
    var stageErrorCode: String? = nil
    var stageReady: Bool = false
    var statusBanner: String? = nil
    /// 最近一次上游音频加载/播放失败错误文案，与正常暂停明确区分 (F21)
    var playbackErrorText: String? = nil

    // MARK: - Dynamic Album Artwork & Colors
    var currentArtworkImage: UIImage? {
        didSet {
            if let img = currentArtworkImage {
                stage.updateArtwork(img)
            } else if currentTrack == nil {
                stage.updateArtwork(nil)
            }
        }
    }
    var currentCoverDataUrl: String?
    var albumPalette: AlbumPalette = .defaultDarkVelvet {
        didSet {
            stage.updatePalette(albumPalette)
        }
    }

    // MARK: - Lyric Engine Config & Manual Glow
    var engineConfig: EngineConfig = .default
    var lyricOffsetSec: Double = 0.0
    var manualGlowBackup: [String: [ManualGlowMark]] = [:]
    /// 单曲繁简转换偏好（按 track.canonicalKey 独立持久化，默认保持原样）
    var trackChineseScriptModes: [String: ChineseScriptMode] = [:]
    /// 单曲独立词源偏好（按 track.canonicalKey 独立持久化，未单独设置时默认跟随自动最优/全局默认词源）
    var trackLyricSourcePrefs: [String: LyricSourcePref] = [:]

    // MARK: - Bridge & Settings
    var bridgeBaseURL: String
    var bridgeOnline: Bool = false
    var bridgeSettings: BridgeAppSettings = .default
    var kugouQuality: KugouQuality = .flac
    var bilibiliQuality: BilibiliQuality = .high192k
    var mediaCacheLimit: MediaCacheLimitOption = MediaCacheLimitOption.loadPersisted()
    var sourcePolicy: AudioSourcePolicy = .default
    var accounts: AccountsState = .empty
    var appleMusicSyncEnabled: Bool = false
    var lyricEngineMode: LyricEngineMode = .auto
    var stageRendererBackend: StageRendererBackend = .metal
    var stageRenderProfile: StageRenderProfile = .balanced
    var keepScreenAwakeOnLyrics: Bool = true
    #if os(macOS)
    /// macOS 专属逐字歌词字号（默认「标准 36pt」，可在设置中实时调节；iOS / 鸿蒙不受影响）
    var macLyricFontSize: MacLyricFontSize = MacLyricFontSize.loadPersisted()
    /// macOS 顶部菜单栏迷你播控显隐开关（默认开启）
    var showMacMenuBarPlayer: Bool = {
        let key = "lumia.mac.showMenuBarPlayer.v1"
        if UserDefaults.standard.object(forKey: key) == nil { return true }
        return UserDefaults.standard.bool(forKey: key)
    }()

    func setMacLyricFontSize(_ size: MacLyricFontSize) {
        guard macLyricFontSize != size else { return }
        macLyricFontSize = size
        size.save(to: defaults)
        stage.setFontScale(size.scale)
    }

    func setShowMacMenuBarPlayer(_ show: Bool) {
        guard showMacMenuBarPlayer != show else { return }
        showMacMenuBarPlayer = show
        defaults.set(show, forKey: "lumia.mac.showMenuBarPlayer.v1")
    }
    #endif
    /// 手机登录凭据默认仅保留在本机 Keychain，不自动同步到桌面桥接（需显式开启）(F12)
    var syncCredentialsToBridge: Bool = false

    // MARK: - Catalog & Official Charts Cache
    var homeShelves: [CatalogShelf] = []
    var officialCharts: [CatalogCard] = []
    var recommendedPlaylists: [CatalogCard] = []
    var podcastHomeSections: [PodcastHomeSection] = []
    var subscribedPodcasts: [PodcastShow] = []
    var isLoadingPodcasts: Bool = false
    var catalogBackend: String = "netease"
    var isLoadingCatalog: Bool = false
    var searchHistory: [String] = []
    var cachedHomeShelvesByBackend: [String: [CatalogShelf]] = [:]
    var cachedChartsByBackend: [String: [CatalogCard]] = [:]
    var cachedRecommendedPlaylistsByBackend: [String: [CatalogCard]] = [:]
    /// 歌单/榜单详情内存缓存（按 backend|kind|id 键缓存，防止从全屏播放页返回或重进歌单时重新加载丢滚动位置）
    @ObservationIgnored var catalogDetailCache: [String: CatalogDetail] = [:]
    @ObservationIgnored var catalogDetailCacheOrder: [String] = []

    /// 艺人/专辑详情带 TTL(15m) + LRU(48) 缓存与在途并发合并，杜绝预取撞车、同名串页和无限增长
    struct TimedProfileCacheEntry<T> {
        var value: T
        var storedAt: Date
        var lastAccessTick: UInt64
    }
    static let profileCacheMaxEntries = 48
    static let profileCacheTTLSec: TimeInterval = 900
    @ObservationIgnored var profileCacheTick: UInt64 = 0
    @ObservationIgnored var profileLoadGeneration: UInt64 = 0
    @ObservationIgnored var artistProfileCache: [String: TimedProfileCacheEntry<ArtistProfile>] = [:]
    @ObservationIgnored var albumProfileCache: [String: TimedProfileCacheEntry<AlbumProfile>] = [:]
    @ObservationIgnored var inFlightArtistLoads: [String: (generation: UInt64, task: Task<ArtistProfile, Error>)] = [:]
    @ObservationIgnored var inFlightAlbumLoads: [String: (generation: UInt64, task: Task<AlbumProfile, Error>)] = [:]
    @ObservationIgnored var inflightEnrichKeys: Set<String> = []
    /// 启动恢复最近一次听的歌或恢复暂停态播放列表断点时为 true：仅展示封面/标题/精确断点时间与歌词不自动出声，点播放时无缝从断点起播
    var isCurrentTrackPendingLoad: Bool = false
    var pendingResumePositionSec: Double = 0
    @ObservationIgnored var lastPlaylistProgressPersistAt: CFTimeInterval = 0
    #if os(iOS)
    @ObservationIgnored var mirrorBackgroundTask: UIBackgroundTaskIdentifier = .invalid
    #endif

    // MARK: - Monotonic Clock Calibration for Codex Stage
    var timelineSeq: Int = 0
    var lastCalibrationSentAt: CFTimeInterval = 0
    var lastSystemSnapshotAt: CFTimeInterval = 0
    var lastStageVisualPaused: Bool = true
    var isAppForeground: Bool = true
    var lastObservedSystemTrackId: String = ""
    var playbackSessionId: Int = 0
    enum RecoveryStep { case original, downgraded, crossPlatform }
    var recoveryStep: RecoveryStep = .original
    var recovering = false
    var pendingBackupStreamUrls: [URL] = []
    var pendingBackupStreamHeaders: [String: String] = [:]
    var pendingBackupStreamMime: String?
    var isSwitchingTrack: Bool = false
    var isPlayingAppQueue: Bool = false
    @ObservationIgnored var isUserScrubbing: Bool = false
    @ObservationIgnored var lastScrubPreviewSentAt: CFTimeInterval = 0
    @ObservationIgnored var lastScrubPreviewSec: Double = -1
    @ObservationIgnored var suppressSystemClockUntil: CFTimeInterval = 0
    var lastSentInsets: (top: CGFloat, bottom: CGFloat, left: CGFloat, right: CGFloat, widescreen: Bool) = (0, 0, 0, 0, false)
    var activeLyricTask: Task<Void, Never>?
    var activeArtworkTask: Task<Void, Never>?
    var activePlayResolutionTask: Task<Void, Never>?
    var activeBackgroundArtworkRepairTask: Task<Void, Never>?
    let musicHub: NativeMusicHub
    var currentLyricFormat: LyricFormat = .ttml
    var currentLyricContent: String = ""
    var currentTranslationLrc: String?
    var currentTrackDefaultChineseScript: DetectedChineseScript = .none
    @ObservationIgnored var lastChineseScriptDetectKey: String = ""

    let defaults: UserDefaults
    let bridgeTransport: BridgeAPIClient.Transport?
    let configKey = "glowmusic.engineConfig.v1"
    let bridgeUrlKey = "glowmusic.bridgeURL.v1"
    let offsetKey = "glowmusic.lyricOffset.v1"
    let translationKey = "glowmusic.showTranslation.v1"
    let manualGlowKey = "glowmusic.manualGlowBackup.v1"
    let trackChineseScriptKey = "glowmusic.trackChineseScript.v1"
    let trackLyricSourceKey = "glowmusic.trackLyricSourcePrefs.v1"
    let perTrackLyricSourceMigratedKey = "glowmusic.perTrackLyricSourceMigrated.v1"
    let searchHistoryKey = "glowmusic.searchHistory.v1"
    let lyricEngineModeKey = "glowmusic.lyricEngineMode.v1"
    let stageRendererBackendKey = "glowmusic.stageRendererBackend.v1"
    let stageRenderProfileKey = "glowmusic.stageRenderProfile.v1"
    let keepScreenAwakeKey = "glowmusic.keepScreenAwakeOnLyrics.v1"
    let localStorefrontKey = "glowmusic.localStorefront.v1"
    let localLyricSourceKey = "glowmusic.localLyricSource.v1"
    let localAutoBackfillKey = "glowmusic.localAutoBackfill.v1"
    let localNeQualityKey = "glowmusic.localNeQuality.v1"
    let localQqQualityKey = "glowmusic.localQqQuality.v1"
    let localKugouQualityKey = "glowmusic.localKugouQuality.v1"
    let localBilibiliQualityKey = "glowmusic.localBilibiliQuality.v1"
    let sourcePolicyKey = "glowmusic.audioSourcePolicy.v1"

    var api: BridgeAPIClient {
        BridgeAPIClient(baseURLString: bridgeBaseURL, transport: bridgeTransport)
    }

    init(
        library: LibraryStore,
        playlists: PlaylistStore? = nil,
        downloads: DownloadManager? = nil,
        mirrorStore: LibraryMirrorStore? = nil,
        favoriteCoordinator: FavoriteCoordinator? = nil,
        systemVolume: SystemVolumeController? = nil,
        defaults: UserDefaults = .standard,
        bridgeTransport: BridgeAPIClient.Transport? = nil,
        musicHub: NativeMusicHub = .shared
    ) {
        self.library = library
        self.playlists = playlists ?? PlaylistStore()
        self.downloads = downloads ?? DownloadManager()
        self.musicHub = musicHub
        let resolvedVolume = systemVolume ?? .shared
        self.systemVolume = resolvedVolume
        let resolvedMirror = mirrorStore ?? LibraryMirrorStore()
        self.mirrorStore = resolvedMirror
        self.favoriteCoordinator = favoriteCoordinator ?? FavoriteCoordinator(
            library: library,
            mirrorStore: resolvedMirror,
            defaults: defaults
        )
        self.defaults = defaults
        self.bridgeTransport = bridgeTransport
        self.bridgeBaseURL = defaults.string(forKey: "glowmusic.bridgeURL.v1") ?? BridgeAPIClient.defaultBaseURL
        self.volume = resolvedVolume.volume
        self.audioRouteName = resolvedVolume.routeName
        loadPersistedPreferences()
        wireAudioCallbacks()
        wireStageCallbacks()
        wireSystemVolumeCallbacks()
        AudioBeatAnalyzer.shared.setVisualConsumerActive(shouldStageVisualBeActive)
        self.favoriteCoordinator.onSyncResultNotice = { [weak self] notice in
            self?.showTransientBanner(notice)
            if notice.contains("失败") || notice.contains("异常") {
                HapticsManager.shared.actionError()
            }
        }

        // 启动恢复：优先恢复上次活动的播放列表曲目与精确断点（静默暂停态，不自动出声），其次回退最近播放
        if let activePl = self.playlists.activePlaylist,
           let saved = activePl.resolvedSavedTrack() {
            let ordered = activePl.orderedTracks
            self.queue = ordered
            self.queueIndex = saved.index
            self.isPlayingAppQueue = ordered.count > 1
            self.isShuffled = activePl.playbackState.isShuffled
            self.repeatMode = activePl.playbackState.repeatMode
            self.playbackRate = activePl.playbackState.playbackRate
            self.audio.setPlaybackRate(activePl.playbackState.playbackRate)
            prepareRestoredTrackWithoutAutoplay(saved.track, resumePositionSec: activePl.playbackState.positionSec)
        } else if let lastPlayed = library.recent.first {
            self.queue = library.recent
            self.queueIndex = 0
            prepareRestoredTrackWithoutAutoplay(lastPlayed, resumePositionSec: 0)
        }

        // 启动时若原生 Apple Music 正在播放，自动接管无损联动；若未播放则保持静默，不影响网易云/QQ/酷狗点播
        probeExternalAppleMusicIfNeeded()
    }

    // MARK: - Startup & Bridge / Native Refresh

    /// 收集当前资料库、播放列表及已下载曲目引用的全部封面 URL（用于持久缓存预热与容量清理优先保护）
    func allReferencedArtworkURLs() -> [String] {
        var urls: [String] = []
        urls.reserveCapacity(library.favorites.count + library.recent.count + downloads.records.count + 64)
        for t in library.favorites where !t.artworkUrl.isEmpty { urls.append(t.artworkUrl) }
        for t in library.recent where !t.artworkUrl.isEmpty { urls.append(t.artworkUrl) }
        for pl in playlists.playlists {
            for t in pl.tracks where !t.artworkUrl.isEmpty { urls.append(t.artworkUrl) }
        }
        for rec in downloads.records where !rec.track.artworkUrl.isEmpty {
            urls.append(rec.track.artworkUrl)
        }
        return urls
    }

    func setMediaCacheLimit(_ option: MediaCacheLimitOption) {
        mediaCacheLimit = option
        option.save()
        let preserved = allReferencedArtworkURLs()
        Task(priority: .utility) {
            await ArtworkCacheActor.shared.setDiskCacheLimitBytes(
                option.artworkBudgetBytes,
                preservingArtworkURLs: preserved
            )
            await NativeLyricsService.shared.setDiskCacheLimitBytes(option.lyricBudgetBytes)
        }
    }

    func bootstrap() async {
        // 启动即静默预热 TTML 词库索引到内存与 O(1) 哈希表，加速后续首次搜词
        Task(priority: .utility) {
            await NativeLyricsService.shared.prewarmIndexes()
        }
        // 启动后台按用户设置的缓存上限清理过期磁盘缓存，优先保护播放列表与资料库封面
        let referencedArtworkURLs = allReferencedArtworkURLs()
        let cacheLimit = mediaCacheLimit
        Task(priority: .utility) {
            await ArtworkCacheActor.shared.setDiskCacheLimitBytes(
                cacheLimit.artworkBudgetBytes,
                preservingArtworkURLs: referencedArtworkURLs
            )
            await NativeLyricsService.shared.setDiskCacheLimitBytes(cacheLimit.lyricBudgetBytes)
        }
        // 优先让当前页（首页与登录态）立即可用；历史补图与封面离线预热延后在低优先级后台静默执行
        async let healthTask: Void = refreshBridgeHealthAndSettings()
        async let catalogTask: Void = loadCatalogAndCharts()
        _ = await (healthTask, catalogTask)

        activeBackgroundArtworkRepairTask?.cancel()
        activeBackgroundArtworkRepairTask = Task(priority: .utility) { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(900))
            guard !Task.isCancelled, let self else { return }
            await self.repairMissingLibraryArtworks()
            guard !Task.isCancelled else { return }
            let urlsToCache = self.allReferencedArtworkURLs()
            let base = self.bridgeBaseURL
            await ArtworkCacheActor.shared.prefetchMissingArtworks(urls: urlsToCache, bridgeBaseURL: base)
        }
    }

    /// 自动修复收藏夹与最近播放中缺失或旧沙盒失效的专辑封面（特别是历史 Apple Music 收藏）
    func repairMissingLibraryArtworks() async {
        let sf = bridgeSettings.storefront
        var candidates: [TrackItem] = []
        var pendingBatchUpdates: [(track: TrackItem, artworkUrl: String)] = []
        var seen: Set<String> = []
        let allItems = library.favorites + Array(library.recent.prefix(30))
        for item in allItems {
            let key = item.canonicalKey
            guard !seen.contains(key) else { continue }
            seen.insert(key)
            guard item.backend != "local" else { continue }

            let art = item.artworkUrl.trimmingCharacters(in: .whitespacesAndNewlines)
            if art.isEmpty {
                candidates.append(item)
            } else if art.hasPrefix("file://") || art.hasPrefix("local-art://") {
                if let migrated = ArtworkCacheActor.migratedLocalArtworkSchemeIfPresent(for: art) {
                    if migrated != art {
                        pendingBatchUpdates.append((track: item, artworkUrl: migrated))
                    }
                } else {
                    // 本地缓存文件已不存在，需要从远端补图
                    candidates.append(item)
                }
            }
        }
        if !pendingBatchUpdates.isEmpty {
            library.updateArtworksBatch(pendingBatchUpdates)
            pendingBatchUpdates.removeAll()
        }
        guard !candidates.isEmpty else { return }

        for item in candidates.prefix(25) {
            if Task.isCancelled { break }
            if let remoteArt = await musicHub.lookupItunesArtworkUrl(
                title: item.title,
                artist: item.artist,
                storefront: sf,
                enabledBackends: sourcePolicy.enabledPlaybackBackends
            ) {
                pendingBatchUpdates.append((track: item, artworkUrl: remoteArt))
                if currentTrack?.canonicalKey == item.canonicalKey {
                    currentTrack?.artworkUrl = remoteArt
                    if currentArtworkImage == nil {
                        loadArtworkAndPalette(for: currentTrack ?? item)
                    }
                }
            }
        }
        if !pendingBatchUpdates.isEmpty {
            // 合并连续修图更新为单次后台原子写盘，避免主线程连写 25 次 (F22)
            library.updateArtworksBatch(pendingBatchUpdates)
        }
    }

    // 每个平台独立隔离凭据变更，旧扫码、旧校验和旧写入不能越过换号边界。
    @ObservationIgnored var accountRevision: [SyncPlatform: UInt64] = [:]
    @ObservationIgnored var changingAccounts: Set<SyncPlatform> = []
    @ObservationIgnored var qrKeys: [SyncPlatform: String] = [:]
    @ObservationIgnored var refreshRevision: UInt64 = 0

    func beginAccountChange(_ platform: SyncPlatform) -> UInt64 {
        accountRevision[platform, default: 0] &+= 1
        changingAccounts.insert(platform)
        qrKeys[platform] = nil
        favoriteCoordinator.cancelPendingTasks(for: platform)
        _ = mirrorStore.updateAccount(platform: platform, accountKey: nil)
        switch platform {
        case .netease: accounts.netease = .empty
        case .qq: accounts.qq = .empty
        case .kugou: accounts.kugou = .empty
        case .bilibili: accounts.bilibili = .empty
        }
        return accountRevision[platform, default: 0]
    }

    func finishAccountChange(_ platform: SyncPlatform, revision: UInt64) {
        guard accountRevision[platform] == revision else { return }
        changingAccounts.remove(platform)
        accountRevision[platform, default: 0] &+= 1
    }

    func updateSourcePolicy(_ newPolicy: AudioSourcePolicy) {
        let oldPolicy = sourcePolicy
        sourcePolicy = newPolicy
        if let data = try? JSONEncoder().encode(newPolicy) {
            defaults.set(data, forKey: sourcePolicyKey)
        }

        // 若当前主页音源已被关闭，自动回切至网易云主源
        if !newPolicy.isBackendEnabled(catalogBackend) {
            catalogBackend = "netease"
            homeShelves = cachedHomeShelvesByBackend["netease"] ?? []
        }

        // 清理已关闭音源的账号展示与镜像作用域，避免残留或继续后台同步
        if !newPolicy.enableQQMusic {
            accounts.qq = .empty
            cachedChartsByBackend.removeValue(forKey: "qq")
            cachedRecommendedPlaylistsByBackend.removeValue(forKey: "qq")
            cachedHomeShelvesByBackend.removeValue(forKey: "qq")
        }
        if !newPolicy.enableKugou {
            accounts.kugou = .empty
            cachedChartsByBackend.removeValue(forKey: "kugou")
            cachedRecommendedPlaylistsByBackend.removeValue(forKey: "kugou")
            cachedHomeShelvesByBackend.removeValue(forKey: "kugou")
        }
        if !newPolicy.enableBilibili {
            accounts.bilibili = .empty
            cachedChartsByBackend.removeValue(forKey: "bilibili")
            cachedRecommendedPlaylistsByBackend.removeValue(forKey: "bilibili")
            cachedHomeShelvesByBackend.removeValue(forKey: "bilibili")
        }
        rebuildEnabledCatalogAggregates()
        syncAccountScopesAndRefreshMirrors(triggerRefresh: true)

        // 若用户刚刚手动开启了扩展音源，仅按需校验新开启平台的账号态（不主动拉取其他音源主页）
        let newlyEnabledQQ = !oldPolicy.enableQQMusic && newPolicy.enableQQMusic
        let newlyEnabledKugou = !oldPolicy.enableKugou && newPolicy.enableKugou
        let newlyEnabledBili = !oldPolicy.enableBilibili && newPolicy.enableBilibili
        if newlyEnabledQQ || newlyEnabledKugou || newlyEnabledBili {
            Task { @MainActor [weak self] in
                guard let self else { return }
                if newlyEnabledQQ && self.sourcePolicy.enableQQMusic {
                    self.accounts.qq = await NativeQqService.shared.verifyAccount()
                }
                if newlyEnabledKugou && self.sourcePolicy.enableKugou {
                    self.accounts.kugou = await NativeKugouService.shared.verifyAccount()
                }
                if newlyEnabledBili && self.sourcePolicy.enableBilibili {
                    self.accounts.bilibili = await NativeBilibiliService.shared.verifyAccount()
                }
                self.syncAccountScopesAndRefreshMirrors(triggerRefresh: true)
            }
        }
    }

    func refreshBridgeHealthAndSettings() async {
        refreshRevision &+= 1
        let request = refreshRevision
        let revisions = accountRevision
        let policy = sourcePolicy
        async let nativeNe = NativeNeteaseService.shared.verifyAccount()
        async let nativeQq: QQAccountInfo = policy.enableQQMusic ? NativeQqService.shared.verifyAccount() : .empty
        async let nativeKg: KugouAccountInfo = policy.enableKugou ? NativeKugouService.shared.verifyAccount() : .empty
        async let nativeBili: BilibiliAccountInfo = policy.enableBilibili ? NativeBilibiliService.shared.verifyAccount() : .empty
        async let healthTask = api.checkHealth()
        let (ne, qq, kg, bili) = await (nativeNe, nativeQq, nativeKg, nativeBili)
        guard request == refreshRevision, !Task.isCancelled else { return }
        // 桥接端的登录凭据不能用于本机直连收藏。桥接离线也不阻塞本机镜像恢复。
        for platform in SyncPlatform.allCases where revisions[platform] == accountRevision[platform] && !changingAccounts.contains(platform) {
            switch platform {
            case .netease: accounts.netease = ne
            case .qq: accounts.qq = sourcePolicy.enableQQMusic ? qq : .empty
            case .kugou: accounts.kugou = sourcePolicy.enableKugou ? kg : .empty
            case .bilibili: accounts.bilibili = sourcePolicy.enableBilibili ? bili : .empty
            }
        }
        syncAccountScopesAndRefreshMirrors(triggerRefresh: true)
        let health = await healthTask
        guard request == refreshRevision else { return }
        bridgeOnline = health?.ok == true
        if bridgeOnline, let status = try? await api.fetchAccountStatus(),
           request == refreshRevision, let settings = status.settings {
            bridgeSettings = settings
            saveLocalLyricPreferences()
        }
    }

    // MARK: - Account Scopes, Mirror Refresh & Unified Favorite Sync

    /// 将当前已启用平台的登录状态同步到 LibraryMirrorStore，未启用音源绝不发同步请求
    func syncAccountScopesAndRefreshMirrors(triggerRefresh: Bool) {
        let neKey: String? = (accounts.netease.loggedIn && accounts.netease.uid > 0) ? "\(accounts.netease.uid)" : nil
        let qqKey: String? = (sourcePolicy.enableQQMusic && accounts.qq.loggedIn && !accounts.qq.uin.isEmpty) ? accounts.qq.uin : nil
        let kgKey: String? = (sourcePolicy.enableKugou && accounts.kugou.loggedIn && !accounts.kugou.userid.isEmpty) ? accounts.kugou.userid : nil
        let biliKey: String? = (sourcePolicy.enableBilibili && accounts.bilibili.loggedIn && !accounts.bilibili.mid.isEmpty) ? accounts.bilibili.mid : nil

        let prevNe = mirrorStore.activeScope(for: .netease)?.accountKey
        let prevQq = mirrorStore.activeScope(for: .qq)?.accountKey
        let prevKg = mirrorStore.activeScope(for: .kugou)?.accountKey
        let prevBili = mirrorStore.activeScope(for: .bilibili)?.accountKey

        if prevNe != neKey { favoriteCoordinator.cancelPendingTasks(for: .netease) }
        if prevQq != qqKey { favoriteCoordinator.cancelPendingTasks(for: .qq) }
        if prevKg != kgKey { favoriteCoordinator.cancelPendingTasks(for: .kugou) }
        if prevBili != biliKey { favoriteCoordinator.cancelPendingTasks(for: .bilibili) }

        _ = mirrorStore.updateAccount(platform: .netease, accountKey: neKey)
        _ = mirrorStore.updateAccount(platform: .qq, accountKey: qqKey)
        _ = mirrorStore.updateAccount(platform: .kugou, accountKey: kgKey)
        _ = mirrorStore.updateAccount(platform: .bilibili, accountKey: biliKey)

        if triggerRefresh {
            Task { @MainActor in
                await mirrorStore.refreshAllLoggedIn(force: false)
            }
        }
    }

    func isTrackInLocalLibrary(_ track: TrackItem) -> Bool {
        library.containsTrack(track)
    }

    @discardableResult
    func toggleLocalLibrary(_ track: TrackItem) -> Bool {
        let adding = !library.containsTrack(track)
        library.setMembership(adding, track: track)
        HapticsManager.shared.favoriteToggled(isActive: adding)
        showTransientBanner(adding ? "已添加到本地资料库" : "已从本地资料库移除")
        return adding
    }

    /// 喜欢状态与本地资料库成员身份分开。
    func isTrackFavorite(_ track: TrackItem) -> Bool {
        favoriteCoordinator.isTrackLiked(track)
    }

    /// 统一用户显式星标点击入口：即时更新本地收藏并按原曲来源平台后台同步红心
    @discardableResult
    func toggleTrackFavorite(_ track: TrackItem, showBanner: Bool = true) -> String {
        let msg = favoriteCoordinator.toggleFavorite(for: track)
        HapticsManager.shared.favoriteToggled(isActive: isTrackFavorite(track))
        if showBanner {
            showTransientBanner(msg)
        }
        return msg
    }


    // MARK: - Private Wiring

    func liveDisplayedTimeSec() -> Double {
        progressAnchor.interpolatedTime(at: CACurrentMediaTime())
    }

    func reconcileProgressAnchor(
        reportedPos: Double,
        durationSec newDuration: Double,
        isAdvancing: Bool,
        discontinuity: Bool
    ) {
        let next = progressAnchor.reconciled(
            reportedPos: reportedPos,
            durationSec: newDuration,
            isAdvancing: isAdvancing,
            playbackRate: Double(playbackRate),
            hostNow: CACurrentMediaTime(),
            discontinuity: discontinuity
        )
        if next != progressAnchor {
            progressAnchor = next
        }
    }

    func wireAudioCallbacks() {
        audio.onClockStateChanged = { [weak self] pos, dur, advancing, discontinuity in
            guard let self else { return }
            if advancing {
                self.playbackErrorText = nil
            }
            self.currentTimeSec = pos
            if dur > 0 { self.durationSec = dur }
            self.reconcileProgressAnchor(
                reportedPos: pos,
                durationSec: dur > 0 ? dur : self.durationSec,
                isAdvancing: advancing,
                discontinuity: discontinuity
            )
            if !self.isUserScrubbing {
                self.sendClockSnapshotToStage(
                    discontinuity: discontinuity,
                    explicitPos: pos,
                    explicitAdvancing: advancing
                )
            }
            self.syncNowPlayingMetadata()
        }

        audio.onPlaybackFailed = { [weak self] reason in
            guard let self else { return }
            guard !self.recovering else { return }
            let failedSession = self.playbackSessionId
            // 1. 优先尝试同音质备用 CDN 节点（如酷狗 backupUrl），无损直切零降质
            if !self.pendingBackupStreamUrls.isEmpty,
               let track = self.currentTrack {
                let nextUrl = self.pendingBackupStreamUrls.removeFirst()
                let headers = self.pendingBackupStreamHeaders
                let mime = self.pendingBackupStreamMime
                self.playbackErrorText = nil
                self.audio.loadStream(
                    url: nextUrl,
                    fallbackDurationSec: track.durationSec > 0 ? track.durationSec : 210,
                    autoPlay: true,
                    httpHeaders: headers,
                    overrideMIMEType: mime
                )
                return
            }

            // 2. 若当前为酷狗直连流全部同档 CDN 均失败，自动降级 320k/128k 或跨源重连一次
            if let track = self.currentTrack,
               track.backend == "kugou",
               self.recoveryStep != .crossPlatform {
                self.recovering = true
                self.showTransientBanner("酷狗音频节点异常，正在自动切换备用线路…")
                self.activePlayResolutionTask = Task { @MainActor [weak self] in
                    guard let self, !Task.isCancelled, self.playbackSessionId == failedSession else { return }
                    defer {
                        if self.playbackSessionId == failedSession { self.recovering = false }
                    }
                    let tryDowngrade = self.recoveryStep == .original && self.kugouQuality != .mp3_128
                    var stream: NativeMusicHub.ResolvedDirectPlayback?
                    if tryDowngrade {
                        self.recoveryStep = .downgraded
                        stream = await self.musicHub.resolveTrackStream(
                            track: track, neteaseQuality: self.bridgeSettings.neteaseQuality,
                            qqQuality: self.bridgeSettings.qqQuality,
                            kugouQuality: self.kugouQuality == .flac ? .mp3_320 : .mp3_128,
                            allowFallback: false,
                            enabledBackends: self.sourcePolicy.enabledPlaybackBackends
                        )
                    }
                    guard !Task.isCancelled, self.playbackSessionId == failedSession else { return }
                    if stream?.isTrial != false {
                        self.recoveryStep = .crossPlatform
                        stream = await self.musicHub.resolveTrackStream(
                            track: track, neteaseQuality: self.bridgeSettings.neteaseQuality,
                            qqQuality: self.bridgeSettings.qqQuality, skipOriginal: true,
                            enabledBackends: self.sourcePolicy.enabledPlaybackBackends
                        )
                    }
                    guard !Task.isCancelled, self.playbackSessionId == failedSession,
                          self.currentTrack?.canonicalKey == track.canonicalKey else { return }
                    if let cross = stream, !cross.isTrial {
                        self.pendingBackupStreamUrls = cross.backupUrls
                        self.pendingBackupStreamHeaders = cross.headers
                        self.pendingBackupStreamMime = cross.mimeType
                        self.recovering = false
                        self.qualityBadge = cross.qualityLabel
                        self.playbackErrorText = nil
                        if let r = cross.fallbackReason, !r.isEmpty {
                            self.showTransientBanner(r)
                        }
                        self.audio.loadStream(
                            url: cross.url,
                            fallbackDurationSec: track.durationSec > 0 ? track.durationSec : 210,
                            autoPlay: true,
                            httpHeaders: cross.headers,
                            overrideMIMEType: cross.mimeType
                        )
                        return
                    }
                    self.isPlaying = false
                    self.playbackErrorText = reason
                    self.showTransientBanner("音频播放失败：\(reason)")
                    self.sendClockSnapshotToStage(discontinuity: false, explicitAdvancing: false)
                }
                return
            }

            self.isPlaying = false
            self.playbackErrorText = reason
            self.reconcileProgressAnchor(
                reportedPos: self.currentTimeSec,
                durationSec: self.durationSec,
                isAdvancing: false,
                discontinuity: true
            )
            self.showTransientBanner("音频播放失败：\(reason)")
            self.sendClockSnapshotToStage(discontinuity: false, explicitAdvancing: false)
        }

        audio.onTimeUpdate = { [weak self] pos, dur, playing in
            guard let self else { return }
            self.currentTimeSec = pos
            if dur > 0 { self.durationSec = dur }
            self.reconcileProgressAnchor(
                reportedPos: pos,
                durationSec: dur > 0 ? dur : self.durationSec,
                isAdvancing: self.audio.isClockAdvancing,
                discontinuity: false
            )
            let playingChanged = (self.isPlaying != playing)
            self.isPlaying = playing
            if playingChanged {
                self.refreshSystemPollingProfile()
            }

            let now = CACurrentMediaTime()
            if self.playlists.activePlaylistId != nil && now - self.lastPlaylistProgressPersistAt >= 2.0 {
                self.lastPlaylistProgressPersistAt = now
                self.snapshotActivePlaylistState(immediate: false, explicitPlaying: playing, explicitPosition: pos)
            }
            // 仅当歌词舞台可见且用户未在拖动进度条时才做周期校准（Metal 进程内同步零开销，0.5s 校准彻底杜绝微漂移）
            let calInterval: Double = (self.stage.backend == .metal) ? 0.50 : 1.20
            if !self.lastStageVisualPaused && !self.isUserScrubbing && self.audio.isClockAdvancing && now - self.lastCalibrationSentAt >= calInterval {
                self.sendClockSnapshotToStage(discontinuity: false)
            }
        }

        audio.onTrackEnded = { [weak self] in
            guard let self else { return }
            if self.repeatMode == .one {
                self.seek(to: 0)
                self.audio.play()
                self.isPlaying = true
                self.sendClockSnapshotToStage(discontinuity: true)
            } else if self.repeatMode == .all && !self.queue.isEmpty {
                self.nextTrack()
            } else if self.queueIndex + 1 < self.queue.count {
                self.nextTrack()
            } else {
                // F07: repeatMode == .off 且到达队尾时自然停止，不回卷到第一首
                self.isPlaying = false
                self.reconcileProgressAnchor(
                    reportedPos: self.durationSec,
                    durationSec: self.durationSec,
                    isAdvancing: false,
                    discontinuity: true
                )
                self.snapshotActivePlaylistState(immediate: true, explicitPlaying: false, explicitPosition: self.durationSec)
                self.sendClockSnapshotToStage(discontinuity: false)
            }
        }

        audio.onRemoteCommand = { [weak self] cmd, value in
            guard let self else { return }
            switch cmd {
            case "play": if !self.isPlaying { self.togglePlayPause() }
            case "pause": if self.isPlaying { self.togglePlayPause() }
            case "toggle": self.togglePlayPause()
            case "next": self.nextTrack()
            case "prev": self.previousTrack()
            case "seek": if let sec = value { self.seek(to: sec) }
            default: break
            }
        }

        audio.onSystemAppleMusicSnapshot = { [weak self] snap in
            guard let self, self.appleMusicSyncEnabled, !self.isSwitchingTrack, snap.hasSession else { return }
            let sysId = "apple_music:\(snap.persistentID)"
            let systemTrackChangedExternally = (sysId != self.lastObservedSystemTrackId)
            self.lastObservedSystemTrackId = sysId

            // 判断当前是否已经在播同一首歌（兼容站内点播 itunes:<storeId> 平滑过渡到系统 apple_music:<pid> 进度接管，不重置歌词与封面）
            let isSameSong: Bool = {
                guard let cur = self.currentTrack else { return false }
                if cur.id == sysId { return true }
                if self.audio.mode == .systemAppleMusic {
                    let tMatch = NativeLyricsMatcher.normalize(cur.title) == NativeLyricsMatcher.normalize(snap.title)
                        || NativeLyricsMatcher.textSimilarity(cur.title, snap.title) >= 0.78
                    let aMatch = cur.artist.isEmpty || snap.artist.isEmpty
                        || NativeLyricsMatcher.normalize(cur.artist) == NativeLyricsMatcher.normalize(snap.artist)
                        || NativeLyricsMatcher.textSimilarity(cur.artist, snap.artist) >= 0.45
                    return tMatch && aMatch
                }
                return false
            }()

            // 若当前正在 Glow Music 内播放网易云/QQ 音频流，且系统 Apple Music 仅处于静态暂停，绝不抢回焦点
            if !isSameSong && self.audio.mode == .avPlayer && !snap.isPlaying && !systemTrackChangedExternally {
                return
            }

            if !isSameSong {
                self.isPlayingAppQueue = false
                self.audio.adoptSystemAppleMusicControl(snapshot: snap)
                // 切歌瞬间清空上一首封面与背景数据，防止 MiniPlayer 残留旧曲（如 GLOW）封面
                self.currentArtworkImage = nil
                self.currentCoverDataUrl = nil
                self.albumPalette = .defaultDarkVelvet
                self.currentLyricContent = ""
                self.currentTranslationLrc = nil

                let track = TrackItem(
                    id: sysId,
                    rawId: snap.persistentID,
                    backend: "apple_music",
                    title: snap.title,
                    artist: snap.artist,
                    album: snap.album,
                    durationSec: snap.durationSec,
                    artworkUrl: ""
                )
                self.isCurrentTrackPendingLoad = false
                self.currentTrack = track
                self.durationSec = max(1, snap.durationSec)
                self.currentTimeSec = snap.positionSec
                self.isPlaying = snap.isPlaying
                self.reconcileProgressAnchor(
                    reportedPos: snap.positionSec,
                    durationSec: self.durationSec,
                    isAdvancing: snap.isPlaying,
                    discontinuity: true
                )
                self.qualityBadge = "Apple Music 无损"
                self.library.recordRecent(track)
                self.pushTrackToStage(track: track, format: .ttml, content: "", translation: nil, coverDataUrl: nil)

                if let art = snap.artwork {
                    let needsDataUrl = (self.stage.backend != .metal)
                    Task {
                        let registered = await ArtworkCacheActor.shared.registerNativeImage(
                            art,
                            key: sysId,
                            includeDataUrl: needsDataUrl
                        )
                        guard self.currentTrack?.id == sysId else { return }
                        if let localSchemeUrl = registered.fileUrl {
                            self.currentTrack?.artworkUrl = localSchemeUrl
                            self.library.updateArtwork(for: track, artworkUrl: localSchemeUrl)
                        }
                        withAnimation(.easeInOut(duration: 0.5)) {
                            self.currentArtworkImage = art
                            self.albumPalette = registered.palette
                        }
                        self.currentCoverDataUrl = registered.dataUrl
                        if self.stage.backend != .metal {
                            self.pushTrackToStage(track: self.currentTrack ?? track, format: self.currentLyricFormat, content: self.currentLyricContent, translation: self.currentTranslationLrc, coverDataUrl: registered.dataUrl)
                        }
                    }
                } else {
                    // 非资料库流媒体首帧系统未返回封面时，并发用 iTunes 补高清专辑封面 URL
                    let sf = self.bridgeSettings.storefront
                    let base = self.bridgeBaseURL
                    let needsDataUrl = (self.stage.backend != .metal)
                    Task {
                        if let remoteArt = await NativeMusicHub.shared.lookupItunesArtworkUrl(
                            title: snap.title,
                            artist: snap.artist,
                            storefront: sf
                        ) {
                            self.library.updateArtwork(for: track, artworkUrl: remoteArt)
                            guard self.currentTrack?.id == sysId, self.currentArtworkImage == nil else { return }
                            self.currentTrack?.artworkUrl = remoteArt
                            let loaded = await ArtworkCacheActor.shared.loadArtwork(
                                urlString: remoteArt,
                                bridgeBaseURL: base,
                                includeDataUrl: needsDataUrl
                            )
                            guard self.currentTrack?.id == sysId, self.currentArtworkImage == nil, let img = loaded.image else { return }
                            withAnimation(.easeInOut(duration: 0.5)) {
                                self.currentArtworkImage = img
                                self.albumPalette = loaded.palette
                            }
                            self.currentCoverDataUrl = loaded.dataUrl
                            if self.stage.backend != .metal {
                                self.pushTrackToStage(track: self.currentTrack ?? track, format: self.currentLyricFormat, content: self.currentLyricContent, translation: self.currentTranslationLrc, coverDataUrl: loaded.dataUrl)
                            }
                        }
                    }
                }
                self.lastSystemSnapshotAt = CACurrentMediaTime()
                self.fetchLyricsForTrack(track, force: false)
                self.sendClockSnapshotToStage(discontinuity: true)
            } else {
                // 冷启动恢复最近一次播放的 Apple Music 曲目时 audio.mode 仍为默认 demoClock；
                // 若此时系统 Apple Music 正在播同一首歌，必须立刻接管系统控制权与同步时钟
                var adoptedSameSong = false
                if self.audio.mode != .systemAppleMusic {
                    if self.audio.mode == .avPlayer && self.isPlaying {
                        return
                    }
                    guard snap.isPlaying else { return }
                    self.audio.adoptSystemAppleMusicControl(snapshot: snap)
                    self.isCurrentTrackPendingLoad = false
                    self.qualityBadge = "Apple Music 无损"
                    adoptedSameSong = true
                }
                if let art = snap.artwork, let current = self.currentTrack {
                    let currentKey = current.canonicalKey
                    let needsDataUrl = (self.stage.backend != .metal)
                    Task {
                        let registered = await ArtworkCacheActor.shared.registerNativeImage(
                            art,
                            key: sysId,
                            includeDataUrl: needsDataUrl
                        )
                        guard self.currentTrack?.canonicalKey == currentKey else { return }
                        if let localSchemeUrl = registered.fileUrl {
                            // 若当前曲目尚未保存有效远程/本地封面，写入永久 local-art:// 路径供收藏与最近播放持久使用
                            let curArt = self.currentTrack?.artworkUrl ?? ""
                            if curArt.isEmpty || curArt.hasPrefix("file://") {
                                self.currentTrack?.artworkUrl = localSchemeUrl
                                self.library.updateArtwork(for: current, artworkUrl: localSchemeUrl)
                            }
                        }
                        if self.currentArtworkImage == nil {
                            withAnimation(.easeInOut(duration: 0.5)) {
                                self.currentArtworkImage = art
                                self.albumPalette = registered.palette
                            }
                            self.currentCoverDataUrl = registered.dataUrl
                            if self.stage.backend != .metal {
                                self.pushTrackToStage(track: self.currentTrack ?? current, format: self.currentLyricFormat, content: self.currentLyricContent, translation: self.currentTranslationLrc, coverDataUrl: registered.dataUrl)
                            }
                        }
                    }
                }
                let now = CACurrentMediaTime()
                let inSeekGrace = now < self.suppressSystemClockUntil
                let stateFlipped = self.isPlaying != snap.isPlaying
                let expectedPos: Double = {
                    guard self.isPlaying, self.lastSystemSnapshotAt > 0 else { return self.currentTimeSec }
                    let elapsed = max(0, now - self.lastSystemSnapshotAt)
                    return min(max(1, snap.durationSec), self.currentTimeSec + elapsed)
                }()
                // 按真实时钟漂移判断是否外部拖动进度，避免省电校时把正常前进误判为 jumped，导致滑词被强行拉回
                let drift = abs(snap.positionSec - expectedPos)
                let jumpThreshold = self.isBrowsingLyrics ? 2.5 : 1.35
                let jumped = !stateFlipped && !inSeekGrace && drift > jumpThreshold
                self.lastSystemSnapshotAt = now
                self.durationSec = max(1, snap.durationSec)
                self.isPlaying = snap.isPlaying
                if !inSeekGrace {
                    self.currentTimeSec = snap.positionSec
                    self.reconcileProgressAnchor(
                        reportedPos: snap.positionSec,
                        durationSec: self.durationSec,
                        isAdvancing: snap.isPlaying,
                        discontinuity: adoptedSameSong || jumped || stateFlipped
                    )
                } else if stateFlipped || adoptedSameSong {
                    let live = self.audio.livePlaybackTimeSec()
                    self.reconcileProgressAnchor(
                        reportedPos: live,
                        durationSec: self.durationSec,
                        isAdvancing: snap.isPlaying,
                        discontinuity: true
                    )
                }
                if stateFlipped || adoptedSameSong {
                    self.refreshSystemPollingProfile()
                }
                if !self.isUserScrubbing && (adoptedSameSong || stateFlipped || (!inSeekGrace && (jumped || (!self.lastStageVisualPaused && snap.isPlaying && now - self.lastCalibrationSentAt >= 0.65)))) {
                    self.sendClockSnapshotToStage(discontinuity: adoptedSameSong || jumped)
                }
            }
        }
    }

    func wireStageCallbacks() {
        stage.onReady = { [weak self] in
            guard let self else { return }
            self.stageReady = true
            self.stageErrorCode = nil
            self.stage.setLyricsLayerVisible(self.showLyrics)
            if let img = self.currentArtworkImage {
                self.stage.updateArtwork(img, immediate: true)
            }
            let active = self.shouldStageVisualBeActive
            self.stage.updateOptions([
                "showTranslation": self.showTranslation,
                "lyricOffsetSec": self.lyricOffsetSec,
                "config": self.engineConfig.toBridgeDictionary(),
                "pausedVisual": !active,
                "manualGlowBackup": self.serializedManualGlowDictionary(),
            ])
            self.lastStageVisualPaused = !active
        }

        stage.onSeek = { [weak self] pos, trackKey in
            guard let self, let track = self.currentTrack, track.id == trackKey else { return }
            // 立即停掉残留滑词惯性并静默 320ms 尾随 wheel，防止把刚退出的浏览态重新锁死
            self.stage.notifyManualSeekStarted()
            // 还原原版 Apple Music 交互：点任意一句歌词不仅跳转进度，暂停时还会自动开始播放
            self.seek(to: pos, autoPlayIfPaused: true)
        }

        stage.onPalette = { [weak self] highlightHex, hexColors in
            guard let self else { return }
            // 已有高清专辑图时保留 Swift 端提取的通透封面色，避免被舞台较暗的 0.06..0.40 调色板回写压暗封面页背景
            guard self.currentArtworkImage == nil else { return }
            withAnimation(.easeInOut(duration: 0.6)) {
                self.albumPalette = AlbumPalette.fromHexes(highlightHex: highlightHex, colors: hexColors)
            }
        }

        stage.onBrowsingChanged = { [weak self] browsing in
            guard let self else { return }
            self.isBrowsingLyrics = browsing
        }

        stage.onUserScrollStateChanged = { [weak self] _ in
            // Codex physics.ts 已原生实现 direct 1:1 触屏紧贴与临界阻尼，不再临时覆写用户弹簧参数
            _ = self
        }

        stage.onError = { [weak self] code in
            self?.stageErrorCode = code
        }
    }


    func syncNowPlayingMetadata() {
        guard let track = currentTrack else { return }
        let scriptMode = chineseScriptMode(for: track)
        audio.updateNowPlayingInfo(
            title: displayTitle(for: track),
            artist: displayArtist(for: track),
            album: NativeLyricsCrypto.convertChineseScript(track.album, mode: scriptMode, protectJapanese: true),
            duration: durationSec,
            elapsed: currentTimeSec,
            playing: isPlaying,
            artwork: currentArtworkImage
        )
    }

    func showTransientBanner(_ text: String) {
        statusBanner = text
        Task {
            try? await Task.sleep(for: .seconds(3.2))
            if self.statusBanner == text {
                withAnimation { self.statusBanner = nil }
            }
        }
    }


    func loadPersistedPreferences() {
        if let data = defaults.data(forKey: configKey),
           let decoded = try? JSONDecoder().decode(EngineConfig.self, from: data) {
            engineConfig = decoded
            // v2.0 一次性自动迁移：若本地保留的是 v1 旧版偏暗背景默认值，自动升级为原版 Apple Music 通透流光默认参数
            let bgV2Key = "glowmusic.bgPresetMigratedV2.v1"
            if !defaults.bool(forKey: bgV2Key) {
                defaults.set(true, forKey: bgV2Key)
                let isLegacyDarkDefault = abs(engineConfig.scrimStrength - 0.54) < 0.04
                    && abs(engineConfig.bgSaturation - 0.72) < 0.05
                    && abs(engineConfig.bgDepthContrast - 1.06) < 0.05
                if isLegacyDarkDefault {
                    engineConfig.scrimStrength = EngineConfig.default.scrimStrength
                    engineConfig.bgSaturation = EngineConfig.default.bgSaturation
                    engineConfig.bgDepthContrast = EngineConfig.default.bgDepthContrast
                    persistEngineConfig()
                }
            }
            // v3.0 一次性自动迁移：对齐 Apple iOS 26.1 整词弹簧与 5pt 轮廓外光参数刻度，保留背景/滚屏/中英文阈值配置
            let appleEffectV3Key = "glowmusic.appleEffectEngineMigratedV3.v1"
            if !defaults.bool(forKey: appleEffectV3Key) {
                defaults.set(true, forKey: appleEffectV3Key)
                let d = EngineConfig.default
                engineConfig.longNoteScale = d.longNoteScale
                engineConfig.longNoteRiseSec = d.longNoteRiseSec
                engineConfig.longNoteRecoverySec = d.longNoteRecoverySec
                engineConfig.longNoteExpansionStrength = d.longNoteExpansionStrength
                engineConfig.longNoteLiftStrength = d.longNoteLiftStrength
                engineConfig.longNoteShiftStrength = d.longNoteShiftStrength
                engineConfig.lensSigma = d.lensSigma
                engineConfig.unitReleaseSec = d.unitReleaseSec
                engineConfig.bloomIntensity = d.bloomIntensity
                engineConfig.bloomRadius = d.bloomRadius
                engineConfig.bloomTintMix = d.bloomTintMix
                persistEngineConfig()
            }
            // v3.1 一次性升级：若仍为 v3.0 初始默认 0.40，自动升级到方案 A 通透高光默认值 0.65（保留手动调过的自定义值）
            let glowPlanAKey = "glowmusic.appleGlowPlanAMigratedV31.v1"
            if !defaults.bool(forKey: glowPlanAKey) {
                defaults.set(true, forKey: glowPlanAKey)
                if abs(engineConfig.bloomIntensity - 0.40) < 0.005 {
                    engineConfig.bloomIntensity = EngineConfig.default.bloomIntensity
                    persistEngineConfig()
                }
            }
            // v3.1 默认抬起幅度升级：若仍保留旧默认 1.05，自动升级为 1.70（保留用户自定义调参）
            let liftDefaultV31Key = "glowmusic.liftStrengthDefault170.v1"
            if !defaults.bool(forKey: liftDefaultV31Key) {
                defaults.set(true, forKey: liftDefaultV31Key)
                if abs(engineConfig.longNoteLiftStrength - 1.05) < 0.005 {
                    engineConfig.longNoteLiftStrength = EngineConfig.default.longNoteLiftStrength
                    persistEngineConfig()
                }
            }
            // v3.2 一次性升级：若仍为旧版过亮过艳默认值 (0.04 / 1.22 / 0.84)，自动校准至原版暗丝绒深邃默认参数 (0.22 / 1.00 / 1.04)
            let bgV32Key = "glowmusic.bgAppleVelvetMigratedV32.v1"
            if !defaults.bool(forKey: bgV32Key) {
                defaults.set(true, forKey: bgV32Key)
                let isLegacyBrightDefault = abs(engineConfig.scrimStrength - 0.04) < 0.03
                    && abs(engineConfig.bgSaturation - 1.22) < 0.05
                    && abs(engineConfig.bgDepthContrast - 0.84) < 0.05
                if isLegacyBrightDefault {
                    engineConfig.scrimStrength = EngineConfig.default.scrimStrength
                    engineConfig.bgSaturation = EngineConfig.default.bgSaturation
                    engineConfig.bgDepthContrast = EngineConfig.default.bgDepthContrast
                    persistEngineConfig()
                }
            }
            // v3.2 一次性升级：对齐 Apple Music Specs.lineDelay = 50ms（若用户未手动改动旧默认 22ms，自动升级至 50ms）
            let lineDelayV32Key = "glowmusic.appleLineDelay50MigratedV32.v1"
            if !defaults.bool(forKey: lineDelayV32Key) {
                defaults.set(true, forKey: lineDelayV32Key)
                if abs(engineConfig.lineCascadeDelayMs - 22.0) < 0.5 {
                    engineConfig.lineCascadeDelayMs = EngineConfig.default.lineCascadeDelayMs
                    persistEngineConfig()
                }
            }
        }
        lyricOffsetSec = defaults.double(forKey: offsetKey)
        if defaults.object(forKey: translationKey) != nil {
            showTranslation = defaults.bool(forKey: translationKey)
        }
        if let savedHistory = defaults.stringArray(forKey: searchHistoryKey) {
            searchHistory = savedHistory
        }
        if let rawMode = defaults.string(forKey: lyricEngineModeKey),
           let mode = LyricEngineMode(rawValue: rawMode) {
            lyricEngineMode = mode
        }
        if let rawBackend = defaults.string(forKey: stageRendererBackendKey),
           let backend = StageRendererBackend(rawValue: rawBackend) {
            stageRendererBackend = backend
        }
        stage.setBackend(stageRendererBackend)
        if let rawProfile = defaults.string(forKey: stageRenderProfileKey),
           let profile = StageRenderProfile(rawValue: rawProfile) {
            stageRenderProfile = profile
        }
        stage.applyRenderProfile(stageRenderProfile)
        stage.updateEngineConfig(engineConfig)
        if defaults.object(forKey: keepScreenAwakeKey) != nil {
            keepScreenAwakeOnLyrics = defaults.bool(forKey: keepScreenAwakeKey)
        }
        if let rawSf = defaults.string(forKey: localStorefrontKey),
           let sf = StorefrontCode(rawValue: rawSf) {
            bridgeSettings.storefront = sf
        }
        if let rawPref = defaults.string(forKey: localLyricSourceKey),
           let pref = LyricSourcePref(rawValue: rawPref) {
            bridgeSettings.lyricSourcePref = pref
        }
        // 升级到单曲独立词源后，执行一次历史全局词源归位，避免旧版单曲点过 QQ/网易云 导致所有新歌仍被锁死在单一词源
        if !defaults.bool(forKey: perTrackLyricSourceMigratedKey) {
            defaults.set(true, forKey: perTrackLyricSourceMigratedKey)
            if bridgeSettings.lyricSourcePref != .auto {
                bridgeSettings.lyricSourcePref = .auto
                defaults.set(LyricSourcePref.auto.rawValue, forKey: localLyricSourceKey)
            }
        }
        if let trackPrefData = defaults.data(forKey: trackLyricSourceKey),
           let decoded = try? JSONDecoder().decode([String: LyricSourcePref].self, from: trackPrefData) {
            trackLyricSourcePrefs = decoded
        }
        if defaults.object(forKey: localAutoBackfillKey) != nil {
            bridgeSettings.autoBackfillTranslation = defaults.bool(forKey: localAutoBackfillKey)
        }
        if let rawNeQ = defaults.string(forKey: localNeQualityKey),
           let neQ = NetEaseQuality(rawValue: rawNeQ) {
            bridgeSettings.neteaseQuality = neQ
        }
        if let rawQqQ = defaults.string(forKey: localQqQualityKey),
           let qqQ = QQQuality(rawValue: rawQqQ) {
            bridgeSettings.qqQuality = qqQ
        }
        if let rawKgQ = defaults.string(forKey: localKugouQualityKey),
           let kgQ = KugouQuality(rawValue: rawKgQ) {
            kugouQuality = kgQ
        }
        if let rawBiliQ = defaults.string(forKey: localBilibiliQualityKey),
           let biliQ = BilibiliQuality(rawValue: rawBiliQ) {
            bilibiliQuality = biliQ
        }
        mediaCacheLimit = MediaCacheLimitOption.loadPersisted()
        if let policyData = defaults.data(forKey: sourcePolicyKey),
           let decodedPolicy = try? JSONDecoder().decode(AudioSourcePolicy.self, from: policyData) {
            sourcePolicy = decodedPolicy
        }
        if !sourcePolicy.isBackendEnabled(catalogBackend) {
            catalogBackend = "netease"
        }
        if let mgData = defaults.data(forKey: manualGlowKey),
           let decoded = try? JSONDecoder().decode([String: [ManualGlowMark]].self, from: mgData) {
            // 自动迁移并规范化旧版未去汉字间空格的 text: 键
            var migrated: [String: [ManualGlowMark]] = [:]
            var didChange = false
            for (k, marks) in decoded {
                var list: [ManualGlowMark] = []
                for raw in marks {
                    guard let norm = Self.normalizeManualGlowMark(raw) else {
                        didChange = true
                        continue
                    }
                    if norm != raw { didChange = true }
                    if !list.contains(norm) {
                        list.append(norm)
                    } else {
                        didChange = true
                    }
                }
                if !list.isEmpty { migrated[k] = list }
            }
            manualGlowBackup = migrated
            stage.updateManualGlowMarks(manualGlowBackup)
            if didChange { persistManualGlowBackup() }
        }
        if let scriptData = defaults.data(forKey: trackChineseScriptKey),
           let decoded = try? JSONDecoder().decode([String: ChineseScriptMode].self, from: scriptData) {
            trackChineseScriptModes = decoded.filter { $0.value != .original }
        }
    }

    func persistTrackChineseScriptModes() {
        if let data = try? JSONEncoder().encode(trackChineseScriptModes) {
            defaults.set(data, forKey: trackChineseScriptKey)
        }
    }

    func persistTrackLyricSourcePrefs() {
        if let data = try? JSONEncoder().encode(trackLyricSourcePrefs) {
            defaults.set(data, forKey: trackLyricSourceKey)
        }
    }

    func persistEngineConfig() {
        if let data = try? JSONEncoder().encode(engineConfig) {
            defaults.set(data, forKey: configKey)
        }
    }

    static func formatClockTime(_ sec: Double) -> String {
        let clamped = max(0, Int(sec.isFinite ? sec.rounded(.down) : 0))
        return String(format: "%d:%02d", clamped / 60, clamped % 60)
    }

    func persistManualGlowBackup() {
        if let data = try? JSONEncoder().encode(manualGlowBackup) {
            defaults.set(data, forKey: manualGlowKey)
        }
    }
}
