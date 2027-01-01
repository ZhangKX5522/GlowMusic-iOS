import SwiftUI
import UniformTypeIdentifiers

/// 资料库内部二级页面路由
private enum LibraryHubRoute: Hashable {
    case localMusic
    case downloads
    case recent
    case platformDirectory
    case platformSingle(SyncPlatform)
}

/// 资料库 Tab（应用首屏）：
/// - 顶部 4 行精简核心入口：本地音乐 / 下载管理 / 最近播放 / 平台曲库（单源直达，多源进聚合目录）
/// - 下方直接展示「我的收藏」封面网格（消除原「本地收藏」与「最近添加」重复）
/// - 右上角仅保留符合 Apple HIG 的单一设置入口
struct LibraryView: View {
    @Environment(PlayerStore.self) private var player
    @Environment(LibraryStore.self) private var library
    @Environment(DownloadManager.self) private var downloads
    @Environment(LocalAudioStore.self) private var localAudio
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    @Binding var selectedTab: AppTab
    var isSelectedTab: Bool = false

    @State private var navPath = NavigationPath()
    @State private var showSettingsSheet = false
    @State private var addToPlaylistTracks: [TrackItem]? = nil

    private var isRegularWidth: Bool {
        horizontalSizeClass == .regular
    }

    private var horizontalPad: CGFloat {
        isRegularWidth ? 28 : 16
    }

    private var columns: [GridItem] {
        if isRegularWidth {
            return [GridItem(.adaptive(minimum: 168, maximum: 220), spacing: 20)]
        }
        return [
            GridItem(.flexible(), spacing: 16),
            GridItem(.flexible(), spacing: 16),
        ]
    }

    private var enabledPlatforms: [SyncPlatform] {
        player.sourcePolicy.enabledSyncPlatforms
    }

    private var loggedInPlatformCount: Int {
        enabledPlatforms.filter { isLoggedIn($0) }.count
    }

    private var platformHubTitle: String {
        if enabledPlatforms.count == 1, let only = enabledPlatforms.first {
            return only.displayName
        }
        return "平台曲库"
    }

    private var platformHubSubtitle: String? {
        if enabledPlatforms.count == 1, let only = enabledPlatforms.first {
            if isLoggedIn(only) {
                let snap = player.mirrorStore.snapshot(for: only)
                let likedCount = snap?.likedTracks.count ?? 0
                let plCount = (snap?.createdPlaylists.count ?? 0) + (snap?.collectedPlaylists.count ?? 0)
                if likedCount > 0 || plCount > 0 {
                    return "\(likedCount) 首喜欢 · \(plCount) 个歌单"
                }
                return nickname(for: only)
            }
            return "未登录"
        }
        return enabledPlatforms.map(\.shortName).joined(separator: " · ")
    }

    private var platformHubTrailing: String? {
        if enabledPlatforms.count == 1, let only = enabledPlatforms.first {
            guard isLoggedIn(only), let snap = player.mirrorStore.snapshot(for: only) else { return nil }
            let plCount = snap.createdPlaylists.count + snap.collectedPlaylists.count
            return plCount > 0 ? "\(plCount)" : nil
        }
        return loggedInPlatformCount > 0 ? "\(loggedInPlatformCount)/\(enabledPlatforms.count)" : nil
    }

    var body: some View {
        NavigationStack(path: $navPath) {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    // 顶部 4 行极简入口：本地音乐 / 下载管理 / 最近播放 / 平台曲库
                    VStack(spacing: 0) {
                        NavigationLink(value: LibraryHubRoute.localMusic) {
                            let localCount = localAudio.tracks.count
                            let sub = localCount > 0
                                ? DownloadsManagerView.formatBytes(localAudio.totalBytes)
                                : "文件导入与 Wi-Fi 传歌"
                            libraryQuickRow(
                                icon: "internaldrive.fill",
                                title: "本地音乐",
                                subtitle: sub,
                                trailingText: localCount > 0 ? "\(localCount)" : nil,
                                isLoading: localAudio.isImporting
                            )
                        }
                        .buttonStyle(.plain)

                        Divider().padding(.leading, horizontalPad + 42)

                        NavigationLink(value: LibraryHubRoute.downloads) {
                            let completedCount = downloads.completedRecords.count
                            let activeCount = downloads.activeTransferCount
                            let sub = activeCount > 0
                                ? "正在下载 \(activeCount) 项 · \(DownloadsManagerView.formatBytes(downloads.totalDownloadedBytes))"
                                : (completedCount > 0 ? DownloadsManagerView.formatBytes(downloads.totalDownloadedBytes) : "离线歌曲与播客")
                            libraryQuickRow(
                                icon: "arrow.down.circle.fill",
                                title: "下载管理",
                                subtitle: sub,
                                trailingText: completedCount > 0 ? "\(completedCount)" : nil,
                                isLoading: activeCount > 0
                            )
                        }
                        .buttonStyle(.plain)

                        Divider().padding(.leading, horizontalPad + 42)

                        NavigationLink(value: LibraryHubRoute.recent) {
                            libraryQuickRow(
                                icon: "clock.arrow.circlepath",
                                title: "最近播放",
                                subtitle: nil,
                                trailingText: library.recent.count > 0 ? "\(library.recent.count)" : nil,
                                isLoading: false
                            )
                        }
                        .buttonStyle(.plain)

                        Divider().padding(.leading, horizontalPad + 42)

                        NavigationLink(value: enabledPlatforms.count == 1 ? LibraryHubRoute.platformSingle(enabledPlatforms[0]) : LibraryHubRoute.platformDirectory) {
                            libraryQuickRow(
                                icon: "rectangle.stack.person.crop.fill",
                                title: platformHubTitle,
                                subtitle: platformHubSubtitle,
                                trailingText: platformHubTrailing,
                                isLoading: !player.mirrorStore.loadingPlatforms.isEmpty
                            )
                        }
                        .buttonStyle(.plain)

                        Divider().padding(.leading, horizontalPad + 42)
                    }

                    // 下方直接展示「我的收藏」封面网格
                    VStack(alignment: .leading, spacing: 14) {
                        HStack {
                            Text("我的收藏")
                                .font(.title3.bold())
                            Spacer()
                            if !library.favorites.isEmpty {
                                Text("\(library.favorites.count) 首")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.horizontal, horizontalPad)

                        if library.favorites.isEmpty {
                            emptyLibraryCard
                        } else {
                            LazyVGrid(columns: columns, spacing: 20) {
                                ForEach(library.favorites) { track in
                                    Button {
                                        player.playTrack(track, inQueue: library.favorites, openFullPlayer: true)
                                    } label: {
                                        VStack(alignment: .leading, spacing: 6) {
                                            ArtworkImageView(
                                                urlString: track.artworkUrl,
                                                cornerRadius: 12,
                                                bridgeBaseURL: player.bridgeBaseURL
                                            )
                                            .aspectRatio(1, contentMode: .fit)
                                            Text(track.title)
                                                .font(.subheadline.weight(.medium))
                                                .foregroundStyle(.primary)
                                                .lineLimit(1)
                                            Text(track.artist)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }
                                    }
                                    .buttonStyle(.plain)
                                    .hoverEffect(.lift)
                                    .contextMenu {
                                        Button("立即播放", systemImage: "play.fill") {
                                            player.playTrack(track, inQueue: library.favorites, openFullPlayer: true)
                                        }
                                        Button("添加到播放列表", systemImage: "text.badge.plus") {
                                            addToPlaylistTracks = [track]
                                        }
                                        Button(downloads.isDownloaded(track) ? "已离线下载" : "下载到本地", systemImage: "arrow.down.circle") {
                                            player.enqueueBatchDownload([track], sourceGroupTitle: track.album)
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
                                        LocalLibraryAction(track: track)
                                        Button(player.isTrackFavorite(track) ? "取消喜欢" : "喜欢", systemImage: "star") {
                                            _ = player.toggleTrackFavorite(track)
                                        }
                                    }
                                }
                            }
                            .padding(.horizontal, horizontalPad)
                        }
                    }
                }
                .padding(.top, 8)
                .padding(.bottom, 130)
            }
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Text("资料库")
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
            }
            .navigationDestination(for: LibraryHubRoute.self) { route in
                switch route {
                case .localMusic:
                    LocalLibraryView()
                case .downloads:
                    DownloadsManagerView()
                case .recent:
                    LibraryTrackListView(title: "最近播放", showsRecent: true, emptyText: "播放过的歌曲会记录在这里。")
                case .platformDirectory:
                    PlatformSourcesDirectoryView(showSettingsSheet: $showSettingsSheet)
                case .platformSingle(let platform):
                    PlatformLibraryHubView(platform: platform, showSettingsSheet: $showSettingsSheet)
                }
            }
            .navigationDestinationForArtistSongs()
            .navigationDestination(for: CatalogCard.self) { card in
                CatalogCardDestinationView(card: card)
            }
            .navigationDestination(for: CatalogRouteTarget.self) { target in
                CatalogRouteDestinationView(target: target)
            }
            .navigationDestination(for: SyncPlatform.self) { platform in
                PlatformLikedTracksView(platform: platform)
            }
            .onAppear {
                let missing = enabledPlatforms.filter { isLoggedIn($0) && player.mirrorStore.snapshot(for: $0) == nil }
                if !missing.isEmpty {
                    Task {
                        for p in missing {
                            await player.mirrorStore.refresh(platform: p, force: false)
                        }
                    }
                }
            }
            .refreshable {
                await player.mirrorStore.refreshAllLoggedIn(force: true)
            }
            .sheet(isPresented: $showSettingsSheet) {
                SettingsSheetView()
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

    private func libraryQuickRow(
        icon: String,
        title: String,
        subtitle: String?,
        trailingText: String?,
        isLoading: Bool
    ) -> some View {
        HStack(spacing: 14) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(Color.accentColor)
                .frame(width: 28)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.body)
                    .foregroundStyle(.primary)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer()

            if isLoading {
                ProgressView()
                    .controlSize(.small)
            } else if let trailingText, !trailingText.isEmpty {
                Text(trailingText)
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, horizontalPad)
        .padding(.vertical, 10)
        .contentShape(Rectangle())
    }

    private var emptyLibraryCard: some View {
        VStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Color(.secondarySystemGroupedBackground))
                    .frame(width: 60, height: 60)
                Image(systemName: "star.fill")
                    .font(.system(size: 26))
                    .foregroundStyle(Color.accentColor.opacity(0.85))
            }

            Text("暂无收藏歌曲")
                .font(.headline)

            GlassCapsuleActionButton(
                title: "去搜索音乐",
                systemImage: "magnifyingglass",
                tint: .accentColor,
                prominent: true
            ) {
                selectedTab = .search
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 22)
        .padding(.horizontal, 16)
    }
}

struct LibraryJSONDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    var data: Data

    init(data: Data) {
        self.data = data
    }

    init(configuration: ReadConfiguration) throws {
        self.data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}
