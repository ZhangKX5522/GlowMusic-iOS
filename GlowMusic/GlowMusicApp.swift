import SwiftUI
import UIKit

/// 承接系统后台 URLSession 唤醒事件，确保锁屏或退后台后完成的批量离线下载能正常落盘并通知系统结束后台任务
final class GlowMusicAppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        handleEventsForBackgroundURLSession identifier: String,
        completionHandler: @escaping () -> Void
    ) {
        DownloadBackgroundSessionCoordinator.shared.registerCompletionHandler(
            completionHandler,
            for: identifier
        )
    }
}

@main
struct GlowMusicApp: App {
    @UIApplicationDelegateAdaptor(GlowMusicAppDelegate.self) private var appDelegate

    @State private var libraryStore: LibraryStore
    @State private var playlistStore: PlaylistStore
    @State private var downloadManager: DownloadManager
    @State private var localAudioStore: LocalAudioStore
    @State private var playerStore: PlayerStore

    init() {
        let lib = LibraryStore()
        let pl = PlaylistStore()
        let dl = DownloadManager()
        let local = LocalAudioStore()
        _libraryStore = State(initialValue: lib)
        _playlistStore = State(initialValue: pl)
        _downloadManager = State(initialValue: dl)
        _localAudioStore = State(initialValue: local)
        _playerStore = State(initialValue: PlayerStore(library: lib, playlists: pl, downloads: dl))
    }

    var body: some Scene {
        WindowGroup {
            RootTabView()
                .environment(libraryStore)
                .environment(playlistStore)
                .environment(downloadManager)
                .environment(localAudioStore)
                .environment(playerStore)
                .onOpenURL { url in
                    let ext = url.pathExtension.lowercased()
                    guard LocalAudioStore.supportedExtensions.contains(ext) else { return }
                    Task { @MainActor in
                        let report = await localAudioStore.importURLs([url])
                        if let first = report.importedTracks.first {
                            playerStore.playTrack(first, inQueue: localAudioStore.tracks, at: 0, openFullPlayer: true)
                            playerStore.showTransientBanner("已导入并播放：\(first.title)")
                        } else if report.skippedDuplicates > 0 {
                            playerStore.showTransientBanner("该本地音频已在曲库中")
                        }
                    }
                }
        }
    }
}
