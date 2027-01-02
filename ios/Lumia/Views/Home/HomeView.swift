import SwiftUI

/// 发现 Tab：承接全部在线音乐推荐、精选歌单、官方排行榜与播客发现（单排轻量筛选条，零冗余重复）
struct HomeView: View {
    var isSelectedTab: Bool = true
    @Environment(PlayerStore.self) private var player
    @Environment(DownloadManager.self) private var downloads
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    @State private var navPath = NavigationPath()
    @State private var showSettingsSheet = false
    @State private var selectedMode: DiscoverMode = .backend("netease")
    @State private var addToPlaylistTracks: [TrackItem]? = nil
    @State private var showAllCharts: Bool = false

    private enum DiscoverMode: Hashable {
        case backend(String)
        case podcast
    }

    private var isRegularWidth: Bool {
        horizontalSizeClass == .regular && verticalSizeClass == .regular
    }

    private var horizontalPad: CGFloat {
        isRegularWidth ? 28 : 16
    }

    private var regularTrackColumns: [GridItem] {
        [
            GridItem(.flexible(), spacing: 20),
            GridItem(.flexible(), spacing: 20),
        ]
    }

    private var chartGridColumns: [GridItem] {
        if isRegularWidth {
            return [GridItem(.adaptive(minimum: 200, maximum: 280), spacing: 14)]
        }
        return [
            GridItem(.flexible(), spacing: 12),
            GridItem(.flexible(), spacing: 12),
        ]
    }

    private let chartGradients: [[Color]] = [
        [Color(hex: "#E6B400"), Color(hex: "#C58D00")],
        [Color(hex: "#EC488B"), Color(hex: "#C72B6C")],
        [Color(hex: "#00B66B"), Color(hex: "#00874E")],
        [Color(hex: "#C8233C"), Color(hex: "#8F1429")],
        [Color(hex: "#4B86F7"), Color(hex: "#2B56C6")],
        [Color(hex: "#E68A12"), Color(hex: "#BA6106")],
        [Color(hex: "#EA5E28"), Color(hex: "#BE3D12")],
        [Color(hex: "#8B69D6"), Color(hex: "#5A3BA3")],
        [Color(hex: "#1E88E5"), Color(hex: "#12519E")],
        [Color(hex: "#263238"), Color(hex: "#10171B")],
    ]

    private var activeBackend: String {
        if case .backend(let b) = selectedMode, player.sourcePolicy.isBackendEnabled(b) {
            return b
        }
        return "netease"
    }

    private var availableModes: [DiscoverMode] {
        var list = player.sourcePolicy.enabledCatalogBackends.map { DiscoverMode.backend($0) }
        list.append(.podcast)
        return list
    }

    private var allCharts: [CatalogCard] {
        let enabled = Set(player.sourcePolicy.enabledCatalogBackends)
        let loaded = player.officialCharts.filter { enabled.contains($0.backend) }
        if !loaded.isEmpty {
            return loaded
        }
        let defaults: [CatalogCard] = [
            CatalogCard(id: "19723756", kind: "ne-playlist", backend: "netease", title: "飙升榜", subtitle: "网易云官方 · 每日更新", badge: "网易云", artworkUrl: ""),
            CatalogCard(id: "3778678", kind: "ne-playlist", backend: "netease", title: "热歌榜", subtitle: "网易云官方 · 热门单曲", badge: "网易云", artworkUrl: ""),
            CatalogCard(id: "3779629", kind: "ne-playlist", backend: "netease", title: "新歌榜", subtitle: "网易云官方 · 新歌速递", badge: "网易云", artworkUrl: ""),
            CatalogCard(id: "2884035", kind: "ne-playlist", backend: "netease", title: "原创榜", subtitle: "网易云官方 · 原创音乐", badge: "网易云", artworkUrl: ""),
            CatalogCard(id: "26", kind: "qq-toplist", backend: "qq", title: "QQ 巅峰热歌榜", subtitle: "QQ 音乐官方 · 每日更新", badge: "QQ 音乐", artworkUrl: ""),
            CatalogCard(id: "4", kind: "qq-toplist", backend: "qq", title: "流行指数榜", subtitle: "QQ 音乐官方 · 热度飙升", badge: "QQ 音乐", artworkUrl: ""),
            CatalogCard(id: "27", kind: "qq-toplist", backend: "qq", title: "QQ 巅峰新歌榜", subtitle: "QQ 音乐官方 · 新歌首发", badge: "QQ 音乐", artworkUrl: ""),
            CatalogCard(id: "8888", kind: "kg-toplist", backend: "kugou", title: "酷狗 TOP500", subtitle: "酷狗官方 · 每日更新", badge: "酷狗榜", artworkUrl: ""),
            CatalogCard(id: "6666", kind: "kg-toplist", backend: "kugou", title: "酷狗 飙升榜", subtitle: "酷狗官方 · 实时蹿升", badge: "酷狗榜", artworkUrl: ""),
            CatalogCard(id: "31308", kind: "kg-toplist", backend: "kugou", title: "酷狗 内地榜", subtitle: "酷狗官方 · 华语热歌", badge: "酷狗榜", artworkUrl: ""),
            CatalogCard(id: "music-comprehensive", kind: "bili-chart", backend: "bilibili", title: "B 站音乐综合榜", subtitle: "哔哩哔哩官方 · 热度综合", badge: "哔哩哔哩", artworkUrl: ""),
            CatalogCard(id: "new-music", kind: "bili-chart", backend: "bilibili", title: "B 站新歌热推", subtitle: "哔哩哔哩官方 · 新曲速递", badge: "哔哩哔哩", artworkUrl: ""),
            CatalogCard(id: "music-rank", kind: "bili-chart", backend: "bilibili", title: "音乐区全站热榜", subtitle: "哔哩哔哩 · 音乐分区 TOP", badge: "哔哩哔哩", artworkUrl: ""),
            CatalogCard(id: "music-region", kind: "bili-chart", backend: "bilibili", title: "音乐区近期热门", subtitle: "哔哩哔哩 · 三日精选", badge: "哔哩哔哩", artworkUrl: ""),
            CatalogCard(id: "popular", kind: "bili-chart", backend: "bilibili", title: "全站热门影音", subtitle: "哔哩哔哩 · 实时热播", badge: "哔哩哔哩", artworkUrl: ""),
            CatalogCard(id: "kichiku-rank", kind: "bili-chart", backend: "bilibili", title: "鬼畜区热门榜", subtitle: "哔哩哔哩 · 创意混音", badge: "哔哩哔哩", artworkUrl: ""),
        ]
        return defaults.filter { enabled.contains($0.backend) }
    }

    private var displayedCharts: [CatalogCard] {
        allCharts.filter { $0.backend == activeBackend }
    }

    private var displayedRecommendedPlaylists: [CatalogCard] {
        player.recommendedPlaylists.filter { $0.backend == activeBackend }
    }

    var body: some View {
        NavigationStack(path: $navPath) {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    // 单排轻量化筛选条：单源显示「音乐 | 播客」，多源直接展示「网易云 | 哔哩哔哩 | ... | 播客」
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 10) {
                            ForEach(availableModes, id: \.self) { mode in
                                GlassFilterChip(title: modeLabel(mode), isSelected: selectedMode == mode) {
                                    selectedMode = mode
                                    switch mode {
                                    case .podcast:
                                        Task { await player.loadPodcastHome() }
                                    case .backend(let b):
                                        player.switchHomeCatalogBackend(b)
                                    }
                                }
                            }
                        }
                        .padding(.horizontal, horizontalPad)
                        .padding(.vertical, 2)
                    }
                    .scrollClipDisabled()

                    if selectedMode == .podcast {
                        podcastDiscoverySection
                    } else {
                        musicDiscoverySection
                    }
                }
                .padding(.top, 10)
                .padding(.bottom, 130)
            }
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(.visible, for: .navigationBar)
            .toolbar {
                #if os(iOS)
                ToolbarItem(placement: .topBarLeading) {
                    Text("发现")
                        .font(.system(size: isRegularWidth ? 32 : 34, weight: .bold))
                        .foregroundStyle(.primary)
                        .fixedSize()
                }
                .sharedBackgroundVisibility(.hidden)

                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showSettingsSheet = true
                    } label: {
                        Image(systemName: "gearshape")
                            .font(.system(size: 16, weight: .medium))
                    }
                    .accessibilityLabel("设置")
                }
                #endif
            }
            .sheet(isPresented: $showSettingsSheet) {
                SettingsSheetView()
            }
            .sheet(isPresented: Binding(
                get: { addToPlaylistTracks != nil },
                set: { if !$0 { addToPlaylistTracks = nil } }
            )) {
                if let items = addToPlaylistTracks {
                    AddToPlaylistSheet(tracks: items, suggestedKind: selectedMode == .podcast ? .podcast : .music)
                }
            }
            .navigationDestinationForArtistSongs()
            .navigationDestination(for: CatalogCard.self) { card in
                CatalogCardDestinationView(card: card)
            }
            .navigationDestination(for: CatalogRouteTarget.self) { target in
                CatalogRouteDestinationView(target: target)
            }
            .refreshable {
                if selectedMode == .podcast {
                    await player.loadPodcastHome(force: true)
                } else {
                    await player.loadCatalogAndCharts(for: activeBackend)
                }
            }
            .onChange(of: player.sourcePolicy) { _, policy in
                if case .backend(let b) = selectedMode, !policy.isBackendEnabled(b) {
                    selectedMode = .backend("netease")
                    player.switchHomeCatalogBackend("netease")
                }
            }
            .onChange(of: player.catalogBackend) { _, newBackend in
                if selectedMode != .podcast {
                    selectedMode = .backend(newBackend)
                }
            }
        }
        .onChange(of: player.pendingRouteTarget, initial: true) { _, target in
            consumePendingRouteIfActive(target)
        }
        .onChange(of: isSelectedTab) { _, selected in
            if selected { consumePendingRouteIfActive(player.pendingRouteTarget) }
        }
    }

    private func consumePendingRouteIfActive(_ target: CatalogRouteTarget?) {
        guard isSelectedTab, let target, player.pendingRouteTarget == target else { return }
        player.pendingRouteTarget = nil
        navPath.append(target)
    }

    // MARK: - 音乐发现（官方排行榜 + 精选歌单 + 推荐书架）

    @ViewBuilder
    private var musicDiscoverySection: some View {
        if !displayedRecommendedPlaylists.isEmpty {
            recommendedPlaylistsSection
        }

        if !displayedCharts.isEmpty {
            officialChartsGrid
        }

        if player.isLoadingCatalog && player.homeShelves.isEmpty {
            HStack {
                Spacer()
                ProgressView("正在加载推荐内容…")
                Spacer()
            }
            .padding(.vertical, 24)
        } else if player.homeShelves.isEmpty {
            VStack(spacing: 12) {
                Text("暂未加载到推荐内容，请检查网络后重试")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                GlassCapsuleActionButton(title: "重新加载", systemImage: "arrow.clockwise") {
                    Task { await player.loadCatalogAndCharts(for: activeBackend) }
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 20)
            .padding(.horizontal, 16)
        } else {
            // 过滤掉已在上移到「精选歌单」「官方排行榜」的重复卡片架
            let filteredShelves = player.homeShelves.filter { shelf in
                if shelf.id == "bili-charts-shelf" && !displayedCharts.isEmpty { return false }
                if !displayedRecommendedPlaylists.isEmpty && (shelf.id == "ne-top-picks" || shelf.id == "ne-hot-playlists" || shelf.id.hasSuffix("-rec-playlists")) {
                    return false
                }
                return true
            }
            ForEach(filteredShelves) { shelf in
                shelfView(shelf)
            }
        }
    }

    private var officialChartsGrid: some View {
        let visibleCharts = showAllCharts ? displayedCharts : Array(displayedCharts.prefix(6))
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("官方排行榜")
                    .font(.title3.bold())
                Spacer()
                if displayedCharts.count > 6 {
                    Button {
                        withAnimation(.spring(response: 0.32, dampingFraction: 0.85)) {
                            showAllCharts.toggle()
                        }
                    } label: {
                        Text(showAllCharts ? "收起" : "全部 (\(displayedCharts.count))")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(Color.accentColor)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, horizontalPad)

            LazyVGrid(columns: chartGridColumns, spacing: isRegularWidth ? 14 : 12) {
                ForEach(Array(visibleCharts.enumerated()), id: \.element.compositeKey) { idx, chart in
                    NavigationLink(value: chart) {
                        officialChartTile(chart: chart, index: idx)
                    }
                    .buttonStyle(.plain)
                    .hoverEffect(.lift)
                }
            }
            .padding(.horizontal, horizontalPad)
        }
    }

    private func officialChartTile(chart: CatalogCard, index: Int) -> some View {
        let colors = chartGradients[index % chartGradients.count]
        return Color.clear
            .frame(height: isRegularWidth ? 124 : 108)
            .background(
                ZStack {
                    LinearGradient(
                        colors: colors,
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )

                    if !chart.artworkUrl.isEmpty {
                        ArtworkImageView(
                            urlString: chart.artworkUrl,
                            cornerRadius: 0,
                            bridgeBaseURL: player.bridgeBaseURL
                        )
                        .opacity(0.26)
                    } else {
                        Image(systemName: index % 2 == 0 ? "chart.line.uptrend.xyaxis" : "music.note.list")
                            .font(.system(size: 50, weight: .bold))
                            .foregroundStyle(.white.opacity(0.18))
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                            .padding(10)
                    }

                    LinearGradient(
                        colors: [Color.clear, Color.black.opacity(0.55)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                }
            )
            .overlay(alignment: .bottomLeading) {
                VStack(alignment: .leading, spacing: 2) {
                    if let badge = chart.badge, !badge.isEmpty {
                        Text(badge)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.82))
                    }
                    Text(chart.title)
                        .font(.headline.bold())
                        .foregroundStyle(.white)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
                .padding(12)
            }
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.12), lineWidth: 0.5)
                    .allowsHitTesting(false)
            }
    }

    private var recommendedPlaylistsSection: some View {
        let cardSide: CGFloat = isRegularWidth ? 168 : 144
        return VStack(alignment: .leading, spacing: 12) {
            Text("精选歌单")
                .font(.title3.bold())
                .padding(.horizontal, horizontalPad)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: isRegularWidth ? 18 : 14) {
                    ForEach(Array(displayedRecommendedPlaylists.prefix(16))) { card in
                        NavigationLink(value: card) {
                            VStack(alignment: .leading, spacing: 7) {
                                ArtworkImageView(
                                    urlString: card.artworkUrl,
                                    cornerRadius: 12,
                                    bridgeBaseURL: player.bridgeBaseURL
                                )
                                .frame(width: cardSide, height: cardSide)

                                Text(card.title)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Text(card.subtitle)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            .frame(width: cardSide, alignment: .leading)
                        }
                        .buttonStyle(.plain)
                        .hoverEffect(.lift)
                    }
                }
                .padding(.horizontal, horizontalPad)
            }
        }
    }

    @ViewBuilder
    private func shelfView(_ shelf: CatalogShelf) -> some View {
        let cardSide: CGFloat = isRegularWidth ? 176 : 148
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(shelf.title)
                    .font(.title3.bold())
                if let sub = shelf.subtitle, !sub.isEmpty {
                    Text(sub)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, horizontalPad)

            if let items = shelf.items, !items.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: isRegularWidth ? 18 : 14) {
                        ForEach(items) { card in
                            NavigationLink(value: card) {
                                VStack(alignment: .leading, spacing: 7) {
                                    ArtworkImageView(
                                        urlString: card.artworkUrl,
                                        cornerRadius: 12,
                                        bridgeBaseURL: player.bridgeBaseURL
                                    )
                                    .frame(width: cardSide, height: cardSide)
                                    Text(card.title)
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    Text(card.subtitle)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                .frame(width: cardSide, alignment: .leading)
                            }
                            .buttonStyle(.plain)
                            .hoverEffect(.lift)
                        }
                    }
                    .padding(.horizontal, horizontalPad)
                }
            } else if let tracks = shelf.tracks, !tracks.isEmpty {
                if isRegularWidth {
                    LazyVGrid(columns: regularTrackColumns, spacing: 8) {
                        ForEach(tracks.prefix(8).indices, id: \.self) { index in
                            discoverTrackRow(track: tracks[index], queue: tracks, index: index)
                        }
                    }
                    .padding(.horizontal, horizontalPad)
                } else {
                    VStack(spacing: 4) {
                        ForEach(tracks.prefix(6).indices, id: \.self) { index in
                            discoverTrackRow(track: tracks[index], queue: tracks, index: index)
                                .padding(.horizontal, horizontalPad)
                        }
                    }
                }
            }
        }
    }

    // MARK: - 网易云播客发现

    @ViewBuilder
    private var podcastDiscoverySection: some View {
        let cardSide: CGFloat = isRegularWidth ? 176 : 148
        if player.isLoadingPodcasts && player.podcastHomeSections.isEmpty {
            HStack {
                Spacer()
                ProgressView("正在加载播客…")
                Spacer()
            }
            .padding(.vertical, 36)
        } else if player.podcastHomeSections.isEmpty {
            VStack(spacing: 12) {
                Text("暂未加载到播客推荐，请检查网络后重试")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                GlassCapsuleActionButton(title: "重新加载", systemImage: "arrow.clockwise") {
                    Task { await player.loadPodcastHome(force: true) }
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 28)
        } else {
            ForEach(player.podcastHomeSections) { section in
                VStack(alignment: .leading, spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(section.title)
                            .font(.title3.bold())
                        if let sub = section.subtitle, !sub.isEmpty {
                            Text(sub)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.horizontal, horizontalPad)

                    if !section.shows.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            LazyHStack(spacing: isRegularWidth ? 18 : 14) {
                                ForEach(section.shows) { show in
                                    NavigationLink(value: CatalogRouteTarget.podcastShow(show)) {
                                        VStack(alignment: .leading, spacing: 7) {
                                            ArtworkImageView(
                                                urlString: show.coverUrl,
                                                cornerRadius: 12,
                                                bridgeBaseURL: player.bridgeBaseURL
                                            )
                                            .frame(width: cardSide, height: cardSide)
                                            Text(show.name)
                                                .font(.subheadline.weight(.medium))
                                                .foregroundStyle(.primary)
                                                .lineLimit(1)
                                            Text(show.hostName)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }
                                        .frame(width: cardSide, alignment: .leading)
                                    }
                                    .buttonStyle(.plain)
                                    .hoverEffect(.lift)
                                }
                            }
                            .padding(.horizontal, horizontalPad)
                        }
                    } else if !section.episodes.isEmpty {
                        VStack(spacing: 4) {
                            ForEach(Array(section.episodes.prefix(8).enumerated()), id: \.element.id) { idx, ep in
                                discoverTrackRow(track: ep, queue: section.episodes, index: idx)
                                    .padding(.horizontal, horizontalPad)
                            }
                        }
                    }
                }
            }
        }
    }

    private func modeLabel(_ mode: DiscoverMode) -> String {
        switch mode {
        case .podcast:
            return "播客"
        case .backend(let b):
            if player.sourcePolicy.enabledCatalogBackends.count == 1 {
                return "音乐"
            }
            switch b {
            case "netease": return "网易云"
            case "qq": return "QQ 音乐"
            case "kugou": return "酷狗"
            case "bilibili": return "哔哩哔哩"
            default: return b
            }
        }
    }

    private func discoverTrackRow(track: TrackItem, queue: [TrackItem], index: Int) -> some View {
        let fav = player.isTrackFavorite(track)
        return HStack(spacing: 12) {
            Button {
                player.playTrack(track, inQueue: queue, at: index, openFullPlayer: true)
            } label: {
                HStack(spacing: 12) {
                    ArtworkImageView(
                        urlString: track.artworkUrl,
                        cornerRadius: 8,
                        bridgeBaseURL: player.bridgeBaseURL
                    )
                    .frame(width: 48, height: 48)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(track.title)
                            .font(.body)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Text(track.artist)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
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
                    size: 34,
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
                    .frame(width: 30, height: 34)
                    .contentShape(Rectangle())
            }
            .tint(.secondary)
            .accessibilityLabel("更多操作")
        }
        .padding(.vertical, 4)
    }
}
