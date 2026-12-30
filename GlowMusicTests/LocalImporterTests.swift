import XCTest

/// Phase 5 单元测试：本地音频导入、SHA-256 去重、同名外挂歌词绑定、元数据编辑、排序与磁盘空间释放
final class LocalImporterTests: XCTestCase {

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("glowmusic-local-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @MainActor
    func testImportDeduplicationSidecarLyricsSortEditAndDelete() async throws {
        let storageDir = try makeTempDir()
        let dropDir = try makeTempDir()
        defer {
            try? FileManager.default.removeItem(at: storageDir)
            try? FileManager.default.removeItem(at: dropDir)
        }

        let songA = dropDir.appendingPathComponent("周杰伦 - 晴天.mp3")
        let songALrc = dropDir.appendingPathComponent("周杰伦 - 晴天.lrc")
        let songB = dropDir.appendingPathComponent("Beyond - 海阔天空.flac")

        try Data(repeating: 0x11, count: 10_000).write(to: songA)
        try "[00:01.00]故事的小黄花".write(to: songALrc, atomically: true, encoding: .utf8)
        try Data(repeating: 0x22, count: 50_000).write(to: songB)

        let store = LocalAudioStore(storageDirectory: storageDir)
        let report1 = await store.importURLs([dropDir])
        XCTAssertEqual(report1.importedTracks.count, 2)
        XCTAssertEqual(report1.skippedDuplicates, 0)
        XCTAssertEqual(store.tracks.count, 2)
        XCTAssertEqual(store.totalBytes, 60_000)

        // 验证文件名回退解析与外挂 .lrc 自动绑定
        let importedA = try XCTUnwrap(store.tracks.first(where: { $0.title == "晴天" }))
        XCTAssertEqual(importedA.artist, "周杰伦")
        XCTAssertTrue(importedA.isLocalAudioFile)
        XCTAssertEqual(importedA.inlineLyricFormat, .lrc)
        XCTAssertEqual(importedA.inlineLyricContent, "[00:01.00]故事的小黄花")

        // 重复导入同一目录应全部 SHA-256 去重
        let report2 = await store.importURLs([dropDir])
        XCTAssertEqual(report2.importedTracks.count, 0)
        XCTAssertEqual(report2.skippedDuplicates, 2)
        XCTAssertEqual(store.tracks.count, 2)

        // 验证按文件大小降序排序（50KB FLAC 在前）
        let bySize = store.sortedTracks(order: .sizeDescending)
        XCTAssertEqual(bySize.first?.title, "海阔天空")

        // 编辑元数据并验证重启持久化
        store.updateMetadata(trackKey: importedA.canonicalKey, title: "晴天 (无损版)", artist: "周杰伦", album: "叶惠美")
        store.flushPendingWrites()

        let reloaded = LocalAudioStore(storageDirectory: storageDir)
        let edited = try XCTUnwrap(reloaded.tracks.first(where: { $0.canonicalKey == importedA.canonicalKey }))
        XCTAssertEqual(edited.title, "晴天 (无损版)")
        XCTAssertEqual(edited.album, "叶惠美")
        let diskURL = try XCTUnwrap(reloaded.fileURL(for: edited))
        XCTAssertTrue(FileManager.default.fileExists(atPath: diskURL.path))

        // 删除后磁盘文件与索引同步释放
        reloaded.deleteTracks(keys: [edited.canonicalKey])
        XCTAssertEqual(reloaded.tracks.count, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: diskURL.path))
    }
}
