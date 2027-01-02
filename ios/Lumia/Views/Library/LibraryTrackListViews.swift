import SwiftUI
import UniformTypeIdentifiers

struct LibraryTrackListView: View {
    let title: String
    let showsRecent: Bool
    let emptyText: String
    var showInlineHeader: Bool = true

    @Environment(PlayerStore.self) private var player
    @Environment(LibraryStore.self) private var library
    @Environment(DownloadManager.self) private var downloads
    @State private var showClearRecentConfirm: Bool = false
    @State private var addToPlaylistTracks: [TrackItem]? = nil

    var body: some View {
        let tracks = showsRecent ? library.recent : library.favorites
        Group {
            if tracks.isEmpty {
                #if os(macOS)
                ContentUnavailableView(title, systemImage: "music.note", description: Text(emptyText))
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                #else
                ContentUnavailableView(title, systemImage: "music.note", description: Text(emptyText))
                #endif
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
                                    let list = tracks.shuffled()
                                    player.isShuffled = true
                                    player.playTrack(list[0], inQueue: list, openFullPlayer: true)
                                }
                            }
                        }
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))
                    } header: {
                        if showInlineHeader {
                            Text(title)
                                .font(.system(size: 34, weight: .bold))
                                .foregroundStyle(.primary)
                                .textCase(nil)
                                .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 10, trailing: 0))
                        }
                    }

                    Section {
                        ForEach(tracks.indices, id: \.self) { index in
                            let track = tracks[index]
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
                                    LocalLibraryAction(track: track)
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
                                    if showsRecent {
                                        Button(role: .destructive) {
                                            library.removeRecent(track)
                                        } label: {
                                            Label("从最近播放移除", systemImage: "trash")
                                        }
                                    }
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

                                Menu {
                                    Button("添加到播放列表", systemImage: "text.badge.plus") {
                                        addToPlaylistTracks = [track]
                                    }
                                    Button(downloads.isDownloaded(track) ? "已离线下载" : "下载到本地", systemImage: "arrow.down.circle") {
                                        player.enqueueBatchDownload([track], sourceGroupTitle: track.album)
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
                                    if showsRecent {
                                        Divider()
                                        Button("从最近播放移除", systemImage: "trash", role: .destructive) {
                                            library.removeRecent(track)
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
                            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                Button(role: .destructive) {
                                    if showsRecent {
                                        library.removeRecent(atOffsets: IndexSet(integer: index))
                                    } else {
                                        library.removeFavorite(track)
                                    }
                                } label: {
                                    Label(showsRecent ? "删除" : "移出", systemImage: "trash")
                                }
                            }
                        }
                    }
                }
                .listStyle(.insetGrouped)
                .contentMargins(.top, showInlineHeader ? 0 : 8, for: .scrollContent)
                .safeAreaPadding(.bottom, 110)
            }
        }
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .toolbar {
            if showsRecent && !library.recent.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("清空", role: .destructive) {
                        showClearRecentConfirm = true
                    }
                    .foregroundStyle(.red)
                }
            }
        }
        .alert("清空最近播放？", isPresented: $showClearRecentConfirm) {
            Button("取消", role: .cancel) {}
            Button("清空", role: .destructive) {
                library.clearRecent()
                player.showTransientBanner("已清空最近播放")
            }
        } message: {
            Text("将清空全部最近播放记录，不会影响本地收藏与播放列表。")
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

// MARK: - iPad 侧边栏专属一级视图（最近添加 / 最近播放 / 喜爱歌曲 / 平台歌单分平台页）

/// iPad 侧边栏「资料库 -> 最近添加」：大标题与导入/导出按钮直接放入导航顶栏与左侧收起侧边栏按钮齐平，封面墙整体上移
struct IPadRecentlyAddedView: View {
    var isSelectedTab: Bool
    var onOpenSearch: () -> Void

    @Environment(PlayerStore.self) private var player
    @Environment(LibraryStore.self) private var library
    @Environment(DownloadManager.self) private var downloads
    @State private var showClearRecentConfirm: Bool = false
    @State private var addToPlaylistTracks: [TrackItem]? = nil

    @State private var navPath = NavigationPath()
    @State private var showImportPicker = false
    @State private var showExportSheet = false
    @State private var showSettingsSheet = false
    @State private var exportDocument: LibraryJSONDocument?
    @State private var toastMessage: String?

    private let columns = [GridItem(.adaptive(minimum: 164, maximum: 220), spacing: 20)]

    var body: some View {
        NavigationStack(path: $navPath) {
            Group {
                #if os(macOS)
                if library.favorites.isEmpty {
                    VStack(spacing: 14) {
                        Image(systemName: "music.note.house.fill")
                            .font(.system(size: 42))
                            .foregroundStyle(Color.accentColor.opacity(0.85))
                        Text("暂无收藏歌曲")
                            .font(.headline)
                        GlassCapsuleActionButton(
                            title: "去搜索音乐",
                            systemImage: "magnifyingglass",
                            tint: .accentColor,
                            prominent: true
                        ) {
                            onOpenSearch()
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                } else {
                    recentlyAddedScrollContent
                }
                #else
                recentlyAddedScrollContent
                #endif
            }
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                #if os(iOS)
                ToolbarItem(placement: .topBarLeading) {
                    Text("我的收藏")
                        .font(.system(size: 32, weight: .bold))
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
            .navigationDestinationForArtistSongs()
            .navigationDestination(for: CatalogCard.self) { card in
                CatalogCardDestinationView(card: card)
            }
            .navigationDestination(for: CatalogRouteTarget.self) { target in
                CatalogRouteDestinationView(target: target)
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

    private var recentlyAddedScrollContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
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
                    .padding(.horizontal, 28)
                }

                if library.favorites.isEmpty {
                    VStack(spacing: 14) {
                        Image(systemName: "music.note.house.fill")
                            .font(.system(size: 42))
                            .foregroundStyle(Color.accentColor.opacity(0.85))
                        Text("暂无收藏歌曲")
                            .font(.headline)
                        GlassCapsuleActionButton(
                            title: "去搜索音乐",
                            systemImage: "magnifyingglass",
                            tint: .accentColor,
                            prominent: true
                        ) {
                            onOpenSearch()
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 56)
                } else {
                    LazyVGrid(columns: columns, spacing: 22) {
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
                    .padding(.horizontal, 28)
                }
            }
            .padding(.top, 10)
            .padding(.bottom, 130)
        }
    }

    private func consumePendingRouteIfActive(_ target: CatalogRouteTarget?) {
        guard isSelectedTab, let target, player.pendingRouteTarget == target else { return }
        player.pendingRouteTarget = nil
        navPath.append(target)
    }

    private func showToast(_ text: String) {
        withAnimation { toastMessage = text }
        Task {
            try? await Task.sleep(for: .seconds(3))
            if toastMessage == text { toastMessage = nil }
        }
    }
}

/// iPad 侧边栏「资料库 -> 最近播放 / 喜爱歌曲」独立根页（大标题直接放入导航顶栏与左侧收起侧边栏按钮齐平）
struct IPadLibraryTrackListRootView: View {
    let title: String
    let showsRecent: Bool
    let emptyText: String
    var isSelectedTab: Bool

    @Environment(PlayerStore.self) private var player
    @State private var navPath = NavigationPath()

    var body: some View {
        NavigationStack(path: $navPath) {
            LibraryTrackListView(title: title, showsRecent: showsRecent, emptyText: emptyText, showInlineHeader: false)
                .toolbar {
                    #if os(iOS)
                    ToolbarItem(placement: .topBarLeading) {
                        Text(title)
                            .font(.system(size: 32, weight: .bold))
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
}

