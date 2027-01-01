import SwiftUI

// MARK: - 二级页：平台我喜欢（三个平台的喜欢列表完全分开独立展示）

struct PlatformLikedHubView: View {
    @Environment(PlayerStore.self) private var player
    @Binding var showSettingsSheet: Bool

    var body: some View {
        let isRefreshing = !player.mirrorStore.loadingPlatforms.isEmpty
        let platforms = player.sourcePolicy.enabledSyncPlatforms
        List {
            Section {
                ForEach(platforms) { platform in
                    platformRow(platform)
                }
            } header: {
                Text(platforms.count > 1 ? "平台收藏" : "网易云收藏")
                    .font(.system(size: 34, weight: .bold))
                    .foregroundStyle(.primary)
                    .textCase(nil)
                    .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 10, trailing: 0))
            } footer: {
                Text("＋ 只添加到本地资料库。开启对应平台同步后，星标会同步到该平台的喜欢列表。")
            }
        }
        .listStyle(.insetGrouped)
        .contentMargins(.top, 4, for: .scrollContent)
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Task { await player.mirrorStore.refreshAllLoggedIn(force: true) }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .opacity(isRefreshing ? 0.35 : 1.0)
                }
                .disabled(isRefreshing)
                .accessibilityLabel("刷新平台收藏列表")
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

    @ViewBuilder
    private func platformRow(_ platform: SyncPlatform) -> some View {
        let loggedIn = isLoggedIn(platform)
        let snap = player.mirrorStore.snapshot(for: platform)
        let loading = player.mirrorStore.isLoading(platform)
        let err = player.mirrorStore.errorMessage(for: platform)
        let count = snap?.likedTracks.count ?? 0

        if loggedIn {
            NavigationLink(value: platform) {
                HStack(spacing: 14) {
                    Image(systemName: platform.systemIcon)
                        .font(.title2)
                        .foregroundStyle(platformAccentColor(platform))
                        .frame(width: 30)

                    VStack(alignment: .leading, spacing: 3) {
                        Text(platform.likedListTitle)
                            .font(.body.weight(.medium))
                            .foregroundStyle(.primary)
                        Text(err ?? nickname(for: platform))
                            .font(.caption)
                            .foregroundStyle(err == nil ? Color.secondary : Color.orange)
                            .lineLimit(1)
                    }

                    Spacer()

                    if loading {
                        ProgressView().controlSize(.small)
                    } else {
                        Text("\(count) 首")
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)
            }
        } else {
            Button {
                showSettingsSheet = true
            } label: {
                HStack(spacing: 14) {
                    Image(systemName: platform.systemIcon)
                        .font(.title2)
                        .foregroundStyle(platformAccentColor(platform).opacity(0.5))
                        .frame(width: 30)

                    VStack(alignment: .leading, spacing: 3) {
                        Text(platform.likedListTitle)
                            .font(.body.weight(.medium))
                            .foregroundStyle(.primary)
                        Text("未登录 · 点击前往扫码绑定")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    Text("去登录")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(Color.accentColor)
                }
                .padding(.vertical, 4)
            }
            .buttonStyle(.plain)
        }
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

// MARK: - 二级页：平台歌单（按网易云 / QQ 音乐 / 酷狗分组展示全部自建与收藏歌单）

struct PlatformPlaylistsHubView: View {
    @Environment(PlayerStore.self) private var player
    @Binding var showSettingsSheet: Bool

    private var enabledPlatforms: [SyncPlatform] {
        player.sourcePolicy.enabledSyncPlatforms
    }

    private var hasAnyLoggedIn: Bool {
        enabledPlatforms.contains { isLoggedIn($0) }
    }

    var body: some View {
        let isRefreshing = !player.mirrorStore.loadingPlatforms.isEmpty
        let platforms = enabledPlatforms
        Group {
            if !hasAnyLoggedIn {
                ContentUnavailableView {
                    Label(platforms.count > 1 ? "未登录音乐平台" : "未登录网易云音乐", systemImage: "music.note.list")
                } description: {
                    Text(platforms.count > 1
                         ? "登录后即可在此浏览并直接播放已启用平台的自建与收藏歌单。"
                         : "扫码或绑定网易云账号后，即可在此浏览并直接播放你的自建与收藏歌单。")
                } actions: {
                    GlassCapsuleActionButton(title: "前往登录", systemImage: "qrcode", tint: .accentColor, prominent: true) {
                        showSettingsSheet = true
                    }
                }
            } else {
                List {
                    Section {
                        EmptyView()
                    } header: {
                        Text(platforms.count > 1 ? "平台歌单" : "网易云歌单")
                            .font(.system(size: 34, weight: .bold))
                            .foregroundStyle(.primary)
                            .textCase(nil)
                            .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 2, trailing: 0))
                    }
                    .listSectionSpacing(8)

                    ForEach(platforms) { platform in
                        if isLoggedIn(platform) {
                            let snap = player.mirrorStore.snapshot(for: platform)
                            let playlists = (snap?.createdPlaylists ?? []) + (snap?.collectedPlaylists ?? [])
                            Section {
                                if player.mirrorStore.isLoading(platform) && playlists.isEmpty {
                                    HStack(spacing: 10) {
                                        ProgressView().controlSize(.small)
                                        Text("正在同步\(platform.displayName)歌单…")
                                            .font(.subheadline)
                                            .foregroundStyle(.secondary)
                                    }
                                } else if playlists.isEmpty {
                                    Text("暂无自建或收藏歌单")
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                } else {
                                    ForEach(playlists) { card in
                                        NavigationLink(value: card) {
                                            HStack(spacing: 12) {
                                                ArtworkImageView(
                                                    urlString: card.artworkUrl,
                                                    cornerRadius: 8,
                                                    bridgeBaseURL: player.bridgeBaseURL
                                                )
                                                .frame(width: 52, height: 52)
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
                            } header: {
                                Text("\(platform.displayName)（\(playlists.count)）")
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
                    Task { await player.mirrorStore.refreshAllLoggedIn(force: true) }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .opacity(isRefreshing ? 0.35 : 1.0)
                }
                .disabled(isRefreshing)
                .accessibilityLabel("刷新平台歌单")
            }
        }
        .refreshable {
            await player.mirrorStore.refreshAllLoggedIn(force: true)
        }
        .task {
            let missing = enabledPlatforms.filter { isLoggedIn($0) && player.mirrorStore.snapshot(for: $0) == nil }
            for p in missing {
                await player.mirrorStore.refresh(platform: p, force: false)
            }
        }
    }

    private func isLoggedIn(_ platform: SyncPlatform) -> Bool {
        switch platform {
        case .netease: return player.accounts.netease.loggedIn
        case .qq: return player.accounts.qq.loggedIn
        case .kugou: return player.accounts.kugou.loggedIn
        case .bilibili: return player.accounts.bilibili.loggedIn
        }
    }
}

// MARK: - 单平台「我喜欢」完整曲目页（独立分开展示、保留原序与重复项、支持直接播放与下拉同步）

struct PlatformLikedTracksView: View {
    let platform: SyncPlatform
    @Environment(PlayerStore.self) private var player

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
                ProgressView("正在同步\(platform.displayName)「我喜欢」…")
            } else if tracks.isEmpty {
                ContentUnavailableView {
                    Label(platform.likedListTitle, systemImage: platform.systemIcon)
                } description: {
                    Text(errorMsg ?? "该账号下暂未读取到喜欢的歌曲，可下拉刷新重试。")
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
                                .font(.system(size: 34, weight: .bold))
                                .foregroundStyle(.primary)
                            HStack {
                                let sync = player.favoriteCoordinator.isSyncEnabled(for: platform)
                                Text("\(tracks.count) 首歌曲 · \(sync ? "星标同步已开启" : "星标仅保存在本机")")
                                if snapshot?.coverage == .capped || snapshot?.coverage == .partial {
                                    Text("仅显示部分曲目").foregroundStyle(.secondary)
                                }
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
                        // 使用偏移量索引作为 ForEach ID，完整保留原平台歌单顺序与重复条目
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
                                .contextMenu {
                                    LocalLibraryAction(track: track)
                                    Button {
                                        _ = player.toggleTrackFavorite(track)
                                    } label: {
                                        Label(liked ? "取消喜欢" : "喜欢", systemImage: liked ? "star.slash" : "star.fill")
                                    }
                                    Button {
                                        player.navigateToArtist(from: track)
                                    } label: {
                                        Label("前往艺人", systemImage: "music.mic")
                                    }
                                    if !track.album.isEmpty {
                                        Button {
                                            player.navigateToAlbum(from: track)
                                        } label: {
                                            Label("前往专辑", systemImage: "square.stack")
                                        }
                                    }
                                }

                                LocalLibraryAction(track: track, compact: true)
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
                .accessibilityLabel("刷新\(platform.displayName)喜欢列表")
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
    }
}


/// iPad 侧边栏「平台歌单 -> 网易云 / QQ 音乐 / 酷狗」专属整合页：
/// 顶部展示与全站齐平的平台大标题，内置「我喜欢」直达卡片与该平台全部自建/收藏歌单宽屏宫格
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
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    if !isLoggedIn {
                        VStack(spacing: 14) {
                            Image(systemName: platform.systemIcon)
                                .font(.system(size: 44))
                                .foregroundStyle(accentColor)
                            Text("尚未登录\(platform.displayName)")
                                .font(.headline)
                            Text("扫码或绑定账号后，即可在此直接浏览并播放\(platform.displayName)的「我喜欢」与个人歌单。")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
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
                    } else {
                        // 1) 「我喜欢」入口卡片（点击进入完整曲目列表，也可直接点播）
                        HStack(spacing: 16) {
                            NavigationLink(value: platform) {
                                HStack(spacing: 16) {
                                    ZStack {
                                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                                            .fill(accentColor.gradient)
                                            .frame(width: 68, height: 68)
                                        Image(systemName: "heart.fill")
                                            .font(.title.weight(.semibold))
                                            .foregroundStyle(.white)
                                    }

                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(platform.likedListTitle)
                                            .font(.title3.bold())
                                            .foregroundStyle(.primary)
                                        Text(err ?? (nickname.isEmpty ? "\(likedTracks.count) 首歌曲" : "\(nickname) · \(likedTracks.count) 首歌曲"))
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

                        // 2) 自建歌单
                        if !created.isEmpty {
                            playlistGridSection(title: "自建歌单（\(created.count)）", cards: created)
                        }

                        // 3) 收藏歌单
                        if !collected.isEmpty {
                            playlistGridSection(title: "收藏歌单（\(collected.count)）", cards: collected)
                        }

                        if created.isEmpty && collected.isEmpty && !isLoading {
                            Text("暂无自建或收藏歌单")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 28)
                        }
                    }
                }
                .padding(.top, 10)
                .padding(.bottom, 130)
            }
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Text(platform.shortName)
                        .font(.system(size: 32, weight: .bold))
                        .foregroundStyle(.primary)
                        .fixedSize()
                }
                .sharedBackgroundVisibility(.hidden)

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

