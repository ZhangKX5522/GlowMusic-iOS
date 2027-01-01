#if os(macOS)
import AppKit
import SwiftUI

/// macOS 顶部状态栏菜单栏迷你播控面板（`.menuBarExtraStyle(.window)`）：
/// 克制通透的原生桌面胶囊卡片，提供封面、曲目、实时平滑进度条、5 键播控、音量滑块与一键直达主窗口/沉浸逐字舞台。
struct MacMenuBarPlayerView: View {
    @Environment(PlayerStore.self) private var player
    @Environment(\.openWindow) private var openWindow

    @State private var isScrubbing: Bool = false
    @State private var scrubValue: Double = 0

    var body: some View {
        let track = player.currentTrack
        let hasTrack = (track != nil)
        let isPodcast = (track?.isPodcastEpisode == true)
        let isFav = track.map { player.isTrackFavorite($0) } ?? false

        VStack(spacing: 14) {
            // 1. 封面 + 曲目信息 + 收藏 / 展开歌词舞台
            HStack(spacing: 12) {
                Button {
                    openMainWindow(expandLyrics: hasTrack)
                } label: {
                    Group {
                        if let track {
                            ArtworkImageView(
                                urlString: track.artworkUrl,
                                preloadedImage: player.currentArtworkImage,
                                cornerRadius: 11,
                                bridgeBaseURL: player.bridgeBaseURL,
                                maxPixelSize: 220
                            )
                        } else {
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .fill(Color.primary.opacity(0.08))
                                .overlay {
                                    Image(systemName: "music.note")
                                        .font(.system(size: 20, weight: .semibold))
                                        .foregroundStyle(.secondary)
                                }
                        }
                    }
                    .frame(width: 54, height: 54)
                    .shadow(color: .black.opacity(0.16), radius: 6, y: 2)
                }
                .buttonStyle(.plain)
                .hoverEffect(.lift)
                .help(hasTrack ? "打开沉浸逐字舞台" : "打开 Lumia 主窗口")

                VStack(alignment: .leading, spacing: 3) {
                    Text(track.map { player.displayTitle(for: $0) } ?? "未在播放")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    Text(track.map { player.displayArtist(for: $0) } ?? "在 Lumia 中选择曲目开始聆听")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if let track {
                    Button {
                        HapticsManager.shared.favoriteToggled(isActive: !isFav)
                        _ = player.toggleTrackFavorite(track)
                    } label: {
                        Image(systemName: isFav ? "star.fill" : "star")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(isFav ? Color.accentColor : .secondary)
                            .frame(width: 28, height: 28)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .hoverEffect(.highlight)
                    .help(isFav ? "取消收藏" : "收藏歌曲")
                }
            }

            // 2. 实时平滑进度条
            TimelineView(.animation(minimumInterval: 0.25, paused: !player.isPlaying || isScrubbing)) { _ in
                let dur = max(1.0, player.durationSec)
                let livePos = isScrubbing
                    ? scrubValue
                    : player.progressAnchor.interpolatedTime(at: CACurrentMediaTime())
                let comps = PlaybackProgressAnchor.displayTimeComponents(positionSec: livePos, durationSec: dur)

                VStack(spacing: 4) {
                    Slider(
                        value: Binding(
                            get: { min(dur, max(0, livePos)) },
                            set: { newVal in
                                scrubValue = newVal
                            }
                        ),
                        in: 0...dur,
                        onEditingChanged: { editing in
                            if editing {
                                isScrubbing = true
                                scrubValue = livePos
                            } else {
                                isScrubbing = false
                                player.seek(to: scrubValue)
                            }
                        }
                    )
                    .controlSize(.mini)
                    .disabled(!hasTrack)

                    HStack {
                        Text(formatWholeSeconds(comps.elapsedSec))
                            .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("-\(formatWholeSeconds(comps.remainingSec))")
                            .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
            }

            // 3. 完整 5 键播控
            HStack(spacing: 0) {
                Button {
                    HapticsManager.shared.transportTap(isPrimary: false)
                    player.toggleShuffle()
                } label: {
                    Image(systemName: "shuffle")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(player.isShuffled ? Color.accentColor : .secondary)
                        .frame(width: 34, height: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!hasTrack || isPodcast)
                .opacity((hasTrack && !isPodcast) ? 1.0 : 0.35)
                .help("随机播放")

                Spacer(minLength: 4)

                Button {
                    HapticsManager.shared.transportTap(isPrimary: false)
                    if isPodcast {
                        player.seek(to: max(0, player.currentTimeSec - 15))
                    } else {
                        player.previousTrack()
                    }
                } label: {
                    Image(systemName: isPodcast ? "gobackward.15" : "backward.fill")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(hasTrack ? .primary : .tertiary)
                        .frame(width: 38, height: 34)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!hasTrack)
                .help(isPodcast ? "后退 15 秒" : "上一首 (⌘←)")

                Spacer(minLength: 6)

                Button {
                    HapticsManager.shared.transportTap(isPrimary: true)
                    player.togglePlayPause()
                } label: {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 19, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 42, height: 42)
                        .background(Circle().fill(hasTrack ? Color.accentColor : Color.secondary.opacity(0.35)))
                        .contentShape(Circle())
                }
                .buttonStyle(AppleMusicPressScaleStyle())
                .disabled(!hasTrack)
                .help(player.isPlaying ? "暂停 (Space)" : "播放 (Space)")

                Spacer(minLength: 6)

                Button {
                    HapticsManager.shared.transportTap(isPrimary: false)
                    if isPodcast {
                        player.seek(to: min(max(1, player.durationSec), player.currentTimeSec + 30))
                    } else {
                        player.nextTrack()
                    }
                } label: {
                    Image(systemName: isPodcast ? "goforward.30" : "forward.fill")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(hasTrack ? .primary : .tertiary)
                        .frame(width: 38, height: 34)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!hasTrack)
                .help(isPodcast ? "快进 30 秒" : "下一首 (⌘→)")

                Spacer(minLength: 4)

                Button {
                    HapticsManager.shared.transportTap(isPrimary: false)
                    player.cycleRepeatMode()
                } label: {
                    Image(systemName: player.repeatMode == .one ? "repeat.1" : "repeat")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(player.repeatMode != .off ? Color.accentColor : .secondary)
                        .frame(width: 34, height: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!hasTrack || isPodcast)
                .opacity((hasTrack && !isPodcast) ? 1.0 : 0.35)
                .help("循环模式")
            }

            // 4. 音量滑块 + 当前音频输出设备
            VStack(spacing: 6) {
                HStack(spacing: 8) {
                    Button {
                        _ = player.systemVolume.stepUserVolume(delta: -0.1)
                    } label: {
                        Image(systemName: player.volume <= 0.01 ? "speaker.slash.fill" : "speaker.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)

                    Slider(
                        value: Binding(
                            get: { Double(player.volume) },
                            set: { player.systemVolume.setUserVolume(Float($0), forceCommit: true) }
                        ),
                        in: 0...1
                    )
                    .controlSize(.mini)

                    Button {
                        _ = player.systemVolume.stepUserVolume(delta: 0.1)
                    } label: {
                        Image(systemName: "speaker.wave.3.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }

                HStack(spacing: 5) {
                    Image(systemName: "hifispeaker")
                        .font(.system(size: 10.5))
                    Text(player.audioRouteName)
                        .font(.system(size: 11))
                        .lineLimit(1)
                }
                .foregroundStyle(.tertiary)
                .frame(maxWidth: .infinity, alignment: .center)
            }

            Divider().opacity(0.5)

            // 5. 底部快捷入口
            HStack(spacing: 8) {
                Button {
                    openMainWindow(expandLyrics: false)
                } label: {
                    Label("打开主窗口", systemImage: "macwindow")
                        .font(.system(size: 12, weight: .medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(Color.primary.opacity(0.06))
                        )
                }
                .buttonStyle(.plain)

                if hasTrack {
                    Button {
                        openMainWindow(expandLyrics: true)
                    } label: {
                        Label("逐字舞台", systemImage: "quote.bubble")
                            .font(.system(size: 12, weight: .medium))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(Color.accentColor.opacity(0.14))
                            )
                            .foregroundStyle(Color.accentColor)
                    }
                    .buttonStyle(.plain)
                }

                Button {
                    NSApp.terminate(nil)
                } label: {
                    Image(systemName: "power")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 30, height: 28)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(Color.primary.opacity(0.06))
                        )
                }
                .buttonStyle(.plain)
                .help("退出 Lumia (⌘Q)")
            }
        }
        .padding(16)
        .frame(width: 324)
    }

    private func openMainWindow(expandLyrics: Bool) {
        NSApp.activate()
        if let mainWin = NSApp.windows.first(where: { $0.canBecomeMain && $0.title == "Lumia" })
            ?? NSApp.windows.first(where: { $0.canBecomeMain }) {
            mainWin.makeKeyAndOrderFront(nil)
        } else {
            openWindow(id: "main")
        }
        if expandLyrics && player.currentTrack != nil {
            withAnimation(.spring(duration: 0.34, bounce: 0.04)) {
                player.showLyrics = true
                player.isPlayerExpanded = true
            }
        }
    }
}
#endif
