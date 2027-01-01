import CryptoKit
import Foundation
import Observation
import QuartzCore

/// 后台原子写盘队列：持久化 `downloads-index.json`，避免进度高频回调卡顿主线程
private final class DownloadIndexWriter: @unchecked Sendable {
    static let shared = DownloadIndexWriter()

    private let queue = DispatchQueue(label: "com.glowmusic.downloadIndexWriter", qos: .utility)
    private let lock = NSLock()
    private var latestVersion: [String: UInt64] = [:]

    func enqueue(bundle: DownloadsPersistenceBundle, to fileURL: URL, backupURL: URL, version: UInt64) {
        let key = fileURL.standardizedFileURL.path
        lock.lock()
        latestVersion[key] = version
        lock.unlock()

        queue.async { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let cur = self.latestVersion[key] ?? 0
            self.lock.unlock()
            if version < cur { return }
            do {
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                let data = try encoder.encode(bundle)
                let fm = FileManager.default
                let dir = fileURL.deletingLastPathComponent()
                try fm.createDirectory(at: dir, withIntermediateDirectories: true)
                if fm.fileExists(atPath: fileURL.path),
                   let old = try? Data(contentsOf: fileURL),
                   (try? JSONDecoder().decode(DownloadsPersistenceBundle.self, from: old)) != nil {
                    try? old.write(to: backupURL, options: .atomic)
                }
                let tmp = dir.appendingPathComponent(".\(fileURL.lastPathComponent).\(UUID().uuidString).tmp")
                try data.write(to: tmp, options: [])
                do {
                    _ = try fm.replaceItemAt(fileURL, withItemAt: tmp, backupItemName: nil, options: [])
                } catch {
                    try? fm.removeItem(at: tmp)
                    throw error
                }
            } catch {}
        }
    }

    func flush() {
        queue.sync {}
    }
}

/// 系统后台 URLSession 唤醒完成回调注册表：
/// 配合 `GlowMusicAppDelegate.application(_:handleEventsForBackgroundURLSession:completionHandler:)` 使用，
/// 在锁屏/退后台完成流式下载落盘后通过 `urlSessionDidFinishEvents(forBackgroundURLSession:)` 安全交还控制权给系统。
final class DownloadBackgroundSessionCoordinator: @unchecked Sendable {
    static let shared = DownloadBackgroundSessionCoordinator()

    private let lock = NSLock()
    private var handlers: [String: () -> Void] = [:]

    func registerCompletionHandler(_ handler: @escaping () -> Void, for identifier: String) {
        lock.lock()
        handlers[identifier] = handler
        lock.unlock()
    }

    func completeEvents(for identifier: String) {
        lock.lock()
        let handler = handlers.removeValue(forKey: identifier)
        lock.unlock()
        guard let handler else { return }
        DispatchQueue.main.async {
            handler()
        }
    }
}

/// URLSessionDownloadDelegate 桥接器（隔离非 MainActor 回调，支持后台保活流式磁盘下载、HTTP 206 断点续传与 403/410 过期链接识别）
private final class DownloadSessionDelegateBridge: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    var onProgress: (@Sendable (String, Int64, Int64) -> Void)?
    var onFinished: (@Sendable (String, URL, Int?, String?) -> Void)?
    var onFailed: (@Sendable (String, Error, Data?) -> Void)?
    var onBackgroundEventsFinished: (@Sendable (String) -> Void)?

    private let taskMapLock = NSLock()
    private var recordIdByTaskId: [Int: String] = [:]

    func register(taskId: Int, recordId: String) {
        taskMapLock.lock()
        recordIdByTaskId[taskId] = recordId
        taskMapLock.unlock()
    }

    func unregister(task: URLSessionTask) -> String? {
        taskMapLock.lock()
        let mapped = recordIdByTaskId.removeValue(forKey: task.taskIdentifier)
        taskMapLock.unlock()
        return mapped ?? task.taskDescription
    }

    func lookup(task: URLSessionTask) -> String? {
        taskMapLock.lock()
        let mapped = recordIdByTaskId[task.taskIdentifier]
        taskMapLock.unlock()
        return mapped ?? task.taskDescription
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        guard let rid = lookup(task: downloadTask) else { return }
        onProgress?(rid, totalBytesWritten, totalBytesExpectedToWrite)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        guard let rid = lookup(task: downloadTask) else { return }
        let http = downloadTask.response as? HTTPURLResponse
        let statusCode = http?.statusCode
        let mime = http?.mimeType
        // URLSession 在此回调返回后会立即清理临时文件，因此同步搬运至同目录暂存位置再移交 MainActor
        let fm = FileManager.default
        let staging = fm.temporaryDirectory.appendingPathComponent("glow-dl-\(UUID().uuidString).part")
        do {
            if fm.fileExists(atPath: staging.path) {
                try? fm.removeItem(at: staging)
            }
            try fm.moveItem(at: location, to: staging)
            onFinished?(rid, staging, statusCode, mime)
        } catch {
            onFailed?(rid, error, nil)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let rid = unregister(task: task) else { return }
        guard let error else { return }
        let nsErr = error as NSError
        let resumeData = nsErr.userInfo[NSURLSessionDownloadTaskResumeData] as? Data
        onFailed?(rid, error, resumeData)
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        guard let identifier = session.configuration.identifier else { return }
        onBackgroundEventsFinished?(identifier)
    }
}

/// 统一批量下载与离线内容管理引擎：
/// - 同时支持歌曲播放列表与播客单集批量下载、并发控制（1–3 路）、暂停/断点续传、失败重试与存储管理
/// - 严格执行 JIT（启动前）URL 解析，彻底规避网易云 CDN `expi=1200` 20 分钟过期问题；若断点恢复遇 403/410 自动刷新链接重下
/// - 音频落盘后自动附带离线缓存专辑封面与歌曲逐字歌词，实现真正飞行模式离线播放
@Observable
@MainActor
final class DownloadManager {
    static var backgroundSessionIdentifier: String {
        "\(Bundle.main.bundleIdentifier ?? "com.glowmusic.app").downloads.bg"
    }

    private(set) var records: [DownloadedRecord] = []
    var settings: DownloadSettings = .default

    let rootDirectory: URL
    private let useBackgroundSession: Bool
    private let audioDirectory: URL
    private let resumeDirectory: URL
    private let indexFileURL: URL
    private let indexBackupURL: URL
    private let defaults: UserDefaults
    private let settingsKey = "glowmusic.downloadSettings.v1"

    private let delegateBridge = DownloadSessionDelegateBridge()
    private var urlSession: URLSession!
    @ObservationIgnored private let liveActivity: DownloadLiveActivityCoordinator?
    @ObservationIgnored private var activeTasks: [String: URLSessionDownloadTask] = [:]
    @ObservationIgnored private var activeResolveTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var retryFreshURLRecordIds: Set<String> = []
    @ObservationIgnored private var lastProgressEmitAt: [String: CFTimeInterval] = [:]
    @ObservationIgnored private var recordIndexById: [String: Int] = [:]
    private var writeVersion: UInt64 = 0

    /// 供单元测试注入自定义流解析器，避免访问真实公网
    typealias StreamResolver = @Sendable (TrackItem, NetEaseQuality) async -> NativeNeteaseService.DownloadResolveOutcome
    private let customStreamResolver: StreamResolver?

    init(
        storageDirectory: URL? = nil,
        defaults: UserDefaults = .standard,
        streamResolver: StreamResolver? = nil,
        useBackgroundSession: Bool? = nil
    ) {
        self.defaults = defaults
        self.customStreamResolver = streamResolver
        let isProduction = (storageDirectory == nil)
        let enableBg = useBackgroundSession ?? isProduction
        self.useBackgroundSession = enableBg
        self.liveActivity = isProduction ? DownloadLiveActivityCoordinator() : nil
        let baseDir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let root = storageDirectory ?? baseDir.appendingPathComponent("GlowMusic/Downloads", isDirectory: true)
        self.rootDirectory = root
        self.audioDirectory = root.appendingPathComponent("audio", isDirectory: true)
        self.resumeDirectory = root.appendingPathComponent("resume", isDirectory: true)
        self.indexFileURL = root.appendingPathComponent("downloads-index.json")
        self.indexBackupURL = root.appendingPathComponent("downloads-index.backup.json")

        prepareDirectories()
        loadSettings()
        loadIndexFromDisk()
        configureURLSession()
        if enableBg {
            reattachExistingBackgroundTasks()
        }
    }

    // MARK: - Computed Views & Storage Stats

    var activeRecords: [DownloadedRecord] {
        records.filter { !$0.isCompleted }
    }

    var completedRecords: [DownloadedRecord] {
        records.filter { $0.isCompleted }
    }

    var completedMusicRecords: [DownloadedRecord] {
        records.filter { $0.isCompleted && !$0.isPodcast }
    }

    var completedPodcastRecords: [DownloadedRecord] {
        records.filter { $0.isCompleted && $0.isPodcast }
    }

    var activeTransferCount: Int {
        records.filter { $0.state.isActiveOrPending }.count
    }

    var totalDownloadedBytes: Int64 {
        completedRecords.reduce(0) { $0 + max($1.totalBytes, $1.bytesWritten) }
    }

    var musicDownloadedBytes: Int64 {
        completedMusicRecords.reduce(0) { $0 + max($1.totalBytes, $1.bytesWritten) }
    }

    var podcastDownloadedBytes: Int64 {
        completedPodcastRecords.reduce(0) { $0 + max($1.totalBytes, $1.bytesWritten) }
    }

    // MARK: - Offline-First Lookup (Priority 0 for PlayerStore)

    func record(for track: TrackItem) -> DownloadedRecord? {
        record(forKey: track.canonicalKey)
    }

    func record(forKey key: String) -> DownloadedRecord? {
        guard let idx = recordIndexById[key], records.indices.contains(idx) else { return nil }
        return records[idx]
    }

    func isDownloaded(_ track: TrackItem) -> Bool {
        localFileURL(for: track) != nil
    }

    /// 返回已下载音频的真实本机文件 URL（若磁盘文件丢失则自动返回 nil）
    func localFileURL(for track: TrackItem) -> URL? {
        // 1. 本地导入文件本身携带的沙盒相对路径（由 LocalAudioStore 管理，位于 GlowMusic/LocalAudio/...）
        if let localRel = track.localFileRelativePath, !localRel.isEmpty {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            let candidate = appSupport.appendingPathComponent("GlowMusic", isDirectory: true).appendingPathComponent(localRel)
            if FileManager.default.fileExists(atPath: candidate.path) {
                return candidate
            }
            let direct = rootDirectory.appendingPathComponent(localRel)
            if FileManager.default.fileExists(atPath: direct.path) {
                return direct
            }
        }
        // 2. 通过 DownloadManager 离线下载的音频
        guard let rec = record(for: track), rec.isCompleted, let rel = rec.localRelativePath else {
            return nil
        }
        let url = rootDirectory.appendingPathComponent(rel)
        guard FileManager.default.fileExists(atPath: url.path) else {
            return nil
        }
        return url
    }

    func downloadedCount(in tracks: [TrackItem]) -> Int {
        tracks.reduce(0) { acc, t in acc + (isDownloaded(t) ? 1 : 0) }
    }

    // MARK: - Settings

    func updateSettings(_ newSettings: DownloadSettings) {
        var clamped = newSettings
        clamped.maxConcurrentDownloads = max(1, min(3, clamped.maxConcurrentDownloads))
        let wifiChanged = (clamped.wifiOnly != settings.wifiOnly)
        settings = clamped
        if let data = try? JSONEncoder().encode(clamped) {
            defaults.set(data, forKey: settingsKey)
        }
        if wifiChanged && !useBackgroundSession {
            reconfigureSessionForNetworkPolicy()
        }
        scheduleNextDownloadsIfNeeded()
    }

    // MARK: - Batch & Single Enqueue

    @discardableResult
    func enqueue(_ track: TrackItem, sourceGroupTitle: String? = nil) -> Bool {
        let res = enqueueBatch([track], sourceGroupTitle: sourceGroupTitle)
        return res.enqueued > 0
    }

    /// 批量加入下载队列（自动去重已完成/进行中曲目；支持歌曲播放列表与播客单集）
    @discardableResult
    func enqueueBatch(_ tracks: [TrackItem], sourceGroupTitle: String? = nil) -> (enqueued: Int, skippedExisting: Int) {
        var enqueuedIds: [String] = []
        var enqueued = 0
        var skipped = 0
        var seenInBatch = Set<String>()

        for raw in tracks {
            let key = raw.canonicalKey
            guard seenInBatch.insert(key).inserted else { continue }
            if raw.isLocalAudioFile {
                skipped += 1
                continue
            }
            if let idx = recordIndexById[key], records.indices.contains(idx) {
                let existing = records[idx]
                if existing.isCompleted, let rel = existing.localRelativePath,
                   FileManager.default.fileExists(atPath: rootDirectory.appendingPathComponent(rel).path) {
                    skipped += 1
                    continue
                }
                if existing.state.isActiveOrPending {
                    skipped += 1
                    continue
                }
                // 失败/受限/已暂停重新排队
                records[idx].state = .queued
                records[idx].errorMessage = nil
                if let group = sourceGroupTitle, !group.isEmpty {
                    records[idx].sourceGroupTitle = group
                }
                enqueuedIds.append(key)
                enqueued += 1
                continue
            }

            var item = raw
            item.key = key
            let rec = DownloadedRecord(
                id: key,
                track: item,
                sourceGroupTitle: sourceGroupTitle,
                state: .queued,
                progress: 0,
                bytesWritten: 0,
                totalBytes: item.fileSizeBytes ?? 0
            )
            records.insert(rec, at: 0)
            enqueuedIds.append(key)
            enqueued += 1
        }

        if enqueued > 0 {
            rebuildIndexMap()
            saveIndexNow()
            liveActivity?.noteBatchEnqueued(recordIds: enqueuedIds, groupTitle: sourceGroupTitle)
            liveActivity?.sync(records: records, force: true)
            scheduleNextDownloadsIfNeeded()
        }
        return (enqueued, skipped)
    }

    // MARK: - Task Control (Pause / Resume / Retry / Delete)

    func pause(recordId: String) {
        guard let idx = recordIndexById[recordId], records.indices.contains(idx) else { return }
        activeResolveTasks[recordId]?.cancel()
        activeResolveTasks.removeValue(forKey: recordId)

        if let task = activeTasks.removeValue(forKey: recordId) {
            let resumeURL = resumeFileURL(for: recordId)
            task.cancel { data in
                if let data, !data.isEmpty {
                    try? data.write(to: resumeURL, options: .atomic)
                }
            }
        }
        if records[idx].state != .completed {
            records[idx].state = .paused
            saveIndexNow()
            liveActivity?.sync(records: records, force: true)
        }
        scheduleNextDownloadsIfNeeded()
    }

    func resume(recordId: String) {
        guard let idx = recordIndexById[recordId], records.indices.contains(idx) else { return }
        guard records[idx].state == .paused || records[idx].state == .failed || records[idx].state == .restricted else { return }
        records[idx].state = .queued
        records[idx].errorMessage = nil
        saveIndexNow()
        liveActivity?.noteBatchEnqueued(recordIds: [recordId], groupTitle: records[idx].sourceGroupTitle)
        liveActivity?.sync(records: records, force: true)
        scheduleNextDownloadsIfNeeded()
    }

    func pauseAll() {
        for rec in records where rec.state.isActiveOrPending {
            pause(recordId: rec.id)
        }
        liveActivity?.sync(records: records, force: true)
    }

    func resumeAll() {
        var resumedIds: [String] = []
        for i in records.indices where records[i].state == .paused || records[i].state == .failed {
            records[i].state = .queued
            records[i].errorMessage = nil
            resumedIds.append(records[i].id)
        }
        if !resumedIds.isEmpty {
            saveIndexNow()
            liveActivity?.noteBatchEnqueued(recordIds: resumedIds, groupTitle: nil)
            liveActivity?.sync(records: records, force: true)
            scheduleNextDownloadsIfNeeded()
        }
    }

    func retryAllFailed() {
        var retriedIds: [String] = []
        for i in records.indices where records[i].state == .failed {
            records[i].state = .queued
            records[i].errorMessage = nil
            retriedIds.append(records[i].id)
        }
        if !retriedIds.isEmpty {
            saveIndexNow()
            liveActivity?.noteBatchEnqueued(recordIds: retriedIds, groupTitle: nil)
            liveActivity?.sync(records: records, force: true)
            scheduleNextDownloadsIfNeeded()
        }
    }

    func deleteRecord(recordId: String) {
        activeResolveTasks[recordId]?.cancel()
        activeResolveTasks.removeValue(forKey: recordId)
        if let task = activeTasks.removeValue(forKey: recordId) {
            task.cancel()
        }
        try? FileManager.default.removeItem(at: resumeFileURL(for: recordId))

        if let idx = recordIndexById[recordId], records.indices.contains(idx) {
            if let rel = records[idx].localRelativePath {
                try? FileManager.default.removeItem(at: rootDirectory.appendingPathComponent(rel))
            }
            records.remove(at: idx)
            rebuildIndexMap()
            saveIndexNow()
            liveActivity?.sync(records: records, force: true)
        }
        scheduleNextDownloadsIfNeeded()
    }

    func deleteRecords(ids: Set<String>) {
        for id in ids {
            deleteRecord(recordId: id)
        }
    }

    func clearCompleted(onlyPodcasts: Bool? = nil) {
        let targets = completedRecords.filter { rec in
            guard let onlyPodcasts else { return true }
            return rec.isPodcast == onlyPodcasts
        }
        deleteRecords(ids: Set(targets.map(\.id)))
    }

    /// 供测试或手工注入已完成记录并校验本地文件解析
    func registerCompletedLocalFile(
        for track: TrackItem,
        fileURL: URL,
        qualityLabel: String,
        sourceGroupTitle: String? = nil
    ) throws {
        let ext = fileURL.pathExtension.isEmpty ? "mp3" : fileURL.pathExtension.lowercased()
        let fileName = "\(Self.sha256Hex(track.canonicalKey)).\(ext)"
        let relPath = "audio/\(fileName)"
        let dest = rootDirectory.appendingPathComponent(relPath)
        let fm = FileManager.default
        if fm.fileExists(atPath: dest.path) {
            try fm.removeItem(at: dest)
        }
        try fm.copyItem(at: fileURL, to: dest)
        Self.markExcludedFromBackup(dest)
        let attrs = try? fm.attributesOfItem(atPath: dest.path)
        let size = (attrs?[.size] as? Int64) ?? 0

        var item = track
        item.key = track.canonicalKey
        item.fileSizeBytes = size
        item.downloadedQuality = qualityLabel

        let rec = DownloadedRecord(
            id: track.canonicalKey,
            track: item,
            sourceGroupTitle: sourceGroupTitle,
            state: .completed,
            progress: 1.0,
            bytesWritten: size,
            totalBytes: size,
            localRelativePath: relPath,
            fileExtension: ext,
            qualityLabel: qualityLabel,
            completedAt: Date().timeIntervalSince1970
        )
        if let idx = recordIndexById[rec.id], records.indices.contains(idx) {
            records[idx] = rec
        } else {
            records.insert(rec, at: 0)
        }
        rebuildIndexMap()
        saveIndexNow()
    }

    func flushPendingWrites() {
        saveIndexNow()
        DownloadIndexWriter.shared.flush()
    }

    // MARK: - Scheduling & JIT Resolution

    private func scheduleNextDownloadsIfNeeded() {
        let runningCount = activeTasks.count + activeResolveTasks.count
        let slots = max(0, settings.maxConcurrentDownloads - runningCount)
        guard slots > 0 else { return }

        // 按 FIFO 顺序启动最早入队的 queued 任务
        let queuedCandidates = records
            .filter { $0.state == .queued }
            .sorted { $0.createdAt < $1.createdAt }

        for rec in queuedCandidates.prefix(slots) {
            startDownload(for: rec.id)
        }
    }

    private func startDownload(for recordId: String) {
        guard let idx = recordIndexById[recordId], records.indices.contains(idx) else { return }
        let rec = records[idx]

        // 若存在断点 resumeData 且未要求强制刷新链接，优先尝试 HTTP 206 续传
        let resumeURL = resumeFileURL(for: recordId)
        if !retryFreshURLRecordIds.contains(recordId),
           let resumeData = try? Data(contentsOf: resumeURL),
           !resumeData.isEmpty {
            try? FileManager.default.removeItem(at: resumeURL)
            records[idx].state = .downloading
            records[idx].errorMessage = nil
            let task = urlSession.downloadTask(withResumeData: resumeData)
            task.taskDescription = recordId
            delegateBridge.register(taskId: task.taskIdentifier, recordId: recordId)
            activeTasks[recordId] = task
            task.resume()
            saveIndexNow()
            liveActivity?.sync(records: records, force: true)
            return
        }

        retryFreshURLRecordIds.remove(recordId)
        records[idx].state = .resolving
        records[idx].errorMessage = nil

        let track = rec.track
        let targetQuality = track.isPodcastEpisode ? settings.podcastQuality : settings.musicQuality
        let resolver = customStreamResolver

        activeResolveTasks[recordId] = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.activeResolveTasks.removeValue(forKey: recordId)
            }

            let outcome: NativeNeteaseService.DownloadResolveOutcome
            if let resolver {
                outcome = await resolver(track, targetQuality)
            } else if track.backend == "netease" {
                outcome = await NativeNeteaseService.shared.resolveDownloadableStream(for: track, quality: targetQuality)
            } else if track.backend == "bilibili" {
                let rawBiliQ = self.defaults.string(forKey: "glowmusic.localBilibiliQuality.v1") ?? ""
                let biliQ = BilibiliQuality(rawValue: rawBiliQ) ?? .high192k
                if let direct = await NativeBilibiliService.shared.resolveStream(
                    bvid: track.rawId,
                    cid: track.bilibiliCid,
                    quality: biliQ
                ) {
                    let wrapped = NativeNeteaseService.DirectStream(
                        url: direct.url,
                        ext: direct.ext,
                        qualityLabel: direct.qualityLabel,
                        bitrateKbps: direct.bitrateKbps,
                        isTrial: false,
                        headers: direct.headers,
                        expectedSizeBytes: direct.expectedSizeBytes
                    )
                    outcome = .ready(wrapped)
                } else {
                    outcome = .failed(reason: "未能获取到哔哩哔哩音频流直链")
                }
            } else {
                // 兼容用户手动开启的其他音源（QQ / 酷狗）单曲下载
                if let direct = await NativeMusicHub.shared.resolveTrackStream(
                    track: track,
                    neteaseQuality: targetQuality,
                    qqQuality: .mp3_320,
                    kugouQuality: .mp3_320,
                    allowFallback: false,
                    enabledBackends: [track.backend]
                ) {
                    if direct.isTrial {
                        outcome = .restricted(reason: "该音源仅返回试听片段，无法完整下载")
                    } else {
                        let wrapped = NativeNeteaseService.DirectStream(
                            url: direct.url,
                            ext: direct.ext,
                            qualityLabel: direct.qualityLabel,
                            bitrateKbps: direct.bitrateKbps,
                            isTrial: false,
                            headers: direct.headers
                        )
                        outcome = .ready(wrapped)
                    }
                } else {
                    outcome = .failed(reason: "未能获取到有效下载直链")
                }
            }

            guard !Task.isCancelled,
                  let curIdx = self.recordIndexById[recordId],
                  self.records.indices.contains(curIdx),
                  self.records[curIdx].state == .resolving else {
                self.scheduleNextDownloadsIfNeeded()
                return
            }

            switch outcome {
            case .restricted(let reason):
                self.records[curIdx].state = .restricted
                self.records[curIdx].errorMessage = reason
                self.saveIndexNow()
                self.liveActivity?.sync(records: self.records, force: true)
                self.scheduleNextDownloadsIfNeeded()

            case .failed(let reason):
                self.records[curIdx].state = .failed
                self.records[curIdx].errorMessage = reason
                self.saveIndexNow()
                self.liveActivity?.sync(records: self.records, force: true)
                self.scheduleNextDownloadsIfNeeded()

            case .ready(let stream):
                self.records[curIdx].state = .downloading
                self.records[curIdx].fileExtension = stream.ext
                self.records[curIdx].qualityLabel = stream.qualityLabel
                if let expected = stream.expectedSizeBytes, expected > 0 {
                    self.records[curIdx].totalBytes = expected
                }
                var req = URLRequest(url: stream.url)
                req.allowsCellularAccess = !self.settings.wifiOnly
                for (k, v) in stream.headers {
                    req.setValue(v, forHTTPHeaderField: k)
                }
                let task = self.urlSession.downloadTask(with: req)
                task.taskDescription = recordId
                self.delegateBridge.register(taskId: task.taskIdentifier, recordId: recordId)
                self.activeTasks[recordId] = task
                task.resume()
                self.saveIndexNow()
                self.liveActivity?.sync(records: self.records, force: true)
            }
        }
    }

    // MARK: - Delegate Event Handlers

    private func handleProgress(recordId: String, bytesWritten: Int64, totalBytes: Int64) {
        let now = CACurrentMediaTime()
        if let last = lastProgressEmitAt[recordId], now - last < 0.16, bytesWritten < totalBytes {
            return
        }
        lastProgressEmitAt[recordId] = now
        guard let idx = recordIndexById[recordId], records.indices.contains(idx) else { return }
        records[idx].bytesWritten = bytesWritten
        if totalBytes > 0 {
            records[idx].totalBytes = totalBytes
            records[idx].progress = min(1.0, max(0.0, Double(bytesWritten) / Double(totalBytes)))
        } else if records[idx].totalBytes > 0 {
            records[idx].progress = min(0.99, Double(bytesWritten) / Double(records[idx].totalBytes))
        }
        liveActivity?.sync(records: records, force: false)
    }

    private func handleFinished(recordId: String, tempFileURL: URL, statusCode: Int?, mimeType: String?) {
        activeTasks.removeValue(forKey: recordId)
        lastProgressEmitAt.removeValue(forKey: recordId)
        try? FileManager.default.removeItem(at: resumeFileURL(for: recordId))

        guard let idx = recordIndexById[recordId], records.indices.contains(idx) else {
            try? FileManager.default.removeItem(at: tempFileURL)
            scheduleNextDownloadsIfNeeded()
            return
        }

        // 若旧 resumeData 续传遇到 403/410（expi=1200 链接过期），自动静默重新 JIT 解析新链接重试一次！
        if let code = statusCode, (code == 403 || code == 410 || code == 416) {
            try? FileManager.default.removeItem(at: tempFileURL)
            if !retryFreshURLRecordIds.contains(recordId) {
                retryFreshURLRecordIds.insert(recordId)
                records[idx].state = .queued
                records[idx].bytesWritten = 0
                records[idx].progress = 0
                saveIndexNow()
                scheduleNextDownloadsIfNeeded()
                return
            }
            records[idx].state = .failed
            records[idx].errorMessage = "下载链接已过期或被拒绝 (HTTP \(code))"
            saveIndexNow()
            scheduleNextDownloadsIfNeeded()
            return
        }

        if let code = statusCode, !(200...299).contains(code) {
            try? FileManager.default.removeItem(at: tempFileURL)
            records[idx].state = .failed
            records[idx].errorMessage = "服务器返回异常状态码 (HTTP \(code))"
            saveIndexNow()
            scheduleNextDownloadsIfNeeded()
            return
        }

        let fm = FileManager.default
        let actualSize = ((try? fm.attributesOfItem(atPath: tempFileURL.path))?[.size] as? Int64) ?? 0
        // 再次兜底拦截极小损坏/付费提示文件
        if actualSize < 4096 || (records[idx].track.backend == "netease" && NativeNeteaseService.isSuspiciouslyTinyPaidNotice(
            sizeBytes: actualSize,
            durationSec: records[idx].track.durationSec,
            isPodcast: records[idx].isPodcast,
            fee: nil
        )) {
            try? fm.removeItem(at: tempFileURL)
            records[idx].state = .restricted
            records[idx].errorMessage = "返回音频为受限试听或无效片段，已自动拦截"
            saveIndexNow()
            scheduleNextDownloadsIfNeeded()
            return
        }

        let ext = Self.resolveExtension(preferred: records[idx].fileExtension, mimeType: mimeType)
        let fileName = "\(Self.sha256Hex(recordId)).\(ext)"
        let relPath = "audio/\(fileName)"
        let finalURL = rootDirectory.appendingPathComponent(relPath)

        do {
            try fm.createDirectory(at: audioDirectory, withIntermediateDirectories: true)
            if fm.fileExists(atPath: finalURL.path) {
                try fm.removeItem(at: finalURL)
            }
            try fm.moveItem(at: tempFileURL, to: finalURL)
            Self.markExcludedFromBackup(finalURL)

            records[idx].state = .completed
            records[idx].progress = 1.0
            records[idx].bytesWritten = actualSize
            records[idx].totalBytes = actualSize
            records[idx].localRelativePath = relPath
            records[idx].fileExtension = ext
            records[idx].errorMessage = nil
            records[idx].completedAt = Date().timeIntervalSince1970
            records[idx].track.fileSizeBytes = actualSize
            records[idx].track.downloadedQuality = records[idx].qualityLabel
            saveIndexNow()

            // 真离线附带缓存：后台顺带缓存高清封面与歌曲同步歌词，飞行模式照常展示流体封面背景与逐字歌词
            let trackSnapshot = records[idx].track
            let cacheLyrics = settings.cacheLyricsWithAudio && !trackSnapshot.isPodcastEpisode
            Task(priority: .utility) {
                if !trackSnapshot.artworkUrl.isEmpty {
                    _ = await ArtworkCacheActor.shared.loadArtwork(
                        urlString: trackSnapshot.artworkUrl,
                        bridgeBaseURL: BridgeAPIClient.defaultBaseURL,
                        includeDataUrl: false,
                        maxPixelSize: 800
                    )
                }
                if cacheLyrics {
                    let lyricTrack: TrackItem = {
                        guard trackSnapshot.backend == "bilibili" else { return trackSnapshot }
                        var cleaned = trackSnapshot
                        let pair = NativeBilibiliService.cleanedLyricQuery(title: trackSnapshot.title, artist: trackSnapshot.artist)
                        cleaned.title = pair.title
                        cleaned.artist = pair.artist
                        return cleaned
                    }()
                    _ = await NativeLyricsService.shared.resolveAutoLyrics(
                        track: lyricTrack,
                        sourcePref: .auto,
                        storefront: .cn,
                        autoBackfillTranslation: true,
                        deferTranslationBackfill: false,
                        force: false
                    )
                }
            }
        } catch {
            try? fm.removeItem(at: tempFileURL)
            records[idx].state = .failed
            records[idx].errorMessage = "保存本地音频失败：\(error.localizedDescription)"
            saveIndexNow()
        }

        liveActivity?.sync(records: records, force: true)
        scheduleNextDownloadsIfNeeded()
    }

    private func handleFailed(recordId: String, error: Error, resumeData: Data?) {
        activeTasks.removeValue(forKey: recordId)
        lastProgressEmitAt.removeValue(forKey: recordId)

        let nsErr = error as NSError
        if nsErr.domain == NSURLErrorDomain && nsErr.code == NSURLErrorCancelled {
            liveActivity?.sync(records: records, force: true)
            scheduleNextDownloadsIfNeeded()
            return
        }

        if let resumeData, !resumeData.isEmpty {
            try? resumeData.write(to: resumeFileURL(for: recordId), options: .atomic)
        }

        if let idx = recordIndexById[recordId], records.indices.contains(idx), records[idx].state != .paused {
            records[idx].state = .failed
            records[idx].errorMessage = error.localizedDescription
            saveIndexNow()
        }
        liveActivity?.sync(records: records, force: true)
        scheduleNextDownloadsIfNeeded()
    }

    // MARK: - Private Setup & Persistence

    private func prepareDirectories() {
        let fm = FileManager.default
        try? fm.createDirectory(at: audioDirectory, withIntermediateDirectories: true)
        try? fm.createDirectory(at: resumeDirectory, withIntermediateDirectories: true)
        Self.markExcludedFromBackup(rootDirectory)
    }

    private func configureURLSession() {
        delegateBridge.onProgress = { [weak self] rid, written, total in
            Task { @MainActor [weak self] in
                self?.handleProgress(recordId: rid, bytesWritten: written, totalBytes: total)
            }
        }
        delegateBridge.onFinished = { [weak self] rid, tmpURL, statusCode, mime in
            Task { @MainActor [weak self] in
                self?.handleFinished(recordId: rid, tempFileURL: tmpURL, statusCode: statusCode, mimeType: mime)
            }
        }
        delegateBridge.onFailed = { [weak self] rid, err, resumeData in
            Task { @MainActor [weak self] in
                self?.handleFailed(recordId: rid, error: err, resumeData: resumeData)
            }
        }
        delegateBridge.onBackgroundEventsFinished = { identifier in
            DownloadBackgroundSessionCoordinator.shared.completeEvents(for: identifier)
        }
        reconfigureSessionForNetworkPolicy()
    }

    private func reconfigureSessionForNetworkPolicy() {
        let cfg: URLSessionConfiguration
        if useBackgroundSession {
            cfg = URLSessionConfiguration.background(withIdentifier: Self.backgroundSessionIdentifier)
            cfg.isDiscretionary = false
            cfg.sessionSendsLaunchEvents = true
            // 后台会话不允许轻易销毁重建，仅 Wi-Fi 策略通过每条 URLRequest.allowsCellularAccess 实时生效
            cfg.allowsCellularAccess = true
        } else {
            cfg = URLSessionConfiguration.default
            cfg.allowsCellularAccess = !settings.wifiOnly
        }
        cfg.waitsForConnectivity = true
        cfg.timeoutIntervalForRequest = 30
        cfg.timeoutIntervalForResource = 7200
        cfg.httpMaximumConnectionsPerHost = 4
        urlSession = URLSession(configuration: cfg, delegate: delegateBridge, delegateQueue: nil)
    }

    /// 冷启或后台唤醒后自动接管仍在系统后台守护进程中运行的下载任务，避免任务失联或被误标为已暂停
    private func reattachExistingBackgroundTasks() {
        urlSession.getAllTasks { [weak self] tasks in
            let downloads = tasks.compactMap { $0 as? URLSessionDownloadTask }
            guard !downloads.isEmpty else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                var reattachedIds: [String] = []
                for task in downloads {
                    guard task.state == .running || task.state == .suspended,
                          let rid = task.taskDescription,
                          let idx = self.recordIndexById[rid],
                          self.records.indices.contains(idx) else { continue }
                    self.delegateBridge.register(taskId: task.taskIdentifier, recordId: rid)
                    self.activeTasks[rid] = task
                    if task.state == .running {
                        self.records[idx].state = .downloading
                        reattachedIds.append(rid)
                    }
                }
                if !reattachedIds.isEmpty {
                    self.saveIndexNow()
                    self.liveActivity?.noteBatchEnqueued(recordIds: reattachedIds, groupTitle: nil)
                    self.liveActivity?.sync(records: self.records, force: true)
                }
            }
        }
    }

    private func loadSettings() {
        if let data = defaults.data(forKey: settingsKey),
           let decoded = try? JSONDecoder().decode(DownloadSettings.self, from: data) {
            settings = decoded
        }
    }

    private func loadIndexFromDisk() {
        DownloadIndexWriter.shared.flush()
        let fm = FileManager.default
        guard fm.fileExists(atPath: indexFileURL.path) else {
            records = []
            rebuildIndexMap()
            return
        }
        let bundle: DownloadsPersistenceBundle?
        if let data = try? Data(contentsOf: indexFileURL),
           let decoded = try? JSONDecoder().decode(DownloadsPersistenceBundle.self, from: data) {
            bundle = decoded
        } else if let backup = try? Data(contentsOf: indexBackupURL),
                  let decoded = try? JSONDecoder().decode(DownloadsPersistenceBundle.self, from: backup) {
            bundle = decoded
        } else {
            bundle = nil
        }

        var loaded = bundle?.records ?? []
        // 上次意外中断的下载中任务恢复为 paused，避免假死在 downloading 状态；校验已完成文件仍存在磁盘
        for i in loaded.indices {
            if loaded[i].state == .downloading || loaded[i].state == .resolving {
                loaded[i].state = .paused
            } else if loaded[i].state == .completed {
                if let rel = loaded[i].localRelativePath,
                   !fm.fileExists(atPath: rootDirectory.appendingPathComponent(rel).path) {
                    loaded[i].state = .failed
                    loaded[i].errorMessage = "本地缓存文件已被清理，可点击重新下载"
                    loaded[i].localRelativePath = nil
                }
            }
        }
        records = loaded
        rebuildIndexMap()
    }

    private func rebuildIndexMap() {
        var map: [String: Int] = [:]
        map.reserveCapacity(records.count)
        for (i, r) in records.enumerated() {
            map[r.id] = i
        }
        recordIndexById = map
    }

    private func saveIndexNow() {
        writeVersion &+= 1
        let bundle = DownloadsPersistenceBundle(records: records, updatedAt: Date().timeIntervalSince1970)
        DownloadIndexWriter.shared.enqueue(bundle: bundle, to: indexFileURL, backupURL: indexBackupURL, version: writeVersion)
    }

    private func resumeFileURL(for recordId: String) -> URL {
        resumeDirectory.appendingPathComponent("\(Self.sha256Hex(recordId)).resume")
    }

    private static func resolveExtension(preferred: String?, mimeType: String?) -> String {
        if let p = preferred?.lowercased(), ["flac", "mp3", "m4a", "aac", "wav", "ogg"].contains(p) {
            return p
        }
        switch mimeType?.lowercased() {
        case "audio/flac": return "flac"
        case "audio/mp4", "audio/m4a", "audio/aac": return "m4a"
        case "audio/wav", "audio/x-wav": return "wav"
        default: return "mp3"
        }
    }

    private static func sha256Hex(_ text: String) -> String {
        let digest = SHA256.hash(data: Data(text.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private static func markExcludedFromBackup(_ url: URL) {
        var mutable = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? mutable.setResourceValues(values)
    }
}
