import XCTest

/// Phase 4 单元测试：批量下载队列去重、付费播客 26KB 假成功拦截、离线本地文件登记与持久化恢复
final class DownloadManagerTests: XCTestCase {

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("glowmusic-dl-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func testTinyPaidPodcastAudioIsFlaggedAsRestricted() {
        // 实测场景：48 分钟付费广播剧返回 code=200 且 freeTrialInfo=nil，但文件仅 26,576 bytes 提示语音
        XCTAssertTrue(
            NativeNeteaseService.isSuspiciouslyTinyPaidNotice(
                sizeBytes: 26_576,
                durationSec: 2873,
                isPodcast: true,
                fee: 1
            )
        )
        // 正常 48 分钟 128k 播客约 46MB，不应被误拦截
        XCTAssertFalse(
            NativeNeteaseService.isSuspiciouslyTinyPaidNotice(
                sizeBytes: 46_000_000,
                durationSec: 2873,
                isPodcast: true,
                fee: 0
            )
        )
    }

    @MainActor
    func testBatchDownloadRegistrationDeduplicationAndPersistence() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let suite = "glowmusic.dl.test.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let sampleAudio = dir.appendingPathComponent("sample.mp3")
        try Data(repeating: 0xAA, count: 65_536).write(to: sampleAudio)

        let song = TrackItem(id: "ne:1001", rawId: "1001", backend: "netease", title: "测试歌曲", artist: "歌手", durationSec: 200)
        let episode = TrackItem(
            id: "ne-ep:2002",
            rawId: "99002",
            backend: "netease",
            title: "故事FM 第 1 期",
            artist: "故事FM",
            durationSec: 1200,
            mediaKind: .podcastEpisode,
            podcastRadioId: "350038649",
            podcastProgramId: "2002"
        )

        let manager = DownloadManager(storageDirectory: dir, defaults: defaults) { _, _ in
            .restricted(reason: "测试受限拦截")
        }
        try manager.registerCompletedLocalFile(for: song, fileURL: sampleAudio, qualityLabel: "极高 320k", sourceGroupTitle: "我的歌单")
        try manager.registerCompletedLocalFile(for: episode, fileURL: sampleAudio, qualityLabel: "标准 128k", sourceGroupTitle: "故事FM")

        XCTAssertTrue(manager.isDownloaded(song))
        XCTAssertTrue(manager.isDownloaded(episode))
        XCTAssertNotNil(manager.localFileURL(for: song))
        XCTAssertNotNil(manager.localFileURL(for: episode))
        XCTAssertEqual(manager.completedMusicRecords.count, 1)
        XCTAssertEqual(manager.completedPodcastRecords.count, 1)
        XCTAssertEqual(manager.totalDownloadedBytes, 65_536 * 2)

        // 重复批量入队已完成项应自动跳过，不重复消耗网络
        let batchResult = manager.enqueueBatch([song, episode])
        XCTAssertEqual(batchResult.enqueued, 0)
        XCTAssertEqual(batchResult.skippedExisting, 2)

        // 持久化落盘并重启校验相对路径依然有效
        manager.flushPendingWrites()
        let reloaded = DownloadManager(storageDirectory: dir, defaults: defaults)
        XCTAssertTrue(reloaded.isDownloaded(song))
        XCTAssertTrue(reloaded.isDownloaded(episode))
        XCTAssertNotNil(reloaded.localFileURL(for: song))

        // 删除后应同时释放本地文件
        let cachedURL = try XCTUnwrap(reloaded.localFileURL(for: song))
        reloaded.deleteRecord(recordId: song.canonicalKey)
        XCTAssertFalse(reloaded.isDownloaded(song))
        XCTAssertFalse(FileManager.default.fileExists(atPath: cachedURL.path))
    }
}
