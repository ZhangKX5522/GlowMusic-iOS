import SwiftUI
import UniformTypeIdentifiers
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

/// iPad 侧边栏导航项：
/// - 顶部主入口：搜索 / 主页 / 播放列表
/// - 可折叠「资料库」分组：本地音乐 / 下载管理 / 最近添加 / 最近播放 / 喜爱歌曲
/// - 可折叠「平台歌单」分组：默认仅网易云（在设置中开启 QQ / 酷狗后按需显示）
private enum IPadSidebarItem: Hashable {
    case search
    case home
    case playlists
    case localMusic
    case downloads
    case recentlyAdded
    case recentlyPlayed
    case favorites
    case platform(SyncPlatform)
}

/// 应用根视图：
/// - iPhone 紧凑宽：底部原生悬浮液态玻璃 TabView（主页 / 调参 / 资料库 / 搜索）+ 底部迷你播控条
/// - iPad 宽屏：原生可折叠侧边栏（搜索 / 主页 / 调参 + 可折叠「资料库」与「平台歌单」分区）+ 底部居中悬浮液态玻璃迷你播控栏
struct RootTabView: View {
    @Environment(PlayerStore.self) private var player
    @Environment(LibraryStore.self) private var library
    @Environment(PlaylistStore.self) private var playlists
    @Environment(LocalAudioStore.self) private var localAudio
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    @State private var selectedTab: AppTab = .library
    @State private var selectedSidebarItem: IPadSidebarItem = .recentlyAdded
    @State private var hasRunStartupBootstrap: Bool = false
    #if os(iOS)
    @State private var zoomPresenter = ZoomPlayerPresenter()
    #else
    @State private var showMacSettingsSheet: Bool = false
    @State private var showMacFileImporter: Bool = false
    @State private var isDropTargeted: Bool = false
    @State private var macMiniBarWidth: CGFloat = 696
    @State private var isMacSidebarVisible: Bool = true
    #endif
    @State private var showMiniQueueSheet: Bool = false

    private var isRegularWidth: Bool {
        #if os(macOS)
        return true
        #else
        return horizontalSizeClass == .regular && verticalSizeClass == .regular
        #endif
    }

    var body: some View {
        Group {
            #if os(macOS)
            macOSMainShellView
            #else
            if isRegularWidth {
                iPadSidebarTabView
            } else {
                compactPhoneTabView
            }
            #endif
        }
        .overlay(alignment: .top) {
            if !player.isPlayerExpanded, let notice = player.statusBanner {
                Text(notice)
                    .font(.callout)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(.regularMaterial, in: Capsule())
                    .padding(.top, 12)
                    .padding(.horizontal)
                    .allowsHitTesting(false)
            }
        }
        .sheet(isPresented: $showMiniQueueSheet) {
            QueueSheetView()
                #if os(iOS)
                .preferredColorScheme(.dark)
                #else
                .frame(minWidth: 440, minHeight: 520)
                #endif
        }
        .onChange(of: player.sourcePolicy) { _, policy in
            if case .platform(let p) = selectedSidebarItem, !policy.isPlatformEnabled(p) {
                selectedSidebarItem = .home
            }
        }
        .onChange(of: player.pendingRouteTarget) { _, target in
            guard target != nil else { return }
            if isRegularWidth {
                if selectedSidebarItem == .playlists {
                    selectedSidebarItem = .home
                }
            }
        }
        .onChange(of: selectedTab) { _, _ in
            HapticsManager.shared.tabChanged()
        }
        .onChange(of: selectedSidebarItem) { _, _ in
            HapticsManager.shared.tabChanged()
        }
        #if os(iOS)
        .onChange(of: player.isPlayerExpanded) { _, expanded in
            zoomPresenter.syncPresentation(
                isExpanded: expanded,
                player: player,
                library: library
            )
        }
        #endif
        .task {
            guard !hasRunStartupBootstrap else { return }
            hasRunStartupBootstrap = true
            player.stage.prewarmIfNeeded()
            #if DEBUG
            applyDebugLaunchArgumentsIfNeeded()
            #endif
            await player.bootstrap()
            #if os(iOS)
            if player.isPlayerExpanded {
                zoomPresenter.syncPresentation(
                    isExpanded: true,
                    player: player,
                    library: library
                )
            }
            #endif
        }
        .onChange(of: scenePhase) { oldPhase, phase in
            if phase == .active {
                let returnedFromBackground = (oldPhase == .background)
                player.setAppForeground(true)
                player.sendClockSnapshotToStage(discontinuity: returnedFromBackground)
                player.setStageVisualVisible(player.shouldStageVisualBeActive)
            } else if phase == .background {
                player.setAppForeground(false)
                player.setStageVisualVisible(false)
            }
        }
    }

    #if os(macOS)
    // MARK: - macOS 原生桌面窗口壳（悬浮液态玻璃侧栏 + 居中悬浮迷你播控 + 全窗口沉浸双栏播放页 + Finder 拖拽入库）

    private var macSidebarLeadingFootprint: CGFloat {
        isMacSidebarVisible ? 240 : 0
    }

    private var macOSMainShellView: some View {
        ZStack(alignment: .leading) {
            // 1. 主内容区（自动避让悬浮侧栏与底部悬浮迷你播控，保证所有空态与网格在可视区域精确居中）
            ZStack(alignment: .bottom) {
                macOSDetailContent
                    .id(selectedSidebarItem)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .safeAreaPadding(.bottom, 88)

                MiniPlayerBarView(
                    isSystemDarkMode: colorScheme == .dark,
                    isRegularWide: macMiniBarWidth >= PlayerLayout.wideBarMinimum,
                    onOpenQueue: { showMiniQueueSheet = true }
                )
                .frame(height: 64)
                .frame(maxWidth: 696)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { macMiniBarWidth = $0 }
                .glassEffect(.regular.interactive(), in: .capsule)
                .padding(.horizontal, 24)
                .padding(.bottom, 12)
                .allowsHitTesting(!player.isPlayerExpanded)
                .accessibilityHidden(player.isPlayerExpanded)
            }
            .padding(.leading, macSidebarLeadingFootprint)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(.windowBackgroundColor).ignoresSafeArea())
            .transaction { $0.animation = nil }
            .allowsHitTesting(!player.isPlayerExpanded)
            .accessibilityHidden(player.isPlayerExpanded)

            // 2. 悬浮液态玻璃圆角侧边栏（四周内缩 12pt 独立悬浮，底部与迷你播控严格齐平）
            if isMacSidebarVisible {
                macOSFloatingSidebarCard
                    .frame(width: 218)
                    .padding(.leading, 12)
                    .padding(.top, 4)
                    .padding(.bottom, 12)
                    .transition(.move(edge: .leading).combined(with: .opacity))
                    .allowsHitTesting(!player.isPlayerExpanded)
                    .accessibilityHidden(player.isPlayerExpanded)
                    .zIndex(20)
            }

            // 3. 全窗口沉浸双栏播放页（纯不透明独立顶层覆盖，严禁外层弹簧动画波及主视图与 windowToolbar）
            if player.isPlayerExpanded {
                ZStack {
                    Color(red: 0.06, green: 0.06, blue: 0.09)
                        .ignoresSafeArea()
                    NowPlayingSheetView {
                        player.isPlayerExpanded = false
                    }
                    .ignoresSafeArea()
                }
                .environment(\.colorScheme, .dark)
                .zIndex(100)
            }

            // 4. Finder 拖入音频 / 整张无损专辑文件夹引导浮层
            if isDropTargeted {
                ZStack {
                    Color.black.opacity(0.28)
                    VStack(spacing: 12) {
                        Image(systemName: "square.and.arrow.down.on.square.fill")
                            .font(.system(size: 38, weight: .medium))
                            .foregroundStyle(Color.accentColor)
                        Text("松开导入本地音乐或专辑文件夹")
                            .font(.title3.weight(.semibold))
                        Text("拖入整个文件夹时将自动按文件夹名生成播放列表")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 36)
                    .padding(.vertical, 28)
                    .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                }
                .ignoresSafeArea()
                .allowsHitTesting(false)
                .zIndex(200)
            }
        }
        .toolbar {
            if !player.isPlayerExpanded {
                ToolbarItem(placement: .navigation) {
                    Button {
                        withAnimation(.spring(duration: 0.28, bounce: 0.06)) {
                            isMacSidebarVisible.toggle()
                        }
                    } label: {
                        Image(systemName: "sidebar.left")
                            .font(.system(size: 14, weight: .medium))
                    }
                    .help(isMacSidebarVisible ? "隐藏侧边栏 (⌥⌘S)" : "显示侧边栏 (⌥⌘S)")
                    .accessibilityLabel(isMacSidebarVisible ? "隐藏侧边栏" : "显示侧边栏")
                }
            }
        }
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .toolbarVisibility(player.isPlayerExpanded ? .hidden : .visible, for: .windowToolbar)
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleMacFileDrop(providers: providers)
        }
        .fileImporter(
            isPresented: $showMacFileImporter,
            allowedContentTypes: [.audio, .folder],
            allowsMultipleSelection: true
        ) { result in
            guard case .success(let urls) = result, !urls.isEmpty else { return }
            Task { @MainActor in
                await importMacURLs(urls)
            }
        }
        .sheet(isPresented: $showMacSettingsSheet) {
            SettingsSheetView()
                .frame(minWidth: 560, idealWidth: 640, minHeight: 540, idealHeight: 680)
        }
        .onReceive(NotificationCenter.default.publisher(for: .lumiaMacFocusSearch)) { _ in
            selectedSidebarItem = .search
        }
        .onReceive(NotificationCenter.default.publisher(for: .lumiaMacImportLocalFiles)) { _ in
            showMacFileImporter = true
        }
        .onReceive(NotificationCenter.default.publisher(for: .lumiaMacToggleSidebar)) { _ in
            withAnimation(.spring(duration: 0.28, bounce: 0.06)) {
                isMacSidebarVisible.toggle()
            }
        }
    }

    private var macOSFloatingSidebarCard: some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        return VStack(spacing: 0) {
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 3) {
                    macSidebarItemRow(title: "搜索", systemImage: "magnifyingglass", item: .search)
                    macSidebarItemRow(title: "发现", systemImage: "safari", item: .home)
                    macSidebarItemRow(title: "播放列表", systemImage: "music.note.list", item: .playlists)

                    macSidebarSectionTitle("资料库")
                    macSidebarItemRow(title: "本地音乐", systemImage: "internaldrive.fill", item: .localMusic)
                    macSidebarItemRow(title: "下载管理", systemImage: "arrow.down.circle.fill", item: .downloads)
                    macSidebarItemRow(title: "我的收藏", systemImage: "star.fill", item: .recentlyAdded)
                    macSidebarItemRow(title: "最近播放", systemImage: "clock.arrow.circlepath", item: .recentlyPlayed)
                    macSidebarItemRow(title: "喜爱歌曲", systemImage: "heart.fill", item: .favorites)

                    if !player.sourcePolicy.enabledSyncPlatforms.isEmpty {
                        macSidebarSectionTitle("平台曲库")
                        ForEach(player.sourcePolicy.enabledSyncPlatforms) { platform in
                            macSidebarItemRow(
                                title: platform.shortName,
                                systemImage: platform.systemIcon,
                                item: .platform(platform)
                            )
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 12)
            }

            Divider()
                .opacity(0.35)
                .padding(.horizontal, 12)

            MacSidebarSettingsButton {
                showMacSettingsSheet = true
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 4)
        }
        .frame(maxHeight: .infinity)
        .glassEffect(.regular, in: shape)
        .overlay {
            shape
                .strokeBorder(
                    Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.08),
                    lineWidth: 0.6
                )
                .allowsHitTesting(false)
        }
        .shadow(
            color: Color.black.opacity(colorScheme == .dark ? 0.34 : 0.09),
            radius: 16,
            x: 0,
            y: 6
        )
    }

    private func macSidebarSectionTitle(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.tertiary)
            .padding(.horizontal, 10)
            .padding(.top, 14)
            .padding(.bottom, 4)
    }

    private func macSidebarItemRow(title: String, systemImage: String, item: IPadSidebarItem) -> some View {
        MacFloatingSidebarRow(
            title: title,
            systemImage: systemImage,
            isSelected: selectedSidebarItem == item
        ) {
            selectedSidebarItem = item
        }
    }

    @ViewBuilder
    private var macOSDetailContent: some View {
        switch selectedSidebarItem {
        case .search:
            SearchView(isSelectedTab: true)
        case .home:
            HomeView(isSelectedTab: true)
        case .playlists:
            PlaylistsView(isSelectedTab: true)
        case .localMusic:
            NavigationStack {
                LocalLibraryView(showInlineHeader: false)
            }
        case .downloads:
            NavigationStack {
                DownloadsManagerView(showInlineHeader: false)
            }
        case .recentlyAdded:
            IPadRecentlyAddedView(
                isSelectedTab: true,
                onOpenSearch: { selectedSidebarItem = .search }
            )
        case .recentlyPlayed:
            IPadLibraryTrackListRootView(
                title: "最近播放",
                showsRecent: true,
                emptyText: "播放过的歌曲会记录在这里。",
                isSelectedTab: true
            )
        case .favorites:
            IPadLibraryTrackListRootView(
                title: "喜爱歌曲",
                showsRecent: false,
                emptyText: "点＋或在歌曲菜单中选择「添加到资料库」。",
                isSelectedTab: true
            )
        case .platform(let platform):
            IPadPlatformPlaylistHubView(
                platform: platform,
                isSelectedTab: true
            )
        }
    }

    private func handleMacFileDrop(providers: [NSItemProvider]) -> Bool {
        let matching = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        guard !matching.isEmpty else { return false }
        Task { @MainActor in
            var urls: [URL] = []
            for provider in matching {
                if let url: URL = await withCheckedContinuation({ cont in
                    provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                        if let data = item as? Data, let u = URL(dataRepresentation: data, relativeTo: nil) {
                            cont.resume(returning: u)
                        } else if let u = item as? URL {
                            cont.resume(returning: u)
                        } else {
                            cont.resume(returning: nil)
                        }
                    }
                }) {
                    urls.append(url)
                }
            }
            if !urls.isEmpty {
                await importMacURLs(urls)
            }
        }
        return true
    }

    private func importMacURLs(_ urls: [URL]) async {
        var totalImported = 0
        var createdPlaylists = 0
        var looseFiles: [URL] = []

        for url in urls {
            var isDir: ObjCBool = false
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
                let folderName = url.lastPathComponent
                let report = await localAudio.importURLs([url])
                if !report.importedTracks.isEmpty {
                    totalImported += report.importedTracks.count
                    let existing = playlists.playlists.first { $0.name == folderName }
                    if let existing {
                        playlists.addTracks(report.importedTracks, to: existing.id)
                    } else {
                        playlists.createPlaylist(name: folderName, kind: .music, initialTracks: report.importedTracks)
                        createdPlaylists += 1
                    }
                }
            } else {
                looseFiles.append(url)
            }
        }

        if !looseFiles.isEmpty {
            let report = await localAudio.importURLs(looseFiles)
            totalImported += report.importedTracks.count
        }

        if totalImported > 0 {
            if createdPlaylists > 0 {
                player.showTransientBanner("已导入 \(totalImported) 首本地曲目并生成 \(createdPlaylists) 个播放列表")
            } else {
                player.showTransientBanner("已导入 \(totalImported) 首本地曲目")
            }
            selectedSidebarItem = .localMusic
        } else {
            player.showTransientBanner("未发现新的可导入音频文件")
        }
    }
    #endif

    #if os(iOS)
    // MARK: - iPhone 紧凑底栏（资料库 → 播放列表 → 发现 → 搜索）

    private var compactPhoneTabView: some View {
        TabView(selection: $selectedTab) {
            Tab(AppTab.library.title, systemImage: AppTab.library.systemImage, value: AppTab.library) {
                LibraryView(selectedTab: $selectedTab, isSelectedTab: selectedTab == .library)
            }

            Tab(AppTab.playlists.title, systemImage: AppTab.playlists.systemImage, value: AppTab.playlists) {
                PlaylistsView(isSelectedTab: selectedTab == .playlists)
            }

            Tab(AppTab.home.title, systemImage: AppTab.home.systemImage, value: AppTab.home) {
                HomeView(isSelectedTab: selectedTab == .home)
            }

            Tab(AppTab.search.title, systemImage: AppTab.search.systemImage, value: AppTab.search) {
                SearchView(isSelectedTab: selectedTab == .search)
            }
        }
        .tabViewStyle(.sidebarAdaptable)
        .tabBarMinimizeBehavior(.onScrollDown)
        .modifier(CompactBottomAccessoryModifier(
            isEnabled: true,
            isDarkMode: colorScheme == .dark,
            presenter: zoomPresenter
        ))
    }

    // MARK: - iPad 原生可折叠侧边栏（搜索 / 主页 / 调参 + 可折叠资料库 + 可折叠平台歌单）

    private var iPadSidebarTabView: some View {
        TabView(selection: $selectedSidebarItem) {
            Tab("搜索", systemImage: "magnifyingglass", value: IPadSidebarItem.search) {
                SearchView(isSelectedTab: selectedSidebarItem == .search)
                    .modifier(iPadFloatingMiniPlayerModifier(
                        isEnabled: selectedSidebarItem == .search,
                        isDarkMode: colorScheme == .dark,
                        presenter: zoomPresenter,
                        onOpenQueue: { showMiniQueueSheet = true }
                    ))
            }

            Tab("发现", systemImage: "safari", value: IPadSidebarItem.home) {
                HomeView(isSelectedTab: selectedSidebarItem == .home)
                    .modifier(iPadFloatingMiniPlayerModifier(
                        isEnabled: selectedSidebarItem == .home,
                        isDarkMode: colorScheme == .dark,
                        presenter: zoomPresenter,
                        onOpenQueue: { showMiniQueueSheet = true }
                    ))
            }

            Tab("播放列表", systemImage: "music.note.list", value: IPadSidebarItem.playlists) {
                PlaylistsView(isSelectedTab: selectedSidebarItem == .playlists)
                    .modifier(iPadFloatingMiniPlayerModifier(
                        isEnabled: selectedSidebarItem == .playlists,
                        isDarkMode: colorScheme == .dark,
                        presenter: zoomPresenter,
                        onOpenQueue: { showMiniQueueSheet = true }
                    ))
            }

            TabSection("资料库") {
                Tab("本地音乐", systemImage: "internaldrive.fill", value: IPadSidebarItem.localMusic) {
                    NavigationStack {
                        LocalLibraryView(showInlineHeader: true)
                    }
                    .modifier(iPadFloatingMiniPlayerModifier(
                        isEnabled: selectedSidebarItem == .localMusic,
                        isDarkMode: colorScheme == .dark,
                        presenter: zoomPresenter,
                        onOpenQueue: { showMiniQueueSheet = true }
                    ))
                }

                Tab("下载管理", systemImage: "arrow.down.circle.fill", value: IPadSidebarItem.downloads) {
                    NavigationStack {
                        DownloadsManagerView(showInlineHeader: true)
                    }
                    .modifier(iPadFloatingMiniPlayerModifier(
                        isEnabled: selectedSidebarItem == .downloads,
                        isDarkMode: colorScheme == .dark,
                        presenter: zoomPresenter,
                        onOpenQueue: { showMiniQueueSheet = true }
                    ))
                }

                Tab("我的收藏", systemImage: "star.fill", value: IPadSidebarItem.recentlyAdded) {
                    IPadRecentlyAddedView(
                        isSelectedTab: selectedSidebarItem == .recentlyAdded,
                        onOpenSearch: { selectedSidebarItem = .search }
                    )
                    .modifier(iPadFloatingMiniPlayerModifier(
                        isEnabled: selectedSidebarItem == .recentlyAdded,
                        isDarkMode: colorScheme == .dark,
                        presenter: zoomPresenter,
                        onOpenQueue: { showMiniQueueSheet = true }
                    ))
                }

                Tab("最近播放", systemImage: "clock.arrow.circlepath", value: IPadSidebarItem.recentlyPlayed) {
                    IPadLibraryTrackListRootView(
                        title: "最近播放",
                        showsRecent: true,
                        emptyText: "播放过的歌曲会记录在这里。",
                        isSelectedTab: selectedSidebarItem == .recentlyPlayed
                    )
                    .modifier(iPadFloatingMiniPlayerModifier(
                        isEnabled: selectedSidebarItem == .recentlyPlayed,
                        isDarkMode: colorScheme == .dark,
                        presenter: zoomPresenter,
                        onOpenQueue: { showMiniQueueSheet = true }
                    ))
                }

                Tab("喜爱歌曲", systemImage: "star.fill", value: IPadSidebarItem.favorites) {
                    IPadLibraryTrackListRootView(
                        title: "喜爱歌曲",
                        showsRecent: false,
                        emptyText: "点＋或在歌曲菜单中选择「添加到资料库」。",
                        isSelectedTab: selectedSidebarItem == .favorites
                    )
                    .modifier(iPadFloatingMiniPlayerModifier(
                        isEnabled: selectedSidebarItem == .favorites,
                        isDarkMode: colorScheme == .dark,
                        presenter: zoomPresenter,
                        onOpenQueue: { showMiniQueueSheet = true }
                    ))
                }
            }

            TabSection("平台曲库") {
                ForEach(player.sourcePolicy.enabledSyncPlatforms) { platform in
                    Tab(platform.shortName, systemImage: platform.systemIcon, value: IPadSidebarItem.platform(platform)) {
                        IPadPlatformPlaylistHubView(
                            platform: platform,
                            isSelectedTab: selectedSidebarItem == .platform(platform)
                        )
                        .modifier(iPadFloatingMiniPlayerModifier(
                            isEnabled: selectedSidebarItem == .platform(platform),
                            isDarkMode: colorScheme == .dark,
                            presenter: zoomPresenter,
                            onOpenQueue: { showMiniQueueSheet = true }
                        ))
                    }
                }
            }
        }
        .tabViewStyle(.sidebarAdaptable)
    }
    #endif

    #if DEBUG
    private func applyDebugLaunchArgumentsIfNeeded() {
        let args = ProcessInfo.processInfo.arguments
        if let idx = args.firstIndex(of: "--demo-tab"), idx + 1 < args.count {
            if let tab = AppTab(rawValue: args[idx + 1]) {
                selectedTab = tab
                switch tab {
                case .home: selectedSidebarItem = .home
                case .playlists: selectedSidebarItem = .playlists
                case .library: selectedSidebarItem = .recentlyAdded
                case .search: selectedSidebarItem = .search
                }
            }
        }
        #if os(macOS)
        if let idx = args.firstIndex(of: "--demo-sidebar"), idx + 1 < args.count {
            switch args[idx + 1] {
            case "local": selectedSidebarItem = .localMusic
            case "downloads": selectedSidebarItem = .downloads
            case "playlists": selectedSidebarItem = .playlists
            case "favorites": selectedSidebarItem = .favorites
            case "recent": selectedSidebarItem = .recentlyPlayed
            case "search": selectedSidebarItem = .search
            case "home": selectedSidebarItem = .home
            default: break
            }
        }
        if let idx = args.firstIndex(of: "--demo-font-size"), idx + 1 < args.count,
           let size = MacLyricFontSize(rawValue: args[idx + 1]) {
            player.setMacLyricFontSize(size)
        }
        if args.contains("--demo-open-settings") {
            showMacSettingsSheet = true
        }
        #endif
        if args.contains("--demo-open-cover") {
            player.showLyrics = false
            player.isPlayerExpanded = true
            if player.currentTrack == nil, let first = BuiltInDemoTracks.all.first {
                player.playTrack(first, inQueue: BuiltInDemoTracks.all, openFullPlayer: true)
                player.showLyrics = false
            }
        } else if args.contains("--demo-open-lyrics") {
            player.showLyrics = true
            player.isPlayerExpanded = true
            if let first = BuiltInDemoTracks.all.first {
                player.playTrack(first, inQueue: BuiltInDemoTracks.all, openFullPlayer: true)
            }
        }
    }
    #endif
}

#if os(macOS)
private struct MacFloatingSidebarRow: View {
    let title: String
    let systemImage: String
    let isSelected: Bool
    let action: () -> Void

    @State private var isHovering: Bool = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: systemImage)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(isSelected ? .white : Color.accentColor)
                    .frame(width: 20, alignment: .center)

                Text(title)
                    .font(.system(size: 13.5, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? .white : .primary)
                    .lineLimit(1)

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .frame(height: 33)
            .background {
                if isSelected {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.accentColor)
                } else if isHovering {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.primary.opacity(0.065))
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .animation(.easeOut(duration: 0.14), value: isHovering)
        .animation(.easeOut(duration: 0.16), value: isSelected)
        .onHover { isHovering = $0 }
    }
}

private struct MacSidebarSettingsButton: View {
    let action: () -> Void
    @State private var isHovering: Bool = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: "gearshape")
                    .font(.system(size: 14, weight: .medium))
                Text("设置")
                    .font(.subheadline.weight(.medium))
                Spacer()
                Text("⌘,")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            .foregroundStyle(isHovering ? .primary : .secondary)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isHovering ? Color.primary.opacity(0.08) : Color.clear)
            )
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("打开设置 (⌘,)")
        .animation(.easeOut(duration: 0.14), value: isHovering)
        .onHover { isHovering = $0 }
    }
}
#endif

#if os(iOS)
/// 仅在紧凑宽度（iPhone / 分屏窄窗）启用原生 `.tabViewBottomAccessory`，兼容 iOS 26.0 与 iOS 26.1+
private struct CompactBottomAccessoryModifier: ViewModifier {
    let isEnabled: Bool
    let isDarkMode: Bool
    let presenter: ZoomPlayerPresenter

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.1, *) {
            content.tabViewBottomAccessory(isEnabled: isEnabled) {
                MiniPlayerBarView(isSystemDarkMode: isDarkMode)
                    .background(MiniPlayerSourceViewProbe(presenter: presenter))
            }
        } else if isEnabled {
            content.tabViewBottomAccessory {
                MiniPlayerBarView(isSystemDarkMode: isDarkMode)
                    .background(MiniPlayerSourceViewProbe(presenter: presenter))
            }
        } else {
            content
        }
    }
}

/// iPad 宽屏专属：在内容区底部居中悬浮 64pt × 696pt 液态玻璃播控胶囊（侧边栏展开/收起时自动居中于内容区，比例对齐原版）
private struct iPadFloatingMiniPlayerModifier: ViewModifier {
    let isEnabled: Bool
    let isDarkMode: Bool
    let presenter: ZoomPlayerPresenter
    let onOpenQueue: () -> Void

    @State private var barWidth: CGFloat = 0

    func body(content: Content) -> some View {
        content.overlay(alignment: .bottom) {
            if isEnabled {
                MiniPlayerBarView(
                    isSystemDarkMode: isDarkMode,
                    isRegularWide: barWidth >= PlayerLayout.wideBarMinimum,
                    onOpenQueue: onOpenQueue
                )
                .frame(height: 64)
                .frame(maxWidth: 696)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { barWidth = $0 }
                .glassEffect(.regular.interactive(), in: .capsule)
                .background(MiniPlayerSourceViewProbe(presenter: presenter))
                .padding(.horizontal, 24)
                .padding(.bottom, 10)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
    }
}

/// 零布局干扰的透明 UIView 探针：仅向 `ZoomPlayerPresenter` 暴露原生 `.tabViewBottomAccessory` 容器视图，
/// 不包裹子 `UIHostingController`、不覆写 `safeAreaInsets`，确保 iOS 26 液态玻璃底栏与搜索条形变 100% 由系统原生驱动。
private struct MiniPlayerSourceViewProbe: UIViewRepresentable {
    let presenter: ZoomPlayerPresenter

    func makeUIView(context: Context) -> MiniPlayerProbeView {
        let view = MiniPlayerProbeView()
        view.onAttach = { [weak presenter] host in
            presenter?.sourceView = host
        }
        return view
    }

    func updateUIView(_ uiView: MiniPlayerProbeView, context: Context) {
        uiView.onAttach = { [weak presenter] host in
            presenter?.sourceView = host
        }
        uiView.reportHostIfReady()
    }
}

private final class MiniPlayerProbeView: UIView {
    var onAttach: ((UIView) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        isUserInteractionEnabled = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        reportHostIfReady()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        reportHostIfReady()
    }

    func reportHostIfReady() {
        guard window != nil, bounds.width > 40, bounds.height > 20 else { return }
        if let parent = superview,
           parent.bounds.width <= bounds.width + 48,
           parent.bounds.height <= bounds.height + 36,
           !(parent is UIWindow) {
            onAttach?(parent)
        } else {
            onAttach?(self)
        }
    }
}

/// 承载全屏播放页的 UIHostingController：
/// - 挂载原生 120Hz 手动下拉收起手势（与点击顶部横条走完全同一套物理弹簧下滑转场）；
/// - 收起完成时精准同步 `player.isPlayerExpanded = false`。
private final class NowPlayingHostingController<Content: View>: UIHostingController<Content>, UIGestureRecognizerDelegate {
    private let onDidDismiss: () -> Void
    private weak var player: PlayerStore?
    private weak var transitionCoordinatorDelegate: NowPlayingSheetTransitionDelegate?
    private var dismissPanGesture: UIPanGestureRecognizer?
    private var interactiveTravelDistance: CGFloat = 680

    init(
        rootView: Content,
        player: PlayerStore,
        transitionDelegate: NowPlayingSheetTransitionDelegate,
        onDidDismiss: @escaping () -> Void
    ) {
        self.player = player
        self.transitionCoordinatorDelegate = transitionDelegate
        self.onDidDismiss = onDidDismiss
        super.init(rootView: rootView)
    }

    @available(*, unavailable)
    required init?(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var preferredStatusBarStyle: UIStatusBarStyle {
        .lightContent
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handleInteractiveDismissPan(_:)))
        pan.maximumNumberOfTouches = 1
        pan.cancelsTouchesInView = true
        pan.delaysTouchesBegan = false
        pan.delegate = self
        view.addGestureRecognizer(pan)
        dismissPanGesture = pan
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isBeingDismissed || presentingViewController == nil {
            onDidDismiss()
        }
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer === dismissPanGesture,
              let pan = gestureRecognizer as? UIPanGestureRecognizer,
              let player,
              !player.isUserScrubbing else {
            return false
        }
        let velocity = pan.velocity(in: view)
        // 仅允许明确向下的纵向滑动收起；彻底禁止左滑、右滑与上滑误触发
        guard velocity.y > 10, velocity.y > abs(velocity.x) * 1.15 else {
            return false
        }
        let location = pan.location(in: view)
        let lyricStart = PlayerLayout.lyricStart(view.bounds.size)
        if lyricStart > 0 {
            // iPad 横屏分栏：左侧封面/播控栏与顶部抓手区允许下拉收起；右侧歌词栏完全让给 1:1 自由上下翻词
            if player.showLyrics && location.x >= lyricStart && location.y >= max(36, view.safeAreaInsets.top + 22) {
                return false
            }
        } else {
            // iPhone / 竖屏：歌词模式下仅顶部 168pt 抬头区允许下拉收起；下方歌词区完全让给 1:1 自由上下翻词
            if player.showLyrics && location.y >= 168 {
                return false
            }
        }
        return true
    }

    @objc private func handleInteractiveDismissPan(_ pan: UIPanGestureRecognizer) {
        guard let delegate = transitionCoordinatorDelegate else { return }
        // 必须在静止的 window 坐标系读取位移与速度；严禁在正在平移缩放的 `self.view` 坐标系读取，否则会触发反馈振荡导致卡片抽搐
        let coordSpace: UIView = view.window ?? view
        let translationY = max(0, pan.translation(in: coordSpace).y)
        let velocityY = pan.velocity(in: coordSpace).y

        switch pan.state {
        case .began:
            guard !isBeingDismissed else { return }
            let pillTopY = delegate.resolvedPillTopY(in: coordSpace)
            interactiveTravelDistance = max(280, pillTopY)
            let interaction = UIPercentDrivenInteractiveTransition()
            interaction.timingCurve = UISpringTimingParameters(dampingRatio: 0.92)
            delegate.interactiveDismissController = interaction
            dismiss(animated: true)

        case .changed:
            let progress = min(0.995, translationY / max(280, interactiveTravelDistance))
            delegate.interactiveDismissController?.update(progress)

        case .ended:
            guard let interaction = delegate.interactiveDismissController else { return }
            delegate.interactiveDismissController = nil
            let progress = min(1.0, translationY / max(280, interactiveTravelDistance))
            let shouldDismiss = progress > 0.22 || velocityY > 480
            if shouldDismiss {
                // 舒展柔和的收尾阻尼，让卡片平滑融回底部液态玻璃小横条而非一闪而过
                interaction.completionSpeed = min(0.86, max(0.58, 0.64 + velocityY / 6000))
                interaction.finish()
            } else {
                interaction.completionSpeed = 0.74
                interaction.cancel()
            }

        case .cancelled, .failed:
            guard let interaction = delegate.interactiveDismissController else { return }
            delegate.interactiveDismissController = nil
            interaction.completionSpeed = 0.74
            interaction.cancel()

        default:
            break
        }
    }
}

/// 全屏播放页统一 120Hz 液态玻璃小横条形变转场协调器：
/// - 展开：精准读取底部液态玻璃迷你条的实时矩形与胶囊圆角，实心圆角卡片直接从该胶囊无缝弹升铺满全屏；
/// - 手动下拉收起与点击顶部横条自动收回：共用同一套转场动画，全屏卡片保持完整宽度比例平滑缩回底部液态玻璃小横条，无居中半透明缩方跳变。
@MainActor
private final class ZoomPlayerPresenter {
    weak var sourceView: UIView? {
        didSet {
            transitionDelegate.sourceView = sourceView
        }
    }
    private weak var presentedVC: UIViewController?
    private let transitionDelegate = NowPlayingSheetTransitionDelegate()

    func syncPresentation(
        isExpanded: Bool,
        player: PlayerStore,
        library: LibraryStore
    ) {
        if isExpanded {
            if let existing = presentedVC, !existing.isBeingDismissed {
                return
            }
            guard let hostVC = findRootPresentingController() else {
                player.isPlayerExpanded = false
                return
            }
            if hostVC.presentedViewController != nil {
                player.isPlayerExpanded = false
                return
            }

            transitionDelegate.sourceView = sourceView
            transitionDelegate.player = player

            let rootView = NowPlayingSheetView(
                onDismiss: { [weak self] in
                    self?.dismissPresentedPlayer()
                }
            )
            .environment(player)
            .environment(library)
            .environment(player.playlists)
            .environment(player.downloads)

            let vc = NowPlayingHostingController(
                rootView: rootView,
                player: player,
                transitionDelegate: transitionDelegate
            ) { [weak self, weak player] in
                self?.presentedVC = nil
                if player?.isPlayerExpanded == true {
                    player?.isPlayerExpanded = false
                }
                player?.flushDeferredRouteAfterDismiss()
            }
            vc.modalPresentationStyle = .fullScreen
            vc.transitioningDelegate = transitionDelegate
            vc.overrideUserInterfaceStyle = .dark
            vc.view.backgroundColor = UIColor(red: 0.08, green: 0.09, blue: 0.12, alpha: 1.0)

            presentedVC = vc
            hostVC.present(vc, animated: true)
        } else {
            dismissPresentedPlayer(player: player)
        }
    }

    func dismissPresentedPlayer(player: PlayerStore? = nil) {
        guard let vc = presentedVC else {
            player?.flushDeferredRouteAfterDismiss()
            return
        }
        if !vc.isBeingDismissed {
            transitionDelegate.interactiveDismissController = nil
            vc.dismiss(animated: true) { [weak self, weak player] in
                if self?.presentedVC === vc {
                    self?.presentedVC = nil
                }
                (player ?? self?.transitionDelegate.player)?.flushDeferredRouteAfterDismiss()
            }
        }
    }

    private func findRootPresentingController() -> UIViewController? {
        if let root = sourceView?.window?.rootViewController {
            return root
        }
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        for scene in scenes where scene.activationState == .foregroundActive {
            if let root = scene.windows.first(where: { $0.isKeyWindow })?.rootViewController {
                return root
            }
        }
        return scenes.first?.windows.first?.rootViewController
    }
}

/// 统一的播放页展开 / 收回液态玻璃胶囊转场代理（交互下拉与点击顶部横条复用同一个 Animator）
private final class NowPlayingSheetTransitionDelegate: NSObject, UIViewControllerTransitioningDelegate {
    weak var sourceView: UIView?
    weak var player: PlayerStore?
    var lastKnownPillFrame: CGRect = .zero
    var lastKnownContentInsetRect: CGRect = .zero
    var cachedMiniSnapshotImage: UIImage?
    var cachedMiniSnapshotKey: String = ""
    weak var cachedMiniSnapshotArtwork: UIImage?
    var interactiveDismissController: UIPercentDrivenInteractiveTransition?

    private func currentMiniSnapshotKey(size: CGSize, isDarkMode: Bool, isInlineCompact: Bool, isRegularWide: Bool) -> String {
        guard let player else { return "" }
        let track = player.currentTrack
        let trackId = track?.id ?? ""
        let title = track.map { player.displayTitle(for: $0) } ?? ""
        let artist = track.map { player.displayArtist(for: $0) } ?? ""
        let hasArt = player.currentArtworkImage != nil
        let w = Int(size.width.rounded())
        let h = Int(size.height.rounded())
        return "\(trackId)|\(title)|\(artist)|\(hasArt)|\(player.isPlaying)|\(player.isShuffled)|\(player.repeatMode.rawValue)|\(isDarkMode)|\(isInlineCompact)|\(isRegularWide)|\(w)x\(h)"
    }

    /// 使用 SwiftUI 原生 ImageRenderer 零卡顿离屏渲染当前迷你条前景（透明底，直接呈现最新封面/歌名/播控状态），
    /// 不依赖空背景探针或离屏 UIView 层级截图，彻底根治收回动画后半段液态玻璃胶囊变空白再突现内容的缺陷。
    @MainActor
    func captureOrReuseMiniBarImage(targetSize: CGSize, isDarkMode: Bool) -> UIImage? {
        guard let player, targetSize.width > 40, targetSize.height > 20 else {
            return cachedMiniSnapshotImage
        }
        let isRegularWide = targetSize.width >= PlayerLayout.wideBarMinimum && targetSize.height >= 63
        let isInlineCompact = !isRegularWide && targetSize.width < 290
        let key = currentMiniSnapshotKey(size: targetSize, isDarkMode: isDarkMode, isInlineCompact: isInlineCompact, isRegularWide: isRegularWide)
        if let cached = cachedMiniSnapshotImage,
           !key.isEmpty,
           key == cachedMiniSnapshotKey,
           cachedMiniSnapshotArtwork === player.currentArtworkImage {
            return cached
        }
        let content = MiniPlayerBarView(
            isSystemDarkMode: isDarkMode,
            isInlineCompactOverride: isInlineCompact,
            isRegularWide: isRegularWide,
            isSnapshotRender: true
        )
        .environment(player)
        .frame(width: targetSize.width, height: targetSize.height)

        let renderer = ImageRenderer(content: content)
        renderer.scale = sourceView?.window?.screen.scale ?? 3.0
        renderer.isOpaque = false
        guard let image = renderer.uiImage else {
            return cachedMiniSnapshotImage
        }
        cachedMiniSnapshotImage = image
        cachedMiniSnapshotKey = key
        cachedMiniSnapshotArtwork = player.currentArtworkImage
        return image
    }

    /// 向上查找 `.tabViewBottomAccessory` 的真实液态玻璃外框容器（严格限定在迷你条尺寸容差内，绝不误伤 TabBar 或整页）
    func resolveAccessoryPillHost(from source: UIView) -> UIView {
        let baseSize = source.bounds.size
        guard baseSize.width > 40, baseSize.height > 20 else { return source }
        var best: UIView = source
        var cursor: UIView? = source.superview
        var depth = 0
        while let view = cursor, depth < 6 {
            let s = view.bounds.size
            if s.width > baseSize.width + 48 || s.height > baseSize.height + 36 || view is UIWindow {
                break
            }
            if s.width >= baseSize.width - 1 && s.height >= baseSize.height - 1 {
                best = view
            }
            cursor = view.superview
            depth += 1
        }
        return best
    }

    func resolvePillGeometry(in container: UIView) -> (pillFrame: CGRect, contentInsetRect: CGRect, hostView: UIView?) {
        if let source = sourceView, source.window != nil, source.bounds.width > 40, source.bounds.height > 20 {
            let host = resolveAccessoryPillHost(from: source)
            let converted = host.convert(host.bounds, to: container)
            if converted.width > 40, converted.height > 20, converted.minY > container.bounds.height * 0.4 {
                let insetRect = source.convert(source.bounds, to: host)
                lastKnownPillFrame = converted
                lastKnownContentInsetRect = insetRect
                return (converted, insetRect, host)
            }
        }
        if lastKnownPillFrame.width > 40, lastKnownPillFrame.height > 20 {
            let inset = lastKnownContentInsetRect.width > 20
                ? lastKnownContentInsetRect
                : CGRect(origin: .zero, size: lastKnownPillFrame.size)
            return (lastKnownPillFrame, inset, nil)
        }
        let safeBottom = container.safeAreaInsets.bottom
        let pillH: CGFloat = 56
        let pillW = max(200, container.bounds.width - 40)
        let fallback = CGRect(
            x: (container.bounds.width - pillW) * 0.5,
            y: container.bounds.height - safeBottom - 62 - pillH,
            width: pillW,
            height: pillH
        )
        return (fallback, CGRect(origin: .zero, size: fallback.size), nil)
    }

    func resolvedPillTopY(in view: UIView) -> CGFloat {
        resolvePillGeometry(in: view).pillFrame.minY
    }

    func animationController(
        forPresented presented: UIViewController,
        presenting: UIViewController,
        source: UIViewController
    ) -> (any UIViewControllerAnimatedTransitioning)? {
        NowPlayingSheetAnimator(isPresenting: true, delegate: self)
    }

    func animationController(forDismissed dismissed: UIViewController) -> (any UIViewControllerAnimatedTransitioning)? {
        NowPlayingSheetAnimator(isPresenting: false, delegate: self)
    }

    func interactionControllerForDismissal(
        using animator: any UIViewControllerAnimatedTransitioning
    ) -> (any UIViewControllerInteractiveTransitioning)? {
        interactiveDismissController
    }
}

/// 120Hz 原生 iOS 26 `UIGlassEffect` 液态玻璃融汇转场（1:1 对齐原版 Apple Music 录屏）：
/// - 展开：零卡顿缓存迷你条前景位图，由真实 `UIGlassEffect` + `.capsule(maximumRadius: 55)` 从迷你条原位液态膨胀铺满全屏；
/// - 收回（手动下拉与点击顶部横条 100% 一致）：零 `afterScreenUpdates: true` 主线程等待，迷你条前景固定真实宽度像素对齐（彻底杜绝收尾 40pt 横向抽搐），平滑融回液态玻璃小横条。
private final class NowPlayingSheetAnimator: NSObject, UIViewControllerAnimatedTransitioning {
    private let isPresenting: Bool
    private weak var delegate: NowPlayingSheetTransitionDelegate?
    private var activeAnimator: UIViewPropertyAnimator?

    init(isPresenting: Bool, delegate: NowPlayingSheetTransitionDelegate) {
        self.isPresenting = isPresenting
        self.delegate = delegate
    }

    func transitionDuration(using transitionContext: (any UIViewControllerContextTransitioning)?) -> TimeInterval {
        isPresenting ? 0.50 : 0.56
    }

    func animateTransition(using transitionContext: any UIViewControllerContextTransitioning) {
        let animator = interruptibleAnimator(using: transitionContext)
        animator.startAnimation()
    }

    private func makeLiquidGlassShell(
        frame: CGRect,
        interfaceStyle: UIUserInterfaceStyle
    ) -> UIVisualEffectView {
        let glass = UIGlassEffect(style: .regular)
        let shell = UIVisualEffectView(effect: glass)
        shell.frame = frame
        shell.overrideUserInterfaceStyle = interfaceStyle
        shell.cornerConfiguration = .capsule(maximumRadius: 55)
        shell.contentView.cornerConfiguration = .capsule(maximumRadius: 55)
        shell.contentView.clipsToBounds = true
        return shell
    }

    private func makeMiniBarForegroundImageView(
        image: UIImage?,
        frame: CGRect
    ) -> UIImageView? {
        guard let image else { return nil }
        let iv = UIImageView(image: image)
        iv.frame = frame
        iv.contentMode = .scaleToFill
        // 严禁使用 .flexibleWidth，防止父容器从 402pt 缩到 362pt 时把 362pt 快照再扣掉 40pt 引发收尾横向抽搐
        iv.autoresizingMask = []
        return iv
    }

    func interruptibleAnimator(
        using transitionContext: any UIViewControllerContextTransitioning
    ) -> any UIViewImplicitlyAnimating {
        if let existing = activeAnimator {
            return existing
        }

        let container = transitionContext.containerView
        let bounds = container.bounds
        let duration = transitionDuration(using: transitionContext)
        let safeTop = container.safeAreaInsets.top > 0 ? container.safeAreaInsets.top : 59

        if isPresenting {
            guard let toVC = transitionContext.viewController(forKey: .to),
                  let toView = transitionContext.view(forKey: .to) else {
                let fallback = UIViewPropertyAnimator(duration: 0.01, curve: .linear)
                fallback.addCompletion { _ in transitionContext.completeTransition(false) }
                activeAnimator = fallback
                return fallback
            }

            let fromStyle = transitionContext.viewController(forKey: .from)?.traitCollection.userInterfaceStyle ?? .unspecified
            let finalFrame = transitionContext.finalFrame(for: toVC)
            let geom = delegate?.resolvePillGeometry(in: container)
            let pillFrame = geom?.pillFrame ?? CGRect(x: 20, y: bounds.height - 150, width: bounds.width - 40, height: 56)
            let contentInsetRect = geom?.contentInsetRect ?? CGRect(origin: .zero, size: pillFrame.size)
            let pillHostView = geom?.hostView
            let contentScale = max(0.84, min(0.96, pillFrame.width / max(1, finalFrame.width)))

            let miniStartRect = contentInsetRect.width > 20 ? contentInsetRect : CGRect(origin: .zero, size: pillFrame.size)
            let miniImage = delegate?.captureOrReuseMiniBarImage(
                targetSize: miniStartRect.size,
                isDarkMode: fromStyle == .dark
            )
            let miniEndRect = CGRect(
                x: (finalFrame.width - miniStartRect.width) * 0.5,
                y: miniStartRect.minY,
                width: miniStartRect.width,
                height: miniStartRect.height
            )

            let dimmingView = UIView(frame: bounds)
            dimmingView.backgroundColor = UIColor.black.withAlphaComponent(0.30)
            dimmingView.alpha = 0.0
            container.addSubview(dimmingView)

            let glassShell = makeLiquidGlassShell(frame: pillFrame, interfaceStyle: fromStyle)
            container.addSubview(glassShell)

            toView.autoresizingMask = []
            toView.bounds = CGRect(origin: .zero, size: finalFrame.size)
            toView.transform = CGAffineTransform(scaleX: contentScale, y: contentScale)
            toView.center = CGPoint(
                x: pillFrame.width * 0.5,
                y: (finalFrame.height * contentScale) * 0.5 - (safeTop + 10) * contentScale
            )
            toView.alpha = 0.0
            glassShell.contentView.addSubview(toView)

            let miniImageView = makeMiniBarForegroundImageView(image: miniImage, frame: miniStartRect)
            if let miniImageView {
                miniImageView.alpha = 1.0
                glassShell.contentView.addSubview(miniImageView)
            }

            // 玻璃壳与前景就位后再隐藏原位静态迷你条，零空帧闪动
            pillHostView?.alpha = 0.0

            let timing = UISpringTimingParameters(dampingRatio: 0.88, initialVelocity: CGVector(dx: 0, dy: 0.35))
            let animator = UIViewPropertyAnimator(duration: duration, timingParameters: timing)
            animator.addAnimations {
                glassShell.frame = finalFrame
                toView.transform = .identity
                toView.center = CGPoint(x: finalFrame.width * 0.5, y: finalFrame.height * 0.5)
                miniImageView?.frame = miniEndRect
                dimmingView.alpha = 1.0
                UIView.animateKeyframes(withDuration: 0, delay: 0, options: []) {
                    UIView.addKeyframe(withRelativeStartTime: 0.0, relativeDuration: 0.28) {
                        miniImageView?.alpha = 0.0
                    }
                    UIView.addKeyframe(withRelativeStartTime: 0.08, relativeDuration: 0.46) {
                        toView.alpha = 1.0
                    }
                }
            }
            animator.addCompletion { [weak self] _ in
                let completed = !transitionContext.transitionWasCancelled
                pillHostView?.alpha = 1.0
                dimmingView.removeFromSuperview()
                miniImageView?.removeFromSuperview()
                if completed {
                    toView.alpha = 1.0
                    toView.transform = .identity
                    toView.frame = finalFrame
                    toView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                    container.addSubview(toView)
                } else {
                    toView.removeFromSuperview()
                }
                glassShell.removeFromSuperview()
                self?.activeAnimator = nil
                transitionContext.completeTransition(completed)
            }
            activeAnimator = animator
            return animator
        } else {
            guard let fromView = transitionContext.view(forKey: .from) else {
                let fallback = UIViewPropertyAnimator(duration: 0.01, curve: .linear)
                fallback.addCompletion { _ in transitionContext.completeTransition(false) }
                activeAnimator = fallback
                return fallback
            }

            let initialFrame = fromView.frame
            let toStyle = transitionContext.viewController(forKey: .to)?.traitCollection.userInterfaceStyle ?? .unspecified
            if let toVC = transitionContext.viewController(forKey: .to),
               let toView = transitionContext.view(forKey: .to) {
                toView.frame = transitionContext.finalFrame(for: toVC)
                if toView.superview == nil {
                    container.insertSubview(toView, belowSubview: fromView)
                }
                toView.layoutIfNeeded()
            }

            let geom = delegate?.resolvePillGeometry(in: container)
            let pillFrame = geom?.pillFrame ?? CGRect(x: 20, y: bounds.height - 150, width: bounds.width - 40, height: 56)
            let contentInsetRect = geom?.contentInsetRect ?? CGRect(origin: .zero, size: pillFrame.size)
            let pillHostView = geom?.hostView
            let contentScale = max(0.84, min(0.96, pillFrame.width / max(1, initialFrame.width)))

            // 直接离屏渲染当前最新迷你条前景（封面+歌名+播控按钮），与缩小的液态玻璃胶囊无缝融合无空白空窗
            let miniEndRect = contentInsetRect.width > 20 ? contentInsetRect : CGRect(origin: .zero, size: pillFrame.size)
            let miniImage = delegate?.captureOrReuseMiniBarImage(
                targetSize: miniEndRect.size,
                isDarkMode: toStyle == .dark
            )
            let miniStartRect = CGRect(
                x: (initialFrame.width - miniEndRect.width) * 0.5,
                y: miniEndRect.minY,
                width: miniEndRect.width,
                height: miniEndRect.height
            )

            pillHostView?.alpha = 0.0

            let dimmingView = UIView(frame: bounds)
            dimmingView.backgroundColor = UIColor.black.withAlphaComponent(0.30)
            dimmingView.alpha = 1.0
            container.insertSubview(dimmingView, belowSubview: fromView)

            let glassShell = makeLiquidGlassShell(frame: initialFrame, interfaceStyle: toStyle)
            container.addSubview(glassShell)

            fromView.autoresizingMask = []
            fromView.bounds = CGRect(origin: .zero, size: initialFrame.size)
            fromView.transform = .identity
            fromView.center = CGPoint(x: initialFrame.width * 0.5, y: initialFrame.height * 0.5)
            fromView.alpha = 1.0
            glassShell.contentView.addSubview(fromView)

            let miniImageView = makeMiniBarForegroundImageView(image: miniImage, frame: miniStartRect)
            if let miniImageView {
                miniImageView.alpha = 0.0
                glassShell.contentView.addSubview(miniImageView)
            }

            let animator: UIViewPropertyAnimator
            if transitionContext.isInteractive {
                animator = UIViewPropertyAnimator(duration: duration, curve: .linear)
            } else {
                let timing = UISpringTimingParameters(dampingRatio: 0.92, initialVelocity: CGVector(dx: 0, dy: 0.18))
                animator = UIViewPropertyAnimator(duration: duration, timingParameters: timing)
            }

            animator.addAnimations {
                glassShell.frame = pillFrame
                fromView.transform = CGAffineTransform(scaleX: contentScale, y: contentScale)
                fromView.center = CGPoint(
                    x: pillFrame.width * 0.5,
                    y: (initialFrame.height * contentScale) * 0.5 - (safeTop + 10) * contentScale
                )
                // 收尾精确落位到 miniEndRect（与真实迷你条 0.0pt 偏差，彻底消除收尾横向抽搐）
                miniImageView?.frame = miniEndRect
                dimmingView.alpha = 0.0
                // 前 50% 保持清晰实心卡片，后半段贴近底部液态玻璃小横条时顺滑融出真实 UIGlassEffect 与迷你条前景
                UIView.animateKeyframes(withDuration: 0, delay: 0, options: []) {
                    UIView.addKeyframe(withRelativeStartTime: 0.50, relativeDuration: 0.38) {
                        fromView.alpha = 0.0
                    }
                    UIView.addKeyframe(withRelativeStartTime: 0.54, relativeDuration: 0.36) {
                        miniImageView?.alpha = 1.0
                    }
                }
            }

            animator.addCompletion { [weak self] position in
                let completed = !transitionContext.transitionWasCancelled && position == .end
                // 先恢复真实迷你条再移走玻璃壳，杜绝交接瞬间闪白/空帧
                pillHostView?.alpha = 1.0
                dimmingView.removeFromSuperview()
                miniImageView?.removeFromSuperview()
                if completed {
                    fromView.removeFromSuperview()
                } else {
                    fromView.alpha = 1.0
                    fromView.transform = .identity
                    fromView.frame = initialFrame
                    fromView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                    container.addSubview(fromView)
                }
                glassShell.removeFromSuperview()
                self?.activeAnimator = nil
                transitionContext.completeTransition(completed)
            }

            activeAnimator = animator
            return animator
        }
    }
}
#endif
