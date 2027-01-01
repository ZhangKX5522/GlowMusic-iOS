import XCTest

/// Phase 1 & Phase 2 单元测试：
/// 1. 音源策略默认隐藏 QQ/酷狗并保留全平台歌词竞速可选开关
/// 2. 多播放列表独立保存当前曲目、精确播放位置、播放/暂停状态与倍速
/// 3. 切换播放列表后旧列表历史与断点不被清空，切回与冷重启后精准恢复
final class PlaylistStateTests: XCTestCase {

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("glowmusic-pl-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeDemoTrack(id: String, title: String, duration: Double) -> TrackItem {
        TrackItem(
            id: id,
            rawId: id,
            backend: "local",
            title: title,
            artist: "测试艺人",
            album: "测试专辑",
            durationSec: duration,
            inlineLyricFormat: .lrc,
            inlineLyricContent: "[00:00.00]测试歌词"
        )
    }

    func testDefaultSourcePolicyHidesQQAndKugouWhileKeepingLyricRacing() {
        let policy = AudioSourcePolicy.default
        XCTAssertFalse(policy.enableQQMusic)
        XCTAssertFalse(policy.enableKugou)
        XCTAssertFalse(policy.enableAppleMusicSearch)
        XCTAssertTrue(policy.enableMultiPlatformLyricRacing)
        XCTAssertEqual(policy.enabledSyncPlatforms, [.netease])
        XCTAssertEqual(policy.enabledCatalogBackends, ["netease"])
        XCTAssertEqual(policy.enabledSearchFilters, [.netease])
        XCTAssertEqual(policy.allowedLyricPlatformProviders, ["qq", "kugou", "netease"])

        var restricted = policy
        restricted.enableMultiPlatformLyricRacing = false
        XCTAssertEqual(restricted.allowedLyricPlatformProviders, ["netease"])

        restricted.enableQQMusic = true
        XCTAssertEqual(restricted.enabledSyncPlatforms, [.netease, .qq])
        XCTAssertEqual(restricted.allowedLyricPlatformProviders, ["netease", "qq"])
    }

    @MainActor
    func testMultiplePlaylistsPreserveIndependentPositionsAndStatesAcrossSwitches() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let defaultsSuite = "glowmusic.pl.test.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: defaultsSuite))
        defer { defaults.removePersistentDomain(forName: defaultsSuite) }

        let lib = LibraryStore(storageDirectory: dir)
        let plStore = PlaylistStore(storageDirectory: dir)
        let player = PlayerStore(library: lib, playlists: plStore, defaults: defaults)
        defer { player.audio.stopForTrackSwitch() }

        let tA1 = makeDemoTrack(id: "demo:a1", title: "音乐 A1", duration: 240)
        let tA2 = makeDemoTrack(id: "demo:a2", title: "音乐 A2", duration: 300)
        let tB1 = makeDemoTrack(id: "demo:b1", title: "播客 B1", duration: 1800)
        let tB2 = makeDemoTrack(id: "demo:b2", title: "播客 B2", duration: 2400)

        let listA = plStore.createPlaylist(name: "歌单 A", kind: .music, initialTracks: [tA1, tA2])
        let listB = plStore.createPlaylist(name: "播客 B", kind: .podcast, initialTracks: [tB1, tB2])

        // 1. 播放列表 B 第 2 集并停在 15:40 (940s) 暂停态，倍速 1.5x
        player.playTrackInPlaylist(listB.id, at: 1)
        player.setPlaybackRate(1.5)
        player.seek(to: 940)
        player.togglePlayPause() // 暂停在 940s
        XCTAssertFalse(player.isPlaying)
        XCTAssertEqual(player.currentTimeSec, 940, accuracy: 0.5)

        // 2. 切去播放列表 A 第 2 首并播放至 01:23 (83s) 保持播放态
        player.playTrackInPlaylist(listA.id, at: 1)
        player.seek(to: 83)
        XCTAssertTrue(player.isPlaying)
        XCTAssertEqual(player.activePlaylistId, listA.id)

        // 验证列表 B 的独立历史与断点绝未被清空！
        let savedB = try XCTUnwrap(plStore.playlist(id: listB.id))
        XCTAssertEqual(savedB.playbackState.currentTrackKey, tB2.canonicalKey)
        XCTAssertEqual(savedB.playbackState.currentTrackIndex, 1)
        XCTAssertEqual(savedB.playbackState.positionSec, 940, accuracy: 0.5)
        XCTAssertFalse(savedB.playbackState.wasPlaying)
        XCTAssertEqual(savedB.playbackState.playbackRate, 1.5, accuracy: 0.01)

        // 3. 恢复列表 B：应精确恢复至 tB2 的 15:40 暂停态（不自动开播）与 1.5x 倍速，同时完整保留列表 A 在 83s 播放态
        player.restorePlaylist(listB.id, forcePlay: nil)
        XCTAssertEqual(player.activePlaylistId, listB.id)
        XCTAssertEqual(player.currentTrack?.canonicalKey, tB2.canonicalKey)
        XCTAssertEqual(player.currentTimeSec, 940, accuracy: 0.5)
        XCTAssertFalse(player.isPlaying)
        XCTAssertEqual(player.playbackRate, 1.5, accuracy: 0.01)

        let savedA = try XCTUnwrap(plStore.playlist(id: listA.id))
        XCTAssertEqual(savedA.playbackState.currentTrackKey, tA2.canonicalKey)
        XCTAssertEqual(savedA.playbackState.currentTrackIndex, 1)
        XCTAssertEqual(savedA.playbackState.positionSec, 83, accuracy: 1.0)
        XCTAssertTrue(savedA.playbackState.wasPlaying)

        // 4. 切回列表 A：应恢复至 tA2 约 83s 且恢复为播放态、1.0x 倍速
        player.restorePlaylist(listA.id, forcePlay: nil)
        XCTAssertEqual(player.activePlaylistId, listA.id)
        XCTAssertEqual(player.currentTrack?.canonicalKey, tA2.canonicalKey)
        XCTAssertEqual(player.currentTimeSec, 83, accuracy: 1.0)
        XCTAssertTrue(player.isPlaying)
        XCTAssertEqual(player.playbackRate, 1.0, accuracy: 0.01)

        // 5. 模拟冷重启：持久化落盘后重建 PlaylistStore & PlayerStore，校验两份列表断点全部无损保留
        plStore.flushPendingWrites()
        let reloadedPlStore = PlaylistStore(storageDirectory: dir)
        let reloadedB = try XCTUnwrap(reloadedPlStore.playlist(id: listB.id))
        XCTAssertEqual(reloadedB.playbackState.currentTrackKey, tB2.canonicalKey)
        XCTAssertEqual(reloadedB.playbackState.positionSec, 940, accuracy: 0.5)
        XCTAssertFalse(reloadedB.playbackState.wasPlaying)
        XCTAssertEqual(reloadedB.playbackState.playbackRate, 1.5, accuracy: 0.01)

        let reloadedPlayer = PlayerStore(library: LibraryStore(storageDirectory: dir), playlists: reloadedPlStore, defaults: defaults)
        defer { reloadedPlayer.audio.stopForTrackSwitch() }
        XCTAssertEqual(reloadedPlayer.activePlaylistId, listA.id)
        XCTAssertEqual(reloadedPlayer.currentTrack?.canonicalKey, tA2.canonicalKey)
        XCTAssertEqual(reloadedPlayer.currentTimeSec, 83, accuracy: 1.0)
        XCTAssertFalse(reloadedPlayer.isPlaying) // 冷启动保持静默暂停不自动出声
    }

    @MainActor
    func testReorderingTracksKeepsSavedBreakpointAnchoredToSameTrack() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let plStore = PlaylistStore(storageDirectory: dir)
        let t1 = makeDemoTrack(id: "demo:1", title: "第一首", duration: 180)
        let t2 = makeDemoTrack(id: "demo:2", title: "第二首", duration: 200)
        let t3 = makeDemoTrack(id: "demo:3", title: "第三首", duration: 220)
        let pl = plStore.createPlaylist(name: "排序测试", initialTracks: [t1, t2, t3])

        plStore.savePlaybackSnapshot(
            for: pl.id,
            trackKey: t3.canonicalKey,
            trackIndex: 2,
            positionSec: 125,
            wasPlaying: false,
            isShuffled: false,
            repeatMode: .off,
            playbackRate: 1.0,
            immediate: true
        )

        // 把 t3 拖到首位
        plStore.moveTracks(fromOffsets: IndexSet(integer: 2), toOffset: 0, in: pl.id)
        let updated = try XCTUnwrap(plStore.playlist(id: pl.id))
        XCTAssertEqual(updated.playbackState.currentTrackIndex, 0)
        XCTAssertEqual(updated.playbackState.currentTrackKey, t3.canonicalKey)
        XCTAssertEqual(updated.playbackState.positionSec, 125, accuracy: 0.1)
    }

    func testBilibiliSourcePolicyDefaultHiddenAndBackwardsCompatibleDecode() throws {
        let policy = AudioSourcePolicy.default
        XCTAssertFalse(policy.enableBilibili)
        XCTAssertFalse(policy.isBackendEnabled("bilibili"))
        XCTAssertFalse(policy.isPlatformEnabled(.bilibili))

        // 旧版 JSON 不含 enableBilibili 字段时，必须安全解码为 false
        let legacyJSON = #"{"enableQQMusic":false,"enableKugou":false,"enableAppleMusicSearch":false,"enableMultiPlatformLyricRacing":true}"#
        let decoded = try JSONDecoder().decode(AudioSourcePolicy.self, from: Data(legacyJSON.utf8))
        XCTAssertFalse(decoded.enableBilibili)

        var enabled = policy
        enabled.enableBilibili = true
        XCTAssertTrue(enabled.isBackendEnabled("bilibili"))
        XCTAssertTrue(enabled.isPlatformEnabled(.bilibili))
        XCTAssertEqual(enabled.enabledCatalogBackends, ["netease", "bilibili"])
        XCTAssertEqual(enabled.enabledSearchFilters, [.netease, .bilibili])
        XCTAssertEqual(enabled.enabledSyncPlatforms, [.netease, .bilibili])
        // 关闭全平台歌词竞速后，允许词源不包含 bilibili（避免无意义请求）
        enabled.enableMultiPlatformLyricRacing = false
        XCTAssertEqual(enabled.allowedLyricPlatformProviders, ["netease"])
    }

    func testBilibiliWbiSigningAndLyricTitleCleaning() {
        let signed = NativeBilibiliService.signWbiParams(
            ["bvid": "BV1xx411c7mD", "cid": "123456"],
            imgKey: "7cd084941338484aae1ad9425b84077c",
            subKey: "4932caff0ff746eab6f01bf08b70ac45",
            timestamp: 1700000000
        )
        let dict = Dictionary(uniqueKeysWithValues: signed)
        XCTAssertEqual(dict["wts"], "1700000000")
        XCTAssertEqual(dict["w_rid"]?.count, 32)
        XCTAssertTrue(dict["w_rid"]?.allSatisfy { $0.isHexDigit } == true)

        let c1 = NativeBilibiliService.cleanedLyricQuery(
            title: "【Hi-Res无损】周杰伦 - 晴天 (官方MV)",
            artist: "音乐搬运君"
        )
        XCTAssertEqual(c1.title, "晴天")
        XCTAssertEqual(c1.artist, "周杰伦")

        let c2 = NativeBilibiliService.cleanedLyricQuery(
            title: "【4K修复】《青花瓷》Live纯享",
            artist: "周杰伦"
        )
        XCTAssertTrue(c2.title.contains("青花瓷"))
        XCTAssertFalse(c2.title.contains("4K"))
    }

    func testMediaCacheLimitBudgetsAndPersistence() {
        let defaultsSuite = "glowmusic.cachelimit.test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: defaultsSuite)!
        defer { defaults.removePersistentDomain(forName: defaultsSuite) }

        XCTAssertEqual(MediaCacheLimitOption.loadPersisted(from: defaults), .mb512)
        MediaCacheLimitOption.gb1.save(to: defaults)
        XCTAssertEqual(MediaCacheLimitOption.loadPersisted(from: defaults), .gb1)
        XCTAssertGreaterThan(MediaCacheLimitOption.gb1.artworkBudgetBytes, MediaCacheLimitOption.mb256.artworkBudgetBytes)
        XCTAssertGreaterThanOrEqual(MediaCacheLimitOption.mb100.lyricBudgetBytes, 16 * 1024 * 1024)
        XCTAssertEqual(MediaCacheLimitOption.unlimited.artworkBudgetBytes, Int64.max)
        XCTAssertEqual(MediaCacheLimitOption.unlimited.lyricBudgetBytes, Int64.max)
    }
}
