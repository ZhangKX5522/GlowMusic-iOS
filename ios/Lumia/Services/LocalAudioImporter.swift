import AVFoundation
import CryptoKit
import Foundation
import Observation
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

enum LocalTrackSortOrder: String, Codable, CaseIterable, Identifiable, Sendable {
    case manual
    case importedNewest
    case titleAscending
    case artistAscending
    case albumAscending
    case durationAscending
    case durationDescending
    case sizeDescending

    var id: String { rawValue }

    var label: String {
        switch self {
        case .manual: return "手动顺序"
        case .importedNewest: return "最近导入"
        case .titleAscending: return "按标题"
        case .artistAscending: return "按艺人"
        case .albumAscending: return "按专辑"
        case .durationAscending: return "时长从短到长"
        case .durationDescending: return "时长从长到短"
        case .sizeDescending: return "体积从大到小"
        }
    }
}

struct LocalImportReport: Sendable {
    var importedTracks: [TrackItem]
    var resolvedTracks: [TrackItem] = []
    var skippedDuplicates: Int
    var failedCount: Int

    var summaryText: String {
        if importedTracks.isEmpty && skippedDuplicates > 0 {
            return "所选 \(skippedDuplicates) 首本地音频已在曲库中，已自动去重"
        }
        var parts: [String] = ["成功导入 \(importedTracks.count) 首本地音频"]
        if skippedDuplicates > 0 { parts.append("跳过重复 \(skippedDuplicates) 首") }
        if failedCount > 0 { parts.append("失败 \(failedCount) 个") }
        return parts.joined(separator: " · ")
    }
}

private struct LocalAudioPersistenceBundle: Codable, Sendable {
    var version: Int
    var tracks: [TrackItem]
    var hashesByKey: [String: String]
    var updatedAt: Double
}

private final class LocalAudioDiskWriter: @unchecked Sendable {
    static let shared = LocalAudioDiskWriter()
    private let queue = DispatchQueue(label: "com.glowmusic.localAudioDiskWriter", qos: .utility)

    func enqueue(bundle: LocalAudioPersistenceBundle, to fileURL: URL, backupURL: URL) {
        queue.async {
            do {
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                let data = try encoder.encode(bundle)
                let fm = FileManager.default
                let dir = fileURL.deletingLastPathComponent()
                try fm.createDirectory(at: dir, withIntermediateDirectories: true)
                if fm.fileExists(atPath: fileURL.path), let old = try? Data(contentsOf: fileURL) {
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

/// 本地音乐核心曲库与导入器：
/// - 支持从 iOS「文件」、文件夹、AirDrop / Open-In 导入 MP3/M4A/FLAC/WAV/AIFF/AAC
/// - 自动计算 SHA-256 内容去重、解析 ID3/MP4/FLAC 音频标签与内嵌封面、自动匹配同目录同名 `.ttml`/`.lrc` 歌词
/// - 支持元数据编辑、多维度排序、拖拽调整顺序与释放本地存储空间
@Observable
@MainActor
final class LocalAudioStore {
    nonisolated static let supportedExtensions: Set<String> = [
        "mp3", "m4a", "flac", "wav", "aiff", "aif", "aac", "caf", "alac", "mp4", "ogg", "opus"
    ]

    private(set) var tracks: [TrackItem] = []
    private(set) var isImporting: Bool = false
    private(set) var importProgressText: String = ""

    let baseDirectory: URL
    let audioDirectory: URL
    private let indexFileURL: URL
    private let backupFileURL: URL
    private var hashesByKey: [String: String] = [:]

    init(storageDirectory: URL? = nil) {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let base = storageDirectory ?? appSupport.appendingPathComponent("GlowMusic", isDirectory: true)
        self.baseDirectory = base
        self.audioDirectory = base.appendingPathComponent("LocalAudio", isDirectory: true)
        self.indexFileURL = base.appendingPathComponent("local-audio-index.json")
        self.backupFileURL = base.appendingPathComponent("local-audio-index.backup.json")

        try? FileManager.default.createDirectory(at: audioDirectory, withIntermediateDirectories: true)
        Self.markExcludedFromBackup(audioDirectory)
        loadFromDisk()
    }

    var totalBytes: Int64 {
        tracks.reduce(0) { $0 + max(0, $1.fileSizeBytes ?? 0) }
    }

    func fileURL(for track: TrackItem) -> URL? {
        guard let rel = track.localFileRelativePath, !rel.isEmpty else { return nil }
        let candidate = baseDirectory.appendingPathComponent(rel)
        return FileManager.default.fileExists(atPath: candidate.path) ? candidate : nil
    }

    // MARK: - Import Pipeline (Files / Folders / AirDrop Open-In)

    @discardableResult
    func importURLs(_ inputURLs: [URL]) async -> LocalImportReport {
        guard !inputURLs.isEmpty else {
            return LocalImportReport(importedTracks: [], skippedDuplicates: 0, failedCount: 0)
        }
        isImporting = true
        defer {
            isImporting = false
            importProgressText = ""
        }

        // 1. 展开目录并收集全部支持的音频文件（保持安全作用域访问）
        var expandedFiles: [(url: URL, scopedRoot: URL)] = []
        var openedRoots: [URL] = []
        for root in inputURLs {
            if root.startAccessingSecurityScopedResource() {
                openedRoots.append(root)
            }
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: root.path, isDirectory: &isDir), isDir.boolValue {
                if let enumerator = FileManager.default.enumerator(
                    at: root,
                    includingPropertiesForKeys: [.isRegularFileKey],
                    options: [.skipsHiddenFiles]
                ) {
                    var folderItems: [URL] = []
                    while let item = enumerator.nextObject() as? URL {
                        if Self.supportedExtensions.contains(item.pathExtension.lowercased()) {
                            folderItems.append(item)
                        }
                    }
                    folderItems.sort { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
                    for item in folderItems {
                        expandedFiles.append((item, root))
                    }
                }
            } else if Self.supportedExtensions.contains(root.pathExtension.lowercased()) {
                expandedFiles.append((root, root))
            }
        }
        defer {
            for r in openedRoots {
                r.stopAccessingSecurityScopedResource()
            }
        }

        var existingByHash: [String: TrackItem] = [:]
        for track in tracks {
            if let h = hashesByKey[track.canonicalKey] {
                existingByHash[h] = track
            }
        }
        var existingHashes = Set(hashesByKey.values)
        var imported: [TrackItem] = []
        var resolved: [TrackItem] = []
        var skipped = 0
        var failed = 0
        let total = expandedFiles.count

        for (index, entry) in expandedFiles.enumerated() {
            importProgressText = "正在导入 \(index + 1)/\(total)..."
            let srcURL = entry.url
            do {
                let hash = try await Task.detached(priority: .utility) {
                    try Self.sha256File(at: srcURL)
                }.value

                if existingHashes.contains(hash) {
                    skipped += 1
                    if let existingTrack = existingByHash[hash] {
                        resolved.append(existingTrack)
                    }
                    continue
                }

                let ext = srcURL.pathExtension.lowercased()
                let fileName = "\(String(hash.prefix(20))).\(ext)"
                let relPath = "LocalAudio/\(fileName)"
                let destURL = baseDirectory.appendingPathComponent(relPath)

                try await Task.detached(priority: .utility) {
                    let fm = FileManager.default
                    try fm.createDirectory(at: destURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                    if fm.fileExists(atPath: destURL.path) {
                        try fm.removeItem(at: destURL)
                    }
                    try fm.copyItem(at: srcURL, to: destURL)
                    Self.markExcludedFromBackup(destURL)
                }.value

                let parsed = await Self.extractMetadata(from: destURL, originalFilename: srcURL.deletingPathExtension().lastPathComponent)
                let sidecar = Self.loadSidecarLyrics(nextTo: srcURL)

                let trackId = "local-audio:\(String(hash.prefix(16)))"
                var artworkUrl = ""
                if let artImg = parsed.artwork {
                    let registered = await ArtworkCacheActor.shared.registerNativeImage(
                        artImg,
                        key: trackId,
                        includeDataUrl: false
                    )
                    artworkUrl = registered.fileUrl ?? ""
                }

                let sizeBytes = ((try? FileManager.default.attributesOfItem(atPath: destURL.path))?[.size] as? Int64) ?? 0
                let track = TrackItem(
                    id: trackId,
                    rawId: String(hash.prefix(16)),
                    backend: "local",
                    title: parsed.title,
                    artist: parsed.artist,
                    album: parsed.album,
                    durationSec: parsed.durationSec,
                    artworkUrl: artworkUrl,
                    traits: ext == "flac" || ext == "wav" || ext == "aiff" ? ["lossless"] : nil,
                    key: trackId,
                    addedAt: Date().timeIntervalSince1970 * 1000,
                    origin: TrackOrigin(provider: "local", namespace: "local", songID: trackId, storefront: nil),
                    inlineLyricFormat: sidecar?.format,
                    inlineLyricContent: sidecar?.content,
                    mediaKind: .localAudio,
                    localFileRelativePath: relPath,
                    fileSizeBytes: sizeBytes,
                    downloadedQuality: ext.uppercased()
                )

                existingHashes.insert(hash)
                existingByHash[hash] = track
                hashesByKey[track.canonicalKey] = hash
                tracks.insert(track, at: 0)
                imported.append(track)
                resolved.append(track)
            } catch {
                failed += 1
            }
        }

        if !imported.isEmpty {
            saveNow()
        }
        return LocalImportReport(
            importedTracks: imported,
            resolvedTracks: resolved,
            skippedDuplicates: skipped,
            failedCount: failed
        )
    }

    // MARK: - Manage, Edit, Sort & Delete

    func updateMetadata(trackKey: String, title: String, artist: String, album: String) {
        guard let idx = tracks.firstIndex(where: { $0.canonicalKey == trackKey }) else { return }
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanArtist = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanAlbum = album.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanTitle.isEmpty { tracks[idx].title = cleanTitle }
        tracks[idx].artist = cleanArtist.isEmpty ? "未知艺人" : cleanArtist
        tracks[idx].album = cleanAlbum
        saveNow()
    }

    func moveTracks(fromOffsets source: IndexSet, toOffset destination: Int) {
        tracks.move(fromOffsets: source, toOffset: destination)
        saveNow()
    }

    func deleteTracks(keys: Set<String>) {
        guard !keys.isEmpty else { return }
        let fm = FileManager.default
        for t in tracks where keys.contains(t.canonicalKey) {
            if let rel = t.localFileRelativePath {
                try? fm.removeItem(at: baseDirectory.appendingPathComponent(rel))
            }
            hashesByKey.removeValue(forKey: t.canonicalKey)
        }
        tracks.removeAll { keys.contains($0.canonicalKey) }
        saveNow()
    }

    func sortedTracks(order: LocalTrackSortOrder, query: String = "") -> [TrackItem] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let filtered: [TrackItem]
        if q.isEmpty {
            filtered = tracks
        } else {
            filtered = tracks.filter {
                $0.title.localizedCaseInsensitiveContains(q)
                    || $0.artist.localizedCaseInsensitiveContains(q)
                    || $0.album.localizedCaseInsensitiveContains(q)
            }
        }
        switch order {
        case .manual:
            return filtered
        case .importedNewest:
            return filtered.sorted { ($0.addedAt ?? 0) > ($1.addedAt ?? 0) }
        case .titleAscending:
            return filtered.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        case .artistAscending:
            return filtered.sorted { $0.artist.localizedStandardCompare($1.artist) == .orderedAscending }
        case .albumAscending:
            return filtered.sorted { $0.album.localizedStandardCompare($1.album) == .orderedAscending }
        case .durationAscending:
            return filtered.sorted { $0.durationSec < $1.durationSec }
        case .durationDescending:
            return filtered.sorted { $0.durationSec > $1.durationSec }
        case .sizeDescending:
            return filtered.sorted { ($0.fileSizeBytes ?? 0) > ($1.fileSizeBytes ?? 0) }
        }
    }

    func flushPendingWrites() {
        saveNow()
        LocalAudioDiskWriter.shared.flush()
    }

    // MARK: - Metadata Extraction & Persistence

    private struct ExtractedAudioMeta {
        var title: String
        var artist: String
        var album: String
        var durationSec: Double
        var artwork: UIImage?
    }

    private static func extractMetadata(from url: URL, originalFilename: String) async -> ExtractedAudioMeta {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        var title = ""
        var artist = ""
        var album = ""
        var artwork: UIImage? = nil
        var durationSec: Double = 0

        if let cmDur = try? await asset.load(.duration) {
            let s = cmDur.seconds
            if s.isFinite && s > 0 { durationSec = round(s) }
        }
        if let items = try? await asset.load(.commonMetadata) {
            for item in items {
                guard let key = item.commonKey else { continue }
                switch key {
                case .commonKeyTitle:
                    if title.isEmpty, let v = try? await item.load(.stringValue) {
                        title = v.trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                case .commonKeyArtist:
                    if artist.isEmpty, let v = try? await item.load(.stringValue) {
                        artist = v.trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                case .commonKeyAlbumName:
                    if album.isEmpty, let v = try? await item.load(.stringValue) {
                        album = v.trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                case .commonKeyArtwork:
                    if artwork == nil, let data = try? await item.load(.dataValue), let img = UIImage(data: data) {
                        artwork = img
                    }
                default:
                    break
                }
            }
        }

        // 文件名智能回退解析（如 "周杰伦 - 晴天"）
        if title.isEmpty {
            let parts = originalFilename.components(separatedBy: " - ")
            if parts.count >= 2 && artist.isEmpty {
                artist = parts[0].trimmingCharacters(in: .whitespacesAndNewlines)
                title = parts.dropFirst().joined(separator: " - ").trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                title = originalFilename.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        if title.isEmpty { title = "未命名音频" }
        if artist.isEmpty { artist = "本地音频" }

        return ExtractedAudioMeta(title: title, artist: artist, album: album, durationSec: durationSec, artwork: artwork)
    }

    private static func loadSidecarLyrics(nextTo audioURL: URL) -> (format: LyricFormat, content: String)? {
        let base = audioURL.deletingPathExtension()
        for (ext, fmt): (String, LyricFormat) in [("ttml", .ttml), ("lrc", .lrc)] {
            let cand = base.appendingPathExtension(ext)
            if FileManager.default.fileExists(atPath: cand.path),
               let data = try? Data(contentsOf: cand),
               let txt = NativeLyricsCrypto.decodeTextUTF8OrGBK(data),
               !txt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return (fmt, txt)
            }
        }
        return nil
    }

    nonisolated private static func sha256File(at url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while autoreleasepool(invoking: {
            guard let chunk = try? handle.read(upToCount: 256 * 1024), !chunk.isEmpty else {
                return false
            }
            hasher.update(data: chunk)
            return true
        }) {}
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    nonisolated private static func markExcludedFromBackup(_ url: URL) {
        var u = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? u.setResourceValues(values)
    }

    private func loadFromDisk() {
        LocalAudioDiskWriter.shared.flush()
        let fm = FileManager.default
        guard fm.fileExists(atPath: indexFileURL.path) else {
            tracks = []
            hashesByKey = [:]
            return
        }
        let bundle: LocalAudioPersistenceBundle?
        if let data = try? Data(contentsOf: indexFileURL),
           let decoded = try? JSONDecoder().decode(LocalAudioPersistenceBundle.self, from: data) {
            bundle = decoded
        } else if let data = try? Data(contentsOf: backupFileURL),
                  let decoded = try? JSONDecoder().decode(LocalAudioPersistenceBundle.self, from: data) {
            bundle = decoded
        } else {
            bundle = nil
        }

        // 仅保留本地磁盘上真实存在的导入曲目
        let valid = (bundle?.tracks ?? []).filter { track in
            guard let rel = track.localFileRelativePath, !rel.isEmpty else { return false }
            return fm.fileExists(atPath: baseDirectory.appendingPathComponent(rel).path)
        }
        tracks = valid
        let validKeys = Set(valid.map(\.canonicalKey))
        hashesByKey = (bundle?.hashesByKey ?? [:]).filter { validKeys.contains($0.key) }
    }

    private func saveNow() {
        let bundle = LocalAudioPersistenceBundle(
            version: 1,
            tracks: tracks,
            hashesByKey: hashesByKey,
            updatedAt: Date().timeIntervalSince1970
        )
        LocalAudioDiskWriter.shared.enqueue(bundle: bundle, to: indexFileURL, backupURL: backupFileURL)
    }
}
