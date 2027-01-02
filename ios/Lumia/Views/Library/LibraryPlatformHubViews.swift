import SwiftUI

// MARK: - 多平台目录页（启用多个平台时由「资料库 → 平台曲库」进入）

struct PlatformSourcesDirectoryView: View {
    @Environment(PlayerStore.self) private var player
    @Binding var showSettingsSheet: Bool

    private var platforms: [SyncPlatform] {
        player.sourcePolicy.enabledSyncPlatforms
    }

    var body: some View {
        let isRefreshing = !player.mirrorStore.loadingPlatforms.isEmpty
        List {
            Section {
                ForEach(platforms) { platform in
                    NavigationLink {
                        PlatformLibraryHubView(platform: platform, showSettingsSheet: $showSettingsSheet)
                    } label: {
                        platformDirectoryRow(platform)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("平台曲库")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Task { await player.mirrorStore.refreshAllLoggedIn(force: true) }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .opacity(isRefreshing ? 0.35 : 1.0)
                }
                .disabled(isRefreshing)
                .accessibilityLabel("刷新平台曲库")
            }
        }
        .refreshable {
            await player.mirrorStore.refreshAllLoggedIn(force: true)
        }
        .task {
            let missing = platforms.filter { isLoggedIn($0) && player.mirrorStore.snapshot(for: $0) == nil }
            for p in missing {
                await player.mirrorStore.refresh(platform: p, force: false)
            }
        }
    }

    private func platformDirectoryRow(_ platform: SyncPlatform) -> some View {
        let loggedIn = isLoggedIn(platform)
        let snap = player.mirrorStore.snapshot(for: platform)
        let loading = player.mirrorStore.isLoading(platform)
        let likedCount = snap?.likedTracks.count ?? 0
        let playlistCount = (snap?.createdPlaylists.count ?? 0) + (snap?.collectedPlaylists.count ?? 0)

        return HStack(spacing: 14) {
            Image(systemName: platform.systemIcon)
                .font(.title2)
                .foregroundStyle(platformAccentColor(platform).opacity(loggedIn ? 1.0 : 0.45))
                .frame(width: 30)

            VStack(alignment: .leading, spacing: 3) {
                Text(platform.displayName)
                    .font(.body.weight(.medium))
                    .foregroundStyle(.primary)
                if loggedIn {
                    Text("\(nickname(for: platform)) · \(likedCount) 首喜欢 · \(playlistCount) 个歌单")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                } else {
                    Text("未登录")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()

            if loading {
                ProgressView().controlSize(.small)
            }
        }
        .padding(.vertical, 4)
    }

    private func isLoggedIn(_ platform: SyncPlatform) -> Bool {
        switch platform {
        case .netease: return player.accounts.netease.loggedIn
        case .qq: return player.accounts.qq.loggedIn
        case .kugou: return player.accounts.kugou.loggedIn
        case .bilibili: return player.accounts.bilibili.loggedIn
        }
    }

    private func nickname(for platform: SyncPlatform) -> String {
        switch platform {
        case .netease: return player.accounts.netease.nickname
        case .qq: return player.accounts.qq.nickname
        case .kugou: return player.accounts.kugou.nickname
        case .bilibili: return player.accounts.bilibili.nickname
        }
    }

    private func platformAccentColor(_ platform: SyncPlatform) -> Color {
        switch platform {
        case .netease: return Color(hex: "#E60026")
        case .qq: return Color(hex: "#12B76A")
        case .kugou: return Color(hex: "#2589FF")
        case .bilibili: return Color(hex: "#FB7299")
        }
    }
}

// MARK: - 单平台统一曲库聚合页（合并「我喜欢 / 默认收藏夹」+ 自建与收藏歌单，对齐 iPad 端结构）

struct PlatformLibraryHubView: View {
    let platform: SyncPlatform
    @Environment(PlayerStore.self) private var player
    @Binding var showSettingsSheet: Bool

    private var isLoggedIn: Bool {
        switch platform {
        case .netease: return player.accounts.netease.loggedIn
        case .qq: return player.accounts.qq.loggedIn
        case .kugou: return player.accounts.kugou.loggedIn
        case .bilibili: return player.accounts.bilibili.loggedIn
        }
    }

    private var nickname: String {
        switch platform {
        case .netease: return player.accounts.netease.nickname
        case .qq: return player.accounts.qq.nickname
        case .kugou: return player.accounts.kugou.nickname
        case .bilibili: return player.accounts.bilibili.nickname
        }
    }

    private var accentColor: Color {
        switch platform {
        case .netease: return Color(hex: "#E60026")
        case .qq: return Color(hex: "#12B76A")
        case .kugou: return Color(hex: "#2589FF")
        case .bilibili: return Color(hex: "#FB7299")
        }
    }

    var body: some View {
        let snapshot = player.mirrorStore.snapshot(for: platform)
        let likedTracks = snapshot?.likedTracks ?? []
        let created = snapshot?.createdPlaylists ?? []
        let collected = snapshot?.collectedPlaylists ?? []
        let isLoading = player.mirrorStore.isLoading(platform)
        let err = player.mirrorStore.errorMessage(for: platform)

        Group {
            if !isLoggedIn {
                ContentUnavailableView {
                    Label("未登录\(platform.displayName)", systemImage: platform.systemIcon)
                } description: {
                    Text("登录账号后可同步「我喜欢」与个人歌单。")
                } actions: {
                    GlassCapsuleActionButton(
                        title: "前往登录",
                        systemImage: "qrcode",
                        tint: .accentColor,
                        prominent: true
                    ) {
                        showSettingsSheet = true
                    }
                }
            } else {
                List {
                    // 1. 「我喜欢 / 默认收藏夹」主入口
                    Section {
                        HStack(spacing: 12) {
                            NavigationLink(value: platform) {
                                HStack(spacing: 14) {
                                    ZStack {
                                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                                            .fill(accentColor.gradient)
                                            .frame(width: 54, height: 54)
                                        Image(systemName: platform == .bilibili ? "star.fill" : "heart.fill")
                                            .font(.title3.weight(.semibold))
                                            .foregroundStyle(.white)
                                    }

                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(platform.likedListTitle)
                                            .font(.body.weight(.semibold))
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                        Text(err ?? (nickname.isEmpty ? "\(likedTracks.count) 首" : "\(nickname) · \(likedTracks.count) 首"))
                                            .font(.caption)
                                            .foregroundStyle(err == nil ? Color.secondary : Color.orange)
                                            .lineLimit(1)
                                    }
                                }
                                .padding(.vertical, 2)
                            }

                            if !likedTracks.isEmpty {
                                Button {
                                    player.playTrack(likedTracks[0], inQueue: likedTracks, openFullPlayer: true)
                                } label: {
                                    Image(systemName: "play.fill")
                                        .font(.system(size: 13, weight: .bold))
                                        .foregroundStyle(.white)
                                        .frame(width: 34, height: 34)
                                        .background(Circle().fill(Color.accentColor))
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("播放全部喜欢")
                            }
                        }
                    }

                    // 2. 自建歌单 / 创建的收藏夹
                    if !created.isEmpty {
                        Section("\(platform == .bilibili ? "我的收藏夹" : "自建歌单")（\(created.count)）") {
                            ForEach(created) { card in
                                playlistRow(card)
                            }
                        }
                    }

                    // 3. 收藏歌单 / 收藏的合集
                    if !collected.isEmpty {
                        Section("\(platform == .bilibili ? "收藏合集" : "收藏歌单")（\(collected.count)）") {
                            ForEach(collected) { card in
                                playlistRow(card)
                            }
                        }
                    }

                    if isLoading && likedTracks.isEmpty && created.isEmpty && collected.isEmpty {
                        Section {
                            HStack(spacing: 10) {
                                ProgressView().controlSize(.small)
                                Text("正在同步\(platform.displayName)…")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    } else if created.isEmpty && collected.isEmpty && !isLoading {
                        Section {
                            Text("暂无自建或收藏歌单")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .listStyle(.insetGrouped)
                .safeAreaPadding(.bottom, 110)
            }
        }
        .navigationTitle(platform.displayName)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if isLoggedIn {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Task { await player.mirrorStore.refresh(platform: platform, force: true) }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .opacity(isLoading ? 0.35 : 1.0)
                    }
                    .disabled(isLoading)
                    .accessibilityLabel("刷新\(platform.displayName)")
                }
            }
        }
        .refreshable {
            if isLoggedIn {
                await player.mirrorStore.refresh(platform: platform, force: true)
            }
        }
        .task(id: platform) {
            if isLoggedIn && player.mirrorStore.snapshot(for: platform) == nil {
                await player.mirrorStore.refresh(platform: platform, force: false)
            }
        }
    }

    private func playlistRow(_ card: CatalogCard) -> some View {
        NavigationLink(value: card) {
            HStack(spacing: 12) {
                ArtworkImageView(
                    urlString: card.artworkUrl,
                    cornerRadius: 8,
                    bridgeBaseURL: player.bridgeBaseURL
                )
                .frame(width: 50, height: 50)
                VStack(alignment: .leading, spacing: 3) {
                    Text(card.title)
                        .font(.body.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(card.subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .padding(.vertical, 2)
        }
    }
}

// MARK: - 单平台「我喜欢」完整曲目页（统一精简行尾为 ☆ + … 菜单）

struct PlatformLikedTracksView: View {
    let platform: SyncPlatform
    @Environment(PlayerStore.self) private var player
    @Environment(DownloadManager.self) private var downloads

    @State private var addToPlaylistTracks: [TrackItem]? = nil

    private var snapshot: PlatformLibrarySnapshot? {
        player.mirrorStore.snapshot(for: platform)
    }

    private var tracks: [TrackItem] {
        snapshot?.likedTracks ?? []
    }

    private var isLoading: Bool {
        player.mirrorStore.isLoading(platform)
    }

    private var errorMsg: String? {
        player.mirrorStore.errorMessage(for: platform)
    }

    var body: some View {
        let tracks = self.tracks
        Group {
            if isLoading && tracks.isEmpty {
                ProgressView("正在同步\(platform.displayName)…")
            } else if tracks.isEmpty {
                ContentUnavailableView {
                    Label(platform.likedListTitle, systemImage: platform.systemIcon)
                } description: {
                    Text(errorMsg ?? "暂未读取到曲目，可下拉刷新重试。")
                } actions: {
                    GlassCapsuleActionButton(title: "重新同步", systemImage: "arrow.clockwise") {
                        Task { await player.mirrorStore.refresh(platform: platform, force: true) }
                    }
                }
            } else {
                List {
                    Section {
                        GlassEffectContainer(spacing: 12) {
                            HStack(spacing: 12) {
                                GlassCapsuleActionButton(
                                    title: "播放全部",
                                    systemImage: "play.fill",
                                    tint: .accentColor,
                                    prominent: true,
                                    fullWidth: true
                                ) {
                                    player.playTrack(tracks[0], inQueue: tracks, openFullPlayer: true)
                                }

                                GlassCapsuleActionButton(
                                    title: "随机播放",
                                    systemImage: "shuffle",
                                    foreground: .accentColor,
                                    fullWidth: true
                                ) {
                                    let shuffled = tracks.shuffled()
                                    player.isShuffled = true
                                    player.playTrack(shuffled[0], inQueue: shuffled, openFullPlayer: true)
                                }
                            }
                        }
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))
                    } header: {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(platform.likedListTitle)
                                .font(.system(size: 32, weight: .bold))
                                .foregroundStyle(.primary)
                            HStack {
                                Text("\(tracks.count) 首")
                                if let err = errorMsg {
                                    Spacer()
                                    Text(err)
                                        .foregroundStyle(.orange)
                                }
                            }
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                        .textCase(nil)
                        .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 10, trailing: 0))
                    }

                    Section {
                        ForEach(tracks.indices, id: \.self) { index in
                            let track = tracks[index]
                            let isCurrent = player.currentTrack?.canonicalKey == track.canonicalKey
                            let liked = player.isTrackFavorite(track)

                            HStack(spacing: 12) {
                                Button {
                                    player.playTrack(track, inQueue: tracks, at: index, openFullPlayer: true)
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
                                                .font(.body.weight(isCurrent ? .semibold : .regular))
                                                .foregroundStyle(isCurrent ? Color.accentColor : .primary)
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

                                ListRowCircleIconButton(
                                    systemImage: liked ? "star.fill" : "star",
                                    size: 34,
                                    iconFont: .system(size: 13, weight: .semibold),
                                    foreground: liked ? Color.accentColor : .secondary,
                                    isActive: liked,
                                    activeTint: Color.accentColor.opacity(0.16)
                                ) {
                                    _ = player.toggleTrackFavorite(track)
                                }
                                .accessibilityLabel(liked ? "取消喜欢" : "喜欢")

                                Menu {
                                    Button("添加到播放列表", systemImage: "text.badge.plus") {
                                        addToPlaylistTracks = [track]
                                    }
                                    Button(downloads.isDownloaded(track) ? "已离线下载" : "下载到本地", systemImage: "arrow.down.circle") {
                                        player.enqueueBatchDownload([track], sourceGroupTitle: platform.likedListTitle)
                                    }
                                    LocalLibraryAction(track: track)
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
                        }
                    }
                }
                .listStyle(.insetGrouped)
                .contentMargins(.top, 0, for: .scrollContent)
                .safeAreaPadding(.bottom, 110)
            }
        }
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Task { await player.mirrorStore.refresh(platform: platform, force: true) }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .opacity(isLoading ? 0.35 : 1.0)
                }
                .disabled(isLoading)
                .accessibilityLabel("刷新")
            }
        }
        .refreshable {
            await player.mirrorStore.refresh(platform: platform, force: true)
        }
        .task {
            if snapshot == nil {
                await player.mirrorStore.refresh(platform: platform, force: false)
            }
        }
        .sheet(isPresented: Binding(
            get: { addToPlaylistTracks != nil },
            set: { if !$0 { addToPlaylistTracks = nil } }
        )) {
            if let items = addToPlaylistTracks {
                AddToPlaylistSheet(tracks: items)
            }
        }
    }
}

/// iPad 侧边栏「平台曲库」专属整合页
struct IPadPlatformPlaylistHubView: View {
    let platform: SyncPlatform
    var isSelectedTab: Bool

    @Environment(PlayerStore.self) private var player
    @State private var navPath = NavigationPath()
    @State private var showSettingsSheet = false

    private let gridColumns = [GridItem(.adaptive(minimum: 168, maximum: 224), spacing: 20)]

    private var isLoggedIn: Bool {
        switch platform {
        case .netease: return player.accounts.netease.loggedIn
        case .qq: return player.accounts.qq.loggedIn
        case .kugou: return player.accounts.kugou.loggedIn
        case .bilibili: return player.accounts.bilibili.loggedIn
        }
    }

    private var nickname: String {
        switch platform {
        case .netease: return player.accounts.netease.nickname
        case .qq: return player.accounts.qq.nickname
        case .kugou: return player.accounts.kugou.nickname
        case .bilibili: return player.accounts.bilibili.nickname
        }
    }

    private var accentColor: Color {
        switch platform {
        case .netease: return Color(hex: "#E60026")
        case .qq: return Color(hex: "#12B76A")
        case .kugou: return Color(hex: "#2589FF")
        case .bilibili: return Color(hex: "#FB7299")
        }
    }

    var body: some View {
        let snapshot = player.mirrorStore.snapshot(for: platform)
        let likedTracks = snapshot?.likedTracks ?? []
        let created = snapshot?.createdPlaylists ?? []
        let collected = snapshot?.collectedPlaylists ?? []
        let isLoading = player.mirrorStore.isLoading(platform)
        let err = player.mirrorStore.errorMessage(for: platform)

        NavigationStack(path: $navPath) {
            Group {
                if !isLoggedIn {
                    #if os(macOS)
                    VStack(spacing: 14) {
                        Image(systemName: platform.systemIcon)
                            .font(.system(size: 44))
                            .foregroundStyle(accentColor)
                        Text("尚未登录\(platform.displayName)")
                            .font(.headline)
                        GlassCapsuleActionButton(
                            title: "前往登录",
                            systemImage: "qrcode",
                            tint: .accentColor,
                            prominent: true
                        ) {
                            showSettingsSheet = true
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                    #else
                    ScrollView {
                        VStack(spacing: 14) {
                            Image(systemName: platform.systemIcon)
                                .font(.system(size: 44))
                                .foregroundStyle(accentColor)
                            Text("尚未登录\(platform.displayName)")
                                .font(.headline)
                            GlassCapsuleActionButton(
                                title: "前往登录",
                                systemImage: "qrcode",
                                tint: .accentColor,
                                prominent: true
                            ) {
                                showSettingsSheet = true
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 56)
                        .padding(.horizontal, 28)
                    }
                    #endif
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 24) {
                            HStack(spacing: 16) {
                                NavigationLink(value: platform) {
                                    HStack(spacing: 16) {
                                        ZStack {
                                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                                .fill(accentColor.gradient)
                                                .frame(width: 68, height: 68)
                                            Image(systemName: platform == .bilibili ? "star.fill" : "heart.fill")
                                                .font(.title.weight(.semibold))
                                                .foregroundStyle(.white)
                                        }

                                        VStack(alignment: .leading, spacing: 4) {
                                            Text(platform.likedListTitle)
                                                .font(.title3.bold())
                                                .foregroundStyle(.primary)
                                            Text(err ?? (nickname.isEmpty ? "\(likedTracks.count) 首" : "\(nickname) · \(likedTracks.count) 首"))
                                                .font(.subheadline)
                                                .foregroundStyle(err == nil ? Color.secondary : Color.orange)
                                                .lineLimit(1)
                                        }

                                        Spacer()

                                        Image(systemName: "chevron.right")
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(.tertiary)
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)

                                if !likedTracks.isEmpty {
                                    GlassCapsuleActionButton(
                                        title: "播放",
                                        systemImage: "play.fill",
                                        tint: .accentColor,
                                        prominent: true
                                    ) {
                                        player.playTrack(likedTracks[0], inQueue: likedTracks, openFullPlayer: true)
                                    }
                                }
                            }
                            .padding(16)
                            .background(
                                RoundedRectangle(cornerRadius: 18, style: .continuous)
                                    .fill(Color(.secondarySystemGroupedBackground))
                            )
                            .padding(.horizontal, 28)

                            if !created.isEmpty {
                                playlistGridSection(title: "\(platform == .bilibili ? "我的收藏夹" : "自建歌单")（\(created.count)）", cards: created)
                            }

                            if !collected.isEmpty {
                                playlistGridSection(title: "\(platform == .bilibili ? "收藏合集" : "收藏歌单")（\(collected.count)）", cards: collected)
                            }

                            if created.isEmpty && collected.isEmpty && !isLoading {
                                Text("暂无自建或收藏歌单")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 28)
                            }
                        }
                        .padding(.top, 10)
                        .padding(.bottom, 130)
                    }
                }
            }
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                #if os(iOS)
                ToolbarItem(placement: .topBarLeading) {
                    Text(platform.shortName)
                        .font(.system(size: 32, weight: .bold))
                        .foregroundStyle(.primary)
                        .fixedSize()
                }
                .sharedBackgroundVisibility(.hidden)
                #endif

                if isLoggedIn {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            Task { await player.mirrorStore.refresh(platform: platform, force: true) }
                        } label: {
                            Image(systemName: "arrow.clockwise")
                                .opacity(isLoading ? 0.35 : 1.0)
                        }
                        .disabled(isLoading)
                        .accessibilityLabel("刷新\(platform.displayName)")
                    }
                }
            }
            .navigationDestinationForArtistSongs()
            .navigationDestination(for: SyncPlatform.self) { targetPlatform in
                PlatformLikedTracksView(platform: targetPlatform)
            }
            .navigationDestination(for: CatalogCard.self) { card in
                CatalogCardDestinationView(card: card)
            }
            .navigationDestination(for: CatalogRouteTarget.self) { target in
                CatalogRouteDestinationView(target: target)
            }
            .refreshable {
                if isLoggedIn {
                    await player.mirrorStore.refresh(platform: platform, force: true)
                }
            }
            .task(id: platform) {
                if isLoggedIn && player.mirrorStore.snapshot(for: platform) == nil {
                    await player.mirrorStore.refresh(platform: platform, force: false)
                }
            }
            .sheet(isPresented: $showSettingsSheet) {
                SettingsSheetView()
            }
        }
        .onChange(of: player.pendingRouteTarget, initial: true) { _, target in
            consumePendingRouteIfActive(target)
        }
        .onChange(of: isSelectedTab) { _, selected in
            if selected { consumePendingRouteIfActive(player.pendingRouteTarget) }
        }
    }

    private func playlistGridSection(title: String, cards: [CatalogCard]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title)
                .font(.title3.bold())
                .padding(.horizontal, 28)

            LazyVGrid(columns: gridColumns, spacing: 20) {
                ForEach(cards) { card in
                    NavigationLink(value: card) {
                        VStack(alignment: .leading, spacing: 7) {
                            ArtworkImageView(
                                urlString: card.artworkUrl,
                                cornerRadius: 12,
                                bridgeBaseURL: player.bridgeBaseURL
                            )
                            .aspectRatio(1, contentMode: .fit)
                            Text(card.title)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Text(card.subtitle)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .buttonStyle(.plain)
                    .hoverEffect(.lift)
                }
            }
            .padding(.horizontal, 28)
        }
    }

    private func consumePendingRouteIfActive(_ target: CatalogRouteTarget?) {
        guard isSelectedTab, let target, player.pendingRouteTarget == target else { return }
        player.pendingRouteTarget = nil
        navPath.append(target)
    }
}
