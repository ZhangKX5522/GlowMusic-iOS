import SwiftUI
import UniformTypeIdentifiers

/// 资料库内部二级页面路由
private enum LibraryHubRoute: Hashable {
    case localMusic
    case downloads
    case local, recent
    case platformLikedHub
    case platformPlaylistsHub
}

/// 资料库 Tab：
/// - 顶部保持原版极简列表：本地收藏 / 最近播放 / 平台我喜欢 / 平台歌单（不再在首页冗长展开）
/// - 点进「平台我喜欢」分开展示 网易云 / QQ 音乐 / 酷狗 三个独立喜欢列表
/// - 点进「平台歌单」按三平台分组展示各自的自建与收藏歌单
/// - 下方直接展示清爽的「最近添加」封面网格
struct LibraryView: View {
    @Environment(PlayerStore.self) private var player
    @Environment(LibraryStore.self) private var library
    @Environment(DownloadManager.self) private var downloads
    @Environment(LocalAudioStore.self) private var localAudio
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    @Binding var selectedTab: AppTab
    var isSelectedTab: Bool = false

    @State private var navPath = NavigationPath()
    @State private var showImportPicker = false
    @State private var showExportSheet = false
    @State private var showSettingsSheet = false
    @State private var exportDocument: LibraryJSONDocument?
    @State private var toastMessage: String?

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

    private var totalPlatformPlaylistsCount: Int {
        enabledPlatforms.reduce(0) { acc, p in
            guard isLoggedIn(p), let snap = player.mirrorStore.snapshot(for: p) else { return acc }
            return acc + snap.createdPlaylists.count + snap.collectedPlaylists.count
        }
    }

    private var loggedInPlatformCount: Int {
        enabledPlatforms.filter { isLoggedIn($0) }.count
    }

    var body: some View {
        NavigationStack(path: $navPath) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if let toastMessage {
                        HStack(spacing: 8) {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                            Text(toastMessage)
                                .font(.caption.weight(.medium))
                            Spacer()
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .glassEffect(.regular, in: .capsule)
                        .padding(.horizontal, horizontalPad)
                    }

                    // 顶部极简入口（本地音乐 / 下载管理 / 本地收藏 / 最近播放 / 网易云收藏 / 网易云歌单）
                    VStack(spacing: 0) {
                        NavigationLink(value: LibraryHubRoute.localMusic) {
                            let localCount = localAudio.tracks.count
                            let sub = localCount > 0
                                ? "已导入本地音频 · \(DownloadsManagerView.formatBytes(localAudio.totalBytes))"
                                : "文件导入与局域网 Wi-Fi 传歌"
                            libraryQuickRow(
                                icon: "internaldrive.fill",
                                iconColor: .accentColor,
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
                                ? "正在下载 \(activeCount) 项 · 共占用 \(DownloadsManagerView.formatBytes(downloads.totalDownloadedBytes))"
                                : (completedCount > 0 ? "歌曲与播客离线内容 · \(DownloadsManagerView.formatBytes(downloads.totalDownloadedBytes))" : "支持歌曲与播客批量下载及离线播放")
                            libraryQuickRow(
                                icon: "arrow.down.circle.fill",
                                iconColor: .accentColor,
                                title: "下载管理",
                                subtitle: sub,
                                trailingText: completedCount > 0 ? "\(completedCount)" : nil,
                                isLoading: activeCount > 0
                            )
                        }
                        .buttonStyle(.plain)

                        Divider().padding(.leading, horizontalPad + 42)

                        NavigationLink(value: LibraryHubRoute.local) {
                            libraryQuickRow(
                                icon: "rectangle.stack.fill",
                                iconColor: .accentColor,
                                title: "本地收藏",
                                subtitle: nil,
                                trailingText: library.favorites.count > 0 ? "\(library.favorites.count)" : nil,
                                isLoading: false
                            )
                        }
                        .buttonStyle(.plain)

                        Divider().padding(.leading, horizontalPad + 42)

                        NavigationLink(value: LibraryHubRoute.recent) {
                            libraryQuickRow(
                                icon: "clock.arrow.circlepath",
                                iconColor: .accentColor,
                                title: "最近播放",
                                subtitle: nil,
                                trailingText: library.recent.count > 0 ? "\(library.recent.count)" : nil,
                                isLoading: false
                            )
                        }
                        .buttonStyle(.plain)

                        Divider().padding(.leading, horizontalPad + 42)

                        NavigationLink(value: LibraryHubRoute.platformLikedHub) {
                            let multi = enabledPlatforms.count > 1
                            libraryQuickRow(
                                icon: "heart.text.square.fill",
                                iconColor: .accentColor,
                                title: multi ? "平台收藏" : "网易云收藏",
                                subtitle: loggedInPlatformCount > 0
                                    ? enabledPlatforms.map(\.shortName).joined(separator: " · ")
                                    : (multi ? "点击登录同步已启用平台收藏列表" : "点击登录同步网易云「我喜欢」"),
                                trailingText: multi
                                    ? (loggedInPlatformCount > 0 ? "\(loggedInPlatformCount)/\(enabledPlatforms.count)" : nil)
                                    : (player.mirrorStore.snapshot(for: .netease).map { "\($0.likedTracks.count)" }),
                                isLoading: !player.mirrorStore.loadingPlatforms.isEmpty
                            )
                        }
                        .buttonStyle(.plain)

                        Divider().padding(.leading, horizontalPad + 42)

                        NavigationLink(value: LibraryHubRoute.platformPlaylistsHub) {
                            libraryQuickRow(
                                icon: "music.note.list",
                                iconColor: .accentColor,
                                title: enabledPlatforms.count > 1 ? "平台歌单" : "网易云歌单",
                                subtitle: nil,
                                trailingText: totalPlatformPlaylistsCount > 0 ? "\(totalPlatformPlaylistsCount)" : nil,
                                isLoading: false
                            )
                        }
                        .buttonStyle(.plain)

                        Divider().padding(.leading, horizontalPad + 42)
                    }

                    // 下方紧接原版清爽「最近添加」封面网格
                    VStack(alignment: .leading, spacing: 14) {
                        Text("最近添加")
                            .font(.title3.bold())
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
                                        Button("前往艺人", systemImage: "music.mic") {
                                            player.navigateToArtist(from: track)
                                        }
                                        if !track.album.isEmpty {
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

                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        showImportPicker = true
                    } label: {
                        Image(systemName: "square.and.arrow.down")
                    }
                    .accessibilityLabel("导入收藏备份")

                    Button {
                        if let data = try? library.exportBackupData() {
                            exportDocument = LibraryJSONDocument(data: data)
                            showExportSheet = true
                        }
                    } label: {
                        Image(systemName: "square.and.arrow.up")
                    }
                    .accessibilityLabel("导出收藏备份")

                    Button {
                        showSettingsSheet = true
                    } label: {
                        Image(systemName: "gearshape.fill")
                    }
                    .accessibilityLabel("播放器设置")
                }
            }
            .navigationDestination(for: LibraryHubRoute.self) { route in
                switch route {
                case .localMusic:
                    LocalLibraryView()
                case .downloads:
                    DownloadsManagerView()
                case .local:
                    LibraryTrackListView(title: "本地收藏", showsRecent: false, emptyText: "点＋或在歌曲菜单中选择「添加到资料库」。")
                case .recent:
                    LibraryTrackListView(title: "最近播放", showsRecent: true, emptyText: "播放过的歌曲会记录在这里。")
                case .platformLikedHub:
                    PlatformLikedHubView(showSettingsSheet: $showSettingsSheet)
                case .platformPlaylistsHub:
                    PlatformPlaylistsHubView(showSettingsSheet: $showSettingsSheet)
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
                // 仅当存在已启用、已登录但尚未载入快照的平台时才静默拉取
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
            .fileImporter(isPresented: $showImportPicker, allowedContentTypes: [.json]) { result in
                switch result {
                case .success(let url):
                    let accessed = url.startAccessingSecurityScopedResource()
                    defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                    if let data = try? Data(contentsOf: url),
                       let stats = try? library.importBackupData(data, replace: false) {
                        showToast("已导入 \(stats.addedFavorites) 首收藏、\(stats.addedRecent) 条最近播放")
                    } else {
                        showToast("导入失败：请选择有效的 am-lyric-library-backup JSON 文件")
                    }
                case .failure:
                    break
                }
            }
            .fileExporter(
                isPresented: $showExportSheet,
                document: exportDocument,
                contentType: .json,
                defaultFilename: "am-lyric-library-backup"
            ) { result in
                if case .success = result {
                    showToast("收藏备份已导出")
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

    private func libraryQuickRow(
        icon: String,
        iconColor: Color,
        title: String,
        subtitle: String?,
        trailingText: String?,
        isLoading: Bool
    ) -> some View {
        HStack(spacing: 14) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(iconColor)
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
        VStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Color(.secondarySystemGroupedBackground))
                    .frame(width: 60, height: 60)
                Image(systemName: "star.fill")
                    .font(.system(size: 26))
                    .foregroundStyle(Color.accentColor.opacity(0.85))
            }

            Text("本地收藏还是空的")
                .font(.headline)

            Text("在平台收藏点 ＋，或在歌曲菜单选择「添加到资料库」。移出资料库会保留星标和平台红心。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 20)

            GlassEffectContainer(spacing: 10) {
                HStack(spacing: 10) {
                    GlassCapsuleActionButton(
                        title: "去搜索收藏",
                        systemImage: "magnifyingglass",
                        tint: .accentColor,
                        prominent: true
                    ) {
                        selectedTab = .search
                    }

                    GlassCapsuleActionButton(
                        title: "导入备份",
                        systemImage: "square.and.arrow.down"
                    ) {
                        showImportPicker = true
                    }
                }
            }
            .padding(.top, 2)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 18)
        .padding(.horizontal, 16)
    }

    private func showToast(_ text: String) {
        withAnimation { toastMessage = text }
        Task {
            try? await Task.sleep(for: .seconds(3))
            if toastMessage == text {
                withAnimation { toastMessage = nil }
            }
        }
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
