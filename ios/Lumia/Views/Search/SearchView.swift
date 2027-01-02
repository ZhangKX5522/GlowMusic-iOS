import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// 纯净搜索 Tab：
/// - 顶部常驻液态玻璃搜索框，打开即可直接输入（无需下拉呼出）
/// - 单排胶囊整合全部已启用音源 + 播客（消除双排筛选条拥挤）
/// - 空态仅展示搜索历史，不再堆叠推荐歌单与官方榜单（已迁至「发现」Tab）
struct SearchView: View {
    var isSelectedTab: Bool = false
    @Environment(PlayerStore.self) private var player
    @Environment(DownloadManager.self) private var downloads
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    @State private var navPath = NavigationPath()
    @FocusState private var isSearchFocused: Bool

    private var isRegularWidth: Bool {
        horizontalSizeClass == .regular && verticalSizeClass == .regular
    }

    private var horizontalPad: CGFloat {
        isRegularWidth ? 28 : 16
    }

    private enum UnifiedSearchTab: Hashable {
        case music(SearchSourceFilter)
        case podcast

        var label: String {
            switch self {
            case .music(let f): return f.label
            case .podcast: return "播客"
            }
        }
    }

    @State private var query: String = ""
    @State private var selectedSearchTab: UnifiedSearchTab = .music(.netease)
    @State private var searchResult: CatalogSearchResult?
    @State private var podcastSearchResult: PodcastSearchResult?
    @State private var isSearching: Bool = false
    @State private var searchError: String?
    @State private var addToPlaylistTracks: [TrackItem]? = nil
    @State private var searchTask: Task<Void, Never>?
    @State private var skipNextDebouncedSearch: Bool = false
    /// 统一请求代次：防抖等待与在途网络共享同一递增 ID，任何输入变化/退格/切区都会立即作废旧任务
    @State private var activeQueryID: UInt64 = 0
    @State private var activeContextKey: String = ""
    @State private var loadedPlatforms: Set<SearchSourceFilter> = []
    @State private var failedPlatforms: Set<SearchSourceFilter> = []
    @State private var pendingPlatforms: Set<SearchSourceFilter> = []

    private var availableTabs: [UnifiedSearchTab] {
        var list = player.sourcePolicy.enabledSearchFilters.map { UnifiedSearchTab.music($0) }
        list.append(.podcast)
        return list
    }

    private var activeMusicFilter: SearchSourceFilter {
        if case .music(let f) = selectedSearchTab,
           player.sourcePolicy.enabledSearchFilters.contains(f) {
            return f
        }
        return .netease
    }

    private var isPodcastMode: Bool {
        selectedSearchTab == .podcast
    }

    private var regularSongColumns: [GridItem] {
        [
            GridItem(.flexible(), spacing: 20),
            GridItem(.flexible(), spacing: 20),
        ]
    }

    var body: some View {
        NavigationStack(path: $navPath) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    // 顶部常驻液态玻璃搜索框（iPhone & iPad 一致，无需下拉呼出）
                    alwaysVisibleSearchBar
                        .padding(.horizontal, horizontalPad)

                    // 单排筛选胶囊：已启用音源 + 播客
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 10) {
                            ForEach(availableTabs, id: \.self) { tab in
                                GlassFilterChip(title: tab.label, isSelected: selectedSearchTab == tab) {
                                    handleTabChange(to: tab)
                                }
                            }
                        }
                        .padding(.horizontal, horizontalPad)
                        .padding(.vertical, 2)
                    }
                    .scrollClipDisabled()

                    if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        if !player.searchHistory.isEmpty {
                            recentSearchesSection
                        } else {
                            emptySearchPlaceholder
                        }
                    } else if isPodcastMode {
                        podcastSearchResultsSection
                    } else {
                        searchResultsSection
                    }
                }
                .padding(.top, 8)
                .padding(.bottom, 130)
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(.visible, for: .navigationBar)
            .toolbar {
                #if os(iOS)
                ToolbarItem(placement: .topBarLeading) {
                    Text("搜索")
                        .font(.system(size: isRegularWidth ? 32 : 34, weight: .bold))
                        .foregroundStyle(.primary)
                        .fixedSize()
                }
                .sharedBackgroundVisibility(.hidden)
                #endif
            }
            .navigationDestinationForArtistSongs()
            .navigationDestination(for: CatalogCard.self) { card in
                CatalogCardDestinationView(card: card)
            }
            .navigationDestination(for: CatalogRouteTarget.self) { target in
                CatalogRouteDestinationView(target: target)
            }
            .onChange(of: query) { _, _ in
                if skipNextDebouncedSearch {
                    skipNextDebouncedSearch = false
                    return
                }
                triggerSearch(immediate: false)
            }
            .onChange(of: player.bridgeSettings.storefront) { _, _ in
                let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty, !isPodcastMode else { return }
                triggerSearch(immediate: true, force: true)
            }
            .onChange(of: player.sourcePolicy) { _, _ in
                if case .music(let f) = selectedSearchTab,
                   !player.sourcePolicy.enabledSearchFilters.contains(f) {
                    selectedSearchTab = .music(.netease)
                    let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty {
                        triggerSearch(immediate: true, force: false)
                    }
                }
            }
            .sheet(isPresented: Binding(
                get: { addToPlaylistTracks != nil },
                set: { if !$0 { addToPlaylistTracks = nil } }
            )) {
                if let items = addToPlaylistTracks {
                    AddToPlaylistSheet(tracks: items, suggestedKind: isPodcastMode ? .podcast : .music)
                }
            }
            #if DEBUG
            .onAppear {
                let args = ProcessInfo.processInfo.arguments
                if query.isEmpty, let idx = args.firstIndex(of: "--demo-search"), idx + 1 < args.count {
                    query = args[idx + 1]
                    triggerSearch(immediate: true)
                }
            }
            #endif
        }
        .onChange(of: player.pendingRouteTarget, initial: true) { _, target in
            consumePendingRouteIfActive(target)
        }
        .onChange(of: isSelectedTab) { _, selected in
            if selected {
                consumePendingRouteIfActive(player.pendingRouteTarget)
                if !query.isEmpty && !isSearching { triggerSearch(immediate: true) }
            }
        }
        .onDisappear {
            activeQueryID &+= 1
            searchTask?.cancel()
            searchTask = nil
            pendingPlatforms.removeAll()
            isSearching = false
        }
    }

    // MARK: - 顶部常驻搜索栏

    private var alwaysVisibleSearchBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 9) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(.secondary)

                TextField(
                    isPodcastMode
                        ? "搜索网易云播客节目或单集"
                        : (player.sourcePolicy.enableBilibili ? "歌曲、艺人、UP 主" : "歌曲、艺人"),
                    text: $query
                )
                .textFieldStyle(.plain)
                .focused($isSearchFocused)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .onSubmit {
                    handleSearchSubmit()
                }

                if !query.isEmpty {
                    Button {
                        query = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 16))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("清除搜索词")
                }
            }
            .padding(.horizontal, 14)
            .frame(height: 44)
            .background(
                Capsule()
                    .fill(Color(.secondarySystemFill))
            )
            .overlay {
                Capsule()
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.65)
                    .allowsHitTesting(false)
            }

            if isSearchFocused {
                Button("取消") {
                    isSearchFocused = false
                    dismissKeyboard()
                }
                .font(.body)
                .foregroundStyle(Color.accentColor)
                .fixedSize()
                .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.28, dampingFraction: 0.86), value: isSearchFocused)
    }

    private func handleTabChange(to tab: UnifiedSearchTab) {
        guard selectedSearchTab != tab else { return }
        selectedSearchTab = tab
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        player.recordSearchHistory(trimmed)

        if tab == .podcast {
            triggerSearch(immediate: true, force: podcastSearchResult == nil)
        } else if case .music(let filter) = tab {
            let targetSet = targetPlatforms(for: filter)
            let ctxKey = currentSearchContextKey(for: trimmed)
            let needsFetch = (ctxKey != activeContextKey)
                || targetSet.contains(where: { !loadedPlatforms.contains($0) && !pendingPlatforms.contains($0) })
            if needsFetch {
                triggerSearch(immediate: true, force: false)
            }
        }
    }

    private func handleSearchSubmit() {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        player.recordSearchHistory(trimmed)
        isSearchFocused = false
        dismissKeyboard()
        if isPodcastMode {
            triggerSearch(immediate: true, force: true)
            return
        }
        let ctxKey = currentSearchContextKey(for: trimmed)
        let needed = targetPlatforms(for: activeMusicFilter)
        if ctxKey == activeContextKey {
            let allLoaded = needed.allSatisfy { loadedPlatforms.contains($0) }
            if allLoaded && searchError == nil {
                return
            }
            let allInFlightOrLoaded = needed.allSatisfy { loadedPlatforms.contains($0) || pendingPlatforms.contains($0) }
            if isSearching && allInFlightOrLoaded {
                return
            }
        }
        triggerSearch(immediate: true)
    }

    private func dismissKeyboard() {
        LumiaPlatform.dismissKeyboard()
    }

    private func consumePendingRouteIfActive(_ target: CatalogRouteTarget?) {
        guard isSelectedTab, let target, player.pendingRouteTarget == target else { return }
        player.pendingRouteTarget = nil
        navPath.append(target)
    }

    // MARK: - 空态与最近搜索历史

    private var emptySearchPlaceholder: some View {
        VStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 34, weight: .medium))
                .foregroundStyle(.tertiary)
            Text(isPodcastMode ? "输入关键词搜索播客节目或单集" : "输入关键词搜索歌曲、艺人或视频")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 56)
    }

    private var recentSearchesSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("最近搜索")
                    .font(.title3.bold())
                Spacer()
                Button {
                    withAnimation(.spring(response: 0.30, dampingFraction: 0.85)) {
                        player.clearSearchHistory()
                    }
                } label: {
                    Text("清除")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(Color.accentColor)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, horizontalPad)

            FlowHistoryLayout(spacing: 8) {
                ForEach(player.searchHistory, id: \.self) { keyword in
                    HStack(spacing: 5) {
                        Button {
                            applyHistoryKeyword(keyword)
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "clock.arrow.circlepath")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.secondary)
                                Text(keyword)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                            }
                            .padding(.leading, 12)
                            .padding(.vertical, 8)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        Button {
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                                player.removeSearchHistory(keyword)
                            }
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(.secondary.opacity(0.75))
                                .frame(width: 22, height: 26)
                                .padding(.trailing, 6)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("删除搜索历史 \(keyword)")
                    }
                    .background(Capsule().fill(Color(.secondarySystemFill)))
                    .overlay {
                        Capsule()
                            .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.65)
                            .allowsHitTesting(false)
                    }
                }
            }
            .padding(.horizontal, horizontalPad)
        }
        .padding(.top, 4)
    }

    private func applyHistoryKeyword(_ keyword: String) {
        isSearchFocused = false
        dismissKeyboard()
        skipNextDebouncedSearch = true
        query = keyword
        player.recordSearchHistory(keyword)
        triggerSearch(immediate: true)
    }

    // MARK: - 播客搜索结果

    @ViewBuilder
    private var podcastSearchResultsSection: some View {
        let res = podcastSearchResult
        let shows = res?.shows ?? []
        let episodes = res?.episodes ?? []

        if isSearching && shows.isEmpty && episodes.isEmpty {
            HStack {
                Spacer()
                ProgressView("正在搜索播客…")
                Spacer()
            }
            .padding(.top, 28)
        } else if let res, !res.succeeded && shows.isEmpty && episodes.isEmpty {
            VStack(spacing: 12) {
                Text(res.errorMessage ?? "播客搜索失败，请检查网络后重试")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                GlassCapsuleActionButton(title: "重试搜索", systemImage: "arrow.clockwise") {
                    triggerSearch(immediate: true, force: true)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 24)
        } else if shows.isEmpty && episodes.isEmpty {
            Text("没有找到匹配的播客节目或单集")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .padding(.top, 32)
        } else {
            VStack(alignment: .leading, spacing: 18) {
                if !shows.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("播客节目（\(shows.count)）")
                            .font(.headline)
                            .padding(.horizontal, horizontalPad)
                        ScrollView(.horizontal, showsIndicators: false) {
                            LazyHStack(spacing: 14) {
                                ForEach(shows) { show in
                                    NavigationLink(value: CatalogRouteTarget.podcastShow(show)) {
                                        VStack(alignment: .leading, spacing: 6) {
                                            ArtworkImageView(urlString: show.coverUrl, cornerRadius: 12, bridgeBaseURL: player.bridgeBaseURL)
                                                .frame(width: 132, height: 132)
                                            Text(show.name)
                                                .font(.subheadline.weight(.medium))
                                                .foregroundStyle(.primary)
                                                .lineLimit(1)
                                            Text("\(show.hostName)\(show.programCount > 0 ? " · \(show.programCount) 期" : "")")
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }
                                        .frame(width: 132, alignment: .leading)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.horizontal, horizontalPad)
                        }
                    }
                }

                if !episodes.isEmpty {
                    VStack(alignment: .leading, spacing: 0) {
                        Text("单集声音（\(episodes.count)）")
                            .font(.headline)
                            .padding(.horizontal, horizontalPad)
                            .padding(.bottom, 6)

                        ForEach(Array(episodes.enumerated()), id: \.element.id) { idx, ep in
                            searchTrackRow(track: ep, index: idx, allSongs: episodes)
                                .padding(.horizontal, horizontalPad)
                            if idx < episodes.count - 1 {
                                Divider().padding(.leading, horizontalPad + 66)
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - 音乐搜索结果

    private var searchResultsSection: some View {
        let topArtists = curatedSearchArtists
        let songs = filteredSongs
        let hasVisibleContent = !topArtists.isEmpty || !songs.isEmpty
        let needed = Set(targetPlatforms(for: activeMusicFilter))
        let remainingPending = pendingPlatforms.intersection(needed)
        let failedForCurrent = failedPlatforms.intersection(needed)
        let succeededForCurrent = loadedPlatforms.intersection(needed)

        return VStack(alignment: .leading, spacing: 14) {
            if hasVisibleContent {
                if !remainingPending.isEmpty || !failedForCurrent.isEmpty {
                    HStack(spacing: 8) {
                        if !remainingPending.isEmpty {
                            ProgressView()
                                .controlSize(.mini)
                            Text("正在加载…")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else if !failedForCurrent.isEmpty {
                            Text("部分平台连接失败")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("重试") { triggerSearch(immediate: true) }
                                .font(.caption.weight(.medium))
                                .fixedSize()
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, horizontalPad)
                }

                LazyVStack(spacing: 0) {
                    ForEach(topArtists, id: \.compositeKey) { artist in
                        searchArtistRow(artist)
                        Divider().padding(.leading, horizontalPad + 66)
                    }

                    if isRegularWidth {
                        LazyVGrid(columns: regularSongColumns, spacing: 8) {
                            ForEach(Array(songs.enumerated()), id: \.offset) { idx, track in
                                searchTrackRow(track: track, index: idx, allSongs: songs)
                            }
                        }
                        .padding(.horizontal, horizontalPad)
                        .padding(.top, topArtists.isEmpty ? 0 : 8)
                    } else {
                        ForEach(Array(songs.enumerated()), id: \.offset) { idx, track in
                            searchTrackRow(track: track, index: idx, allSongs: songs)
                                .padding(.horizontal, horizontalPad)
                            if idx < songs.count - 1 {
                                Divider().padding(.leading, horizontalPad + 66)
                            }
                        }
                    }
                }
            } else if isSearching || !remainingPending.isEmpty {
                HStack {
                    Spacer()
                    ProgressView("正在搜索 \(activeMusicFilter.label)…")
                    Spacer()
                }
                .padding(.top, 28)
            } else if !failedForCurrent.isEmpty && succeededForCurrent.isEmpty {
                VStack(spacing: 12) {
                    Text(searchError ?? "搜索请求失败，请检查网络后重试")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    GlassCapsuleActionButton(title: "重试搜索", systemImage: "arrow.clockwise") {
                        triggerSearch(immediate: true, force: true)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 24)
            } else {
                Text("没有找到匹配的艺人或歌曲")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 32)
            }
        }
    }

    private var filteredSongs: [TrackItem] {
        guard let res = searchResult else { return [] }
        switch activeMusicFilter {
        case .all: return res.songs
        case .netease: return res.byPlatform?.netease?.songs ?? res.songs.filter { $0.backend == "netease" }
        case .qq: return res.byPlatform?.qq?.songs ?? res.songs.filter { $0.backend == "qq" }
        case .kugou: return res.byPlatform?.kugou?.songs ?? res.songs.filter { $0.backend == "kugou" }
        case .bilibili: return res.byPlatform?.bilibili?.songs ?? res.songs.filter { $0.backend == "bilibili" }
        case .itunes: return res.byPlatform?.itunes?.songs ?? res.songs.filter { $0.backend == "itunes" }
        }
    }

    private var filteredArtists: [CatalogCard] {
        guard let res = searchResult else { return [] }
        switch activeMusicFilter {
        case .all: return res.artists
        case .netease: return res.byPlatform?.netease?.artists ?? res.artists.filter { $0.backend == "netease" }
        case .qq: return res.byPlatform?.qq?.artists ?? res.artists.filter { $0.backend == "qq" }
        case .kugou: return res.byPlatform?.kugou?.artists ?? res.artists.filter { $0.backend == "kugou" }
        case .bilibili: return res.byPlatform?.bilibili?.artists ?? res.artists.filter { $0.backend == "bilibili" }
        case .itunes: return res.byPlatform?.itunes?.artists ?? res.artists.filter { $0.backend == "itunes" }
        }
    }

    private var curatedSearchArtists: [CatalogCard] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let raw = filteredArtists
        guard !raw.isEmpty else { return [] }

        let ranked = raw.sorted { a, b in
            let aName = a.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let bName = b.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let aExact = (aName == q)
            let bExact = (bName == q)
            if aExact != bExact { return aExact }
            let aHasArt = !a.artworkUrl.isEmpty
            let bHasArt = !b.artworkUrl.isEmpty
            if aHasArt != bHasArt { return aHasArt }
            return aName.count < bName.count
        }

        var result: [CatalogCard] = []
        var seenNames = Set<String>()
        for item in ranked {
            let norm = item.title
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: .punctuationCharacters.union(.symbols))
                .lowercased()
            guard !norm.isEmpty else { continue }
            if seenNames.contains(norm) { continue }
            if !q.isEmpty, result.first?.title.lowercased() == q, norm != q {
                continue
            }
            seenNames.insert(norm)
            result.append(item)
            if result.count >= 2 { break }
        }
        return result
    }

    private func searchArtistRow(_ card: CatalogCard) -> some View {
        NavigationLink(value: card) {
            HStack(spacing: 14) {
                ArtworkImageView(
                    urlString: card.artworkUrl,
                    cornerRadius: 27,
                    bridgeBaseURL: player.bridgeBaseURL,
                    maxPixelSize: 200
                )
                .frame(width: 54, height: 54)
                .clipShape(Circle())

                VStack(alignment: .leading, spacing: 3) {
                    Text(card.title)
                        .font(.body.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(card.backend == "bilibili" ? (card.subtitle.isEmpty ? "UP 主" : "UP 主 · \(card.subtitle)") : "艺人")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer()

                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, horizontalPad)
            .padding(.vertical, 9)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func searchTrackRow(track: TrackItem, index: Int, allSongs: [TrackItem]) -> some View {
        let fav = player.isTrackFavorite(track)
        return HStack(spacing: 12) {
            Button {
                isSearchFocused = false
                dismissKeyboard()
                player.recordSearchHistory(query)
                player.playTrack(track, inQueue: allSongs, at: index, openFullPlayer: true)
            } label: {
                HStack(spacing: 12) {
                    ArtworkImageView(
                        urlString: track.artworkUrl,
                        cornerRadius: 8,
                        bridgeBaseURL: player.bridgeBaseURL
                    )
                    .frame(width: 52, height: 52)

                    VStack(alignment: .leading, spacing: 3) {
                        Text(track.title)
                            .font(.body.weight(.medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        HStack(spacing: 5) {
                            let subtitleText: String = {
                                if track.isPodcastEpisode {
                                    let host = track.podcastShowName ?? track.artist
                                    if track.durationSec > 0 {
                                        return "\(host) · \(formatTimeCode(track.durationSec))"
                                    }
                                    return host
                                }
                                if track.backend == "bilibili" {
                                    if track.durationSec > 0 {
                                        return "UP · \(track.artist) · \(formatTimeCode(track.durationSec))"
                                    }
                                    return "UP · \(track.artist)"
                                }
                                return track.artist
                            }()
                            Text(subtitleText)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            Text(track.backendBadge)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(track.backend == "bilibili" ? Color(hex: "#FB7299") : .secondary)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1.5)
                                .background(
                                    Capsule().fill(
                                        track.backend == "bilibili"
                                            ? Color(hex: "#FB7299").opacity(0.14)
                                            : Color.secondary.opacity(0.12)
                                    )
                                )
                        }
                    }
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if track.isPodcastEpisode {
                TrackDownloadStatusButton(track: track, sourceGroupTitle: track.podcastShowName)
            } else {
                ListRowCircleIconButton(
                    systemImage: fav ? "star.fill" : "star",
                    size: 32,
                    iconFont: .system(size: 13, weight: .semibold),
                    foreground: fav ? Color.accentColor : .secondary,
                    isActive: fav,
                    activeTint: Color.accentColor.opacity(0.16)
                ) {
                    _ = player.toggleTrackFavorite(track)
                }
                .accessibilityLabel(fav ? "取消喜欢" : "喜欢")
            }

            Menu {
                Button("添加到播放列表", systemImage: "text.badge.plus") {
                    addToPlaylistTracks = [track]
                }
                Button(downloads.isDownloaded(track) ? "已离线下载" : "下载到本地", systemImage: "arrow.down.circle") {
                    player.enqueueBatchDownload([track], sourceGroupTitle: track.podcastShowName ?? track.album)
                }
                LocalLibraryAction(track: track)
                if track.isPodcastEpisode {
                    Button(fav ? "取消喜欢" : "喜欢", systemImage: fav ? "star.slash" : "star") {
                        _ = player.toggleTrackFavorite(track)
                    }
                }
                Button(track.backend == "bilibili" ? "查看 UP 主" : "前往艺人", systemImage: track.backend == "bilibili" ? "person.crop.circle" : "music.mic") {
                    player.navigateToArtist(from: track)
                }
                if track.backend == "bilibili" {
                    Button("查看分集 / 合集", systemImage: "list.bullet.rectangle") {
                        player.navigateToAlbum(from: track)
                    }
                } else if !track.album.isEmpty {
                    Button("前往专辑", systemImage: "square.stack") {
                        player.navigateToAlbum(from: track)
                    }
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 32)
                    .contentShape(Rectangle())
            }
            .tint(.secondary)
            .accessibilityLabel("更多操作")
        }
        .padding(.vertical, 8)
    }

    private func currentSearchContextKey(for trimmedQuery: String) -> String {
        "\(trimmedQuery.lowercased())|\(player.bridgeSettings.storefront.rawValue)"
    }

    private func targetPlatforms(for filter: SearchSourceFilter) -> [SearchSourceFilter] {
        let enabled = player.sourcePolicy.enabledSearchFilters
        let active = enabled.contains(filter) ? filter : .netease
        return active == .all ? enabled : [active]
    }

    private func applyProgressiveUpdate(_ update: CatalogSearchSourceUpdate) {
        pendingPlatforms.remove(update.platform)
        if update.succeeded {
            loadedPlatforms.insert(update.platform)
            failedPlatforms.remove(update.platform)
        } else {
            failedPlatforms.insert(update.platform)
            if searchError == nil, let msg = update.errorMessage, !msg.isEmpty {
                searchError = msg
            }
            return
        }

        var current = searchResult ?? CatalogSearchResult(
            backend: activeMusicFilter.rawValue,
            songs: [],
            playlists: [],
            albums: [],
            artists: [],
            byPlatform: CatalogSearchPlatformBuckets()
        )
        var buckets = current.byPlatform ?? CatalogSearchPlatformBuckets()
        switch update.platform {
        case .netease: buckets.netease = update.bucket
        case .qq: buckets.qq = update.bucket
        case .kugou: buckets.kugou = update.bucket
        case .bilibili: buckets.bilibili = update.bucket
        case .itunes: buckets.itunes = update.bucket
        case .all: break
        }
        current.byPlatform = buckets

        var seenSongs = Set(current.songs.map(\.canonicalKey))
        for track in update.bucket.songs ?? [] {
            if seenSongs.insert(track.canonicalKey).inserted {
                current.songs.append(track)
            }
        }

        var seenArtists = Set(current.artists.map(\.compositeKey))
        for artist in update.bucket.artists ?? [] {
            if seenArtists.insert(artist.compositeKey).inserted {
                current.artists.append(artist)
            }
        }
        searchResult = current
        if update.succeeded {
            searchError = nil
        }
    }

    private func triggerSearch(immediate: Bool, force: Bool = false) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        activeQueryID &+= 1
        let requestID = activeQueryID
        searchTask?.cancel()
        searchTask = nil

        guard !trimmed.isEmpty else {
            activeContextKey = ""
            searchResult = nil
            podcastSearchResult = nil
            searchError = nil
            loadedPlatforms.removeAll()
            failedPlatforms.removeAll()
            pendingPlatforms.removeAll()
            isSearching = false
            return
        }

        if isPodcastMode {
            if immediate {
                podcastSearchResult = nil
                searchError = nil
                isSearching = true
            }
            searchTask = Task {
                if !immediate {
                    try? await Task.sleep(for: .milliseconds(350))
                }
                guard !Task.isCancelled, activeQueryID == requestID else { return }
                isSearching = true
                let res = await player.searchPodcasts(query: trimmed)
                guard !Task.isCancelled, activeQueryID == requestID else { return }
                podcastSearchResult = res
                searchError = res.errorMessage
                isSearching = false
            }
            return
        }

        let ctxKey = currentSearchContextKey(for: trimmed)
        let targetList = targetPlatforms(for: activeMusicFilter)
        let isSameContext = (ctxKey == activeContextKey)

        if !force && isSameContext {
            let missing = targetList.filter { !loadedPlatforms.contains($0) }
            if missing.isEmpty && failedPlatforms.intersection(targetList).isEmpty {
                pendingPlatforms.removeAll()
                isSearching = false
                return
            }
        }

        let platformsToFetch: [SearchSourceFilter]
        if force || !isSameContext {
            platformsToFetch = targetList
        } else {
            platformsToFetch = targetList.filter { !loadedPlatforms.contains($0) }
        }
        guard !platformsToFetch.isEmpty else {
            pendingPlatforms.removeAll()
            isSearching = false
            return
        }

        let storefront = player.bridgeSettings.storefront
        let shouldResetForNewContext = force || !isSameContext

        if immediate {
            if shouldResetForNewContext {
                activeContextKey = ctxKey
                searchResult = nil
                searchError = nil
                loadedPlatforms.removeAll()
                failedPlatforms.removeAll()
            } else {
                searchError = nil
            }
            pendingPlatforms = Set(platformsToFetch)
            isSearching = true
        }

        searchTask = Task {
            if !immediate {
                try? await Task.sleep(for: .milliseconds(350))
            }
            guard !Task.isCancelled, activeQueryID == requestID else { return }

            if !immediate {
                if shouldResetForNewContext {
                    activeContextKey = ctxKey
                    searchResult = nil
                    searchError = nil
                    loadedPlatforms.removeAll()
                    failedPlatforms.removeAll()
                } else {
                    searchError = nil
                }
                pendingPlatforms = Set(platformsToFetch)
                isSearching = true
            }

            let stream = player.searchCatalogProgressive(
                platforms: platformsToFetch,
                query: trimmed,
                storefront: storefront,
                scope: .songsAndArtists
            )
            for await update in stream {
                guard !Task.isCancelled, activeQueryID == requestID else { return }
                applyProgressiveUpdate(update)
            }

            guard !Task.isCancelled, activeQueryID == requestID else { return }
            pendingPlatforms.subtract(platformsToFetch)
            if loadedPlatforms.intersection(targetList).isEmpty && !failedPlatforms.intersection(targetList).isEmpty {
                if searchError == nil {
                    searchError = "搜索请求失败，请检查网络后重试"
                }
            }
            isSearching = !pendingPlatforms.isEmpty
        }
    }
}

/// 搜索历史自动换行流式布局（纯 SwiftUI Layout，让搜索空态的历史胶囊整齐排布、充分利用屏幕宽度）
private struct FlowHistoryLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? 360
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0

        for sub in subviews {
            let size = sub.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > maxWidth {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            rowHeight = max(rowHeight, size.height)
            x += size.width + spacing
        }
        return CGSize(width: maxWidth, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0

        for sub in subviews {
            let size = sub.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + spacing
                rowHeight = 0
            }
            sub.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            rowHeight = max(rowHeight, size.height)
            x += size.width + spacing
        }
    }
}
