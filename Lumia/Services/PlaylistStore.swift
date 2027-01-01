import Foundation
import Observation

/// 后台串行原子写盘协调器：合并高频进度保存写入，避免播放秒数更新阻塞主线程
private final class PlaylistDiskWriter: @unchecked Sendable {
    static let shared = PlaylistDiskWriter()

    private let queue = DispatchQueue(label: "com.glowmusic.playlistDiskWriter", qos: .utility)
    private let stateLock = NSLock()
    private var latestVersionByPath: [String: UInt64] = [:]

    func enqueueWrite(
        bundle: PlaylistsPersistenceBundle,
        to fileURL: URL,
        backupURL: URL,
        version: UInt64,
        onComplete: (@Sendable (Bool, String?) -> Void)? = nil
    ) {
        let pathKey = fileURL.standardizedFileURL.path
        stateLock.lock()
        latestVersionByPath[pathKey] = version
        stateLock.unlock()

        queue.async { [weak self] in
            guard let self else { return }
            self.stateLock.lock()
            let currentLatest = self.latestVersionByPath[pathKey] ?? 0
            self.stateLock.unlock()
            if version < currentLatest {
                onComplete?(true, nil)
                return
            }

            let (ok, err) = Self.performAtomicWrite(bundle: bundle, to: fileURL, backupURL: backupURL)
            onComplete?(ok, err)
        }
    }

    func flushPendingWrites() {
        queue.sync {}
    }

    private static func performAtomicWrite(
        bundle: PlaylistsPersistenceBundle,
        to fileURL: URL,
        backupURL: URL
    ) -> (Bool, String?) {
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(bundle)

            let fm = FileManager.default
            let dir = fileURL.deletingLastPathComponent()
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)

            if fm.fileExists(atPath: fileURL.path),
               let existing = try? Data(contentsOf: fileURL),
               (try? JSONDecoder().decode(PlaylistsPersistenceBundle.self, from: existing)) != nil {
                try? existing.write(to: backupURL, options: .atomic)
            }

            let tempURL = dir.appendingPathComponent(".\(fileURL.lastPathComponent).\(UUID().uuidString).tmp")
            try data.write(to: tempURL, options: [])
            do {
                _ = try fm.replaceItemAt(fileURL, withItemAt: tempURL, backupItemName: nil, options: [])
            } catch {
                try? fm.removeItem(at: tempURL)
                throw error
            }
            return (true, nil)
        } catch {
            return (false, error.localizedDescription)
        }
    }
}

/// 多播放列表状态存储：
/// - 支持创建、重命名、编辑备注、删除、增删改查曲目、排序与拖拽重排
/// - 每个播放列表独立保存 `PlaylistPlaybackSnapshot`（当前曲目、精确播放秒数、播放/暂停态、随机、循环与倍速）
/// - 切换或打开其他列表不会清空旧列表的播放历史与断点，重新回到任意列表都能精确恢复上次断点
@Observable
@MainActor
final class PlaylistStore {
    private(set) var playlists: [UserPlaylist] = []
    /// 当前与播放器绑定的活动播放列表 ID（可为 nil，例如用户直接从搜索页单曲点播，不影响已保存的各播放列表断点）
    private(set) var activePlaylistId: String?
    private(set) var lastPersistenceError: String?

    private let fileURL: URL
    private let backupFileURL: URL
    private var writeVersion: UInt64 = 0
    @ObservationIgnored private var debounceSaveTask: Task<Void, Never>?

    init(storageDirectory: URL? = nil) {
        let baseDir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let folder = storageDirectory ?? baseDir.appendingPathComponent("GlowMusic", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        self.fileURL = folder.appendingPathComponent("playlists-state.json")
        self.backupFileURL = folder.appendingPathComponent("playlists-state.backup.json")
        loadFromDisk()
    }

    // MARK: - Lookup

    func playlist(id: String?) -> UserPlaylist? {
        guard let id, !id.isEmpty else { return nil }
        return playlists.first(where: { $0.id == id })
    }

    func index(of id: String?) -> Int? {
        guard let id, !id.isEmpty else { return nil }
        return playlists.firstIndex(where: { $0.id == id })
    }

    var activePlaylist: UserPlaylist? {
        playlist(id: activePlaylistId)
    }

    // MARK: - Playlist CRUD

    @discardableResult
    func createPlaylist(
        name: String,
        note: String = "",
        kind: UserPlaylistKind = .music,
        initialTracks: [TrackItem] = [],
        initialSnapshot: PlaylistPlaybackSnapshot = .empty
    ) -> UserPlaylist {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName = trimmedName.isEmpty ? "新建播放列表 \(playlists.count + 1)" : trimmedName
        let now = Date().timeIntervalSince1970
        let stampedTracks = initialTracks.enumerated().map { idx, raw -> TrackItem in
            var copy = raw
            copy.key = raw.canonicalKey
            if copy.addedAt == nil {
                copy.addedAt = (now - Double(idx) * 0.001) * 1000
            }
            return copy
        }
        let playlist = UserPlaylist(
            name: finalName,
            note: note.trimmingCharacters(in: .whitespacesAndNewlines),
            kind: kind,
            tracks: stampedTracks,
            sortOrder: .manual,
            playbackState: initialSnapshot,
            createdAt: now,
            updatedAt: now
        )
        playlists.insert(playlist, at: 0)
        saveNow()
        return playlist
    }

    func updatePlaylistMeta(id: String, name: String, note: String, kind: UserPlaylistKind? = nil) {
        guard let idx = index(of: id) else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            playlists[idx].name = trimmed
        }
        playlists[idx].note = note.trimmingCharacters(in: .whitespacesAndNewlines)
        if let kind {
            playlists[idx].kind = kind
        }
        playlists[idx].updatedAt = Date().timeIntervalSince1970
        saveNow()
    }

    func deletePlaylist(id: String) {
        playlists.removeAll { $0.id == id }
        if activePlaylistId == id {
            activePlaylistId = nil
        }
        saveNow()
    }

    func movePlaylists(fromOffsets source: IndexSet, toOffset destination: Int) {
        playlists.move(fromOffsets: source, toOffset: destination)
        saveNow()
    }

    // MARK: - Track Management inside Playlist

    /// 向指定播放列表追加曲目（默认跳过同 canonicalKey 重复项，可按需允许重复）
    @discardableResult
    func addTracks(_ tracks: [TrackItem], to playlistId: String, allowDuplicates: Bool = false) -> Int {
        guard let idx = index(of: playlistId), !tracks.isEmpty else { return 0 }
        var existingKeys = Set(playlists[idx].tracks.map(\.canonicalKey))
        let nowMs = Date().timeIntervalSince1970 * 1000
        var added = 0
        for (offset, raw) in tracks.enumerated() {
            let key = raw.canonicalKey
            if !allowDuplicates && !existingKeys.insert(key).inserted {
                continue
            }
            var item = raw
            item.key = key
            item.addedAt = nowMs + Double(offset)
            playlists[idx].tracks.append(item)
            added += 1
        }
        if added > 0 {
            playlists[idx].updatedAt = Date().timeIntervalSince1970
            reconcileSavedTrackIndex(at: idx)
            saveNow()
        }
        return added
    }

    func removeTracks(atOffsets offsets: IndexSet, from playlistId: String) {
        guard let idx = index(of: playlistId), !offsets.isEmpty else { return }
        let ordered = playlists[idx].orderedTracks
        let removedKeys = Set(offsets.compactMap { ordered.indices.contains($0) ? ordered[$0].canonicalKey : nil })
        if playlists[idx].sortOrder == .manual {
            playlists[idx].tracks.remove(atOffsets: offsets)
        } else {
            playlists[idx].tracks.removeAll { removedKeys.contains($0.canonicalKey) }
        }
        playlists[idx].updatedAt = Date().timeIntervalSince1970
        reconcileSavedTrackIndex(at: idx, removedKeys: removedKeys)
        saveNow()
    }

    func removeTracks(withKeys keys: Set<String>, from playlistId: String) {
        guard let idx = index(of: playlistId), !keys.isEmpty else { return }
        playlists[idx].tracks.removeAll { keys.contains($0.canonicalKey) }
        playlists[idx].updatedAt = Date().timeIntervalSince1970
        reconcileSavedTrackIndex(at: idx, removedKeys: keys)
        saveNow()
    }

    func moveTracks(fromOffsets source: IndexSet, toOffset destination: Int, in playlistId: String) {
        guard let idx = index(of: playlistId) else { return }
        if playlists[idx].sortOrder != .manual {
            playlists[idx].tracks = playlists[idx].orderedTracks
            playlists[idx].sortOrder = .manual
        }
        playlists[idx].tracks.move(fromOffsets: source, toOffset: destination)
        playlists[idx].updatedAt = Date().timeIntervalSince1970
        reconcileSavedTrackIndex(at: idx)
        saveNow()
    }

    func setSortOrder(_ sortOrder: TrackSortOrder, for playlistId: String) {
        guard let idx = index(of: playlistId) else { return }
        guard playlists[idx].sortOrder != sortOrder else { return }
        playlists[idx].sortOrder = sortOrder
        playlists[idx].updatedAt = Date().timeIntervalSince1970
        reconcileSavedTrackIndex(at: idx)
        saveNow()
    }

    // MARK: - Independent Playback Snapshot Persistence

    func setActivePlaylistId(_ id: String?, immediatePersist: Bool = true) {
        let validId: String? = (id != nil && index(of: id) != nil) ? id : nil
        guard activePlaylistId != validId else { return }
        activePlaylistId = validId
        if immediatePersist {
            saveNow()
        } else {
            scheduleDebouncedSave()
        }
    }

    /// 精确更新某播放列表的独立播放进度与状态（`immediate: false` 用于播放期节流防抖；暂停/切歌/切换列表/退后台传 `immediate: true`）
    func savePlaybackSnapshot(
        for playlistId: String,
        trackKey: String?,
        trackIndex: Int,
        positionSec: Double,
        wasPlaying: Bool,
        isShuffled: Bool,
        repeatMode: RepeatMode,
        playbackRate: Float,
        immediate: Bool
    ) {
        guard let idx = index(of: playlistId) else { return }
        let safePos = max(0, positionSec.isFinite ? positionSec : 0)
        let safeRate = max(0.5, min(2.5, playbackRate.isFinite ? playbackRate : 1.0))
        let snapshot = PlaylistPlaybackSnapshot(
            currentTrackKey: trackKey,
            currentTrackIndex: max(0, trackIndex),
            positionSec: safePos,
            wasPlaying: wasPlaying,
            isShuffled: isShuffled,
            repeatMode: repeatMode,
            playbackRate: safeRate,
            updatedAt: Date().timeIntervalSince1970
        )
        playlists[idx].playbackState = snapshot
        if immediate {
            saveNow()
        } else {
            scheduleDebouncedSave()
        }
    }

    /// 仅更新某播放列表的倍速/随机/循环偏好而不破坏已保存的断点位置
    func updatePlaybackPreferences(
        for playlistId: String,
        isShuffled: Bool? = nil,
        repeatMode: RepeatMode? = nil,
        playbackRate: Float? = nil
    ) {
        guard let idx = index(of: playlistId) else { return }
        if let isShuffled { playlists[idx].playbackState.isShuffled = isShuffled }
        if let repeatMode { playlists[idx].playbackState.repeatMode = repeatMode }
        if let playbackRate {
            playlists[idx].playbackState.playbackRate = max(0.5, min(2.5, playbackRate))
        }
        playlists[idx].playbackState.updatedAt = Date().timeIntervalSince1970
        saveNow()
    }

    func flushPendingWrites() {
        debounceSaveTask?.cancel()
        debounceSaveTask = nil
        saveNow()
        PlaylistDiskWriter.shared.flushPendingWrites()
    }

    // MARK: - Private Helpers

    /// 当曲目增删、排序变更或拖拽重排后，按 `currentTrackKey` 重新锚定 `currentTrackIndex`，防止断点错位
    private func reconcileSavedTrackIndex(at idx: Int, removedKeys: Set<String> = []) {
        let ordered = playlists[idx].orderedTracks
        if ordered.isEmpty {
            playlists[idx].playbackState.currentTrackKey = nil
            playlists[idx].playbackState.currentTrackIndex = 0
            playlists[idx].playbackState.positionSec = 0
            playlists[idx].playbackState.wasPlaying = false
            return
        }
        if let savedKey = playlists[idx].playbackState.currentTrackKey, !savedKey.isEmpty {
            if let newIndex = ordered.firstIndex(where: { $0.canonicalKey == savedKey }) {
                playlists[idx].playbackState.currentTrackIndex = newIndex
                return
            }
            if removedKeys.contains(savedKey) {
                let clamped = min(playlists[idx].playbackState.currentTrackIndex, ordered.count - 1)
                playlists[idx].playbackState.currentTrackIndex = max(0, clamped)
                playlists[idx].playbackState.currentTrackKey = ordered[max(0, clamped)].canonicalKey
                playlists[idx].playbackState.positionSec = 0
                playlists[idx].playbackState.wasPlaying = false
                return
            }
        }
        let clamped = min(playlists[idx].playbackState.currentTrackIndex, ordered.count - 1)
        playlists[idx].playbackState.currentTrackIndex = max(0, clamped)
    }

    private func loadFromDisk() {
        PlaylistDiskWriter.shared.flushPendingWrites()
        let fm = FileManager.default
        guard fm.fileExists(atPath: fileURL.path) else {
            playlists = []
            activePlaylistId = nil
            return
        }
        do {
            let data = try Data(contentsOf: fileURL)
            let bundle = try JSONDecoder().decode(PlaylistsPersistenceBundle.self, from: data)
            playlists = bundle.playlists
            if let aid = bundle.activePlaylistId, playlists.contains(where: { $0.id == aid }) {
                activePlaylistId = aid
            } else {
                activePlaylistId = nil
            }
            lastPersistenceError = nil
        } catch {
            if let backupData = try? Data(contentsOf: backupFileURL),
               let restored = try? JSONDecoder().decode(PlaylistsPersistenceBundle.self, from: backupData) {
                playlists = restored.playlists
                activePlaylistId = restored.activePlaylistId
                lastPersistenceError = "播放列表主文件异常，已从最近备份自动恢复"
            } else {
                playlists = []
                activePlaylistId = nil
                lastPersistenceError = "播放列表读取失败：\(error.localizedDescription)"
            }
        }
    }

    private func scheduleDebouncedSave() {
        debounceSaveTask?.cancel()
        debounceSaveTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(900))
            guard !Task.isCancelled, let self else { return }
            self.saveNow()
        }
    }

    private func saveNow() {
        debounceSaveTask?.cancel()
        debounceSaveTask = nil
        writeVersion &+= 1
        let version = writeVersion
        let bundle = PlaylistsPersistenceBundle(
            activePlaylistId: activePlaylistId,
            playlists: playlists,
            updatedAt: Date().timeIntervalSince1970
        )
        let targetURL = fileURL
        let backupURL = backupFileURL
        PlaylistDiskWriter.shared.enqueueWrite(
            bundle: bundle,
            to: targetURL,
            backupURL: backupURL,
            version: version
        ) { [weak self] ok, errMsg in
            Task { @MainActor [weak self] in
                guard let self, self.writeVersion == version else { return }
                self.lastPersistenceError = ok ? nil : (errMsg ?? "播放列表保存失败")
            }
        }
    }
}
