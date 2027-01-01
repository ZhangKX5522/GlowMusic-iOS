import SwiftUI

/// 主页：大标题 + 最近播放 + 多平台精选推荐（网易云 / QQ 音乐 / 酷狗）
struct HomeView: View {
    var isSelectedTab: Bool = true
    @Environment(PlayerStore.self) private var player
    @Environment(LibraryStore.self) private var library
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    @State private var navPath = NavigationPath()
    @State private var showSettingsSheet = false
    @State private var contentMode: HomeContentMode = .music
    @State private var addToPlaylistTracks: [TrackItem]? = nil

    private enum HomeContentMode: String, CaseIterable, Identifiable {
        case music, podcast
        var id: String { rawValue }
        var label: String {
            switch self {
            case .music: return "音乐"
            case .podcast: return "播客"
            }
        }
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

    var body: some View {
        NavigationStack(path: $navPath) {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    // 音乐 / 播客轻量化顶部切换
                    HStack(spacing: 10) {
                        ForEach(HomeContentMode.allCases) { mode in
                            GlassFilterChip(title: mode.label, isSelected: contentMode == mode) {
                                contentMode = mode
                                if mode == .podcast {
                                    Task { await player.loadPodcastHome() }
                                }
                            }
                        }
                        Spacer()
                    }
                    .padding(.horizontal, horizontalPad)

                    if contentMode == .music {
                        if !library.recent.isEmpty {
                            recentPlaysSection
                        }

                        curatedCatalogSection
                    } else {
                        podcastDiscoverySection
                    }
                }
                .padding(.top, 10)
                .padding(.bottom, 130)
            }
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Text("主页")
                        .font(.system(size: isRegularWidth ? 32 : 34, weight: .bold))
                        .foregroundStyle(.primary)
                        .fixedSize()
                }
                .sharedBackgroundVisibility(.hidden)

                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showSettingsSheet = true
                    } label: {
                        Image(systemName: "gearshape.fill")
                            .font(.system(size: 16, weight: .semibold))
                    }
                    .accessibilityLabel("播放器设置")
                }
            }
            .sheet(isPresented: $showSettingsSheet) {
                SettingsSheetView()
            }
            .sheet(isPresented: Binding(
                get: { addToPlaylistTracks != nil },
                set: { if !$0 { addToPlaylistTracks = nil } }
            )) {
                if let items = addToPlaylistTracks {
                    AddToPlaylistSheet(tracks: items, suggestedKind: contentMode == .podcast ? .podcast : .music)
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
                if contentMode == .podcast {
                    await player.loadPodcastHome(force: true)
                } else {
                    await player.bootstrap()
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

    // MARK: - 最近播放

    private var recentPlaysSection: some View {
        let cardSide: CGFloat = isRegularWidth ? 164 : 136
        return VStack(alignment: .leading, spacing: 12) {
            Text("最近播放")
                .font(.title3.bold())
                .padding(.horizontal, horizontalPad)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: isRegularWidth ? 18 : 14) {
                    ForEach(Array(library.recent.prefix(12))) { track in
                        Button {
                            player.playTrack(track, inQueue: library.recent, openFullPlayer: true)
                        } label: {
                            VStack(alignment: .leading, spacing: 7) {
                                ArtworkImageView(
                                    urlString: track.artworkUrl,
                                    cornerRadius: 12,
                                    bridgeBaseURL: player.bridgeBaseURL
                                )
                                .frame(width: cardSide, height: cardSide)
                                Text(track.title)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Text(track.artist)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            .frame(width: cardSide, alignment: .leading)
                        }
                        .buttonStyle(.plain)
                        .hoverEffect(.lift)
                        .contextMenu {
                            Button("立即播放", systemImage: "play.fill") {
                                player.playTrack(track, inQueue: library.recent, openFullPlayer: true)
                            }
                            Button("添加到播放列表", systemImage: "text.badge.plus") {
                                addToPlaylistTracks = [track]
                            }
                            Button("从最近播放移除", systemImage: "trash", role: .destructive) {
                                library.removeRecent(track)
                            }
                        }
                    }
                }
                .padding(.horizontal, horizontalPad)
            }
        }
    }

    // MARK: - 精选推荐（网易云 / QQ 音乐 / 酷狗）

    private var curatedCatalogSection: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 10) {
                Text("为你推荐")
                    .font(.title3.bold())
                    .padding(.horizontal, horizontalPad)

                let enabledBackends = player.sourcePolicy.enabledCatalogBackends
                if enabledBackends.count > 1 {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 10) {
                            ForEach(enabledBackends, id: \.self) { backend in
                                GlassFilterChip(
                                    title: homeBackendLabel(backend),
                                    isSelected: player.catalogBackend == backend
                                ) {
                                    player.switchHomeCatalogBackend(backend)
                                }
                            }
                        }
                        .padding(.horizontal, horizontalPad)
                        .padding(.vertical, 2)
                    }
                    .scrollClipDisabled()
                }
            }

            if player.isLoadingCatalog && player.homeShelves.isEmpty {
                HStack {
                    Spacer()
                    ProgressView("正在同步精选曲库...")
                    Spacer()
                }
                .padding(.vertical, 24)
            } else if player.homeShelves.isEmpty {
                VStack(spacing: 12) {
                    Text("暂未加载到精选推荐，请检查手机网络后重试")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    GlassCapsuleActionButton(title: "重新加载", systemImage: "arrow.clockwise") {
                        Task { await player.loadCatalogAndCharts() }
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 20)
                .padding(.horizontal, 16)
            } else {
                ForEach(player.homeShelves) { shelf in
                    shelfView(shelf)
                }
            }
        }
    }

    @ViewBuilder
    private func shelfView(_ shelf: CatalogShelf) -> some View {
        let cardSide: CGFloat = isRegularWidth ? 176 : 148
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(shelf.title)
                    .font(.headline)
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
                            homeTrackRow(track: tracks[index], queue: tracks, index: index)
                        }
                    }
                    .padding(.horizontal, horizontalPad)
                } else {
                    VStack(spacing: 4) {
                        ForEach(tracks.prefix(6).indices, id: \.self) { index in
                            homeTrackRow(track: tracks[index], queue: tracks, index: index)
                                .padding(.horizontal, horizontalPad)
                        }
                    }
                }
            }
        }
    }

    // MARK: - 网易云播客发现（精选推荐 / 热门榜 / 我的订阅）

    @ViewBuilder
    private var podcastDiscoverySection: some View {
        let cardSide: CGFloat = isRegularWidth ? 176 : 148
        if player.isLoadingPodcasts && player.podcastHomeSections.isEmpty {
            HStack {
                Spacer()
                ProgressView("正在加载网易云播客...")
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
                            .font(.headline)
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
                                homeTrackRow(track: ep, queue: section.episodes, index: idx)
                                    .padding(.horizontal, horizontalPad)
                            }
                        }
                    }
                }
            }
        }
    }

    private func homeBackendLabel(_ backend: String) -> String {
        switch backend {
        case "netease": return "网易云"
        case "qq": return "QQ 音乐"
        case "kugou": return "酷狗"
        case "bilibili": return "哔哩哔哩"
        default: return backend
        }
    }

    private func homeTrackRow(track: TrackItem, queue: [TrackItem], index: Int) -> some View {
        HStack(spacing: 12) {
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
            .contextMenu {
                Button("添加到播放列表", systemImage: "text.badge.plus") {
                    addToPlaylistTracks = [track]
                }
                Button(player.downloads.isDownloaded(track) ? "已离线下载" : "下载到本地", systemImage: "arrow.down.circle") {
                    player.enqueueBatchDownload([track], sourceGroupTitle: track.podcastShowName ?? track.album)
                }
                if track.backend == "bilibili" {
                    Button("查看分集 / 合集", systemImage: "list.bullet.rectangle") {
                        player.navigateToAlbum(from: track)
                    }
                    Button("查看 UP 主", systemImage: "person.crop.circle") {
                        player.navigateToArtist(from: track)
                    }
                }
                LocalLibraryAction(track: track)
                Button(player.isTrackFavorite(track) ? "取消喜欢" : "喜欢", systemImage: "star") {
                    _ = player.toggleTrackFavorite(track)
                }
            }

            if track.isPodcastEpisode {
                TrackDownloadStatusButton(track: track, sourceGroupTitle: track.podcastShowName)
            } else {
                LocalLibraryAction(track: track, compact: true)
            }
            let fav = player.isTrackFavorite(track)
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
        }
        .padding(.vertical, 4)
    }
}
