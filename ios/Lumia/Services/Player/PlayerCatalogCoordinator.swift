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

/// 曲库目录、艺人/专辑档案缓存、播客发现搜索、统一搜索与原生账号协调器
extension PlayerStore {
    // MARK: - Artist & Album Navigation / Profile Caching (Validated Keys + In-Flight Dedup + TTL/LRU)

    /// 规范化平台实体 ID：剔除空白、平台前缀与 "0"/"null" 占位值，避免无效 ID 被当成合法缓存键
    static func normalizedCatalogEntityID(_ raw: String, backend: String) -> String? {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }
        let b = backend.lowercased()
        cleaned = cleaned.replacingOccurrences(
            of: #"^(?:itunes:|apple:|ne:|netease:|qq:|kugou:|kg:)"#,
            with: "",
            options: [.regularExpression, .caseInsensitive]
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = cleaned.lowercased()
        if cleaned.isEmpty || lower == "0" || lower == "null" || lower == "undefined" || lower == "none" {
            return nil
        }
        if b == "netease" || b == "itunes" || b == "apple_music" || b == "smtc" {
            return cleaned.allSatisfy(\.isNumber) ? cleaned : nil
        }
        return cleaned
    }

    static func normalizedCatalogBackend(_ backend: String) -> String {
        let b = backend.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if b == "apple_music" || b == "smtc" || b == "local" {
            return "itunes"
        }
        return b.isEmpty ? "netease" : b
    }

    static func normalizedProfileToken(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.diacriticInsensitive, .widthInsensitive, .caseInsensitive], locale: .current)
    }

    func artistProfileCacheKey(backend: String, id: String, name: String, storefront: StorefrontCode? = nil) -> String {
        let normB = Self.normalizedCatalogBackend(backend)
        let sf = (storefront ?? bridgeSettings.storefront).rawValue
        if let validId = Self.normalizedCatalogEntityID(id, backend: normB) {
            return "\(normB)|\(sf)|id:\(validId)"
        }
        return "\(normB)|\(sf)|name:\(Self.normalizedProfileToken(name))"
    }

    func albumProfileCacheKey(backend: String, id: String, title: String, artist: String, storefront: StorefrontCode? = nil) -> String {
        let normB = Self.normalizedCatalogBackend(backend)
        let sf = (storefront ?? bridgeSettings.storefront).rawValue
        if let validId = Self.normalizedCatalogEntityID(id, backend: normB) {
            return "\(normB)|\(sf)|id:\(validId)"
        }
        let normTitle = Self.normalizedProfileToken(title)
        let normArtist = Self.normalizedProfileToken(artist)
        return "\(normB)|\(sf)|title:\(normTitle)|artist:\(normArtist)"
    }

    func readArtistCache(for key: String) -> ArtistProfile? {
        guard var entry = artistProfileCache[key] else { return nil }
        if Date().timeIntervalSince(entry.storedAt) > Self.profileCacheTTLSec {
            artistProfileCache.removeValue(forKey: key)
            return nil
        }
        profileCacheTick &+= 1
        entry.lastAccessTick = profileCacheTick
        artistProfileCache[key] = entry
        return entry.value
    }

    func writeArtistCache(_ profile: ArtistProfile, keys: [String]) {
        // 仅缓存包含有效数据的档案，严禁把完全空白占位档案写入缓存
        let hasUsableContent = !profile.topSongs.isEmpty
            || !profile.albums.isEmpty
            || !profile.singlesAndEPs.isEmpty
            || !(profile.biography ?? "").isEmpty
            || !profile.artworkUrl.isEmpty
        guard hasUsableContent else { return }
        profileCacheTick &+= 1
        let now = Date()
        for key in Set(keys) where !key.isEmpty {
            artistProfileCache[key] = TimedProfileCacheEntry(value: profile, storedAt: now, lastAccessTick: profileCacheTick)
        }
        evictArtistCacheIfNeeded()
    }

    func evictArtistCacheIfNeeded() {
        while artistProfileCache.count > Self.profileCacheMaxEntries {
            if let oldest = artistProfileCache.min(by: { $0.value.lastAccessTick < $1.value.lastAccessTick })?.key {
                artistProfileCache.removeValue(forKey: oldest)
            } else {
                break
            }
        }
    }

    func readAlbumCache(for key: String) -> AlbumProfile? {
        guard var entry = albumProfileCache[key] else { return nil }
        if Date().timeIntervalSince(entry.storedAt) > Self.profileCacheTTLSec {
            albumProfileCache.removeValue(forKey: key)
            return nil
        }
        profileCacheTick &+= 1
        entry.lastAccessTick = profileCacheTick
        albumProfileCache[key] = entry
        return entry.value
    }

    func writeAlbumCache(_ profile: AlbumProfile, keys: [String]) {
        guard !profile.tracks.isEmpty else { return }
        profileCacheTick &+= 1
        let now = Date()
        for key in Set(keys) where !key.isEmpty {
            albumProfileCache[key] = TimedProfileCacheEntry(value: profile, storedAt: now, lastAccessTick: profileCacheTick)
        }
        evictAlbumCacheIfNeeded()
    }

    func evictAlbumCacheIfNeeded() {
        while albumProfileCache.count > Self.profileCacheMaxEntries {
            if let oldest = albumProfileCache.min(by: { $0.value.lastAccessTick < $1.value.lastAccessTick })?.key {
                albumProfileCache.removeValue(forKey: oldest)
            } else {
                break
            }
        }
    }

    func navigateToArtist(from track: TrackItem) {
        let primaryArtist = track.artist
            .components(separatedBy: CharacterSet(charactersIn: "/、,&"))
            .first?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? track.artist
        let backend = Self.normalizedCatalogBackend(track.backend)
        let validArtistId = Self.normalizedCatalogEntityID(track.artistId ?? "", backend: backend) ?? ""
        let target = CatalogRouteTarget.artist(
            backend: backend,
            id: validArtistId,
            name: primaryArtist.isEmpty ? track.artist : primaryArtist,
            artworkUrl: track.artworkUrl
        )
        prefetchRouteTarget(target)
        if isPlayerExpanded {
            deferredRouteAfterDismiss = target
            isPlayerExpanded = false
        } else {
            pendingRouteTarget = target
        }
    }

    func navigateToAlbum(from track: TrackItem) {
        let backend = Self.normalizedCatalogBackend(track.backend)
        if backend == "bilibili" {
            let bvid = track.rawId.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !bvid.isEmpty else { return }
            let card = CatalogCard(
                id: bvid,
                kind: "bili-multipart",
                backend: "bilibili",
                title: track.title,
                subtitle: track.artist,
                badge: "哔哩哔哩",
                artworkUrl: track.artworkUrl
            )
            let target = CatalogRouteTarget.catalog(card)
            if isPlayerExpanded {
                deferredRouteAfterDismiss = target
                isPlayerExpanded = false
            } else {
                pendingRouteTarget = target
            }
            return
        }
        let albumTitle = track.album.trimmingCharacters(in: .whitespacesAndNewlines)
        let validAlbumId = Self.normalizedCatalogEntityID(track.albumId ?? track.kugouAlbumId ?? "", backend: backend) ?? ""
        guard !albumTitle.isEmpty || !validAlbumId.isEmpty else { return }
        let target = CatalogRouteTarget.album(
            backend: backend,
            id: validAlbumId,
            title: albumTitle.isEmpty ? track.title : albumTitle,
            artist: track.artist,
            artworkUrl: track.artworkUrl
        )
        prefetchRouteTarget(target)
        if isPlayerExpanded {
            deferredRouteAfterDismiss = target
            isPlayerExpanded = false
        } else {
            pendingRouteTarget = target
        }
    }

    /// 在全屏播放页完全收起、底层 NavigationStack 回到前台时立即交付路由（丝滑 push，杜绝卡黑）
    func flushDeferredRouteAfterDismiss() {
        guard let target = deferredRouteAfterDismiss else { return }
        deferredRouteAfterDismiss = nil
        pendingRouteTarget = target
    }

    /// 抢先在后台预热目标艺人/专辑档案（与详情页共享同一 inFlight 任务，只发起 1 轮网络请求）
    func prefetchRouteTarget(_ target: CatalogRouteTarget) {
        Task { @MainActor in
            switch target {
            case .artist(let backend, let id, let name, _):
                _ = try? await self.fetchArtistProfile(backend: backend, id: id, nameHint: name, forceRefresh: false)
            case .album(let backend, let id, let title, let artist, _):
                _ = try? await self.fetchAlbumProfile(backend: backend, id: id, titleHint: title, artistHint: artist, forceRefresh: false)
            case .catalog, .artistAlbumGrid, .podcastShow:
                break
            }
        }
    }

    func cachedArtistProfile(backend: String, id: String, name: String) -> ArtistProfile? {
        let key = artistProfileCacheKey(backend: backend, id: id, name: name)
        return readArtistCache(for: key)
    }

    func fetchArtistProfile(backend: String, id: String, nameHint: String, forceRefresh: Bool = false) async throws -> ArtistProfile {
        let sf = bridgeSettings.storefront
        let normB = Self.normalizedCatalogBackend(backend)
        let validId = Self.normalizedCatalogEntityID(id, backend: normB) ?? ""
        let key = artistProfileCacheKey(backend: normB, id: validId, name: nameHint, storefront: sf)
        if !forceRefresh, let cached = readArtistCache(for: key) {
            return cached
        }
        if !forceRefresh, let existing = inFlightArtistLoads[key] {
            return try await existing.task.value
        }

        profileLoadGeneration &+= 1
        let gen = profileLoadGeneration
        let hub = self.musicHub
        let task = Task<ArtistProfile, Error> {
            try await hub.fetchArtistProfile(
                backend: normB,
                id: validId,
                nameHint: nameHint,
                storefront: sf
            )
        }
        inFlightArtistLoads[key] = (gen, task)

        do {
            let fetched = try await task.value
            if inFlightArtistLoads[key]?.generation == gen {
                inFlightArtistLoads.removeValue(forKey: key)
                var cacheKeys = [key]
                if let resolvedValidId = Self.normalizedCatalogEntityID(fetched.id, backend: normB) {
                    cacheKeys.append("\(normB)|\(sf.rawValue)|id:\(resolvedValidId)")
                }
                writeArtistCache(fetched, keys: cacheKeys)
            }
            return fetched
        } catch {
            if inFlightArtistLoads[key]?.generation == gen {
                inFlightArtistLoads.removeValue(forKey: key)
            }
            throw error
        }
    }

    /// 艺人主页主正文展示后，后台异步补齐流派/缺省头像并原地回填缓存
    func enrichArtistProfileIfNeeded(_ base: ArtistProfile, idHint: String, nameHint: String) async -> ArtistProfile? {
        let sf = bridgeSettings.storefront
        let normB = Self.normalizedCatalogBackend(base.backend)
        guard normB != "itunes", (base.genre == nil || base.artworkUrl.isEmpty) else { return nil }
        let enrichKey = "artist|\(normB)|\(sf.rawValue)|\(base.id)"
        guard inflightEnrichKeys.insert(enrichKey).inserted else { return nil }
        defer { inflightEnrichKeys.remove(enrichKey) }

        guard let enriched = await musicHub.enrichArtistMetadata(for: base, storefront: sf) else {
            return nil
        }
        var cacheKeys = [artistProfileCacheKey(backend: normB, id: idHint, name: nameHint, storefront: sf)]
        if let resolvedId = Self.normalizedCatalogEntityID(enriched.id, backend: normB) {
            cacheKeys.append("\(normB)|\(sf.rawValue)|id:\(resolvedId)")
        }
        writeArtistCache(enriched, keys: cacheKeys)
        return enriched
    }

    func cachedAlbumProfile(backend: String, id: String, title: String, artist: String = "") -> AlbumProfile? {
        let key = albumProfileCacheKey(backend: backend, id: id, title: title, artist: artist)
        return readAlbumCache(for: key)
    }

    func fetchAlbumProfile(backend: String, id: String, titleHint: String, artistHint: String, forceRefresh: Bool = false) async throws -> AlbumProfile {
        let sf = bridgeSettings.storefront
        let normB = Self.normalizedCatalogBackend(backend)
        let validId = Self.normalizedCatalogEntityID(id, backend: normB) ?? ""
        let key = albumProfileCacheKey(backend: normB, id: validId, title: titleHint, artist: artistHint, storefront: sf)
        if !forceRefresh, let cached = readAlbumCache(for: key) {
            return cached
        }
        if !forceRefresh, let existing = inFlightAlbumLoads[key] {
            return try await existing.task.value
        }

        profileLoadGeneration &+= 1
        let gen = profileLoadGeneration
        let hub = self.musicHub
        let task = Task<AlbumProfile, Error> {
            try await hub.fetchAlbumProfile(
                backend: normB,
                id: validId,
                titleHint: titleHint,
                artistHint: artistHint,
                storefront: sf
            )
        }
        inFlightAlbumLoads[key] = (gen, task)

        do {
            let fetched = try await task.value
            if inFlightAlbumLoads[key]?.generation == gen {
                inFlightAlbumLoads.removeValue(forKey: key)
                var cacheKeys = [key]
                if let resolvedValidId = Self.normalizedCatalogEntityID(fetched.id, backend: normB) {
                    cacheKeys.append("\(normB)|\(sf.rawValue)|id:\(resolvedValidId)")
                }
                writeAlbumCache(fetched, keys: cacheKeys)
            }
            return fetched
        } catch {
            if inFlightAlbumLoads[key]?.generation == gen {
                inFlightAlbumLoads.removeValue(forKey: key)
            }
            throw error
        }
    }

    /// 专辑详情页主曲目展示后，后台异步补齐流派/发行日期并原地回填缓存
    func enrichAlbumProfileIfNeeded(_ base: AlbumProfile, idHint: String, titleHint: String, artistHint: String) async -> AlbumProfile? {
        let sf = bridgeSettings.storefront
        let normB = Self.normalizedCatalogBackend(base.backend)
        guard normB != "itunes", (base.genre == nil || base.releaseDate == nil || base.artworkUrl.isEmpty) else { return nil }
        let enrichKey = "album|\(normB)|\(sf.rawValue)|\(base.id)"
        guard inflightEnrichKeys.insert(enrichKey).inserted else { return nil }
        defer { inflightEnrichKeys.remove(enrichKey) }

        guard let enriched = await musicHub.enrichAlbumMetadata(for: base, storefront: sf) else {
            return nil
        }
        var cacheKeys = [albumProfileCacheKey(backend: normB, id: idHint, title: titleHint, artist: artistHint, storefront: sf)]
        if let resolvedId = Self.normalizedCatalogEntityID(enriched.id, backend: normB) {
            cacheKeys.append("\(normB)|\(sf.rawValue)|id:\(resolvedId)")
        }
        writeAlbumCache(enriched, keys: cacheKeys)
        return enriched
    }

    /// 按需单源加载主页书架与榜单：默认仅加载网易云音乐，绝不并发同时加载三大音源浪费流量与功耗
    func loadCatalogAndCharts(for targetBackend: String? = nil) async {
        let requested = targetBackend ?? catalogBackend
        let backend = sourcePolicy.isBackendEnabled(requested) ? requested : "netease"
        if catalogBackend != backend {
            catalogBackend = backend
        }
        isLoadingCatalog = true
        defer { isLoadingCatalog = false }

        let shelves: [CatalogShelf]
        switch backend {
        case "qq":
            var qqShelves: [CatalogShelf] = []
            if bridgeOnline {
                qqShelves = (try? await api.fetchCatalogHome(backend: "qq")) ?? []
            }
            if qqShelves.isEmpty {
                qqShelves = await NativeQqService.shared.fetchHome()
            }
            shelves = qqShelves
        case "kugou":
            shelves = await NativeKugouService.shared.fetchHome()
        case "bilibili":
            shelves = await NativeBilibiliService.shared.fetchHome()
        default:
            var neShelves: [CatalogShelf] = []
            if bridgeOnline {
                neShelves = (try? await api.fetchCatalogHome(backend: "netease")) ?? []
            }
            if neShelves.isEmpty {
                neShelves = await NativeNeteaseService.shared.fetchHome()
            }
            shelves = neShelves
        }

        var charts: [CatalogCard] = []
        var playlists: [CatalogCard] = []
        var homeOnly: [CatalogShelf] = []

        for shelf in shelves {
            if shelf.id.hasSuffix("-toplists") {
                charts.append(contentsOf: shelf.items ?? [])
            } else {
                homeOnly.append(shelf)
                if shelf.id == "ne-top-picks" || shelf.id == "ne-hot-playlists" || shelf.id.hasSuffix("-rec-playlists") {
                    let onlyPlaylists = (shelf.items ?? []).filter { $0.kind.contains("playlist") }
                    playlists.append(contentsOf: onlyPlaylists)
                }
            }
        }

        cachedHomeShelvesByBackend[backend] = homeOnly
        cachedChartsByBackend[backend] = charts
        cachedRecommendedPlaylistsByBackend[backend] = deduplicateCatalogCards(playlists)

        if catalogBackend == backend {
            self.homeShelves = homeOnly
        }
        rebuildEnabledCatalogAggregates()
    }

    func deduplicateCatalogCards(_ cards: [CatalogCard]) -> [CatalogCard] {
        var seen = Set<String>()
        return cards.filter { seen.insert($0.compositeKey).inserted }
    }

    func rebuildEnabledCatalogAggregates() {
        let backends = sourcePolicy.enabledCatalogBackends
        let chartBuckets = backends.compactMap { cachedChartsByBackend[$0] }.filter { !$0.isEmpty }
        let playlistBuckets = backends.compactMap { cachedRecommendedPlaylistsByBackend[$0] }.filter { !$0.isEmpty }

        var interleavedCharts: [CatalogCard] = []
        let maxCharts = chartBuckets.map(\.count).max() ?? 0
        for i in 0..<maxCharts {
            for bucket in chartBuckets where i < bucket.count {
                interleavedCharts.append(bucket[i])
            }
        }

        var interleavedPlaylists: [CatalogCard] = []
        let maxPls = playlistBuckets.map(\.count).max() ?? 0
        for i in 0..<maxPls {
            for bucket in playlistBuckets where i < bucket.count {
                interleavedPlaylists.append(bucket[i])
            }
        }

        self.officialCharts = interleavedCharts
        self.recommendedPlaylists = deduplicateCatalogCards(interleavedPlaylists)
    }

    func switchHomeCatalogBackend(_ backend: String) {
        let resolved = sourcePolicy.isBackendEnabled(backend) ? backend : "netease"
        catalogBackend = resolved
        if let cached = cachedHomeShelvesByBackend[resolved], !cached.isEmpty {
            homeShelves = cached
            return
        }
        homeShelves = []
        Task { await loadCatalogAndCharts(for: resolved) }
    }

    // MARK: - NetEase Podcast Discovery, Search & Subscription

    func loadPodcastHome(force: Bool = false) async {
        if !force && !podcastHomeSections.isEmpty { return }
        isLoadingPodcasts = true
        defer { isLoadingPodcasts = false }
        let res = await NativeNeteaseService.shared.fetchPodcastHomeSections()
        podcastHomeSections = res.sections
        subscribedPodcasts = res.subscribed
    }

    func searchPodcasts(query: String) async -> PodcastSearchResult {
        await NativeNeteaseService.shared.searchPodcasts(query: query)
    }

    func togglePodcastSubscription(_ show: PodcastShow) async -> Bool {
        let targetSub = !show.isSubscribed
        do {
            let ok = try await NativeNeteaseService.shared.setPodcastSubscribed(radioId: show.id, subscribed: targetSub)
            if ok {
                if targetSub {
                    var copy = show
                    copy.isSubscribed = true
                    subscribedPodcasts.removeAll { $0.id == show.id }
                    subscribedPodcasts.insert(copy, at: 0)
                    showTransientBanner("已订阅播客「\(show.name)」")
                } else {
                    subscribedPodcasts.removeAll { $0.id == show.id }
                    showTransientBanner("已取消订阅「\(show.name)」")
                }
                return targetSub
            }
        } catch {
            showTransientBanner(error.localizedDescription)
        }
        return show.isSubscribed
    }

    func skipForward(seconds: Double = 30) {
        let live = isCurrentTrackPendingLoad ? pendingResumePositionSec : liveDisplayedTimeSec()
        let target = min(max(1, durationSec), live + seconds)
        seek(to: target)
    }

    func skipBackward(seconds: Double = 15) {
        let live = isCurrentTrackPendingLoad ? pendingResumePositionSec : liveDisplayedTimeSec()
        let target = max(0, live - seconds)
        seek(to: target)
    }

    // MARK: - Unified Catalog Search, Detail & Native Account APIs (Bridge Optional)

    /// 分源流式搜索入口：直接透传 NativeMusicHub 按需实体与增量流（首家到达即展示，不再等最慢平台或未展示实体）
    func searchCatalogProgressive(
        platforms: [SearchSourceFilter],
        query: String,
        storefront: StorefrontCode,
        scope: SearchEntityScope = .songsAndArtists
    ) -> AsyncStream<CatalogSearchSourceUpdate> {
        musicHub.searchCatalogProgressive(
            platforms: platforms,
            query: query,
            storefront: storefront,
            scope: scope
        )
    }

    func searchCatalog(
        backend: SearchSourceFilter,
        query: String,
        storefront: StorefrontCode,
        scope: SearchEntityScope = .all
    ) async throws -> CatalogSearchResult {
        if backend == .kugou || backend == .itunes || backend == .bilibili {
            return await musicHub.searchCatalog(backend: backend, query: query, storefront: storefront, scope: scope)
        }
        if bridgeOnline {
            let allowKugou = sourcePolicy.enableKugou
            let allowApple = sourcePolicy.enableAppleMusicSearch
            async let bridgeTask = try? api.searchCatalog(backend: backend, query: query, storefront: storefront)
            async let kgTask: CatalogSearchBucket? = (backend == .all && allowKugou) ? NativeKugouService.shared.searchCatalog(query: query, scope: scope) : nil
            async let appleTask: CatalogSearchBucket? = (backend == .all && allowApple) ? AppleCatalogService.shared.searchCatalog(query: query, storefront: storefront, scope: scope) : nil
            if var res = await bridgeTask,
               (!res.songs.isEmpty || !res.playlists.isEmpty || !res.albums.isEmpty || !res.artists.isEmpty) {
                var buckets = res.byPlatform ?? CatalogSearchPlatformBuckets(netease: nil, qq: nil, kugou: nil, itunes: nil)
                if backend == .all, let kg = await kgTask {
                    buckets.kugou = kg
                    if let kgSongs = kg.songs, !kgSongs.isEmpty {
                        res.songs.append(contentsOf: kgSongs)
                    }
                    if let kgPlaylists = kg.playlists, !kgPlaylists.isEmpty {
                        res.playlists.append(contentsOf: kgPlaylists)
                    }
                }
                if backend == .all, let ap = await appleTask {
                    let existingIt = buckets.itunes
                    let needAppleArtists = (existingIt?.artists?.isEmpty ?? true) && !(ap.artists?.isEmpty ?? true)
                    let needAppleAlbums = (existingIt?.albums?.isEmpty ?? true) && !(ap.albums?.isEmpty ?? true)
                    if needAppleArtists || needAppleAlbums {
                        var mergedIt = existingIt ?? CatalogSearchBucket(songs: [], playlists: [], albums: [], artists: [])
                        if needAppleArtists {
                            mergedIt.artists = ap.artists
                            var seenArt = Set(res.artists.map(\.compositeKey))
                            for a in ap.artists ?? [] where seenArt.insert(a.compositeKey).inserted {
                                res.artists.append(a)
                            }
                        }
                        if needAppleAlbums {
                            mergedIt.albums = ap.albums
                            var seenAlb = Set(res.albums.map(\.compositeKey))
                            for a in ap.albums ?? [] where seenAlb.insert(a.compositeKey).inserted {
                                res.albums.append(a)
                            }
                        }
                        buckets.itunes = mergedIt
                    }
                }
                res.byPlatform = buckets
                return res
            }
        }
        return await musicHub.searchCatalog(backend: backend, query: query, storefront: storefront, scope: scope)
    }

    func catalogDetailCacheKey(backend: String, kind: String, id: String) -> String {
        "\(backend)|\(bridgeSettings.storefront.rawValue)|\(kind)|\(id)"
    }

    func cachedCatalogDetail(for card: CatalogCard) -> CatalogDetail? {
        catalogDetailCache[catalogDetailCacheKey(backend: card.backend, kind: card.kind, id: card.id)]
    }

    func storeCatalogDetailCache(_ detail: CatalogDetail, key: String) {
        guard !detail.tracks.isEmpty else { return }
        catalogDetailCache[key] = detail
        catalogDetailCacheOrder.removeAll { $0 == key }
        catalogDetailCacheOrder.append(key)
        if catalogDetailCacheOrder.count > 40 {
            let evicted = catalogDetailCacheOrder.removeFirst()
            catalogDetailCache.removeValue(forKey: evicted)
        }
    }

    func fetchCatalogDetail(backend: String, kind: String, id: String, title: String = "", forceRefresh: Bool = false) async throws -> CatalogDetail {
        let cacheKey = catalogDetailCacheKey(backend: backend, kind: kind, id: id)
        if !forceRefresh, let cached = catalogDetailCache[cacheKey], !cached.tracks.isEmpty {
            return cached
        }
        let fetched: CatalogDetail
        if backend == "itunes" || backend == "apple_music" || kind.hasPrefix("itunes-") || kind.hasPrefix("apple-") {
            fetched = try await NativeMusicHub.shared.fetchCatalogDetail(
                backend: backend, kind: kind, id: id, title: title, storefront: bridgeSettings.storefront
            )
        } else if backend == "kugou" || kind.hasPrefix("kg-") || backend == "bilibili" || kind.hasPrefix("bili-") {
            fetched = try await NativeMusicHub.shared.fetchCatalogDetail(
                backend: backend, kind: kind, id: id, title: title, storefront: bridgeSettings.storefront
            )
        } else if bridgeOnline,
                  let detail = try? await api.fetchCatalogDetail(backend: backend, kind: kind, id: id, title: title),
                  !detail.tracks.isEmpty {
            fetched = detail
        } else {
            fetched = try await NativeMusicHub.shared.fetchCatalogDetail(
                backend: backend, kind: kind, id: id, title: title, storefront: bridgeSettings.storefront
            )
        }
        storeCatalogDetailCache(fetched, key: cacheKey)
        return fetched
    }

    func startNeteaseQR() async throws -> QRStartResponse {
        let revision = accountRevision[.netease]
        qrKeys[.netease] = nil
        let start = try await NativeNeteaseService.shared.startQRLogin()
        guard !Task.isCancelled, revision == accountRevision[.netease] else { throw CancellationError() }
        qrKeys[.netease] = start.unikey
        return start
    }

    func pollNeteaseQR(key: String) async throws -> QRPollResponse {
        guard qrKeys[.netease] == key else { throw CancellationError() }
        let (result, credential) = try await NativeNeteaseService.shared.pollQRLogin(key: key)
        guard !Task.isCancelled, qrKeys[.netease] == key else { throw CancellationError() }
        if let credential {
            _ = await saveNeteaseCookie(credential)
        }
        return result
    }

    func saveNeteaseCookie(_ cookie: String) async -> NetEaseAccountInfo {
        let revision = beginAccountChange(.netease)
        defer { finishAccountChange(.netease, revision: revision) }
        let norm = await NativeNeteaseService.shared.saveCookie(cookie)
        guard accountRevision[.netease] == revision else { return .empty }
        if syncCredentialsToBridge && bridgeOnline && !norm.isEmpty {
            _ = try? await api.saveNeteaseCookie(norm)
        }
        let info = await NativeNeteaseService.shared.verifyAccount(rawCookie: norm)
        guard accountRevision[.netease] == revision else { return .empty }
        accounts.netease = info
        syncAccountScopesAndRefreshMirrors(triggerRefresh: info.loggedIn)
        return info
    }

    func logoutNetease() async {
        let revision = beginAccountChange(.netease)
        defer { finishAccountChange(.netease, revision: revision) }
        await NativeNeteaseService.shared.clearCookie()
        guard accountRevision[.netease] == revision else { return }
        if syncCredentialsToBridge && bridgeOnline {
            try? await api.logoutNetease()
        }
    }

    func startQqQR(mode: String) async throws -> QRStartResponse {
        let revision = accountRevision[.qq]
        qrKeys[.qq] = nil
        let start = try await NativeQqService.shared.startQRLogin(mode: mode)
        guard !Task.isCancelled, revision == accountRevision[.qq] else { throw CancellationError() }
        qrKeys[.qq] = start.key
        return start
    }

    func pollQqQR(key: String) async throws -> QRPollResponse {
        guard qrKeys[.qq] == key else { throw CancellationError() }
        let (result, credential) = try await NativeQqService.shared.pollQRLogin(key: key)
        guard !Task.isCancelled, qrKeys[.qq] == key else { throw CancellationError() }
        if let credential {
            _ = await saveQqCookie(credential)
        }
        return result
    }

    func saveQqCookie(_ cookie: String) async -> QQAccountInfo {
        let revision = beginAccountChange(.qq)
        defer { finishAccountChange(.qq, revision: revision) }
        let saved = await NativeQqService.shared.saveCookie(cookie)
        guard accountRevision[.qq] == revision else { return .empty }
        if syncCredentialsToBridge && bridgeOnline && !saved.isEmpty {
            _ = try? await api.saveQqCookie(saved)
        }
        let info = await NativeQqService.shared.verifyAccount(rawCookie: saved)
        guard accountRevision[.qq] == revision else { return .empty }
        accounts.qq = info
        syncAccountScopesAndRefreshMirrors(triggerRefresh: info.loggedIn)
        return info
    }

    func logoutQq() async {
        let revision = beginAccountChange(.qq)
        defer { finishAccountChange(.qq, revision: revision) }
        await NativeQqService.shared.clearCookie()
        guard accountRevision[.qq] == revision else { return }
        if syncCredentialsToBridge && bridgeOnline {
            try? await api.logoutQq()
        }
    }

    func startKugouQR() async throws -> QRStartResponse {
        let revision = accountRevision[.kugou]
        qrKeys[.kugou] = nil
        let start = try await NativeKugouService.shared.startQRLogin()
        guard !Task.isCancelled, revision == accountRevision[.kugou] else { throw CancellationError() }
        qrKeys[.kugou] = start.key
        return start
    }

    func pollKugouQR(key: String) async throws -> QRPollResponse {
        guard qrKeys[.kugou] == key else { throw CancellationError() }
        let (result, credential) = try await NativeKugouService.shared.pollQRLogin(key: key)
        guard !Task.isCancelled, qrKeys[.kugou] == key else { throw CancellationError() }
        if let credential {
            let revision = beginAccountChange(.kugou)
            defer { finishAccountChange(.kugou, revision: revision) }
            await NativeKugouService.shared.persistSession(credential)
            let info = await NativeKugouService.shared.verifyAccount()
            guard accountRevision[.kugou] == revision else { throw CancellationError() }
            accounts.kugou = info
            syncAccountScopesAndRefreshMirrors(triggerRefresh: info.loggedIn)
        }
        return result
    }

    func saveKugouCredentials(_ raw: String) async -> KugouAccountInfo {
        let revision = beginAccountChange(.kugou)
        defer { finishAccountChange(.kugou, revision: revision) }
        guard await NativeKugouService.shared.saveManualCredentials(raw) != nil else {
            let empty = KugouAccountInfo(
                loggedIn: false, userid: "", nickname: "", avatarUrl: "",
                isVip: false, vipLabel: "",
                message: "未识别到 token 与 userid，请使用上方「酷狗概念版」扫码或粘贴 token=...; userid=..."
            )
            guard accountRevision[.kugou] == revision else { return .empty }
            accounts.kugou = empty
            syncAccountScopesAndRefreshMirrors(triggerRefresh: false)
            return empty
        }
        let info = await NativeKugouService.shared.verifyAccount()
        guard accountRevision[.kugou] == revision else { return .empty }
        accounts.kugou = info
        syncAccountScopesAndRefreshMirrors(triggerRefresh: info.loggedIn)
        return info
    }

    func logoutKugou() async {
        let revision = beginAccountChange(.kugou)
        defer { finishAccountChange(.kugou, revision: revision) }
        await NativeKugouService.shared.clearSession()
    }

    func startBilibiliQR() async throws -> QRStartResponse {
        let revision = accountRevision[.bilibili]
        qrKeys[.bilibili] = nil
        let start = await NativeBilibiliService.shared.startQRLogin()
        guard !Task.isCancelled, revision == accountRevision[.bilibili] else { throw CancellationError() }
        qrKeys[.bilibili] = start.key
        return start
    }

    func pollBilibiliQR(key: String) async throws -> QRPollResponse {
        guard qrKeys[.bilibili] == key else { throw CancellationError() }
        let (result, credential) = try await NativeBilibiliService.shared.pollQRLogin(key: key)
        guard !Task.isCancelled, qrKeys[.bilibili] == key else { throw CancellationError() }
        if let credential {
            _ = await saveBilibiliCookie(credential)
        }
        return result
    }

    func saveBilibiliCookie(_ cookie: String) async -> BilibiliAccountInfo {
        let revision = beginAccountChange(.bilibili)
        defer { finishAccountChange(.bilibili, revision: revision) }
        let saved = await NativeBilibiliService.shared.saveCookie(cookie)
        guard accountRevision[.bilibili] == revision else { return .empty }
        guard !saved.isEmpty else {
            let empty = BilibiliAccountInfo(
                loggedIn: false, mid: "", nickname: "", avatarUrl: "",
                isVip: false, vipLabel: "", message: "请输入有效的 SESSDATA Cookie"
            )
            accounts.bilibili = empty
            syncAccountScopesAndRefreshMirrors(triggerRefresh: false)
            return empty
        }
        let info = await NativeBilibiliService.shared.verifyAccount()
        guard accountRevision[.bilibili] == revision else { return .empty }
        accounts.bilibili = info
        syncAccountScopesAndRefreshMirrors(triggerRefresh: info.loggedIn)
        return info
    }

    func logoutBilibili() async {
        let revision = beginAccountChange(.bilibili)
        defer { finishAccountChange(.bilibili, revision: revision) }
        await NativeBilibiliService.shared.clearCookie()
    }


    // MARK: - Search History (Persisted Locally)

    func recordSearchHistory(_ rawQuery: String) {
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        searchHistory.removeAll { $0.localizedCaseInsensitiveCompare(trimmed) == .orderedSame }
        searchHistory.insert(trimmed, at: 0)
        if searchHistory.count > 20 {
            searchHistory = Array(searchHistory.prefix(20))
        }
        defaults.set(searchHistory, forKey: searchHistoryKey)
    }

    func removeSearchHistory(_ keyword: String) {
        searchHistory.removeAll { $0 == keyword }
        defaults.set(searchHistory, forKey: searchHistoryKey)
    }

    func clearSearchHistory() {
        searchHistory.removeAll()
        defaults.removeObject(forKey: searchHistoryKey)
    }

}
