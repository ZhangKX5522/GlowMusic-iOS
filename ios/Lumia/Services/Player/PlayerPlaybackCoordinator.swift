import Foundation
import Observation
import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Glow Music 全局核心状态协调器：
/// 统筹播放队列、AVPlayer/演示时钟/Apple Music 联动、Codex 歌词舞台同步、专辑封面取色、调参与手动特效、Bridge 曲库与设置

/// 播放调度、待播队列管理与播控交互协调器
extension PlayerStore {
    // MARK: - Track Playback Entrypoints

    func appendToQueue(_ tracks: [TrackItem]) {
        queue.append(contentsOf: tracks)
        isPlayingAppQueue = queue.count > 1
    }

    func playTrack(
        _ track: TrackItem,
        inQueue list: [TrackItem]? = nil,
        at index: Int? = nil,
        openFullPlayer: Bool = false,
        playlistId: String? = nil,
        initialPositionSec: Double = 0,
        autoPlay: Bool = true,
        playbackRate overrideRate: Float? = nil
    ) {
        // 切换播放上下文前，先无损落盘即将离开的活动播放列表的精确位置与播放状态
        if let outgoingId = playlists.activePlaylistId, outgoingId != playlistId {
            snapshotActivePlaylistState(immediate: true)
        }

        activePlayResolutionTask?.cancel()
        activePlayResolutionTask = nil
        playbackSessionId &+= 1
        recoveryStep = .original
        recovering = false
        pendingBackupStreamUrls = []
        pendingBackupStreamHeaders = [:]
        pendingBackupStreamMime = nil
        let sessionId = playbackSessionId
        isSwitchingTrack = true
        isUserScrubbing = false
        stage.setScrubbing(false)

        playlists.setActivePlaylistId(playlistId, immediatePersist: true)

        if let list, !list.isEmpty {
            self.queue = list
            if let index, list.indices.contains(index), list[index].canonicalKey == track.canonicalKey {
                queueIndex = index
            } else {
                queueIndex = list.firstIndex(where: { $0.canonicalKey == track.canonicalKey }) ?? 0
            }
        } else if !queue.contains(where: { $0.canonicalKey == track.canonicalKey }) {
            self.queue.insert(track, at: 0)
            self.queueIndex = 0
        } else if let idx = queue.firstIndex(where: { $0.canonicalKey == track.canonicalKey }) {
            self.queueIndex = idx
        }
        isPlayingAppQueue = (self.queue.count > 1)

        let targetRate: Float = overrideRate
            ?? playlistId.flatMap { playlists.playlist(id: $0)?.playbackState.playbackRate }
            ?? 1.0
        let clampedRate = max(0.5, min(2.5, targetRate.isFinite ? targetRate : 1.0))
        playbackRate = clampedRate
        audio.setPlaybackRate(clampedRate)

        let resolvedDur = max(1, track.durationSec)
        let clampedStart = max(0, min(resolvedDur, initialPositionSec.isFinite ? initialPositionSec : 0))

        isCurrentTrackPendingLoad = false
        pendingResumePositionSec = clampedStart
        currentTrack = track
        currentTimeSec = clampedStart
        durationSec = resolvedDur
        reconcileProgressAnchor(reportedPos: clampedStart, durationSec: durationSec, isAdvancing: false, discontinuity: true)
        isPlaying = autoPlay
        stageErrorCode = nil
        currentArtworkImage = nil
        currentCoverDataUrl = nil
        currentLyricContent = ""
        currentTranslationLrc = nil
        lyricSourceLabel = ""
        playbackErrorText = nil

        if autoPlay {
            library.recordRecent(track)
        }

        if openFullPlayer {
            isPlayerExpanded = true
        }

        let isAppleMusicTrack = (track.backend == "apple_music" || track.backend == "itunes" || track.backend == "smtc")

        // 自动切换 Apple Music 联动策略：
        // - 点播网易云 / QQ / 本地曲目：立即关闭 Apple Music 联动、停轮询、暂停系统音乐，彻底杜绝抢焦点与叠音
        // - 点播 Apple Music 曲目：先暂停上一首内部播放源并挂起旧轮询，待新曲目起播成功后自动开启联动
        if !isAppleMusicTrack {
            appleMusicSyncEnabled = false
            audio.stopForTrackSwitch(pauseSystemMusic: true)
        } else {
            audio.stopForTrackSwitch(pauseSystemMusic: false)
            audio.suspendSystemPollingDuringSwitch()
        }

        // 若目标为暂停态恢复（如切回之前停在 15:40 的列表 B）：精准停留在断点暂停态，绝不自动出声，点播放时无缝从断点起播
        if !autoPlay {
            prepareRestoredTrackWithoutAutoplay(track, resumePositionSec: clampedStart)
            snapshotActivePlaylistState(immediate: true, explicitPlaying: false, explicitPosition: clampedStart)
            isSwitchingTrack = false
            return
        }

        // 1. 立即清空上一首歌词并占位新曲目（遵守 Codex 协议）
        pushTrackToStage(track: track, format: .ttml, content: "", translation: nil, coverDataUrl: nil)

        // 2. 加载专辑封面并提取 6 色动态封面色
        loadArtworkAndPalette(for: track)

        // 3. 依据音源类型起播
        // Priority 0（真离线优先）：命中已下载缓存或本地导入音频文件时直接零流量秒开起播，飞行模式完全可用
        if let offlineURL = downloads.localFileURL(for: track) {
            let ext = offlineURL.pathExtension.uppercased()
            let qualityLabel = downloads.record(for: track)?.qualityLabel
                ?? track.downloadedQuality
                ?? (ext.isEmpty ? "本地音频" : ext)
            qualityBadge = track.isLocalAudioFile ? "本地 · \(qualityLabel)" : "离线 · \(qualityLabel)"

            if let inline = track.inlineLyricContent, !inline.isEmpty {
                let fmt = track.inlineLyricFormat ?? .lrc
                lyricStatusText = "离线内嵌歌词"
                lyricSourceLabel = "本地"
                currentLyricFormat = fmt
                currentLyricContent = inline
                currentTranslationLrc = track.inlineTranslationLrc
                pushTrackToStage(track: track, format: fmt, content: inline, translation: track.inlineTranslationLrc, coverDataUrl: currentCoverDataUrl)
            } else {
                fetchLyricsForTrack(track, force: false)
            }

            audio.loadStream(
                url: offlineURL,
                fallbackDurationSec: track.durationSec > 0 ? track.durationSec : 210,
                autoPlay: true,
                initialSeekSec: clampedStart,
                playbackRate: clampedRate,
                overrideMIMEType: NativeMusicHub.mimeType(for: offlineURL.pathExtension)
            )
            snapshotActivePlaylistState(immediate: true, explicitPlaying: true, explicitPosition: clampedStart)
            isSwitchingTrack = false
            return
        }

        if track.backend == "local", let content = track.inlineLyricContent {
            let fmt = track.inlineLyricFormat ?? .ttml
            qualityBadge = "TTML 演示"
            lyricStatusText = "内置逐字验收歌词"
            lyricSourceLabel = "内置 TTML"
            currentLyricFormat = fmt
            currentLyricContent = content
            currentTranslationLrc = track.inlineTranslationLrc
            pushTrackToStage(track: track, format: fmt, content: content, translation: track.inlineTranslationLrc, coverDataUrl: currentCoverDataUrl)
            audio.loadDemoTrack(
                durationSec: track.durationSec > 0 ? track.durationSec : 36,
                autoPlay: true,
                initialSeekSec: clampedStart,
                playbackRate: clampedRate
            )
            snapshotActivePlaylistState(immediate: true, explicitPlaying: true, explicitPosition: clampedStart)
            isSwitchingTrack = false
            return
        }

        snapshotActivePlaylistState(immediate: true, explicitPlaying: true, explicitPosition: clampedStart)

        // 在线曲目：并发拉取多源逐字歌词 v5 + 原生起播 / 无损流解析
        qualityBadge = isAppleMusicTrack ? "Apple Music 连接中..." : "解析中..."
        lyricStatusText = "匹配逐字歌词中..."
        fetchLyricsForTrack(track, force: false)

        let neQuality = bridgeSettings.neteaseQuality
        let qqQuality = bridgeSettings.qqQuality
        let storefront = bridgeSettings.storefront
        let preferBridge = bridgeOnline && (lyricEngineMode != .nativeFirst)
        let hub = self.musicHub

        activePlayResolutionTask = Task {
            defer {
                if sessionId == self.playbackSessionId {
                    self.isSwitchingTrack = false
                }
            }

            // 3a. Apple Music / iTunes 曲目：已有 storeID 时立刻起播、缺图后台独立补齐，绝不因补图拖慢首响
            if isAppleMusicTrack {
                var storeId = Self.extractAppleMusicStoreId(from: track)
                let needsArtwork = track.artworkUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

                if storeId == nil {
                    if let hit = await hub.lookupItunesTrack(
                        title: track.title,
                        artist: track.artist,
                        album: track.album,
                        durationSec: track.durationSec,
                        storefront: storefront
                    ) {
                        guard !Task.isCancelled, sessionId == self.playbackSessionId else { return }
                        storeId = Self.extractAppleMusicStoreId(from: hit)
                        if needsArtwork && !hit.artworkUrl.isEmpty {
                            library.updateArtwork(for: track, artworkUrl: hit.artworkUrl)
                            if currentTrack?.canonicalKey == track.canonicalKey {
                                currentTrack?.artworkUrl = hit.artworkUrl
                                if currentArtworkImage == nil {
                                    loadArtworkAndPalette(for: currentTrack ?? track)
                                }
                            }
                        }
                    }
                } else if needsArtwork {
                    // 已有有效 storeId 仅缺图时，异步后台补图，零阻塞起播
                    weak let weakSelf = self
                    Task(priority: .utility) { @MainActor in
                        guard let self = weakSelf else { return }
                        if let remoteArt = await hub.lookupItunesArtworkUrl(
                            title: track.title,
                            artist: track.artist,
                            storefront: storefront
                        ), !remoteArt.isEmpty {
                            self.library.updateArtwork(for: track, artworkUrl: remoteArt)
                            if sessionId == self.playbackSessionId, self.currentTrack?.canonicalKey == track.canonicalKey {
                                self.currentTrack?.artworkUrl = remoteArt
                                if self.currentArtworkImage == nil {
                                    self.loadArtworkAndPalette(for: self.currentTrack ?? track)
                                }
                            }
                        }
                    }
                }

                guard !Task.isCancelled, sessionId == self.playbackSessionId, currentTrack?.canonicalKey == track.canonicalKey else { return }
                let persistentIdHint = track.backend == "apple_music" ? track.rawId : nil
                let startedNativeAM = await audio.playAppleMusicTrack(
                    storeId: storeId,
                    persistentId: persistentIdHint,
                    title: track.title,
                    artist: track.artist,
                    durationSec: track.durationSec > 0 ? track.durationSec : 210
                )
                guard !Task.isCancelled, sessionId == self.playbackSessionId, currentTrack?.canonicalKey == track.canonicalKey else { return }
                if startedNativeAM {
                    qualityBadge = "Apple Music 无损"
                    appleMusicSyncEnabled = true
                    isSwitchingTrack = false
                    lastSystemSnapshotAt = CACurrentMediaTime()
                    refreshSystemPollingProfile()
                    return
                } else {
                    // Apple Music 站内起播失败时自动关闭联动，平滑回退至网易云/QQ 跨源音源
                    appleMusicSyncEnabled = false
                    audio.deactivateAppleMusicSync(pauseSystemMusic: false)
                }
            }

            guard !Task.isCancelled else { return }

            // 3b. 网易云 / QQ / 酷狗概念版 / 哔哩哔哩曲目（或 Apple Music 站内起播失败时自动跨源兜底）
            if preferBridge && track.backend != "kugou" && track.backend != "bilibili",
               let resolved = try? await api.resolveTrackStream(track: track, allowFallback: true),
               resolved.ok, let audioPath = resolved.audioUrl, let url = api.resolveAbsoluteURL(audioPath) {
                guard !Task.isCancelled, sessionId == self.playbackSessionId, currentTrack?.canonicalKey == track.canonicalKey else { return }
                qualityBadge = resolved.qualityLabel ?? "高品"
                if resolved.fallbackUsed == true, let reason = resolved.fallbackReason, !reason.isEmpty {
                    showTransientBanner(reason)
                }
                let mime = resolved.ext.flatMap { NativeMusicHub.mimeType(for: $0) }
                audio.loadStream(
                    url: url,
                    fallbackDurationSec: track.durationSec > 0 ? track.durationSec : 210,
                    autoPlay: true,
                    initialSeekSec: clampedStart,
                    playbackRate: clampedRate,
                    overrideMIMEType: mime
                )
                return
            }

            guard !Task.isCancelled else { return }

            // 手机纯 Swift 原生直连解析无损/高品 CDN 音频流（自带 Referer/Cookie 与精准 MIME 覆盖，遵循已启用音源策略；播客不做跨平台歌曲匹配）
            let kgQuality = self.kugouQuality
            let biliQuality = self.bilibiliQuality
            let enabledBackends = self.sourcePolicy.enabledPlaybackBackends
            if let direct = await hub.resolveTrackStream(
                track: track,
                neteaseQuality: neQuality,
                qqQuality: qqQuality,
                kugouQuality: kgQuality,
                bilibiliQuality: biliQuality,
                allowFallback: !track.isPodcastEpisode,
                enabledBackends: enabledBackends
            ) {
                guard !Task.isCancelled, sessionId == self.playbackSessionId, currentTrack?.canonicalKey == track.canonicalKey else { return }
                if direct.fallbackUsed { recoveryStep = .crossPlatform }
                qualityBadge = direct.qualityLabel
                pendingBackupStreamUrls = direct.backupUrls
                pendingBackupStreamHeaders = direct.headers
                pendingBackupStreamMime = direct.mimeType
                if direct.fallbackUsed, let reason = direct.fallbackReason, !reason.isEmpty {
                    showTransientBanner(reason)
                }
                audio.loadStream(
                    url: direct.url,
                    fallbackDurationSec: track.durationSec > 0 ? track.durationSec : 210,
                    autoPlay: true,
                    initialSeekSec: clampedStart,
                    playbackRate: clampedRate,
                    httpHeaders: direct.headers,
                    overrideMIMEType: direct.mimeType
                )
                return
            }

            guard sessionId == self.playbackSessionId, currentTrack?.canonicalKey == track.canonicalKey else { return }
            if let preview = track.previewUrl, let previewURL = URL(string: preview) {
                qualityBadge = "试听预览"
                audio.loadStream(
                    url: previewURL,
                    fallbackDurationSec: 30,
                    autoPlay: true,
                    initialSeekSec: clampedStart,
                    playbackRate: clampedRate
                )
            } else {
                qualityBadge = "演示时钟"
                audio.loadDemoTrack(
                    durationSec: track.durationSec > 0 ? track.durationSec : 210,
                    autoPlay: true,
                    initialSeekSec: clampedStart,
                    playbackRate: clampedRate
                )
                let fallbackBanner: String
                if isAppleMusicTrack {
                    fallbackBanner = "Apple Music 未能起播该曲目，请检查系统媒体库权限与账号地区"
                } else if track.backend == "qq" && accounts.qq.loggedIn && accounts.qq.hasKey {
                    fallbackBanner = "该曲目在 QQ 音乐受绿钻/版权限制或凭证已过期，可在设置重新扫码刷新"
                } else if track.backend == "kugou" && accounts.kugou.loggedIn {
                    fallbackBanner = "该曲目在酷狗概念版受 VIP/版权限制，或登录凭证已过期"
                } else if track.backend == "bilibili" {
                    fallbackBanner = "未能获取到哔哩哔哩音频流，请检查网络或尝试登录 B 站账号"
                } else {
                    fallbackBanner = "该曲目受版权/VIP限制，可在设置扫码登录对应平台解锁完整音频"
                }
                showTransientBanner(fallbackBanner)
            }
        }
    }

    static func extractAppleMusicStoreId(from track: TrackItem) -> String? {
        let raw = track.rawId.trimmingCharacters(in: .whitespacesAndNewlines)
        if !raw.isEmpty && raw.allSatisfy(\.isNumber) && raw != "0" {
            return raw
        }
        if track.id.hasPrefix("itunes:") {
            let tail = String(track.id.dropFirst("itunes:".count))
            if !tail.isEmpty && tail.allSatisfy(\.isNumber) && tail != "0" {
                return tail
            }
        }
        for candidate in [track.appleMusicUrl, track.trackViewUrl] {
            guard let str = candidate, let url = URL(string: str),
                  let comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else { continue }
            if let iVal = comps.queryItems?.first(where: { $0.name == "i" })?.value,
               !iVal.isEmpty, iVal.allSatisfy(\.isNumber) {
                return iVal
            }
        }
        return nil
    }

    /// 冷启动或恢复暂停态播放列表（静默暂停态，不抢占音频焦点；精确停留在 `resumePositionSec`，点播放无缝从断点续播）
    func prepareRestoredTrackWithoutAutoplay(_ track: TrackItem, resumePositionSec: Double = 0) {
        let resolvedDur = max(1, track.durationSec)
        let clampedPos = max(0, min(resolvedDur, resumePositionSec.isFinite ? resumePositionSec : 0))
        currentTrack = track
        durationSec = resolvedDur
        currentTimeSec = clampedPos
        pendingResumePositionSec = clampedPos
        reconcileProgressAnchor(reportedPos: clampedPos, durationSec: durationSec, isAdvancing: false, discontinuity: true)
        isPlaying = false
        isCurrentTrackPendingLoad = true
        playbackErrorText = nil
        qualityBadge = track.backendBadge
        loadArtworkAndPalette(for: track)

        if track.backend == "local", let content = track.inlineLyricContent {
            let fmt = track.inlineLyricFormat ?? .ttml
            lyricStatusText = "内置歌词"
            lyricSourceLabel = "内置"
            currentLyricFormat = fmt
            currentLyricContent = content
            currentTranslationLrc = track.inlineTranslationLrc
            audio.loadDemoTrack(
                durationSec: track.durationSec > 0 ? track.durationSec : 36,
                autoPlay: false,
                initialSeekSec: clampedPos,
                playbackRate: playbackRate
            )
            isCurrentTrackPendingLoad = false
            pushTrackToStage(
                track: track,
                format: fmt,
                content: content,
                translation: track.inlineTranslationLrc,
                coverDataUrl: currentCoverDataUrl
            )
            sendClockSnapshotToStage(discontinuity: true, explicitPos: clampedPos, explicitAdvancing: false)
            return
        }

        lyricStatusText = clampedPos > 1 ? "已暂停于 \(Self.formatClockTime(clampedPos))，点击继续" : "点击播放继续聆听"
        lyricSourceLabel = ""
        currentLyricContent = ""
        currentTranslationLrc = nil
        pushTrackToStage(track: track, format: .ttml, content: "", translation: nil, coverDataUrl: nil)
        sendClockSnapshotToStage(discontinuity: true, explicitPos: clampedPos, explicitAdvancing: false)
        fetchLyricsForTrack(track, force: false)
    }


    // MARK: - Transport Actions

    func togglePlayPause() {
        guard let track = currentTrack else {
            if let fallback = library.recent.first ?? library.favorites.first {
                let fallbackQueue = !library.recent.isEmpty ? library.recent : library.favorites
                playTrack(fallback, inQueue: fallbackQueue, openFullPlayer: false)
            }
            return
        }
        if isCurrentTrackPendingLoad {
            let activeQueue = queue.isEmpty ? library.recent : queue
            playTrack(
                track,
                inQueue: activeQueue,
                at: queueIndex,
                openFullPlayer: false,
                playlistId: playlists.activePlaylistId,
                initialPositionSec: pendingResumePositionSec,
                autoPlay: true,
                playbackRate: playbackRate
            )
            return
        }
        if isPlaying {
            isPlaying = false
            audio.pause()
        } else {
            isPlaying = true
            audio.play()
        }
        snapshotActivePlaylistState(immediate: true)
        syncNowPlayingMetadata()
    }

    func seek(to seconds: Double, autoPlayIfPaused: Bool = false) {
        let clamped = max(0, min(durationSec > 0 ? durationSec : seconds, seconds))
        if isCurrentTrackPendingLoad, let track = currentTrack {
            pendingResumePositionSec = clamped
            currentTimeSec = clamped
            reconcileProgressAnchor(reportedPos: clamped, durationSec: durationSec, isAdvancing: false, discontinuity: true)
            sendClockSnapshotToStage(discontinuity: true, explicitPos: clamped, explicitAdvancing: false)
            snapshotActivePlaylistState(immediate: true, explicitPlaying: false, explicitPosition: clamped)
            let activeQueue = queue.isEmpty ? library.recent : queue
            if autoPlayIfPaused {
                playTrack(
                    track,
                    inQueue: activeQueue,
                    at: queueIndex,
                    openFullPlayer: false,
                    playlistId: playlists.activePlaylistId,
                    initialPositionSec: clamped,
                    autoPlay: true,
                    playbackRate: playbackRate
                )
            }
            return
        }
        currentTimeSec = clamped
        reconcileProgressAnchor(reportedPos: clamped, durationSec: durationSec, isAdvancing: false, discontinuity: true)
        snapshotActivePlaylistState(immediate: true, explicitPosition: clamped)
        let now = CACurrentMediaTime()
        lastSystemSnapshotAt = now
        // 对齐原版 Apple Music lastTapDate 1.0 秒防回跳守卫（0x97d4f8）：提交 seek 后 1.0s 内屏蔽滞后的旧进度快照
        suppressSystemClockUntil = now + 1.0
        let shouldStartPlaying = autoPlayIfPaused && !isPlaying
        audio.seek(to: clamped) { [weak self] confirmed in
            guard let self else { return }
            self.currentTimeSec = confirmed
            self.reconcileProgressAnchor(
                reportedPos: confirmed,
                durationSec: self.durationSec,
                isAdvancing: self.audio.isClockAdvancing,
                discontinuity: true
            )
            self.lastSystemSnapshotAt = CACurrentMediaTime()
            if shouldStartPlaying {
                self.isPlaying = true
                self.audio.play()
            }
            self.snapshotActivePlaylistState(immediate: true, explicitPosition: confirmed)
            self.syncNowPlayingMetadata()
        }
    }

    /// 进度条开始横向拖动：冻结舞台自动走时并切换为刚性平滑跟随模式，准备 120Hz 1:1 实时预览逐字歌词进度
    func beginProgressScrubbing(initialSeconds: Double) {
        let clamped = max(0, min(durationSec > 0 ? durationSec : initialSeconds, initialSeconds))
        isUserScrubbing = true
        lastScrubPreviewSentAt = CACurrentMediaTime()
        lastScrubPreviewSec = clamped
        stage.notifyManualSeekStarted()
        stage.setScrubbing(true)
        guard !lastStageVisualPaused else { return }
        // 仅在起拖首帧带 discontinuity: true 退出歌词浏览态并唤醒暂停低帧率
        sendClockSnapshotToStage(
            discontinuity: true,
            explicitPos: clamped,
            explicitAdvancing: false,
            wakeInteractiveFrameRate: true
        )
    }

    /// 进度条拖动中实时同步逐字歌词进度与当前句滚动位置（不触发底层音频 seek，原生 Metal 120Hz 实时逐字预览）
    func previewProgressScrub(to seconds: Double) {
        guard isUserScrubbing else { return }
        let clamped = max(0, min(durationSec > 0 ? durationSec : seconds, seconds))
        guard !lastStageVisualPaused else { return }

        let now = CACurrentMediaTime()
        let elapsed = now - lastScrubPreviewSentAt
        let delta = abs(clamped - lastScrubPreviewSec)
        let isMetal = (stage.backend == .metal)
        let minInterval = isMetal ? 0.008 : 0.016
        let minDelta = isMetal ? 0.004 : 0.012
        guard elapsed >= minInterval || delta >= 0.06 else { return }
        guard delta >= minDelta || elapsed >= 0.06 else { return }

        lastScrubPreviewSentAt = now
        lastScrubPreviewSec = clamped
        sendClockSnapshotToStage(
            discontinuity: false,
            explicitPos: clamped,
            explicitAdvancing: false,
            wakeInteractiveFrameRate: true
        )
    }

    /// 进度条松手或手势取消：退出拖动刚性模式、提交最终目标时间到音频引擎并恢复正常时钟同步
    func endProgressScrubbing(commitSeconds: Double?) {
        let wasScrubbing = isUserScrubbing
        isUserScrubbing = false
        lastScrubPreviewSentAt = 0
        lastScrubPreviewSec = -1
        stage.setScrubbing(false)
        guard wasScrubbing else { return }

        if let target = commitSeconds {
            seek(to: target)
        } else {
            sendClockSnapshotToStage(discontinuity: true)
        }
    }

    func nextTrack() {
        if audio.mode == .systemAppleMusic && !isPlayingAppQueue {
            audio.skipSystemAppleMusicNext()
            return
        }
        guard !queue.isEmpty else { return }
        if isShuffled && queue.count > 1 {
            var nextIdx = Int.random(in: 0..<queue.count)
            if nextIdx == queueIndex { nextIdx = (queueIndex + 1) % queue.count }
            queueIndex = nextIdx
        } else {
            queueIndex = (queueIndex + 1) % queue.count
        }
        playTrack(
            queue[queueIndex],
            inQueue: queue,
            at: queueIndex,
            openFullPlayer: false,
            playlistId: playlists.activePlaylistId,
            initialPositionSec: 0,
            autoPlay: true,
            playbackRate: playbackRate
        )
    }

    func previousTrack() {
        if audio.mode == .systemAppleMusic && !isPlayingAppQueue {
            audio.skipSystemAppleMusicPrevious()
            return
        }
        if liveDisplayedTimeSec() > 3.5 {
            seek(to: 0)
            return
        }
        guard !queue.isEmpty else { return }
        queueIndex = (queueIndex - 1 + queue.count) % queue.count
        playTrack(
            queue[queueIndex],
            inQueue: queue,
            at: queueIndex,
            openFullPlayer: false,
            playlistId: playlists.activePlaylistId,
            initialPositionSec: 0,
            autoPlay: true,
            playbackRate: playbackRate
        )
    }

    func beginVolumeDrag() {
        systemVolume.beginUserDrag()
    }

    func updateVolume(_ val: Float) {
        let clamped = max(0, min(1, val))
        volume = clamped
        systemVolume.setUserVolume(clamped)
    }

    func endVolumeDrag(_ val: Float) {
        let clamped = max(0, min(1, val))
        volume = clamped
        systemVolume.endUserDrag(finalValue: clamped)
    }

    @discardableResult
    func stepVolume(delta: Float) -> Float {
        let updated = systemVolume.stepUserVolume(delta: delta)
        volume = updated
        return updated
    }

    func refreshSystemVolume() {
        systemVolume.refreshFromSystem()
        volume = systemVolume.volume
        audioRouteName = systemVolume.routeName
    }

    /// 支持待播清单拖拽重排，同时保持当前播放曲目的 `queueIndex` 精准对齐
    func moveQueueItems(fromOffsets source: IndexSet, toOffset destination: Int) {
        guard !queue.isEmpty, !source.isEmpty else { return }
        let playingKey = (queueIndex >= 0 && queueIndex < queue.count) ? queue[queueIndex].canonicalKey : currentTrack?.canonicalKey
        queue.move(fromOffsets: source, toOffset: destination)
        if let playingKey,
           let newIdx = queue.firstIndex(where: { $0.canonicalKey == playingKey }) {
            queueIndex = newIdx
        }
        HapticsManager.shared.queueReordered()
    }

    /// 待播队列左滑删除单条或多条曲目：安全维持当前曲目索引；若删掉正在播放的曲目则平滑衔接或暂停
    func removeQueueItems(atOffsets offsets: IndexSet) {
        guard !queue.isEmpty, !offsets.isEmpty else { return }
        if playlists.activePlaylistId != nil {
            snapshotActivePlaylistState(immediate: true)
            playlists.setActivePlaylistId(nil, immediatePersist: false)
        }
        let removingCurrent = offsets.contains(queueIndex)
        let playingKey = (queueIndex >= 0 && queueIndex < queue.count) ? queue[queueIndex].canonicalKey : currentTrack?.canonicalKey
        let wasPlaying = isPlaying

        queue.remove(atOffsets: offsets)

        if queue.isEmpty {
            clearQueue(showBanner: false)
            HapticsManager.shared.toggleSwitch()
            return
        }

        if removingCurrent {
            let nextIdx = min(offsets.min() ?? 0, queue.count - 1)
            queueIndex = nextIdx
            isPlayingAppQueue = queue.count > 1
            if wasPlaying {
                playTrack(queue[nextIdx], inQueue: queue, at: nextIdx, openFullPlayer: false)
            } else {
                prepareRestoredTrackWithoutAutoplay(queue[nextIdx], resumePositionSec: 0)
            }
        } else if let playingKey,
                  let newIdx = queue.firstIndex(where: { $0.canonicalKey == playingKey }) {
            queueIndex = newIdx
        } else {
            queueIndex = min(queueIndex, queue.count - 1)
        }
        isPlayingAppQueue = queue.count > 1
        HapticsManager.shared.toggleSwitch()
    }

    /// 批量清空待播队列（清空前自动快照当前活动播放列表进度，绝不丢失已保存播放列表的断点）
    func clearQueue(showBanner: Bool = true) {
        if playlists.activePlaylistId != nil {
            snapshotActivePlaylistState(immediate: true)
            playlists.setActivePlaylistId(nil, immediatePersist: true)
        }
        activePlayResolutionTask?.cancel()
        activePlayResolutionTask = nil
        activeLyricTask?.cancel()
        activeLyricTask = nil
        audio.pause()
        queue = []
        queueIndex = 0
        isPlayingAppQueue = false
        isPlaying = false
        currentTrack = nil
        currentTimeSec = 0
        durationSec = 0
        progressAnchor = .zero
        isCurrentTrackPendingLoad = false
        pendingResumePositionSec = 0
        lyricStatusText = "等待歌词"
        lyricSourceLabel = ""
        if showBanner {
            showTransientBanner("已清空待播队列")
        }
        HapticsManager.shared.toggleSwitch()
    }

    func wireSystemVolumeCallbacks() {
        systemVolume.onVolumeChanged = { [weak self] sysVol in
            guard let self else { return }
            if abs(self.volume - sysVol) >= 0.001 {
                self.volume = sysVol
            }
        }
        systemVolume.onRouteChanged = { [weak self] route in
            guard let self else { return }
            if self.audioRouteName != route {
                self.audioRouteName = route
            }
        }
    }

    func toggleShuffle() {
        isShuffled.toggle()
        if audio.mode == .systemAppleMusic {
            audio.setSystemAppleMusicShuffle(isShuffled)
        }
        if let aid = playlists.activePlaylistId {
            playlists.updatePlaybackPreferences(for: aid, isShuffled: isShuffled)
        }
    }

    func cycleRepeatMode() {
        repeatMode = repeatMode.next
        if audio.mode == .systemAppleMusic {
            audio.setSystemAppleMusicRepeat(repeatMode)
        }
        if let aid = playlists.activePlaylistId {
            playlists.updatePlaybackPreferences(for: aid, repeatMode: repeatMode)
        }
    }

}
