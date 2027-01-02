import SwiftUI
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

#if os(iOS)
/// 承接系统后台 URLSession 唤醒事件，确保锁屏或退后台后完成的批量离线下载能正常落盘并通知系统结束后台任务
final class LumiaAppDelegate: NSObject, UIApplicationDelegate {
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
#elseif os(macOS)
final class LumiaMacAppDelegate: NSObject, NSApplicationDelegate {
    var onSpaceKeyPressed: (() -> Void)?
    var onEscapeKeyPressed: (() -> Void)?
    private var keyMonitor: Any?

    func applicationDidFinishLaunching(_ notification: Notification) {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--demo-dark") {
            NSApp.appearance = NSAppearance(named: .darkAqua)
        }
        #endif
        // Space 播放/暂停与 Esc 收起全屏播放页：仅在当前未聚焦文本输入框时生效，绝不拦截搜索框打字
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            if event.keyCode == 53 && mods.isEmpty { // Escape
                if let onEscape = self.onEscapeKeyPressed {
                    onEscape()
                }
                return event
            }
            if event.keyCode == 49 && mods.isEmpty { // Space
                let responder = NSApp.keyWindow?.firstResponder
                if responder is NSTextView {
                    return event
                }
                if let onSpace = self.onSpaceKeyPressed {
                    onSpace()
                    return nil
                }
            }
            return event
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
        LumiaPlatform.setPreventDisplaySleep(false)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // 关闭窗口后保持音频在后台持续播放，点击 Dock 图标重新唤出主窗口（对齐 macOS 原生音乐 App）
        return false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            for win in sender.windows where win.canBecomeMain {
                win.makeKeyAndOrderFront(self)
                break
            }
        }
        return true
    }
}

extension Notification.Name {
    static let lumiaMacFocusSearch = Notification.Name("lumia.mac.focusSearch")
    static let lumiaMacImportLocalFiles = Notification.Name("lumia.mac.importLocalFiles")
    static let lumiaMacToggleSidebar = Notification.Name("lumia.mac.toggleSidebar")
}
#endif

@main
struct LumiaApp: App {
    #if os(iOS)
    @UIApplicationDelegateAdaptor(LumiaAppDelegate.self) private var appDelegate
    #elseif os(macOS)
    @NSApplicationDelegateAdaptor(LumiaMacAppDelegate.self) private var appDelegate
    #endif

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
        #if os(macOS)
        WindowGroup("Lumia", id: "main") {
            rootContentView
                .frame(minWidth: 960, minHeight: 620)
                .onAppear {
                    appDelegate.onSpaceKeyPressed = { [playerStore] in
                        guard playerStore.currentTrack != nil else { return }
                        playerStore.togglePlayPause()
                    }
                    appDelegate.onEscapeKeyPressed = { [playerStore] in
                        if playerStore.isPlayerExpanded {
                            playerStore.isPlayerExpanded = false
                        }
                    }
                }
        }
        .defaultSize(width: 1220, height: 800)
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(after: .sidebar) {
                Button("切换悬浮侧边栏") {
                    NotificationCenter.default.post(name: .lumiaMacToggleSidebar, object: nil)
                }
                .keyboardShortcut("s", modifiers: [.command, .option])
            }
            CommandGroup(after: .newItem) {
                Button("导入本地音乐或文件夹…") {
                    NotificationCenter.default.post(name: .lumiaMacImportLocalFiles, object: nil)
                }
                .keyboardShortcut("o", modifiers: .command)
            }
            CommandMenu("播放控制") {
                Button(playerStore.isPlaying ? "暂停" : "播放") {
                    playerStore.togglePlayPause()
                }
                .keyboardShortcut("p", modifiers: .command)
                .disabled(playerStore.currentTrack == nil)

                Button("上一首") {
                    playerStore.previousTrack()
                }
                .keyboardShortcut(.leftArrow, modifiers: .command)
                .disabled(playerStore.currentTrack == nil)

                Button("下一首") {
                    playerStore.nextTrack()
                }
                .keyboardShortcut(.rightArrow, modifiers: .command)
                .disabled(playerStore.currentTrack == nil)

                Divider()

                Button("增大音量") {
                    _ = playerStore.systemVolume.stepUserVolume(delta: 0.08)
                }
                .keyboardShortcut(.upArrow, modifiers: .command)

                Button("减小音量") {
                    _ = playerStore.systemVolume.stepUserVolume(delta: -0.08)
                }
                .keyboardShortcut(.downArrow, modifiers: .command)

                Divider()

                Button(playerStore.isPlayerExpanded ? "收起沉浸播放页" : "展开沉浸逐字舞台") {
                    if !playerStore.isPlayerExpanded {
                        playerStore.showLyrics = true
                    }
                    playerStore.isPlayerExpanded.toggle()
                }
                .keyboardShortcut("l", modifiers: .command)
                .disabled(playerStore.currentTrack == nil)

                Button("搜索曲库") {
                    if playerStore.isPlayerExpanded {
                        playerStore.isPlayerExpanded = false
                    }
                    NotificationCenter.default.post(name: .lumiaMacFocusSearch, object: nil)
                }
                .keyboardShortcut("f", modifiers: .command)

                Divider()

                Picker("逐字歌词字号", selection: Binding(
                    get: { playerStore.macLyricFontSize },
                    set: { playerStore.setMacLyricFontSize($0) }
                )) {
                    ForEach(MacLyricFontSize.allCases) { size in
                        Text(size.label).tag(size)
                    }
                }
            }
        }

        Settings {
            SettingsSheetView(showsDismissButton: false)
                .environment(libraryStore)
                .environment(playlistStore)
                .environment(downloadManager)
                .environment(localAudioStore)
                .environment(playerStore)
                .frame(minWidth: 560, idealWidth: 640, minHeight: 540, idealHeight: 680)
        }

        MenuBarExtra(
            isInserted: Binding(
                get: { playerStore.showMacMenuBarPlayer },
                set: { playerStore.setShowMacMenuBarPlayer($0) }
            )
        ) {
            MacMenuBarPlayerView()
                .environment(libraryStore)
                .environment(playlistStore)
                .environment(downloadManager)
                .environment(localAudioStore)
                .environment(playerStore)
        } label: {
            Image(systemName: playerStore.isPlaying ? "waveform" : "music.note")
                .accessibilityLabel("Lumia 迷你播控")
        }
        .menuBarExtraStyle(.window)
        #else
        WindowGroup {
            rootContentView
        }
        #endif
    }

    private var rootContentView: some View {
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
