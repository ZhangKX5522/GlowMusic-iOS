import AVFoundation
import SwiftUI

/// 全屏沉浸式播放页（像素级对齐原版 Apple Music 比例与三段录屏动效）：
/// 1) 色彩：100% 跟随当前专辑封面 6 色动态提取背景与高光
/// 2) 录屏 1 动效：点击迷你条展开，顶部/封面区跟手下拉缩放变圆角透出背后主页并流体缩回底部迷你条
/// 3) 录屏 2 动效：单一常驻封面 + 标题实例纯 GPU 缩放平移，居中大封面 ⇄ 左上角 76pt 小封面丝滑切换（零重影、零抽搐）
/// 4) 录屏 3 动效：歌词模式下播放约 4 秒后自动平滑隐藏底部播控区（歌词下延铺满全屏），轻点屏幕/滑动歌词/暂停立即丝滑唤出；点任意歌词自动跳转并开始播放
/// 5) 控件：去掉多余圆形白边，还原原版干净图标比例；保留歌词左下原生液态玻璃翻译圆钮，右上角「…」集成手动长音特效编辑器
struct NowPlayingSheetView: View {
    @Environment(PlayerStore.self) var player
    @Environment(LibraryStore.self) var library
    @Environment(DownloadManager.self) var downloads

    let onDismiss: () -> Void

    @State var isScrubbing: Bool = false
    @State var showQueueSheet: Bool = false
    @State var showManualGlowSheet: Bool = false
    @State var showAddToPlaylistSheet: Bool = false
    @State var showPodcastNotesSheet: Bool = false
    @State var showTrackJumpPopover: Bool = false
    @State var bottomControlsHeight: CGFloat = 290
    @State var lyricOverlayHeight: CGFloat = 60
    @State var currentSafeTop: CGFloat = 59
    @State var currentSafeBottom: CGFloat = 34
    @State var currentStageSize: CGSize = .zero

    // 歌词沉浸模式：播放 4.0s 后自动平滑隐藏底部播控界面（1:1 对齐 Apple Music iOS 26.1 双弹簧与四层视差）
    @State var areLyricControlsHidden: Bool = false
    @State var autoHideTask: Task<Void, Never>?
    // 歌词浮层（翻译玻璃圆钮 / 词源胶囊）独立显隐与延迟卸载：收起立刻 Spring B 淡出并卸载 .glassEffect，展开延迟 0.15s Spring A 淡入
    @State var isLyricOverlayMounted: Bool = true
    @State var lyricOverlayAlpha: Double = 1.0
    @State var overlayUnmountTask: Task<Void, Never>?
    // 展开入场柔性阻尼落位：承接 Zoom 转场初段，消除展开过快与生硬感
    @State var hasSettledEntrance: Bool = false

    /// 原版 Apple Music Spring A（0x1001bb8c0 / 0x10029acc0）：位移、展开淡入、布局重排（mass=1, stiffness=300, damping=40，过阻尼零回弹）
    static let appleControlsSpringA = Animation.interpolatingSpring(mass: 1.0, stiffness: 300.0, damping: 40.0)
    /// 原版 Apple Music Spring B（0x1001bb900 / 0x10029ad04）：收起快速淡出（mass=1, stiffness=986, damping=62，临界阻尼干净消隐）
    static let appleControlsSpringB = Animation.interpolatingSpring(mass: 1.0, stiffness: 986.0, damping: 62.0)

    var isSplitLandscape: Bool {
        PlayerLayout.tabletSplit(currentStageSize) || PlayerLayout.shortLandscape(currentStageSize)
    }

    var isRegularPortrait: Bool {
        !isSplitLandscape && currentStageSize.width >= 620
    }

    var controlsCurrentlyHidden: Bool {
        !isSplitLandscape && player.showLyrics && areLyricControlsHidden
    }

    /// 原版 `d8 = mainContainerView.safeArea.maxY - timeControl.frame.maxY`（进度条底边至底部安全区距离）
    var controlsCollapseTravelY: CGFloat {
        max(140, bottomControlsHeight - 40)
    }

    let compactArtSide: CGFloat = 76
    let compactArtLeft: CGFloat = 26
    let compactArtTopOffset: CGFloat = 21

    var compactHeaderInsetBottom: CGFloat {
        currentSafeTop + compactArtTopOffset + compactArtSide + 4
    }

    var body: some View {
        GeometryReader { safeGeo in
            let safeTop = safeGeo.safeAreaInsets.top
            let safeBottom = safeGeo.safeAreaInsets.bottom

            Color.clear
                .ignoresSafeArea()
                .overlay {
                    GeometryReader { fullGeo in
                        let screenW = max(1, fullGeo.size.width)
                        let screenH = max(1, fullGeo.size.height)
                        let splitLandscape = PlayerLayout.tabletSplit(fullGeo.size)
                        let regularPortrait = !splitLandscape && screenW >= 620
                        let portraitColW = regularPortrait ? min(560, screenW - 96) : max(120, screenW - 56)
                        let portraitSidePad = regularPortrait ? max(28, (screenW - portraitColW) * 0.5) : 28.0

                        // 精确计算封面模式与歌词模式的确定性几何坐标（单一常驻视图纯 GPU 矩阵过渡，杜绝 matchedGeometryEffect 越界抽搐与双标题重影）
                        let controlsBottomPad = max(12, safeBottom + 4)
                        let controlsTopY = screenH - controlsBottomPad - bottomControlsHeight
                        let expandedMetaH: CGFloat = 54
                        let expandedMetaY = controlsTopY - 18 - expandedMetaH
                        let expandedMetaCenterY = expandedMetaY + expandedMetaH * 0.5

                        let coverTopLimit = safeTop + 26
                        let coverBottomLimit = expandedMetaY - 18
                        let availableCoverH = max(180, coverBottomLimit - coverTopLimit)
                        let maxCoverCap: CGFloat = regularPortrait ? 430 : 350
                        let largeArtSide = min(portraitColW, min(maxCoverCap, availableCoverH - 12))
                        let largeCenterX = screenW * 0.5
                        let largeCenterY = coverTopLimit + availableCoverH * 0.5

                        let compactArtLeftResolved: CGFloat = regularPortrait ? portraitSidePad : compactArtLeft
                        let compactArtY = safeTop + compactArtTopOffset
                        let compactCenterX = compactArtLeftResolved + compactArtSide * 0.5
                        let compactCenterY = compactArtY + compactArtSide * 0.5
                        let compactScale = compactArtSide / max(1, largeArtSide)
                        let artScale: CGFloat = player.showLyrics ? compactScale : (player.isPlaying ? 1.0 : 0.85)
                        let artCornerRadius: CGFloat = player.showLyrics ? (11.0 / max(0.1, compactScale)) : 12.0

                        let compactMetaX = compactArtLeftResolved + compactArtSide + 14
                        let compactMetaW = max(120, (regularPortrait ? (portraitSidePad + portraitColW) : (screenW - 20)) - compactMetaX)
                        let expandedMetaX: CGFloat = portraitSidePad
                        let expandedMetaW = portraitColW
                        let metaW = player.showLyrics ? compactMetaW : expandedMetaW
                        let metaCenterX = (player.showLyrics ? compactMetaX : expandedMetaX) + metaW * 0.5
                        let metaCenterY = player.showLyrics ? compactCenterY : expandedMetaCenterY
                        let topBarHitHeight = compactArtY + compactArtSide + 8

                        ZStack {
                            // 隐蔽常驻原生 MPVolumeView 桥接器：保持窗口附着且零可见像素，双向驱动真实系统硬件音量并接管实体键反馈
                            SystemVolumeBridgeView(controller: player.systemVolume)
                                .frame(width: 1, height: 1)
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)

                            // WebGL2 兼容模式兜底封面背景；原生 Metal 模式下封面与歌词完全共用同一层真实封面流体背景（零跳变、省双倍 GPU）
                            if player.stageRendererBackend != .metal {
                                FluidAlbumBackgroundView(
                                    palette: player.albumPalette,
                                    artworkImage: player.currentArtworkImage,
                                    isAnimating: !player.showLyrics && player.isPlaying && player.isAppForeground
                                )
                            }

                            // 统一全屏舞台：
                            // - Metal 模式：常驻 1.0 不透明承担原版真实封面流体背景（封面模式 30fps 跳过字形，歌词模式 120Hz 平滑淡入歌词）
                            // - WebGL2 模式：仅在歌词模式淡入显示
                            LyricStageWebView(controller: player.stage, backend: player.stageRendererBackend)
                                .frame(width: screenW, height: screenH)
                                .opacity((player.stageRendererBackend == .metal || player.showLyrics) ? 1.0 : 0.0)
                                .allowsHitTesting(player.showLyrics)
                                .animation(.easeInOut(duration: 0.28), value: player.showLyrics)

                            if PlayerLayout.shortLandscape(fullGeo.size) {
                                shortLandscapeChrome(size: fullGeo.size, safeBottom: safeBottom)
                            } else if splitLandscape {
                                // iPad 横屏 / 宽窗口左右分栏播放页（单画布全景色块流光背景 + 左栏常驻封面与完整播控 + 右栏全高 48pt 宽屏歌词）
                                ipadSplitLandscapeChrome(
                                    screenW: screenW,
                                    screenH: screenH,
                                    safeTop: safeTop,
                                    safeBottom: safeBottom
                                )
                            } else {
                                // 前景层（iPhone 与 iPad 竖屏居中可读列）：顶部抓手 + 底部固定播控 + 单一常驻封面与抬头几何层
                                ZStack(alignment: .topLeading) {
                                    // 顶部抬头空白区：沉浸隐藏态轻点可唤出播控，向下划直接走系统原生 Zoom 收起
                                    Color.clear
                                        .frame(width: screenW, height: topBarHitHeight)
                                        .contentShape(Rectangle())
                                        .onTapGesture {
                                            if controlsCurrentlyHidden {
                                                revealControlsAndResetTimer()
                                            }
                                        }

                                    // 底部固定 chrome：歌词左下翻译玻璃圆钮 / 词源胶囊 + 持久播控面板（切换封面↔歌词时纹丝不动）
                                    // 对整个可见播控区添加 .contentShape(Rectangle()) 与空点按承接，杜绝空白区域穿透误触底层歌词跳转
                                    VStack(spacing: 0) {
                                        Spacer(minLength: 0)

                                        VStack(spacing: 0) {
                                            // 仅在挂载期渲染液态玻璃翻译圆钮；收起时 0.0s Spring B (986/62) 极速淡出并卸载 .glassEffect，
                                            // 展开时延迟 0.15s Spring A (300/40) 柔和淡入（精确对齐 0x10029ac48）
                                            if player.showLyrics && isLyricOverlayMounted {
                                                lyricOverlayChrome(horizontalPad: regularPortrait ? portraitSidePad : 26)
                                                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { h in
                                                        if abs(h - lyricOverlayHeight) >= 2 {
                                                            lyricOverlayHeight = h
                                                            syncStageLayoutInsets()
                                                        }
                                                    }
                                                    .offset(y: hasSettledEntrance ? 0 : 24)
                                                    .opacity(hasSettledEntrance ? lyricOverlayAlpha : 0.0)
                                                    .allowsHitTesting(!controlsCurrentlyHidden)
                                                    .animation(.spring(duration: 0.56, bounce: 0.05), value: hasSettledEntrance)
                                            }

                                            bottomControlsPanel
                                                .frame(maxWidth: regularPortrait ? portraitColW : .infinity)
                                                .padding(.horizontal, regularPortrait ? 0 : 28)
                                                .padding(.bottom, controlsBottomPad)
                                                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { h in
                                                    if abs(h - bottomControlsHeight) >= 2 {
                                                        bottomControlsHeight = h
                                                        syncStageLayoutInsets()
                                                    }
                                                }
                                                .offset(y: hasSettledEntrance ? 0 : 34)
                                                .opacity(hasSettledEntrance ? 1.0 : 0.0)
                                                .allowsHitTesting(!controlsCurrentlyHidden)
                                                .animation(.spring(duration: 0.58, bounce: 0.05), value: hasSettledEntrance)
                                        }
                                        .contentShape(Rectangle())
                                        .onTapGesture {
                                            if !controlsCurrentlyHidden {
                                                revealControlsAndResetTimer()
                                            }
                                        }
                                        .allowsHitTesting(!controlsCurrentlyHidden)
                                    }
                                    .frame(width: screenW, height: screenH)

                                    // 单一常驻专辑封面：居中大封面 ⇄ 左上角 76pt（纯 GPU scale + position 过渡，零重影零抽搐；
                                    // 轻点切换封面/歌词，向下滑动不拦截、直接触发系统原生 Zoom 缩回底部液态玻璃条）
                                    if let track = player.currentTrack {
                                        ArtworkImageView(
                                            urlString: track.artworkUrl,
                                            preloadedImage: player.currentArtworkImage,
                                            cornerRadius: 0,
                                            bridgeBaseURL: player.bridgeBaseURL,
                                            maxPixelSize: regularPortrait ? 1024 : 640
                                        )
                                        .frame(width: largeArtSide, height: largeArtSide)
                                        .clipShape(RoundedRectangle(cornerRadius: artCornerRadius, style: .continuous))
                                        // 将阴影挂在底层几何形状上走硬件 shadowPath，避免在 1050×1050 裁剪图上触发高开销离屏阴影光栅化
                                        .background(
                                            RoundedRectangle(cornerRadius: artCornerRadius, style: .continuous)
                                                .fill(Color.black.opacity(0.24))
                                                .shadow(
                                                    color: Color.black.opacity(player.showLyrics ? 0.28 : (player.isPlaying ? 0.42 : 0.22)),
                                                    radius: player.showLyrics ? 14 : (player.isPlaying ? 22 : 14),
                                                    y: player.showLyrics ? 6 : (player.isPlaying ? 12 : 5)
                                                )
                                        )
                                        .contentShape(Rectangle())
                                        .onTapGesture {
                                            HapticsManager.shared.toggleSwitch()
                                            withAnimation(.spring(duration: 0.44, bounce: 0.04)) {
                                                player.showLyrics.toggle()
                                            }
                                        }
                                        .scaleEffect(artScale * (hasSettledEntrance ? 1.0 : 0.90), anchor: .center)
                                        .opacity(hasSettledEntrance ? 1.0 : 0.72)
                                        .position(
                                            x: player.showLyrics ? compactCenterX : largeCenterX,
                                            y: (player.showLyrics ? compactCenterY : largeCenterY) + (hasSettledEntrance ? 0 : 28)
                                        )
                                        .animation(.spring(duration: 0.44, bounce: 0.04), value: player.showLyrics)
                                        .animation(.spring(duration: 0.42, bounce: 0.14), value: player.isPlaying)
                                        .animation(.spring(duration: 0.58, bounce: 0.07), value: hasSettledEntrance)

                                        // 单一常驻歌名 + 歌手 + ★ / … 抬头行（轻点歌名/艺人弹出原版「前往艺人 / 前往专辑」液态玻璃菜单）
                                        HStack(alignment: .center, spacing: 8) {
                                            trackTitleArtistMenu(track: track, artistFontSize: 17)
                                                .scaleEffect(player.showLyrics ? 0.86 : 1.0, anchor: .leading)
                                                .frame(maxWidth: .infinity, alignment: .leading)

                                            headerAccessoryButtons(track: track)
                                        }
                                        .frame(width: metaW, height: expandedMetaH)
                                        .opacity(hasSettledEntrance ? 1.0 : 0.0)
                                        .position(x: metaCenterX, y: metaCenterY + (hasSettledEntrance ? 0 : 22))
                                        .animation(.spring(duration: 0.44, bounce: 0.04), value: player.showLyrics)
                                        .animation(.spring(duration: 0.56, bounce: 0.05), value: hasSettledEntrance)
                                    }
                                    // 顶部横条抓手置顶最前层，放大命中区（140×28pt）且不受底层手势拦截，轻点即刻平滑收回播放页
                                    topGrabberBar
                                        .position(x: screenW * 0.5, y: safeTop + 9)
                                        .zIndex(20)
                                }
                                .frame(width: screenW, height: screenH)
                            }

                            // 原版同款独立液态玻璃浮层：点击歌名/艺人时原文字纹丝不动，凭空弹出「前往艺人 / 前往专辑」浮层
                            if showTrackJumpPopover, let track = player.currentTrack {
                                let hasAlbum = !track.album.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                let popW: CGFloat = 246
                                let popH: CGFloat = hasAlbum ? 126 : 64
                                let anchorLeft: CGFloat = splitLandscape
                                    ? min(68.0, max(36.0, screenW * 0.052))
                                    : (player.showLyrics ? (compactArtLeft + compactArtSide + 14) : portraitSidePad)
                                let clampedX = min(max(16, anchorLeft), screenW - popW - 16)
                                let anchorY: CGFloat = {
                                    if splitLandscape {
                                        return min(screenH - popH - 36, max(safeTop + 80, screenH * 0.56))
                                    }
                                    if player.showLyrics {
                                        return compactHeaderInsetBottom + 8
                                    }
                                    // 封面模式：优先弹在歌名正下方，若靠底则自动翻到歌名正上方
                                    let belowY = expandedMetaY + expandedMetaH + 10
                                    if belowY + popH < screenH - safeBottom - 20 {
                                        return belowY
                                    }
                                    return max(safeTop + 44, expandedMetaY - popH - 10)
                                }()

                                ZStack(alignment: .topLeading) {
                                    Color.black.opacity(0.001)
                                        .ignoresSafeArea()
                                        .contentShape(Rectangle())
                                        .onTapGesture {
                                            withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
                                                showTrackJumpPopover = false
                                            }
                                            refreshAutoHideState()
                                        }

                                    trackJumpPopoverCard(track: track)
                                        .frame(width: popW)
                                        .offset(x: clampedX, y: anchorY)
                                        .transition(.opacity.combined(with: .scale(scale: 0.86, anchor: .topLeading)))
                                }
                                .frame(width: screenW, height: screenH)
                                .zIndex(40)
                            }

                            // 临时轻提示胶囊
                            if let banner = player.statusBanner {
                                VStack {
                                    Text(banner)
                                        .font(.caption.weight(.medium))
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 14)
                                        .padding(.vertical, 8)
                                        .glassEffect(.regular, in: .capsule)
                                        .padding(.top, safeTop + 44)
                                    Spacer()
                                }
                                .transition(.move(edge: .top).combined(with: .opacity))
                                .allowsHitTesting(false)
                            }
                        }
                        .frame(width: screenW, height: screenH)
                        .onGeometryChange(for: CGSize.self) { $0.size } action: { newSize in
                            if abs(newSize.width - currentStageSize.width) >= 1 || abs(newSize.height - currentStageSize.height) >= 1 {
                                currentStageSize = newSize
                                if isSplitLandscape {
                                    cancelAutoHideTask()
                                    areLyricControlsHidden = false
                                }
                                syncStageLayoutInsets()
                            }
                        }
                    }
                    .ignoresSafeArea()
                }
                .onAppear {
                    currentSafeTop = safeTop
                    currentSafeBottom = safeBottom
                    areLyricControlsHidden = false
                    isLyricOverlayMounted = true
                    lyricOverlayAlpha = 1.0
                    hasSettledEntrance = false
                    wireCanvasTapInteraction()
                    player.stage.setLyricsLayerVisible(player.showLyrics)
                    player.setStageVisualVisible(player.shouldStageVisualBeActive)
                    syncStageLayoutInsets()
                    refreshAutoHideState()
                    withAnimation(.spring(duration: 0.58, bounce: 0.06)) {
                        hasSettledEntrance = true
                    }
                    // 避免在 Zoom 展开动画第 1 帧查询音频路由引起掉帧
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(180))
                        guard player.isPlayerExpanded else { return }
                        player.refreshSystemVolume()
                        syncStageLayoutInsets()
                    }
                }
                .onDisappear {
                    player.setStageVisualVisible(false)
                    cancelAutoHideTask()
                    overlayUnmountTask?.cancel()
                    overlayUnmountTask = nil
                    areLyricControlsHidden = false
                    isLyricOverlayMounted = true
                    lyricOverlayAlpha = 1.0
                    hasSettledEntrance = false
                }
                .onChange(of: safeTop) { _, newTop in
                    if abs(newTop - currentSafeTop) >= 1 {
                        currentSafeTop = newTop
                        syncStageLayoutInsets()
                    }
                }
                .onChange(of: safeBottom) { _, newBot in
                    if abs(newBot - currentSafeBottom) >= 1 {
                        currentSafeBottom = newBot
                        syncStageLayoutInsets()
                    }
                }
                .onChange(of: player.showLyrics) { _, lyricsOn in
                    player.setStageVisualVisible(player.shouldStageVisualBeActive)
                    if !lyricsOn {
                        cancelAutoHideTask()
                        overlayUnmountTask?.cancel()
                        overlayUnmountTask = nil
                        areLyricControlsHidden = false
                        isLyricOverlayMounted = true
                        lyricOverlayAlpha = 1.0
                    } else {
                        revealControlsAndResetTimer()
                    }
                    syncStageLayoutInsets()
                }
                .onChange(of: player.isPlaying) { _, playing in
                    if !playing {
                        // 原版暂停立即唤出播控并取消收起计时器（0x1005c47fc）
                        revealControlsAndPauseAutoHide()
                    } else {
                        refreshAutoHideState()
                    }
                }
                .onChange(of: player.isBrowsingLyrics) { _, browsing in
                    if !browsing {
                        refreshAutoHideState()
                    }
                }
                .onChange(of: showQueueSheet) { _, open in
                    if open { revealControlsAndPauseAutoHide() } else { refreshAutoHideState() }
                }
                .onChange(of: showManualGlowSheet) { _, open in
                    if open { revealControlsAndPauseAutoHide() } else { refreshAutoHideState() }
                }
                .onChange(of: areLyricControlsHidden) { _, _ in
                    syncStageLayoutInsets()
                }
                #if os(iOS)
                .onReceive(NotificationCenter.default.publisher(for: UIAccessibility.voiceOverStatusDidChangeNotification)) { _ in
                    // 原版 VoiceOver 守卫（0x1005c5388）：旁白开启时永不隐藏播控
                    if LumiaPlatform.isVoiceOverRunning {
                        revealControlsAndPauseAutoHide()
                    } else {
                        refreshAutoHideState()
                    }
                }
                #endif
                .sheet(isPresented: $showQueueSheet) {
                    QueueSheetView()
                        #if os(iOS)
                        .preferredColorScheme(.dark)
                        #endif
                }
                .sheet(isPresented: $showManualGlowSheet) {
                    ManualGlowEditorSheet()
                        #if os(iOS)
                        .preferredColorScheme(.dark)
                        #endif
                }
                .sheet(isPresented: $showAddToPlaylistSheet) {
                    if let cur = player.currentTrack {
                        AddToPlaylistSheet(
                            tracks: [cur],
                            suggestedKind: cur.isPodcastEpisode ? .podcast : .music
                        )
                    }
                }
                .sheet(isPresented: $showPodcastNotesSheet) {
                    if let cur = player.currentTrack {
                        PodcastEpisodeNotesSheet(episode: cur)
                    }
                }
        }
        // iOS 在独立 fullScreenCover 内锁定暗色以适配白色状态栏；
        // macOS 严禁在主窗口子视图使用 .preferredColorScheme(.dark)，否则会向上污染整个 NSWindow 与侧边栏/菜单外观且退出后卡黑，
        // 仅向下注入 .environment(\.colorScheme, .dark) 即可完全隔离。
        #if os(iOS)
        .preferredColorScheme(.dark)
        #else
        .environment(\.colorScheme, .dark)
        #endif
    }

    // MARK: - 顶部下拉抓手（原版紧贴状态栏下方）

    var topGrabberBar: some View {
        Button {
            HapticsManager.shared.sheetDismiss()
            dismissWithFluidAnimation()
        } label: {
            Capsule()
                .fill(Color.white.opacity(0.42))
                .frame(width: 38, height: 4.5)
                .frame(width: 140, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(AppleMusicPressScaleStyle())
        .accessibilityLabel("收回播放页")
    }


    // MARK: - 歌词区左下角悬浮原生液态玻璃翻译开关（保留原版图 1 液态玻璃圆钮，自动隐藏时同步淡出）

    func lyricOverlayChrome(horizontalPad: CGFloat) -> some View {
        VStack(spacing: 8) {
            if let err = player.stageErrorCode {
                Text("歌词舞台异常：\(err)")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .glassEffect(.regular.tint(.orange.opacity(0.55)), in: .capsule)
            }
            HStack {
                Button {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
                        player.toggleTranslation()
                    }
                    revealControlsAndResetTimer()
                } label: {
                    ZStack {
                        if player.showTranslation {
                            Circle()
                                .fill(Color.white.opacity(0.90))
                        }
                        Image(systemName: "translate")
                            .font(.system(size: 16.5, weight: .medium))
                            .foregroundStyle(player.showTranslation ? Color.black.opacity(0.74) : Color.white)
                    }
                    .frame(width: 38, height: 38)
                    .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .glassEffect(.clear.interactive(), in: .circle)
                .accessibilityLabel("切换歌词翻译")

                Spacer()

                if !player.lyricSourceLabel.isEmpty {
                    Text(player.lyricSourceLabel)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white.opacity(0.78))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(
                            Capsule()
                                .fill(Color.white.opacity(0.13))
                                .overlay(
                                    Capsule()
                                        .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.5)
                                )
                        )
                }
            }
            .padding(.horizontal, horizontalPad)
            .padding(.bottom, 22)
        }
        .frame(maxWidth: .infinity)
    }


    // MARK: - 自动隐藏 / 全屏底部热区唤出 / 松手速度显隐（1:1 复刻 Apple Music iOS 26.1）

    func wireCanvasTapInteraction() {
        // WebGL2 兼容回调（Metal 模式下优先走下方的 onBottomTapRevealControls 与 onWindowInteraction）
        player.stage.onCanvasTap = {
            if controlsCurrentlyHidden {
                revealControlsAndResetTimer()
            } else if player.showLyrics && player.isPlaying {
                refreshAutoHideState()
            }
        }
        // 原版全屏底部播控原占位热区轻点（0x9819cc）：仅唤出播控并重启 4.0s 倒计时，绝不误触底下歌词
        player.stage.onBottomTapRevealControls = {
            revealControlsAndResetTimer()
        }
        // 原版全局窗口触屏顺延（WindowDidReceiveEvent 0x1005d5950）：仅在播控可见态顺延 4.0s 倒计时
        player.stage.onWindowInteraction = {
            if player.showLyrics && !controlsCurrentlyHidden && player.isPlaying {
                refreshAutoHideState()
            }
        }
        // 原版松手滚动速度触发显隐（scrollViewWillEndDragging 0x997d28）：上滑收起 / 下滑唤出 / 慢拖停稳不变
        // iPad 横屏左右分栏下左栏常驻播控，无需跟随右侧歌词滚动显隐
        player.stage.onScrollControlsVisibilityChanged = { shouldHide in
            guard player.isPlayerExpanded, player.showLyrics, !isSplitLandscape else { return }
            if shouldHide {
                hideControlsForLyrics()
            } else {
                revealControlsAndResetTimer()
            }
        }
    }

    func setLyricControlsHidden(_ hidden: Bool) {
        if hidden && LumiaPlatform.isVoiceOverRunning { return }
        guard areLyricControlsHidden != hidden else { return }

        overlayUnmountTask?.cancel()
        overlayUnmountTask = nil

        areLyricControlsHidden = hidden
        if hidden {
            // 收起时翻译玻璃圆钮与词源胶囊 0.0s 沿 Spring B (986/62) 极速淡出，220ms 后卸载视图停止 .glassEffect 背景回读
            withAnimation(Self.appleControlsSpringB) {
                lyricOverlayAlpha = 0.0
            }
            overlayUnmountTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(220))
                guard !Task.isCancelled, areLyricControlsHidden else { return }
                isLyricOverlayMounted = false
            }
        } else {
            // 展开时先挂载于 alpha=0，再严格延迟 0.15s 沿 Spring A (300/40) 柔和淡入（0x10029ad74），避免同帧合批跳过淡入
            if !isLyricOverlayMounted {
                lyricOverlayAlpha = 0.0
                isLyricOverlayMounted = true
                overlayUnmountTask = Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(150))
                    guard !Task.isCancelled, !areLyricControlsHidden else { return }
                    withAnimation(Self.appleControlsSpringA) {
                        lyricOverlayAlpha = 1.0
                    }
                }
            } else {
                withAnimation(Self.appleControlsSpringA.delay(0.15)) {
                    lyricOverlayAlpha = 1.0
                }
            }
        }
        syncStageLayoutInsets()
    }

    func hideControlsForLyrics() {
        cancelAutoHideTask()
        setLyricControlsHidden(true)
    }

    func revealControlsAndResetTimer() {
        cancelAutoHideTask()
        setLyricControlsHidden(false)
        refreshAutoHideState()
    }

    func revealControlsAndPauseAutoHide() {
        cancelAutoHideTask()
        setLyricControlsHidden(false)
    }

    func refreshAutoHideState() {
        cancelAutoHideTask()
        guard !isSplitLandscape,
              player.isPlayerExpanded,
              player.showLyrics,
              player.isPlaying,
              !isScrubbing,
              !player.isBrowsingLyrics,
              !showQueueSheet,
              !showManualGlowSheet,
              !LumiaPlatform.isVoiceOverRunning else {
            return
        }

        autoHideTask = Task {
            try? await Task.sleep(for: .seconds(4.0))
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard player.isPlayerExpanded,
                      player.showLyrics,
                      player.isPlaying,
                      !isScrubbing,
                      !player.isBrowsingLyrics,
                      !showQueueSheet,
                      !showManualGlowSheet,
                      !LumiaPlatform.isVoiceOverRunning else { return }
                setLyricControlsHidden(true)
            }
        }
    }

    func cancelAutoHideTask() {
        autoHideTask?.cancel()
        autoHideTask = nil
    }

    func dismissWithFluidAnimation() {
        cancelAutoHideTask()
        overlayUnmountTask?.cancel()
        overlayUnmountTask = nil
        // 直接交由 iOS 26 原生 .navigationTransition(.zoom) 执行 120Hz 液态玻璃卡片缩回动画
        onDismiss()
    }

    func syncStageLayoutInsets() {
        if isSplitLandscape {
            let screenW = currentStageSize.width
            let compact = PlayerLayout.shortLandscape(currentStageSize)
            let rightMargin = compact ? min(62, screenW * 0.07) : min(104, max(78, screenW * 0.075))
            let leftInset = PlayerLayout.lyricStart(currentStageSize)
            let topInset = max(36.0, currentSafeTop + 22.0)
            let bottomInset = max(62.0, currentSafeBottom + 48.0)
            player.updateStageInsets(
                top: topInset,
                bottom: bottomInset,
                left: leftInset,
                right: rightMargin,
                widescreen: !compact
            )
            player.stage.updateFullscreenControlsState(
                isHidden: false,
                bottomTapAreaHeight: 0
            )
            return
        }

        // 顶部严格对齐确定性的 76×76 紧凑抬头下缘（永不因模式切换或播控显隐跳变导致歌词锚点乱跳）；
        // 底部边罩在 Metal 侧沿 Spring A (300/40) 120Hz 平滑过渡（收起延迟 0.10s / 展开 0.0s）
        let topInset = max(120, compactHeaderInsetBottom)
        let controlsPad = max(12, currentSafeBottom + 4)
        let overlayH = (player.showLyrics && isLyricOverlayMounted) ? lyricOverlayHeight : 0
        let protectedBottomHeight = bottomControlsHeight + overlayH
        let bottomInset: CGFloat = controlsCurrentlyHidden
            ? max(24, currentSafeBottom + 16)
            : max(290, protectedBottomHeight + 6)
        let sideInset: CGFloat = isRegularPortrait
            ? max(24.0, (currentStageSize.width - min(620.0, currentStageSize.width - 96.0)) * 0.5)
            : 0.0
        player.updateStageInsets(
            top: topInset,
            bottom: bottomInset,
            left: sideInset,
            right: sideInset,
            widescreen: isRegularPortrait
        )
        // 同步底部播控保护区 / 全屏唤出热区高度：可见态完整覆盖翻译圆钮、词源胶囊与全部播控空白区，杜绝点击穿透
        player.stage.updateFullscreenControlsState(
            isHidden: controlsCurrentlyHidden,
            bottomTapAreaHeight: Double(controlsCurrentlyHidden ? (bottomControlsHeight + controlsPad) : protectedBottomHeight)
        )
    }
}
