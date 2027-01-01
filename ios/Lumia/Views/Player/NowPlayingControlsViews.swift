import AVFoundation
import SwiftUI


/// 全屏播放页播控面板、iPad 分栏布局与顶部操作菜单
extension NowPlayingSheetView {
    // MARK: - iPad 横屏 / 宽窗口左右分栏播放页（单画布全景色块流光背景 + 左栏常驻播控 + 右栏全高宽屏歌词）

    func shortLandscapeChrome(size: CGSize, safeBottom: CGFloat) -> some View {
        let start = PlayerLayout.lyricStart(size)
        let width = PlayerLayout.controlsWidth(size.width)
        let pad = min(62, size.width * 0.07)
        let art = max(1, min(size.height - 74, size.width - start - pad))
        return ZStack(alignment: .topLeading) {
            topGrabberBar
                .position(x: size.width / 2, y: 16)
            VStack(spacing: 8) {
                if let track = player.currentTrack {
                    HStack(spacing: 4) {
                        trackTitleArtistMenu(track: track, artistFontSize: 14)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        headerAccessoryButtons(track: track)
                    }
                }
                bottomControlsPanel
            }
            .frame(width: width)
            .position(x: pad + width / 2, y: (size.height + 28 - safeBottom) / 2)
            if !player.showLyrics, let track = player.currentTrack {
                ArtworkImageView(urlString: track.artworkUrl, preloadedImage: player.currentArtworkImage,
                                 cornerRadius: 12, bridgeBaseURL: player.bridgeBaseURL, maxPixelSize: 640)
                    .frame(width: art, height: art)
                    .position(x: (start + size.width - pad) / 2, y: size.height / 2)
                    .onTapGesture { player.showLyrics = true }
            }
        }
        .frame(width: size.width, height: size.height)
    }

    @ViewBuilder
    func ipadSplitLandscapeChrome(
        screenW: CGFloat,
        screenH: CGFloat,
        safeTop: CGFloat,
        safeBottom: CGFloat
    ) -> some View {
        let leftMargin = min(68.0, max(36.0, screenW * 0.052))
        let colW = min(430.0, max(330.0, screenW * 0.365))
        let coverOnlyColW = min(460.0, max(360.0, screenW * 0.40))
        let activeColW = player.showLyrics ? colW : coverOnlyColW
        let verticalBudget = screenH - safeTop - safeBottom - 54.0
        #if os(macOS)
        let macTopOffset: CGFloat = 24.0
        let artSide = min(activeColW, max(1.0, verticalBudget - 318.0))
        let colCenterY = safeTop + 26.0 + macTopOffset + (screenH - safeTop - safeBottom - 36.0 - macTopOffset) * 0.5
        #else
        let artSide = min(activeColW, max(1.0, verticalBudget - 300.0))
        let colCenterY = safeTop + 26.0 + (screenH - safeTop - safeBottom - 36.0) * 0.5
        #endif
        let artScale: CGFloat = player.isPlaying ? 1.0 : 0.90
        let leftColCenterX = player.showLyrics ? (leftMargin + colW * 0.5) : (screenW * 0.5)

        ZStack(alignment: .topLeading) {
            #if os(iOS)
            // 顶部居中收起抓手
            topGrabberBar
                .position(x: screenW * 0.5, y: max(18, safeTop + 12))
                .zIndex(20)
            #else
            // macOS 窗口内沉浸播放页：左上角独立留白区收起按钮（与封面完全零重叠，同步支持 Esc / ⌘L 收起）
            Button {
                HapticsManager.shared.sheetDismiss()
                dismissWithFluidAnimation()
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.9))
                    .frame(width: 32, height: 32)
                    .background(Circle().fill(Color.white.opacity(0.14)))
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.6))
                    .contentShape(Circle())
            }
            .buttonStyle(AppleMusicPressScaleStyle())
            .help("收起播放页 (Esc)")
            .position(x: max(30, leftMargin - 20), y: max(28, safeTop + 24))
            .zIndex(20)
            #endif

            // 左侧（纯封面模式自动平滑居中）：大封面 + 歌名歌手 + 进度条 + 完整 5 键播控 + 音量条 + AirPlay 路由
            VStack(spacing: 0) {
                if let track = player.currentTrack {
                    ArtworkImageView(
                        urlString: track.artworkUrl,
                        preloadedImage: player.currentArtworkImage,
                        cornerRadius: 0,
                        bridgeBaseURL: player.bridgeBaseURL,
                        maxPixelSize: 1024
                    )
                    .frame(width: artSide, height: artSide)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .background(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(Color.black.opacity(0.24))
                            .shadow(
                                color: Color.black.opacity(player.isPlaying ? 0.42 : 0.24),
                                radius: player.isPlaying ? 26 : 16,
                                y: player.isPlaying ? 14 : 6
                            )
                    )
                    .scaleEffect(artScale * (hasSettledEntrance ? 1.0 : 0.92), anchor: .center)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        HapticsManager.shared.toggleSwitch()
                        withAnimation(.spring(duration: 0.46, bounce: 0.05)) {
                            player.showLyrics.toggle()
                        }
                    }
                    .animation(.spring(duration: 0.42, bounce: 0.14), value: player.isPlaying)

                    HStack(alignment: .center, spacing: 10) {
                        trackTitleArtistMenu(track: track, artistFontSize: 16.5)
                            .frame(maxWidth: .infinity, alignment: .leading)

                        headerAccessoryButtons(track: track)
                    }
                    .padding(.top, 22)
                }

                NowPlayingProgressScrubber(
                    isScrubbing: $isScrubbing,
                    isVisible: true,
                    onInteractionBegan: {},
                    onInteractionEnded: {}
                )
                .padding(.top, 14)

                // iPad 宽屏完整 5 键播控：随机 / 上一首 / 播放暂停 / 下一首 / 循环
                let isPodcast = player.currentTrack?.isPodcastEpisode == true
                HStack(spacing: 0) {
                    if isPodcast {
                        Menu {
                            ForEach([Float(0.75), 1.0, 1.25, 1.5, 1.75, 2.0], id: \.self) { rate in
                                Button {
                                    player.setPlaybackRate(rate)
                                } label: {
                                    HStack {
                                        Text(String(format: "%.2g×", rate))
                                        if abs(player.playbackRate - rate) < 0.02 {
                                            Image(systemName: "checkmark")
                                        }
                                    }
                                }
                            }
                        } label: {
                            Text(String(format: "%.2g×", player.playbackRate))
                                .font(.system(size: 14, weight: .bold).monospacedDigit())
                                .foregroundStyle(.white)
                                .frame(width: 44, height: 40)
                        }
                        .accessibilityLabel("播放倍速")
                    } else {
                        AppleMusicCleanIconButton(
                            systemImage: "shuffle",
                            iconFont: .system(size: 17, weight: .semibold),
                            foreground: player.isShuffled ? .white : .white.opacity(0.56),
                            hitSize: 40,
                            isSolidPillActive: player.isShuffled
                        ) {
                            HapticsManager.shared.transportTap(isPrimary: false)
                            player.toggleShuffle()
                        }
                        .hoverEffect(.highlight)
                        .help(player.isShuffled ? "关闭随机播放" : "开启随机播放")
                        .accessibilityLabel(player.isShuffled ? "关闭随机播放" : "开启随机播放")
                    }

                    Spacer(minLength: 8)

                    AppleMusicCleanIconButton(
                        systemImage: isPodcast ? "gobackward.15" : "backward.fill",
                        iconFont: .system(size: isPodcast ? 25 : 28, weight: .semibold),
                        foreground: .white,
                        hitSize: 50
                    ) {
                        HapticsManager.shared.transportTap(isPrimary: false)
                        if isPodcast {
                            player.skipBackward(seconds: 15)
                        } else {
                            player.previousTrack()
                        }
                    }
                    .hoverEffect(.highlight)
                    .help(isPodcast ? "快退 15 秒" : "上一首 (⌘←)")
                    .accessibilityLabel(isPodcast ? "快退 15 秒" : "上一首")

                    Spacer(minLength: 8)

                    AppleMusicCleanIconButton(
                        systemImage: player.isPlaying ? "pause.fill" : "play.fill",
                        iconFont: .system(size: 38, weight: .bold),
                        foreground: .white,
                        hitSize: 60
                    ) {
                        HapticsManager.shared.transportTap(isPrimary: true)
                        player.togglePlayPause()
                    }
                    .hoverEffect(.highlight)
                    .help(player.isPlaying ? "暂停 (Space)" : "播放 (Space)")
                    .accessibilityLabel(player.isPlaying ? "暂停" : "播放")

                    Spacer(minLength: 8)

                    AppleMusicCleanIconButton(
                        systemImage: isPodcast ? "goforward.30" : "forward.fill",
                        iconFont: .system(size: isPodcast ? 25 : 28, weight: .semibold),
                        foreground: .white,
                        hitSize: 50
                    ) {
                        HapticsManager.shared.transportTap(isPrimary: false)
                        if isPodcast {
                            player.skipForward(seconds: 30)
                        } else {
                            player.nextTrack()
                        }
                    }
                    .hoverEffect(.highlight)
                    .help(isPodcast ? "快进 30 秒" : "下一首 (⌘→)")
                    .accessibilityLabel(isPodcast ? "快进 30 秒" : "下一首")

                    Spacer(minLength: 8)

                    if isPodcast {
                        AppleMusicCleanIconButton(
                            systemImage: "doc.text",
                            iconFont: .system(size: 17, weight: .semibold),
                            foreground: .white.opacity(0.86),
                            hitSize: 40
                        ) {
                            showPodcastNotesSheet = true
                        }
                        .hoverEffect(.highlight)
                        .help("节目简介")
                        .accessibilityLabel("节目简介")
                    } else {
                        AppleMusicCleanIconButton(
                            systemImage: player.repeatMode == .one ? "repeat.1" : "repeat",
                            iconFont: .system(size: 17, weight: .semibold),
                            foreground: player.repeatMode == .off ? .white.opacity(0.56) : .white,
                            hitSize: 40,
                            isSolidPillActive: player.repeatMode != .off
                        ) {
                            HapticsManager.shared.transportTap(isPrimary: false)
                            player.cycleRepeatMode()
                        }
                        .hoverEffect(.highlight)
                        .help("切换循环模式")
                        .accessibilityLabel("切换循环模式")
                    }
                }
                .padding(.top, 18)

                volumeControlBar
                    .padding(.top, 20)

                // 左下角 AirPlay 音频输出路由行
                HStack(spacing: 8) {
                    AirPlayCleanButton(hitSize: 34)
                    Text(player.audioRouteName)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.white.opacity(0.68))
                        .lineLimit(1)
                    Spacer()
                }
                .padding(.top, 14)
            }
            .frame(width: activeColW)
            .background(Color.clear.contentShape(Rectangle()))
            .opacity(hasSettledEntrance ? 1.0 : 0.0)
            .position(x: leftColCenterX, y: colCenterY + (hasSettledEntrance ? 0 : 20))
            .animation(.spring(duration: 0.46, bounce: 0.05), value: player.showLyrics)
            .animation(.spring(duration: 0.56, bounce: 0.06), value: hasSettledEntrance)

            // 右上角悬浮圆形快捷按钮（歌词模式：仅保留简洁译文开关，更多选项统一收纳在封面下方「…」菜单）
            if player.showLyrics {
                Button {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
                        player.toggleTranslation()
                    }
                } label: {
                    ZStack {
                        if player.showTranslation {
                            Circle()
                                .fill(Color.white.opacity(0.92))
                        }
                        Image(systemName: "translate")
                            .font(.system(size: 17, weight: .medium))
                            .foregroundStyle(player.showTranslation ? Color.black.opacity(0.76) : Color.white)
                    }
                    .frame(width: 42, height: 42)
                    .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .glassEffect(.clear.interactive(), in: .circle)
                .hoverEffect(.highlight)
                .help(player.showTranslation ? "隐藏歌词翻译" : "显示歌词翻译")
                .accessibilityLabel("切换歌词翻译")
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                .padding(.top, max(32, safeTop + 28))
                .padding(.trailing, 32)
                .opacity(hasSettledEntrance ? 1.0 : 0.0)
                .transition(.opacity.combined(with: .scale(scale: 0.92)))
                .animation(.spring(duration: 0.36, bounce: 0.04), value: player.showLyrics)
            }

            // 右下角悬浮功能键（词源标识 + 歌词开关 + 待播队列）
            HStack(spacing: 14) {
                if player.showLyrics, !player.lyricSourceLabel.isEmpty {
                    Text(player.lyricSourceLabel)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white.opacity(0.72))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(
                            Capsule()
                                .fill(Color.white.opacity(0.12))
                                .overlay(
                                    Capsule()
                                        .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.5)
                                )
                        )
                }

                AppleMusicCleanIconButton(
                    systemImage: "quote.bubble.fill",
                    iconFont: .system(size: 19, weight: .medium),
                    foreground: .white.opacity(0.86),
                    hitSize: 44,
                    isSolidPillActive: player.showLyrics
                ) {
                    HapticsManager.shared.toggleSwitch()
                    withAnimation(.spring(duration: 0.46, bounce: 0.05)) {
                        player.showLyrics.toggle()
                    }
                }
                .hoverEffect(.highlight)
                .help(player.showLyrics ? "隐藏逐字歌词" : "显示逐字歌词")
                .accessibilityLabel(player.showLyrics ? "隐藏歌词" : "显示歌词")

                AppleMusicCleanIconButton(
                    systemImage: "list.bullet",
                    iconFont: .system(size: 20, weight: .medium),
                    foreground: .white.opacity(0.86),
                    hitSize: 44,
                    badgeImage: player.isShuffled ? "shuffle" : nil
                ) {
                    HapticsManager.shared.toggleSwitch()
                    showQueueSheet = true
                }
                .hoverEffect(.highlight)
                .help("待播队列")
                .accessibilityLabel("待播队列")
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            .padding(.trailing, 32)
            .padding(.bottom, max(24, safeBottom + 18))
            .opacity(hasSettledEntrance ? 1.0 : 0.0)
            .animation(.spring(duration: 0.56, bounce: 0.05), value: hasSettledEntrance)
        }
        .frame(width: screenW, height: screenH)
    }


    // MARK: - 顶部右侧 ☆ 收藏 & … 菜单（干净无圈图标，菜单内置「手动长音特效」）

    @ViewBuilder
    func trackOptionsMenuContent(track: TrackItem) -> some View {
        let scriptAction = player.chineseScriptToggleAction(for: track)
        let activeSourcePref = player.lyricSourcePref(for: track)

        Section {
            LocalLibraryAction(track: track)
            Button {
                showAddToPlaylistSheet = true
            } label: {
                Label("添加到播放列表...", systemImage: "text.badge.plus")
            }
            if !track.isLocalAudioFile {
                if downloads.isDownloaded(track) {
                    Button(role: .destructive) {
                        downloads.deleteRecord(recordId: track.canonicalKey)
                        player.showTransientBanner("已移除本地离线缓存")
                    } label: {
                        Label("已离线下载（点击移除缓存）", systemImage: "arrow.down.circle.fill")
                    }
                } else {
                    Button {
                        player.enqueueBatchDownload([track], sourceGroupTitle: track.podcastShowName ?? track.album)
                    } label: {
                        Label("下载到本地离线播放", systemImage: "arrow.down.circle")
                    }
                }
            }
            if track.isPodcastEpisode {
                Button {
                    showPodcastNotesSheet = true
                } label: {
                    Label("查看节目简介", systemImage: "doc.text")
                }
                Button {
                    player.previousTrack()
                } label: {
                    Label("上一集", systemImage: "backward.end")
                }
                Button {
                    player.nextTrack()
                } label: {
                    Label("下一集", systemImage: "forward.end")
                }
            }
            Picker(
                selection: Binding(
                    get: { player.playbackRate },
                    set: { player.setPlaybackRate($0) }
                )
            ) {
                ForEach([Float(0.75), 1.0, 1.25, 1.5, 1.75, 2.0], id: \.self) { rate in
                    Text(String(format: "%.2g×", rate)).tag(rate)
                }
            } label: {
                Label("播放倍速（\(String(format: "%.2g×", player.playbackRate))）", systemImage: "speedometer")
            }
            .pickerStyle(.menu)
            Button {
                showManualGlowSheet = true
            } label: {
                Label("手动长音特效...", systemImage: "sparkles")
            }

            if let scriptAction {
                Button {
                    player.setChineseScriptMode(scriptAction.targetMode, for: track)
                    revealControlsAndResetTimer()
                } label: {
                    Label(scriptAction.title, systemImage: "character.textbox")
                }
            }
        }

        Section {
            Picker(
                selection: Binding(
                    get: { activeSourcePref },
                    set: { player.setLyricSourcePref($0, for: track) }
                )
            ) {
                ForEach(LyricSourcePref.allCases) { pref in
                    Text(pref.label).tag(pref)
                }
            } label: {
                Label("本曲词源（\(activeSourcePref.shortLabel)）", systemImage: "text.quote")
            }
            .pickerStyle(.menu)

            Button {
                player.fetchLyricsForTrack(track, force: true)
            } label: {
                Label("重新强制匹配歌词", systemImage: "arrow.clockwise")
            }

            Button {
                player.toggleTranslation()
            } label: {
                Label(player.showTranslation ? "隐藏歌词翻译" : "显示歌词翻译", systemImage: "translate")
            }

            #if os(macOS)
            Picker(
                selection: Binding(
                    get: { player.macLyricFontSize },
                    set: { player.setMacLyricFontSize($0) }
                )
            ) {
                ForEach(MacLyricFontSize.allCases) { size in
                    Text(size.label).tag(size)
                }
            } label: {
                Label("逐字歌词字号（\(player.macLyricFontSize.shortLabel)）", systemImage: "textformat.size")
            }
            .pickerStyle(.menu)
            #endif
        }

        Section {
            Button {
                jumpToArtistAndDismiss(track, fromSystemMenu: true)
            } label: {
                Label(
                    track.backend == "bilibili"
                        ? "查看 UP 主 · \(player.displayArtist(for: track))"
                        : "前往艺人 · \(player.displayArtist(for: track))",
                    systemImage: track.backend == "bilibili" ? "person.crop.circle" : "music.mic"
                )
            }

            if track.backend == "bilibili" {
                Button {
                    jumpToAlbumAndDismiss(track, fromSystemMenu: true)
                } label: {
                    Label("查看分集 / 合集", systemImage: "list.bullet.rectangle")
                }
            } else if !track.album.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Button {
                    jumpToAlbumAndDismiss(track, fromSystemMenu: true)
                } label: {
                    Label("前往专辑 · \(track.album)", systemImage: "square.stack")
                }
            }
        }

        Section {
            Button {
                dismissWithFluidAnimation()
            } label: {
                Label("收起到主界面", systemImage: "chevron.down")
            }
        }
    }

    /// 立刻把目标艺人页加入预取队列并平滑收起播放页，收起瞬间无缝推入艺人页
    func jumpToArtistAndDismiss(_ track: TrackItem, fromSystemMenu: Bool = false) {
        showTrackJumpPopover = false
        if fromSystemMenu {
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(90))
                guard !Task.isCancelled, player.isPlayerExpanded else { return }
                player.navigateToArtist(from: track)
                dismissWithFluidAnimation()
            }
        } else {
            player.navigateToArtist(from: track)
            dismissWithFluidAnimation()
        }
    }

    /// 立刻把目标专辑页加入预取队列并平滑收起播放页，收起瞬间无缝推入专辑页
    func jumpToAlbumAndDismiss(_ track: TrackItem, fromSystemMenu: Bool = false) {
        showTrackJumpPopover = false
        if fromSystemMenu {
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(90))
                guard !Task.isCancelled, player.isPlayerExpanded else { return }
                player.navigateToAlbum(from: track)
                dismissWithFluidAnimation()
            }
        } else {
            player.navigateToAlbum(from: track)
            dismissWithFluidAnimation()
        }
    }

    /// 原版同款：点击歌名 / 艺人时原文字保持原地不动，凭空在下方弹出液态玻璃浮层（对照录屏 2）
    func trackTitleArtistMenu(track: TrackItem, artistFontSize: CGFloat) -> some View {
        let titleText = player.displayTitle(for: track)
        let artistText = player.displayArtist(for: track)

        return Button {
            HapticsManager.shared.toggleSwitch()
            withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
                showTrackJumpPopover.toggle()
            }
            if showTrackJumpPopover {
                revealControlsAndPauseAutoHide()
            } else {
                refreshAutoHideState()
            }
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(titleText)
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text(artistText)
                    .font(.system(size: artistFontSize))
                    .foregroundStyle(.white.opacity(0.70))
                    .lineLimit(1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// 凭空弹出的独立液态玻璃卡片（含副标题艺人名 / 专辑名）
    func trackJumpPopoverCard(track: TrackItem) -> some View {
        let artistText = player.displayArtist(for: track)
        let albumText = track.album.trimmingCharacters(in: .whitespacesAndNewlines)

        return VStack(spacing: 0) {
            Button {
                jumpToArtistAndDismiss(track)
            } label: {
                HStack(spacing: 14) {
                    Image(systemName: "music.mic")
                        .font(.system(size: 19, weight: .medium))
                        .foregroundStyle(.white.opacity(0.92))
                        .frame(width: 24)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("前往艺人")
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(.white)
                        Text(artistText)
                            .font(.system(size: 13))
                            .foregroundStyle(.white.opacity(0.62))
                            .lineLimit(1)
                    }
                    Spacer()
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 14)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if track.backend == "bilibili" || !albumText.isEmpty {
                Divider()
                    .overlay(Color.white.opacity(0.14))
                    .padding(.leading, 56)

                Button {
                    jumpToAlbumAndDismiss(track)
                } label: {
                    HStack(spacing: 14) {
                        Image(systemName: track.backend == "bilibili" ? "list.bullet.rectangle" : "square.stack")
                            .font(.system(size: 19, weight: .medium))
                            .foregroundStyle(.white.opacity(0.92))
                            .frame(width: 24)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(track.backend == "bilibili" ? "查看分集 / 合集" : "前往专辑")
                                .font(.system(size: 16, weight: .medium))
                                .foregroundStyle(.white)
                            Text(track.backend == "bilibili" ? track.rawId : albumText)
                                .font(.system(size: 13))
                                .foregroundStyle(.white.opacity(0.62))
                                .lineLimit(1)
                        }
                        Spacer()
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 14)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .fill(Color.black.opacity(0.26))
        )
        .glassEffect(.regular.interactive(), in: RoundedRectangle(cornerRadius: 26, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .strokeBorder(Color.white.opacity(0.20), lineWidth: 0.7)
        )
        .shadow(color: .black.opacity(0.32), radius: 22, y: 12)
    }

    func headerAccessoryButtons(track: TrackItem) -> some View {
        let fav = player.isTrackFavorite(track)
        return HStack(spacing: 4) {
            AppleMusicCleanIconButton(
                systemImage: fav ? "star.fill" : "star",
                iconFont: .system(size: 19, weight: .medium),
                foreground: fav ? .white : .white.opacity(0.86),
                hitSize: 38
            ) {
                _ = player.toggleTrackFavorite(track)
                revealControlsAndResetTimer()
            }
            .hoverEffect(.highlight)
            .help(fav ? "取消喜欢" : "喜欢")
            .accessibilityLabel(fav ? "取消喜欢" : "喜欢")

            Menu {
                trackOptionsMenuContent(track: track)
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.88))
                    .frame(width: 38, height: 38)
                    .contentShape(Rectangle())
            }
            .hoverEffect(.highlight)
            .help("更多选项")
            .accessibilityLabel("更多选项")
        }
    }

    // MARK: - 底部播控区（严格对齐原版比例与 4 层视差瀑布显隐动画：1.0× / 0.6× / 0.4× / 0.2×）

    var bottomControlsPanel: some View {
        let compact = PlayerLayout.shortLandscape(currentStageSize)
        let hidden = controlsCurrentlyHidden
        let travelY = controlsCollapseTravelY
        let alphaSpring = hidden ? Self.appleControlsSpringB : Self.appleControlsSpringA

        return VStack(spacing: 0) {
            // Tier 1 (1.0× ΔY): 独立子视图进度条（像素级对齐原版 Apple Music 纵向比例：进度条居中 ~64% 屏高）
            NowPlayingProgressScrubber(
                isScrubbing: $isScrubbing,
                isVisible: !hidden,
                onInteractionBegan: { cancelAutoHideTask() },
                onInteractionEnded: { refreshAutoHideState() }
            )
            .offset(y: hidden ? travelY * 1.0 : 0)
            .animation(Self.appleControlsSpringA, value: hidden)
            .opacity(hidden ? 0.0 : 1.0)
            .animation(alphaSpring, value: hidden)

            // Tier 2 (0.6× ΔY): 歌曲模式为上一首/播放暂停/下一首；播客模式为快退15s/播放暂停/快进30s
            let isPodcast = player.currentTrack?.isPodcastEpisode == true
            HStack(spacing: compact ? 32 : 52) {
                AppleMusicCleanIconButton(
                    systemImage: isPodcast ? "gobackward.15" : "backward.fill",
                    iconFont: .system(size: isPodcast ? 27 : 29, weight: .semibold),
                    foreground: .white,
                    hitSize: 54
                ) {
                    HapticsManager.shared.transportTap(isPrimary: false)
                    if isPodcast {
                        player.skipBackward(seconds: 15)
                    } else {
                        player.previousTrack()
                    }
                    revealControlsAndResetTimer()
                }
                .accessibilityLabel(isPodcast ? "快退 15 秒" : "上一首")

                AppleMusicCleanIconButton(
                    systemImage: player.isPlaying ? "pause.fill" : "play.fill",
                    iconFont: .system(size: 40, weight: .bold),
                    foreground: .white,
                    hitSize: 64
                ) {
                    HapticsManager.shared.transportTap(isPrimary: true)
                    player.togglePlayPause()
                    revealControlsAndResetTimer()
                }
                .accessibilityLabel(player.isPlaying ? "暂停" : "播放")

                AppleMusicCleanIconButton(
                    systemImage: isPodcast ? "goforward.30" : "forward.fill",
                    iconFont: .system(size: isPodcast ? 27 : 29, weight: .semibold),
                    foreground: .white,
                    hitSize: 54
                ) {
                    HapticsManager.shared.transportTap(isPrimary: false)
                    if isPodcast {
                        player.skipForward(seconds: 30)
                    } else {
                        player.nextTrack()
                    }
                    revealControlsAndResetTimer()
                }
                .accessibilityLabel(isPodcast ? "快进 30 秒" : "下一首")
            }
            .padding(.top, compact ? 4 : 22)
            .offset(y: hidden ? travelY * 0.6 : 0)
            .animation(Self.appleControlsSpringA, value: hidden)
            .opacity(hidden ? 0.0 : 1.0)
            .animation(alphaSpring, value: hidden)

            // Tier 3 (0.4× ΔY): 音量条
            volumeControlBar
                .padding(.top, compact ? 4 : 30)
                .offset(y: hidden ? travelY * 0.4 : 0)
                .animation(Self.appleControlsSpringA, value: hidden)
                .opacity(hidden ? 0.0 : 1.0)
                .animation(alphaSpring, value: hidden)

            // Tier 4 (0.2× ΔY): 歌曲为歌词/AirPlay/队列；播客为倍速/节目简介/AirPlay/队列
            VStack(spacing: 3) {
                HStack {
                    if isPodcast {
                        Menu {
                            ForEach([Float(0.75), 1.0, 1.25, 1.5, 1.75, 2.0], id: \.self) { rate in
                                Button {
                                    player.setPlaybackRate(rate)
                                } label: {
                                    HStack {
                                        Text(String(format: "%.2g×", rate))
                                        if abs(player.playbackRate - rate) < 0.02 {
                                            Image(systemName: "checkmark")
                                        }
                                    }
                                }
                            }
                        } label: {
                            Text(String(format: "%.2g×", player.playbackRate))
                                .font(.system(size: 15, weight: .bold).monospacedDigit())
                                .foregroundStyle(.white.opacity(0.92))
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .accessibilityLabel("播放倍速")

                        Spacer()

                        AppleMusicCleanIconButton(
                            systemImage: "doc.text",
                            iconFont: .system(size: 19, weight: .medium),
                            foreground: .white.opacity(0.84),
                            hitSize: 44
                        ) {
                            HapticsManager.shared.toggleSwitch()
                            showPodcastNotesSheet = true
                        }
                        .accessibilityLabel("查看节目简介")
                    } else {
                        AppleMusicCleanIconButton(
                            systemImage: "quote.bubble.fill",
                            iconFont: .system(size: 19, weight: .medium),
                            foreground: .white.opacity(0.82),
                            hitSize: 44,
                            isSolidPillActive: player.showLyrics
                        ) {
                            HapticsManager.shared.toggleSwitch()
                            withAnimation(.spring(duration: 0.44, bounce: 0.04)) {
                                player.showLyrics.toggle()
                            }
                        }
                        .accessibilityLabel(player.showLyrics ? "隐藏歌词" : "显示歌词")
                    }

                    Spacer()

                    AirPlayCleanButton(hitSize: 44)

                    Spacer()

                    AppleMusicCleanIconButton(
                        systemImage: "list.bullet",
                        iconFont: .system(size: 20, weight: .medium),
                        foreground: .white.opacity(0.84),
                        hitSize: 44,
                        badgeImage: player.isShuffled ? "shuffle" : nil
                    ) {
                        HapticsManager.shared.toggleSwitch()
                        showQueueSheet = true
                    }
                    .accessibilityLabel("待播队列")
                }
                .padding(.horizontal, 18)

                Text(player.audioRouteName)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.56))
                    .lineLimit(1)
            }
            .padding(.top, compact ? 4 : 16)
            .offset(y: hidden ? travelY * 0.2 : 0)
            .animation(Self.appleControlsSpringA, value: hidden)
            .opacity(hidden ? 0.0 : 1.0)
            .animation(alphaSpring, value: hidden)
        }
    }

    var volumeControlBar: some View {
        NowPlayingVolumeSlider(
            onInteractionBegan: { cancelAutoHideTask() },
            onInteractionEnded: { refreshAutoHideState() }
        )
    }

}
