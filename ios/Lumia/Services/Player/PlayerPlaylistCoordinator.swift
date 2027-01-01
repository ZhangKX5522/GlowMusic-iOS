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

/// 多播放列表独立断点快照、恢复与批量下载协调器
extension PlayerStore {
    // MARK: - Multi-Playlist State Snapshot & Restoration

    /// 将当前活动播放列表的曲目、精确播放位置与播放/暂停态安全写入独立快照，切换列表绝不清空旧历史
    func snapshotActivePlaylistState(
        immediate: Bool,
        explicitPlaying: Bool? = nil,
        explicitPosition: Double? = nil
    ) {
        guard let activeId = playlists.activePlaylistId else { return }
        let rawPos = explicitPosition ?? (isCurrentTrackPendingLoad ? pendingResumePositionSec : audio.livePlaybackTimeSec())
        let clampedPos = max(0, durationSec > 0 ? min(durationSec, rawPos) : rawPos)
        playlists.savePlaybackSnapshot(
            for: activeId,
            trackKey: currentTrack?.canonicalKey,
            trackIndex: queueIndex,
            positionSec: clampedPos,
            wasPlaying: explicitPlaying ?? isPlaying,
            isShuffled: isShuffled,
            repeatMode: repeatMode,
            playbackRate: playbackRate,
            immediate: immediate
        )
        if immediate {
            lastPlaylistProgressPersistAt = CACurrentMediaTime()
        }
    }

    /// 载入并恢复指定播放列表的独立状态：
    /// - 先完整保存离开的旧列表进度与播放态（不清空任何历史）
    /// - 再按目标列表独立保存的曲目、秒数与播放/暂停态准确恢复（若传入 `forcePlay` 则覆盖自动播放与否）
    func restorePlaylist(
        _ playlistId: String,
        forcePlay: Bool? = nil,
        openFullPlayer: Bool = false
    ) {
        guard let target = playlists.playlist(id: playlistId) else { return }
        let ordered = target.orderedTracks
        guard !ordered.isEmpty, let resolved = target.resolvedSavedTrack() else {
            showTransientBanner("「\(target.name)」暂无可播放曲目")
            return
        }

        // 若目标列表已经是当前活动列表，仅按需切换播放态
        if playlists.activePlaylistId == playlistId,
           currentTrack?.canonicalKey == resolved.track.canonicalKey {
            if let forcePlay {
                if forcePlay && !isPlaying {
                    togglePlayPause()
                } else if !forcePlay && isPlaying {
                    togglePlayPause()
                }
            }
            if openFullPlayer {
                isPlayerExpanded = true
            }
            return
        }

        // 先保存离开的旧列表快照，再切换列表设置
        snapshotActivePlaylistState(immediate: true)

        let saved = target.playbackState
        let shouldPlay = forcePlay ?? saved.wasPlaying
        isShuffled = saved.isShuffled
        repeatMode = saved.repeatMode

        playTrack(
            resolved.track,
            inQueue: ordered,
            at: resolved.index,
            openFullPlayer: openFullPlayer,
            playlistId: target.id,
            initialPositionSec: saved.positionSec,
            autoPlay: shouldPlay,
            playbackRate: saved.playbackRate
        )
    }

    /// 在播放列表详情页点击某一曲目：
    /// - 若点的是本列表已保存断点的同一曲目且未强制从头播，则保留并从该断点秒数续播，绝不误清空进度
    /// - 若点的是本列表内其他曲目，则从 0:00 开始播放该新曲并更新本列表断点
    func playTrackInPlaylist(
        _ playlistId: String,
        at index: Int,
        restartFromBeginning: Bool = false,
        openFullPlayer: Bool = false
    ) {
        guard let target = playlists.playlist(id: playlistId) else { return }
        let ordered = target.orderedTracks
        guard ordered.indices.contains(index) else { return }
        let track = ordered[index]

        let saved = target.playbackState
        let isSavedTrack = !restartFromBeginning
            && saved.currentTrackKey == track.canonicalKey
            && saved.positionSec > 1.0
            && playlists.activePlaylistId != playlistId

        let startPos = isSavedTrack ? saved.positionSec : 0
        isShuffled = saved.isShuffled
        repeatMode = saved.repeatMode

        playTrack(
            track,
            inQueue: ordered,
            at: index,
            openFullPlayer: openFullPlayer,
            playlistId: target.id,
            initialPositionSec: startPos,
            autoPlay: true,
            playbackRate: saved.playbackRate
        )
    }

    func playPlaylistFromBeginning(
        _ playlistId: String,
        shuffled: Bool = false,
        openFullPlayer: Bool = false
    ) {
        guard let target = playlists.playlist(id: playlistId) else { return }
        let ordered = target.orderedTracks
        guard !ordered.isEmpty else { return }
        let startIndex = shuffled ? Int.random(in: 0..<ordered.count) : 0
        isShuffled = shuffled
        repeatMode = target.playbackState.repeatMode
        playTrack(
            ordered[startIndex],
            inQueue: ordered,
            at: startIndex,
            openFullPlayer: openFullPlayer,
            playlistId: target.id,
            initialPositionSec: 0,
            autoPlay: true,
            playbackRate: target.playbackState.playbackRate
        )
    }

    /// 当用户在详情页编辑/重排/删除当前活动播放列表中的曲目时，同步刷新内存队列并保持当前播放索引精确对齐
    func syncQueueIfActivePlaylistChanged(_ playlistId: String) {
        guard playlists.activePlaylistId == playlistId,
              let pl = playlists.playlist(id: playlistId) else { return }
        let ordered = pl.orderedTracks
        self.queue = ordered
        self.isPlayingAppQueue = ordered.count > 1
        if let curKey = currentTrack?.canonicalKey,
           let newIdx = ordered.firstIndex(where: { $0.canonicalKey == curKey }) {
            self.queueIndex = newIdx
        } else if ordered.isEmpty {
            self.queueIndex = 0
        } else {
            self.queueIndex = min(self.queueIndex, ordered.count - 1)
        }
    }

    func setPlaybackRate(_ rate: Float) {
        let clamped = max(0.5, min(2.5, rate.isFinite ? rate : 1.0))
        playbackRate = clamped
        audio.setPlaybackRate(clamped)
        let livePos = isCurrentTrackPendingLoad ? pendingResumePositionSec : audio.livePlaybackTimeSec()
        reconcileProgressAnchor(
            reportedPos: livePos,
            durationSec: durationSec,
            isAdvancing: audio.isClockAdvancing,
            discontinuity: true
        )
        snapshotActivePlaylistState(immediate: true)
        syncNowPlayingMetadata()
    }

    // MARK: - Batch Download Helpers

    func enqueueBatchDownload(_ tracks: [TrackItem], sourceGroupTitle: String? = nil) {
        let res = downloads.enqueueBatch(tracks, sourceGroupTitle: sourceGroupTitle)
        if res.enqueued > 0 {
            let suffix = res.skippedExisting > 0 ? "（跳过已下载/排队 \(res.skippedExisting) 项）" : ""
            showTransientBanner("已加入下载队列：\(res.enqueued) 项\(suffix)")
        } else if res.skippedExisting > 0 {
            showTransientBanner("所选内容均已在本地或下载队列中")
        }
    }

}
