import CryptoKit
import CoreText
import Foundation
import ImageIO
import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// 用户可配置的封面与歌词本地缓存上限
enum MediaCacheLimitOption: Int64, Codable, CaseIterable, Identifiable, Sendable {
    case mb100 = 104_857_600
    case mb256 = 268_435_456
    case mb512 = 536_870_912
    case gb1   = 1_073_741_824
    case gb2   = 2_147_483_648
    case unlimited = 0

    static let userDefaultsKey = "glowmusic.mediaCacheLimitBytes.v1"

    var id: Int64 { rawValue }

    var label: String {
        switch self {
        case .mb100: return "100 MB"
        case .mb256: return "256 MB"
        case .mb512: return "512 MB"
        case .gb1: return "1 GB"
        case .gb2: return "2 GB"
        case .unlimited: return "无限制"
        }
    }

    /// 封面缓存分配预算（总上限的 85%）
    var artworkBudgetBytes: Int64 {
        rawValue == 0 ? Int64.max : max(32 * 1024 * 1024, Int64(Double(rawValue) * 0.85))
    }

    /// 歌词缓存分配预算（总上限的 15%，保底 16 MB）
    var lyricBudgetBytes: Int64 {
        rawValue == 0 ? Int64.max : max(16 * 1024 * 1024, Int64(Double(rawValue) * 0.15))
    }

    static func loadPersisted(from defaults: UserDefaults = .standard) -> MediaCacheLimitOption {
        guard defaults.object(forKey: userDefaultsKey) != nil else { return .mb512 }
        let raw = Int64(defaults.integer(forKey: userDefaultsKey))
        if let exact = MediaCacheLimitOption(rawValue: raw) { return exact }
        if let num = defaults.object(forKey: userDefaultsKey) as? NSNumber,
           let matched = MediaCacheLimitOption(rawValue: num.int64Value) {
            return matched
        }
        return .mb512
    }

    func save(to defaults: UserDefaults = .standard) {
        defaults.set(NSNumber(value: rawValue), forKey: Self.userDefaultsKey)
    }
}

/// 封面下载缓存、内置演示封面生成、以及基于专辑封面的 6 色暗丝绒调色板提取器
/// (F19: 有界解码字节预算 + 下采样解码 + 同键并发合并 + 远程封面永久落盘 LRU 缓存，断网不丢封面)
actor ArtworkCacheActor {
    static let shared = ArtworkCacheActor()

    static let defaultImageCostLimitBytes: Int = 48 * 1024 * 1024 // 48 MiB 解码预算
    static let defaultDiskSoftLimitBytes: Int64 = MediaCacheLimitOption.mb512.artworkBudgetBytes
    private static let maxPaletteEntries = 256
    private static let maxDataUrlEntries = 32

    private struct CachedImageEntry {
        let image: UIImage
        let byteCost: Int
        let pixelMaxSide: Int
        let isFullSourceResolution: Bool
        var lastAccessTick: UInt64
    }

    private struct CachedPaletteEntry {
        let palette: AlbumPalette
        var lastAccessTick: UInt64
    }

    private struct CachedDataUrlEntry {
        let dataUrl: String
        var lastAccessTick: UInt64
    }

    private let imageCostLimitBytes: Int
    private var diskSoftLimitBytes: Int64
    private let cacheDirectory: URL
    private var accessTick: UInt64 = 0
    private var diskWriteCounter: Int = 0
    private var currentImageCostBytes: Int = 0

    private var imageCache: [String: CachedImageEntry] = [:]
    private var paletteCache: [String: CachedPaletteEntry] = [:]
    private var dataUrlCache: [String: CachedDataUrlEntry] = [:]
    /// 按规范化 URL 合并原图下载，避免同一封面被 900px 展示图与 320px 取色同时重复下载
    private var inflightDataDownloads: [String: Task<Data?, Never>] = [:]
    private var inflightLoads: [String: Task<(UIImage?, AlbumPalette?, Bool), Never>] = [:]
    private nonisolated(unsafe) var memoryWarningObserver: NSObjectProtocol?

    init(
        imageCostLimitBytes: Int = ArtworkCacheActor.defaultImageCostLimitBytes,
        diskSoftLimitBytes: Int64? = nil,
        cacheDirectory: URL = ArtworkCacheActor.artworkCacheDirectory
    ) {
        self.imageCostLimitBytes = max(1024 * 1024, imageCostLimitBytes)
        let persistedLimit = MediaCacheLimitOption.loadPersisted().artworkBudgetBytes
        self.diskSoftLimitBytes = diskSoftLimitBytes ?? persistedLimit
        self.cacheDirectory = cacheDirectory
        try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        var dirURL = cacheDirectory
        var res = URLResourceValues()
        res.isExcludedFromBackup = true
        try? dirURL.setResourceValues(res)
        #if os(iOS)
        self.memoryWarningObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            Task { await self?.handleMemoryWarning() }
        }
        #endif
    }

    deinit {
        if let observer = memoryWarningObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    func handleMemoryWarning() {
        imageCache.removeAll()
        dataUrlCache.removeAll()
        currentImageCostBytes = 0
    }

    func memoryStats() -> (imageCount: Int, imageBytes: Int, paletteCount: Int, dataUrlCount: Int) {
        (imageCache.count, currentImageCostBytes, paletteCache.count, dataUrlCache.count)
    }

    func cachedImage(for key: String, minPixelSize: Int = 0) -> UIImage? {
        guard var entry = imageCache[key] else { return nil }
        if minPixelSize > 0 && !entry.isFullSourceResolution && entry.pixelMaxSide < minPixelSize {
            return nil
        }
        accessTick &+= 1
        entry.lastAccessTick = accessTick
        imageCache[key] = entry
        return entry.image
    }

    func cachedPalette(for key: String) -> AlbumPalette? {
        guard var entry = paletteCache[key] else { return nil }
        accessTick &+= 1
        entry.lastAccessTick = accessTick
        paletteCache[key] = entry
        return entry.palette
    }

    private func storeImage(_ image: UIImage, for key: String, isFullSourceResolution: Bool = false) {
        let newMaxSide = Self.imagePixelMaxSide(of: image)
        if var existing = imageCache[key] {
            // 严禁列表小图（320px）反向覆盖播放页大图（640/800px）；允许大图升级替换小图
            if newMaxSide < existing.pixelMaxSide {
                accessTick &+= 1
                existing.lastAccessTick = accessTick
                imageCache[key] = existing
                return
            }
            if newMaxSide == existing.pixelMaxSide && existing.isFullSourceResolution && !isFullSourceResolution {
                accessTick &+= 1
                existing.lastAccessTick = accessTick
                imageCache[key] = existing
                return
            }
            currentImageCostBytes = max(0, currentImageCostBytes - existing.byteCost)
            if newMaxSide > existing.pixelMaxSide {
                dataUrlCache.removeValue(forKey: key)
            }
        }
        let cost = Self.decodedByteCost(of: image)
        accessTick &+= 1
        imageCache[key] = CachedImageEntry(
            image: image,
            byteCost: cost,
            pixelMaxSide: newMaxSide,
            isFullSourceResolution: isFullSourceResolution,
            lastAccessTick: accessTick
        )
        currentImageCostBytes += cost
        evictImagesIfNeeded(keepingKey: key)
    }

    private func evictImagesIfNeeded(keepingKey protectedKey: String) {
        guard currentImageCostBytes > imageCostLimitBytes else { return }
        let sorted = imageCache
            .filter { $0.key != protectedKey }
            .sorted { $0.value.lastAccessTick < $1.value.lastAccessTick }
        for (key, entry) in sorted {
            if currentImageCostBytes <= imageCostLimitBytes { break }
            imageCache.removeValue(forKey: key)
            currentImageCostBytes = max(0, currentImageCostBytes - entry.byteCost)
        }
    }

    private func storePalette(_ palette: AlbumPalette, for key: String) {
        accessTick &+= 1
        paletteCache[key] = CachedPaletteEntry(palette: palette, lastAccessTick: accessTick)
        if paletteCache.count > Self.maxPaletteEntries {
            let overflow = paletteCache.count - Self.maxPaletteEntries
            let victims = paletteCache.sorted { $0.value.lastAccessTick < $1.value.lastAccessTick }.prefix(overflow)
            for (k, _) in victims where k != key {
                paletteCache.removeValue(forKey: k)
            }
        }
    }

    private func storeDataUrl(_ dataUrl: String, for key: String) {
        accessTick &+= 1
        dataUrlCache[key] = CachedDataUrlEntry(dataUrl: dataUrl, lastAccessTick: accessTick)
        if dataUrlCache.count > Self.maxDataUrlEntries {
            let overflow = dataUrlCache.count - Self.maxDataUrlEntries
            let victims = dataUrlCache.sorted { $0.value.lastAccessTick < $1.value.lastAccessTick }.prefix(overflow)
            for (k, _) in victims where k != key {
                dataUrlCache.removeValue(forKey: k)
            }
        }
    }

    private func cachedOrEncodedDataUrl(for image: UIImage?, key: String, includeDataUrl: Bool) -> String? {
        guard includeDataUrl else { return nil }
        if var existing = dataUrlCache[key] {
            accessTick &+= 1
            existing.lastAccessTick = accessTick
            dataUrlCache[key] = existing
            return existing.dataUrl
        }
        guard let image, let encoded = Self.encodeDataUrl(image) else { return nil }
        storeDataUrl(encoded, for: key)
        return encoded
    }

    nonisolated static func decodedByteCost(of image: UIImage) -> Int {
        if let cg = image.cgImage {
            return max(1, cg.bytesPerRow * cg.height)
        }
        let w = max(1, Int((image.size.width * image.scale).rounded()))
        let h = max(1, Int((image.size.height * image.scale).rounded()))
        return w * h * 4
    }

    nonisolated static func imagePixelMaxSide(of image: UIImage) -> Int {
        if let cg = image.cgImage {
            return max(1, max(cg.width, cg.height))
        }
        let w = Int((image.size.width * image.scale).rounded())
        let h = Int((image.size.height * image.scale).rounded())
        return max(1, max(w, h))
    }

    /// 使用 ImageIO 在解码前直接下采样，同时返回是否已达到原图满分辨率（避免小原图反复触发高清重解） (F19)
    nonisolated static func decodeDownsampledImageWithMeta(data: Data, maxPixelSize: Int = 640) -> (image: UIImage, isFullSource: Bool)? {
        let cfData = data as CFData
        let sourceOpts: [CFString: Any] = [kCGImageSourceShouldCache: false]
        let clampedLimit = max(64, maxPixelSize)
        if let source = CGImageSourceCreateWithData(cfData, sourceOpts as CFDictionary) {
            var sourceMaxSide: Int = 0
            if let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] {
                let pw = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
                let ph = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
                sourceMaxSide = max(pw, ph)
            }
            let thumbOpts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: clampedLimit,
            ]
            if let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOpts as CFDictionary) {
                let img = UIImage(cgImage: cgImage)
                let decodedMax = max(cgImage.width, cgImage.height)
                let isFull = (sourceMaxSide > 0) ? (decodedMax >= sourceMaxSide) : (decodedMax < clampedLimit)
                return (img, isFull)
            }
        }
        guard let fallback = UIImage(data: data) else { return nil }
        return (fallback, true)
    }

    nonisolated static func decodeDownsampledImage(data: Data, maxPixelSize: Int = 640) -> UIImage? {
        decodeDownsampledImageWithMeta(data: data, maxPixelSize: maxPixelSize)?.image
    }

    func loadArtwork(
        urlString: String,
        bridgeBaseURL: String,
        includeDataUrl: Bool = false,
        maxPixelSize: Int = 640,
        includePalette: Bool = true
    ) async -> (image: UIImage?, dataUrl: String?, palette: AlbumPalette) {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return (nil, nil, .defaultDarkVelvet)
        }

        if let img = cachedImage(for: trimmed, minPixelSize: maxPixelSize) {
            if !includePalette {
                let dataUrl = cachedOrEncodedDataUrl(for: img, key: trimmed, includeDataUrl: includeDataUrl)
                return (img, dataUrl, cachedPalette(for: trimmed) ?? .defaultDarkVelvet)
            }
            if let pal = cachedPalette(for: trimmed) {
                let dataUrl = cachedOrEncodedDataUrl(for: img, key: trimmed, includeDataUrl: includeDataUrl)
                return (img, dataUrl, pal)
            }
            // 已命中缓存大图但尚未提取调色板时，直接就地从已解码图提取色盘，不再重复走下载/解码路径
            let extracted = await Task.detached(priority: .utility) {
                Self.extractPalette(from: img)
            }.value
            storePalette(extracted, for: trimmed)
            let dataUrl = cachedOrEncodedDataUrl(for: img, key: trimmed, includeDataUrl: includeDataUrl)
            return (img, dataUrl, extracted)
        }

        if trimmed.hasPrefix("demo://") {
            let img = Self.renderDemoArtwork(scheme: trimmed)
            let pal = Self.extractPalette(from: img)
            storeImage(img, for: trimmed, isFullSourceResolution: true)
            storePalette(pal, for: trimmed)
            let dataUrl = cachedOrEncodedDataUrl(for: img, key: trimmed, includeDataUrl: includeDataUrl)
            return (img, dataUrl, pal)
        }

        if trimmed.hasPrefix("data:image/"),
           let commaIdx = trimmed.firstIndex(of: ",") {
            let b64 = String(trimmed[trimmed.index(after: commaIdx)...])
            if let data = Data(base64Encoded: b64),
               let decoded = Self.decodeDownsampledImageWithMeta(data: data, maxPixelSize: maxPixelSize) {
                let pal = Self.extractPalette(from: decoded.image)
                storeImage(decoded.image, for: trimmed, isFullSourceResolution: decoded.isFullSource)
                storePalette(pal, for: trimmed)
                if includeDataUrl { storeDataUrl(trimmed, for: trimmed) }
                return (decoded.image, includeDataUrl ? trimmed : nil, pal)
            }
        }

        // 1) 永久沙盒无关本地封面路径：local-art://art-<hash>.jpg（覆盖安装 IPA 更换沙盒 UUID 后仍 100% 有效）
        if trimmed.hasPrefix("local-art://"),
           let fileURL = Self.resolveLocalArtworkURL(for: trimmed, in: cacheDirectory),
           let data = try? Data(contentsOf: fileURL),
           let decoded = Self.decodeDownsampledImageWithMeta(data: data, maxPixelSize: maxPixelSize) {
            let pal = Self.extractPalette(from: decoded.image)
            storeImage(decoded.image, for: trimmed, isFullSourceResolution: decoded.isFullSource)
            storePalette(pal, for: trimmed)
            let dataUrl = cachedOrEncodedDataUrl(for: decoded.image, key: trimmed, includeDataUrl: includeDataUrl)
            return (decoded.image, dataUrl, pal)
        }

        // 2) 兼容历史旧版绝对 file:// 路径：若旧沙盒 UUID 已失效，自动按文件名重定向到当前沙盒 artwork-cache 目录
        if trimmed.hasPrefix("file://") {
            let candidateURL = URL(string: trimmed)
            let fallbackURL = Self.resolveLocalArtworkURL(for: trimmed, in: cacheDirectory)
            let data = candidateURL.flatMap { try? Data(contentsOf: $0) }
                ?? fallbackURL.flatMap { try? Data(contentsOf: $0) }
            if let data, let decoded = Self.decodeDownsampledImageWithMeta(data: data, maxPixelSize: maxPixelSize) {
                let pal = Self.extractPalette(from: decoded.image)
                storeImage(decoded.image, for: trimmed, isFullSourceResolution: decoded.isFullSource)
                storePalette(pal, for: trimmed)
                let dataUrl = cachedOrEncodedDataUrl(for: decoded.image, key: trimmed, includeDataUrl: includeDataUrl)
                return (decoded.image, dataUrl, pal)
            }
            return (nil, nil, .defaultDarkVelvet)
        }

        let resolvedURL: URL?
        if trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://") {
            resolvedURL = URL(string: trimmed)
        } else if trimmed.hasPrefix("/") {
            let base = bridgeBaseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            resolvedURL = URL(string: base + trimmed)
        } else {
            resolvedURL = URL(string: trimmed)
        }

        guard let url = resolvedURL else {
            return (nil, nil, .defaultDarkVelvet)
        }

        // 1) 优先读取本地持久化远程封面磁盘缓存（断网/重开秒出封面，零重复流量消耗）
        let rawKey = url.absoluteString
        let remoteDiskFile = Self.remoteDiskFileURL(for: rawKey, in: cacheDirectory)
        if FileManager.default.fileExists(atPath: remoteDiskFile.path),
           let diskData = try? Data(contentsOf: remoteDiskFile),
           !diskData.isEmpty,
           let decoded = Self.decodeDownsampledImageWithMeta(data: diskData, maxPixelSize: maxPixelSize) {
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: remoteDiskFile.path)
            storeImage(decoded.image, for: trimmed, isFullSourceResolution: decoded.isFullSource)
            let resolvedPal: AlbumPalette
            if includePalette {
                if let existingPal = cachedPalette(for: trimmed) {
                    resolvedPal = existingPal
                } else {
                    let extracted = await Task.detached(priority: .utility) {
                        Self.extractPalette(from: decoded.image)
                    }.value
                    storePalette(extracted, for: trimmed)
                    resolvedPal = extracted
                }
            } else {
                resolvedPal = cachedPalette(for: trimmed) ?? .defaultDarkVelvet
            }
            let bestImg = cachedImage(for: trimmed) ?? decoded.image
            let dataUrl = cachedOrEncodedDataUrl(for: bestImg, key: trimmed, includeDataUrl: includeDataUrl)
            return (bestImg, dataUrl, resolvedPal)
        }

        // 2) 未命中本地磁盘时按最终 URL 共享原图下载，避免 900px 大图与 320px 取色并发发起两份重复网络请求
        let dataTask: Task<Data?, Never>
        if let existingData = inflightDataDownloads[rawKey] {
            dataTask = existingData
        } else {
            let diskTarget = remoteDiskFile
            let dirURL = cacheDirectory
            let task = Task.detached(priority: .userInitiated) { () -> Data? in
                do {
                    var req = URLRequest(url: url, timeoutInterval: 10)
                    req.cachePolicy = .returnCacheDataElseLoad
                    let host = (url.host ?? "").lowercased()
                    if host.contains("qq.com") || host.contains("gtimg.cn") || host.contains("qpic.cn") {
                        req.setValue("https://y.qq.com/", forHTTPHeaderField: "Referer")
                    } else if host.contains("126.net") || host.contains("163.com") {
                        req.setValue("https://music.163.com/", forHTTPHeaderField: "Referer")
                    } else if host.contains("hdslb.com") || host.contains("bilibili.com") {
                        req.setValue("https://www.bilibili.com/", forHTTPHeaderField: "Referer")
                    }
                    let (data, resp) = try await URLSession.shared.data(for: req)
                    guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode), !data.isEmpty else {
                        return nil
                    }
                    try? FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
                    var fileTarget = diskTarget
                    try? data.write(to: fileTarget, options: .atomic)
                    var rv = URLResourceValues()
                    rv.isExcludedFromBackup = true
                    try? fileTarget.setResourceValues(rv)
                    return data
                } catch {
                    return nil
                }
            }
            inflightDataDownloads[rawKey] = task
            dataTask = task
        }

        // 2) 同尺寸同取色解码任务合并
        let inflightKey = "\(rawKey)|\(maxPixelSize)|\(includePalette ? 1 : 0)"
        let sharedTask: Task<(UIImage?, AlbumPalette?, Bool), Never>
        if let existing = inflightLoads[inflightKey] {
            sharedTask = existing
        } else {
            let needPalette = includePalette
            let task = Task.detached(priority: .userInitiated) { () -> (UIImage?, AlbumPalette?, Bool) in
                guard let data = await dataTask.value,
                      let decoded = Self.decodeDownsampledImageWithMeta(data: data, maxPixelSize: maxPixelSize) else {
                    return (nil, nil, false)
                }
                let pal: AlbumPalette? = needPalette ? Self.extractPalette(from: decoded.image) : nil
                return (decoded.image, pal, decoded.isFullSource)
            }
            inflightLoads[inflightKey] = task
            sharedTask = task
        }

        let (img, maybePal, isFullSource) = await sharedTask.value
        if inflightLoads[inflightKey] == sharedTask {
            inflightLoads.removeValue(forKey: inflightKey)
        }
        if inflightDataDownloads[rawKey] == dataTask {
            inflightDataDownloads.removeValue(forKey: rawKey)
        }
        guard let img else {
            return (nil, nil, .defaultDarkVelvet)
        }
        storeImage(img, for: trimmed, isFullSourceResolution: isFullSource)
        let resolvedPal: AlbumPalette
        if let pal = maybePal {
            storePalette(pal, for: trimmed)
            resolvedPal = pal
        } else if includePalette {
            let extracted = Self.extractPalette(from: img)
            storePalette(extracted, for: trimmed)
            resolvedPal = extracted
        } else {
            resolvedPal = cachedPalette(for: trimmed) ?? .defaultDarkVelvet
        }
        let bestImg = cachedImage(for: trimmed) ?? img
        let dataUrl = cachedOrEncodedDataUrl(for: bestImg, key: trimmed, includeDataUrl: includeDataUrl)
        diskWriteCounter += 1
        if diskWriteCounter == 1 || diskWriteCounter % 24 == 0 {
            _ = pruneDiskCacheIfNeeded(preservingArtworkURLs: [])
        }
        return (bestImg, dataUrl, resolvedPal)
    }

    nonisolated static func remoteDiskFileURL(for rawURLString: String, in directory: URL = artworkCacheDirectory) -> URL {
        let hash = SHA256.hash(data: Data(rawURLString.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent("remote-\(hash).img")
    }

    func hasRemoteDiskCache(for urlString: String) -> Bool {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://"),
              let url = URL(string: trimmed) else { return false }
        return FileManager.default.fileExists(atPath: Self.remoteDiskFileURL(for: url.absoluteString, in: cacheDirectory).path)
    }

    func diskCacheStatistics() -> (imageCount: Int, totalBytes: Int64) {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(
            at: cacheDirectory,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return (0, 0)
        }
        var count = 0
        var bytes: Int64 = 0
        for file in items {
            let name = file.lastPathComponent
            guard name.hasPrefix("remote-") || name.hasPrefix("art-") else { continue }
            count += 1
            if let sz = (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize {
                bytes += Int64(sz)
            }
        }
        return (count, bytes)
    }

    func setDiskCacheLimitBytes(_ maxBytes: Int64, preservingArtworkURLs referencedUrls: [String] = []) {
        diskSoftLimitBytes = maxBytes <= 0 ? Int64.max : max(4 * 1024 * 1024, maxBytes)
        _ = pruneDiskCacheIfNeeded(preservingArtworkURLs: referencedUrls)
    }

    /// 清理所有远程封面磁盘与内存缓存（保留本地导入音频的 `art-*` 永久封面）
    func clearRemoteDiskCache() {
        let fm = FileManager.default
        if let items = try? fm.contentsOfDirectory(at: cacheDirectory, includingPropertiesForKeys: nil) {
            for file in items where file.lastPathComponent.hasPrefix("remote-") {
                try? fm.removeItem(at: file)
            }
        }
        imageCache.removeAll()
        dataUrlCache.removeAll()
        currentImageCostBytes = 0
    }

    /// 低优先级静默预热播放列表与资料库中尚未落盘的远程封面（已命中磁盘直接跳过，并发上限 2）
    func prefetchMissingArtworks(urls: [String], bridgeBaseURL: String) async {
        var unique: [String] = []
        var seen = Set<String>()
        for raw in urls {
            let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard t.hasPrefix("http://") || t.hasPrefix("https://"),
                  seen.insert(t).inserted,
                  !hasRemoteDiskCache(for: t) else { continue }
            unique.append(t)
        }
        guard !unique.isEmpty else { return }
        let cap = Array(unique.prefix(48))
        for i in stride(from: 0, to: cap.count, by: 2) {
            if Task.isCancelled { break }
            let slice = Array(cap[i..<min(i + 2, cap.count)])
            await withTaskGroup(of: Void.self) { group in
                for u in slice {
                    group.addTask {
                        _ = await self.loadArtwork(
                            urlString: u,
                            bridgeBaseURL: bridgeBaseURL,
                            includeDataUrl: false,
                            maxPixelSize: 320,
                            includePalette: false
                        )
                    }
                }
            }
        }
    }

    nonisolated static func downsampleImageIfNeeded(_ image: UIImage, maxPixelSize: Int = 640) -> UIImage {
        let pxW = image.cgImage.map { CGFloat($0.width) } ?? (image.size.width * image.scale)
        let pxH = image.cgImage.map { CGFloat($0.height) } ?? (image.size.height * image.scale)
        let maxSide = max(pxW, pxH)
        let limit = CGFloat(max(64, maxPixelSize))
        guard maxSide > limit, pxW > 0, pxH > 0 else { return image }
        let ratio = limit / maxSide
        let targetSize = CGSize(width: max(1, (pxW * ratio).rounded()), height: max(1, (pxH * ratio).rounded()))
        #if os(iOS)
        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = 1.0
        fmt.opaque = true
        let renderer = UIGraphicsImageRenderer(size: targetSize, format: fmt)
        return renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: targetSize))
        }
        #else
        return Self.scaleCGImage(image, to: targetSize) ?? image
        #endif
    }

    #if os(macOS)
    private nonisolated static func scaleCGImage(_ image: NSImage, to targetSize: CGSize) -> NSImage? {
        guard let cg = image.cgImage else { return nil }
        let w = max(1, Int(targetSize.width.rounded()))
        let h = max(1, Int(targetSize.height.rounded()))
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let out = ctx.makeImage() else { return nil }
        return NSImage(cgImage: out, size: NSSize(width: w, height: h))
    }
    #endif

    func registerNativeImage(
        _ image: UIImage,
        key: String,
        includeDataUrl: Bool = false
    ) -> (dataUrl: String?, palette: AlbumPalette, fileUrl: String?) {
        // F19: 系统原生大图先按 640px 上限下采样再缓存，避免 3× 视网膜 / 3000px 原图单张占用 9~36 MiB
        let sized = Self.downsampleImageIfNeeded(image, maxPixelSize: 640)
        let pal = Self.extractPalette(from: sized)
        storeImage(sized, for: key, isFullSourceResolution: true)
        storePalette(pal, for: key)
        let dataUrl = cachedOrEncodedDataUrl(for: sized, key: key, includeDataUrl: includeDataUrl)

        // 将系统 Apple Music 封面落盘缓存，供主页「最近播放」与资料库直接展示高清封面
        let fileUrl = saveImageToDisk(sized, key: key)
        if let fileUrl {
            storeImage(sized, for: fileUrl, isFullSourceResolution: true)
            storePalette(pal, for: fileUrl)
            if let dataUrl { storeDataUrl(dataUrl, for: fileUrl) }
        }
        return (dataUrl, pal, fileUrl)
    }

    /// 清理超出磁盘软限的旧本地/远程封面，按 LRU 淘汰并优先保护资料库与播放列表中被引用的封面 (F19)
    @discardableResult
    func pruneDiskCacheIfNeeded(preservingArtworkURLs referencedUrls: [String]) -> Int {
        guard diskSoftLimitBytes < Int64.max else { return 0 }
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(
            at: cacheDirectory,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return 0
        }
        var preservedNames = Set<String>()
        for raw in referencedUrls {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if let url = Self.resolveLocalArtworkURL(for: trimmed, in: cacheDirectory) {
                preservedNames.insert(url.lastPathComponent)
            } else if trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://"),
                      let parsed = URL(string: trimmed) {
                preservedNames.insert(Self.remoteDiskFileURL(for: parsed.absoluteString, in: cacheDirectory).lastPathComponent)
            }
        }
        struct DiskEntry {
            let url: URL
            let name: String
            let size: Int64
            let modDate: Date
            let isRemote: Bool
        }
        var entries: [DiskEntry] = []
        var totalBytes: Int64 = 0
        for file in items {
            let name = file.lastPathComponent
            let isRemote = name.hasPrefix("remote-")
            let isLocalArt = name.hasPrefix("art-")
            guard isRemote || isLocalArt else { continue }
            let values = try? file.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            let sz = Int64(values?.fileSize ?? 0)
            totalBytes += sz
            entries.append(DiskEntry(
                url: file,
                name: name,
                size: sz,
                modDate: values?.contentModificationDate ?? .distantPast,
                isRemote: isRemote
            ))
        }
        guard totalBytes > diskSoftLimitBytes else { return 0 }
        var removed = 0
        // 第一轮：按最久未访问顺序优先淘汰未被引用的远程/本地封面
        let sorted = entries.sorted { $0.modDate < $1.modDate }
        for entry in sorted {
            if totalBytes <= diskSoftLimitBytes { break }
            if preservedNames.contains(entry.name) { continue }
            if (try? fm.removeItem(at: entry.url)) != nil {
                totalBytes = max(0, totalBytes - entry.size)
                removed += 1
            }
        }
        // 第二轮：若仍超上限，仅对远程缓存继续按 LRU 淘汰（永不误删本地导入音频的永久 `art-*` 封面）
        if totalBytes > diskSoftLimitBytes {
            for entry in sorted where entry.isRemote && preservedNames.contains(entry.name) {
                if totalBytes <= diskSoftLimitBytes { break }
                if (try? fm.removeItem(at: entry.url)) != nil {
                    totalBytes = max(0, totalBytes - entry.size)
                    removed += 1
                }
            }
        }
        return removed
    }

    nonisolated static var artworkCacheDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("GlowMusic/artwork-cache", isDirectory: true)
    }

    /// 将 `local-art://<name>` 或历史旧版 `file://.../artwork-cache/<name>` 解析为当前沙盒内的真实本地文件 URL
    nonisolated static func resolveLocalArtworkURL(
        for rawUrl: String,
        in directory: URL = artworkCacheDirectory
    ) -> URL? {
        let trimmed = rawUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("local-art://") {
            let name = String(trimmed.dropFirst("local-art://".count))
            guard !name.isEmpty, !name.contains("/") else { return nil }
            return directory.appendingPathComponent(name)
        }
        if trimmed.hasPrefix("file://"), let url = URL(string: trimmed) {
            let name = url.lastPathComponent
            if name.hasPrefix("art-") && name.hasSuffix(".jpg") {
                return directory.appendingPathComponent(name)
            }
        }
        return nil
    }

    /// 检测本地缓存封面文件是否存在，并返回规范化的沙盒无关 `local-art://` 路径
    nonisolated static func migratedLocalArtworkSchemeIfPresent(for rawUrl: String) -> String? {
        guard let fileURL = resolveLocalArtworkURL(for: rawUrl),
              FileManager.default.fileExists(atPath: fileURL.path) else {
            return nil
        }
        return "local-art://\(fileURL.lastPathComponent)"
    }

    private func saveImageToDisk(_ image: UIImage, key: String) -> String? {
        let dir = cacheDirectory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let hash = SHA256.hash(data: Data(key.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
        let fileName = "art-\(hash).jpg"
        let file = dir.appendingPathComponent(fileName)
        guard let jpeg = image.jpegData(compressionQuality: 0.85) else { return nil }
        do {
            try jpeg.write(to: file, options: .atomic)
            // 使用沙盒无关的相对 scheme，彻底解决覆盖安装 IPA 后容器 UUID 变化导致收藏封面丢失的问题
            return "local-art://\(fileName)"
        } catch {
            return nil
        }
    }

    nonisolated static func encodeDataUrl(_ image: UIImage) -> String? {
        // 压缩至 256px（scale = 1.0 避免 3× Retina 屏膨胀 9 倍像素）供 WebGL2 调色板快速提取，减少桥接负载
        let target = CGSize(width: 256, height: 256)
        #if os(iOS)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: target, format: format)
        let scaled = renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: target))
        }
        #else
        let scaled = Self.scaleCGImage(image, to: target) ?? image
        #endif
        guard let jpeg = scaled.jpegData(compressionQuality: 0.78) else { return nil }
        return "data:image/jpeg;base64,\(jpeg.base64EncodedString())"
    }

    nonisolated static func renderDemoArtwork(scheme: String) -> UIImage {
        let size = CGSize(width: 512, height: 512)
        let isCrimson = scheme.contains("crimson")
        let colors: [UIColor] = isCrimson
            ? [
                UIColor(red: 0.56, green: 0.13, blue: 0.25, alpha: 1),
                UIColor(red: 0.24, green: 0.10, blue: 0.34, alpha: 1),
                UIColor(red: 0.88, green: 0.36, blue: 0.28, alpha: 1),
                UIColor(red: 0.14, green: 0.12, blue: 0.26, alpha: 1),
            ]
            : [
                UIColor(red: 0.12, green: 0.34, blue: 0.52, alpha: 1),
                UIColor(red: 0.28, green: 0.16, blue: 0.48, alpha: 1),
                UIColor(red: 0.16, green: 0.58, blue: 0.56, alpha: 1),
                UIColor(red: 0.62, green: 0.26, blue: 0.44, alpha: 1),
            ]

        let drawArtwork: (CGContext) -> Void = { cg in
            let space = CGColorSpaceCreateDeviceRGB()
            if let grad = CGGradient(
                colorsSpace: space,
                colors: [colors[0].cgColor, colors[1].cgColor, colors[3].cgColor] as CFArray,
                locations: [0.0, 0.55, 1.0]
            ) {
                cg.drawLinearGradient(grad, start: .zero, end: CGPoint(x: 512, y: 512), options: [])
            }

            let orbs: [(CGPoint, CGFloat, UIColor, CGFloat)] = [
                (CGPoint(x: 130, y: 150), 270, colors[2], 0.82),
                (CGPoint(x: 390, y: 360), 290, colors[0], 0.72),
                (CGPoint(x: 365, y: 120), 210, UIColor.white, 0.22),
                (CGPoint(x: 165, y: 400), 230, colors[3], 0.58),
            ]
            for (center, radius, color, alpha) in orbs {
                if let rad = CGGradient(
                    colorsSpace: space,
                    colors: [color.withAlphaComponent(alpha).cgColor, color.withAlphaComponent(0).cgColor] as CFArray,
                    locations: [0.0, 1.0]
                ) {
                    cg.drawRadialGradient(rad, startCenter: center, startRadius: 0, endCenter: center, endRadius: radius, options: [])
                }
            }

            cg.setStrokeColor(UIColor.white.withAlphaComponent(0.18).cgColor)
            cg.setLineWidth(2.0)
            for r in stride(from: CGFloat(86), through: 200, by: 38) {
                cg.strokeEllipse(in: CGRect(x: 256 - r, y: 236 - r, width: r * 2, height: r * 2))
            }

            let title = isCrimson ? "DUSK" : "AURORA"
            let titleFont = UIFont.systemFont(ofSize: 72, weight: .semibold)
            let titleStr = NSAttributedString(string: title, attributes: [
                .font: titleFont,
                .foregroundColor: UIColor.white.withAlphaComponent(0.92),
            ])
            let sub = isCrimson ? "LUMEN QUARTET" : "LUMIA STUDIO"
            let subFont = UIFont.systemFont(ofSize: 21, weight: .medium)
            let subStr = NSAttributedString(string: sub, attributes: [
                .font: subFont,
                .foregroundColor: UIColor.white.withAlphaComponent(0.72),
            ])

            #if os(iOS)
            let strSize = titleStr.size()
            titleStr.draw(at: CGPoint(x: (512 - strSize.width) / 2, y: 236 - strSize.height / 2))
            let subSize = subStr.size()
            subStr.draw(at: CGPoint(x: (512 - subSize.width) / 2, y: 432))
            #else
            cg.saveGState()
            cg.textMatrix = .identity
            let titleLine = CTLineCreateWithAttributedString(titleStr)
            let titleBounds = CTLineGetBoundsWithOptions(titleLine, [])
            cg.textPosition = CGPoint(x: (512 - titleBounds.width) / 2, y: 252)
            CTLineDraw(titleLine, cg)

            let subLine = CTLineCreateWithAttributedString(subStr)
            let subBounds = CTLineGetBoundsWithOptions(subLine, [])
            cg.textPosition = CGPoint(x: (512 - subBounds.width) / 2, y: 68)
            CTLineDraw(subLine, cg)
            cg.restoreGState()
            #endif
        }

        #if os(iOS)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        return renderer.image { ctx in
            drawArtwork(ctx.cgContext)
        }
        #else
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: 512,
            height: 512,
            bitsPerComponent: 8,
            bytesPerRow: 512 * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return NSImage(size: size)
        }
        drawArtwork(ctx)
        if let cg = ctx.makeImage() {
            return NSImage(cgImage: cg, size: size)
        }
        return NSImage(size: size)
        #endif
    }

    /// 确定性提取专辑封面的 6 色暗丝绒背景色与高光主色（镜像 src/core/colorExtractor.ts）
    nonisolated static func extractPalette(from image: UIImage) -> AlbumPalette {
        guard let cgImage = image.cgImage else { return .defaultDarkVelvet }
        let sampleW = 24
        let sampleH = 24
        var pixels = [UInt8](repeating: 0, count: sampleW * sampleH * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &pixels,
            width: sampleW,
            height: sampleH,
            bitsPerComponent: 8,
            bytesPerRow: sampleW * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return .defaultDarkVelvet
        }
        ctx.interpolationQuality = .low
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: sampleW, height: sampleH))

        struct BucketColor {
            var r: Double
            var g: Double
            var b: Double
            var weight: Double
        }

        // 将封面切分为 3x2 区域并按饱和度加权，保证覆盖封面上下左右所有主色块
        var regionBuckets = [BucketColor](repeating: BucketColor(r: 0, g: 0, b: 0, weight: 0), count: 6)
        var bestHighlight: (r: Double, g: Double, b: Double, score: Double) = (0.98, 0.35, 0.47, 0)

        for y in 0..<sampleH {
            for x in 0..<sampleW {
                let offset = (y * sampleW + x) * 4
                let r = Double(pixels[offset]) / 255.0
                let g = Double(pixels[offset + 1]) / 255.0
                let b = Double(pixels[offset + 2]) / 255.0
                let maxC = max(r, max(g, b))
                let minC = min(r, min(g, b))
                let l = (maxC + minC) * 0.5
                let d = maxC - minC
                let s = d == 0 ? 0 : d / (1 - abs(2 * l - 1))

                let col = min(2, x * 3 / sampleW)
                let row = min(1, y * 2 / sampleH)
                let idx = row * 3 + col

                // 保留封面真实暗部比例与冷暖层次，避免高饱和亮色过度淹没深色区块
                let weight = 0.70 + s * 0.65 + (1.0 - abs(l - 0.42)) * 0.25
                regionBuckets[idx].r += r * weight
                regionBuckets[idx].g += g * weight
                regionBuckets[idx].b += b * weight
                regionBuckets[idx].weight += weight

                let hlScore = s * 2.2 + (1.0 - abs(l - 0.56)) * 1.1
                if hlScore > bestHighlight.score {
                    bestHighlight = (r, g, b, hlScore)
                }
            }
        }

        // 暗丝绒色彩分级：保留封面鲜明色相，同时把亮度约束在保证白色歌词清晰可读的暗丝绒区间
        var graded: [Color] = []
        for bucket in regionBuckets {
            let w = max(0.001, bucket.weight)
            let rgb = gradeVelvetRGB(r: bucket.r / w, g: bucket.g / w, b: bucket.b / w)
            graded.append(Color(red: rgb.r, green: rgb.g, blue: rgb.b))
        }

        let hlRgb = gradeHighlightRGB(r: bestHighlight.r, g: bestHighlight.g, b: bestHighlight.b)
        let hlHex = String(
            format: "#%02X%02X%02X",
            Int(round(hlRgb.r * 255)),
            Int(round(hlRgb.g * 255)),
            Int(round(hlRgb.b * 255))
        )

        return AlbumPalette(
            colors: graded,
            highlight: Color(red: hlRgb.r, green: hlRgb.g, blue: hlRgb.b),
            highlightHex: hlHex
        )
    }

    private nonisolated static func rgbToHsl(r: Double, g: Double, b: Double) -> (h: Double, s: Double, l: Double) {
        let maxC = max(r, max(g, b))
        let minC = min(r, min(g, b))
        let l = (maxC + minC) * 0.5
        let d = maxC - minC
        guard d > 0.0001 else { return (0, 0, l) }
        let s = d / (1.0 - abs(2.0 * l - 1.0))
        var h: Double
        if maxC == r {
            h = ((g - b) / d).truncatingRemainder(dividingBy: 6.0)
        } else if maxC == g {
            h = (b - r) / d + 2.0
        } else {
            h = (r - g) / d + 4.0
        }
        h /= 6.0
        if h < 0 { h += 1.0 }
        return (h, s, l)
    }

    private nonisolated static func hslToRgb(h: Double, s: Double, l: Double) -> (r: Double, g: Double, b: Double) {
        if s <= 0.0001 { return (l, l, l) }
        let q = l < 0.5 ? l * (1.0 + s) : l + s - l * s
        let p = 2.0 * l - q
        func hue2rgb(_ tIn: Double) -> Double {
            var t = tIn
            if t < 0 { t += 1 }
            if t > 1 { t -= 1 }
            if t < 1.0 / 6.0 { return p + (q - p) * 6.0 * t }
            if t < 1.0 / 2.0 { return q }
            if t < 2.0 / 3.0 { return p + (q - p) * (2.0 / 3.0 - t) * 6.0 }
            return p
        }
        return (hue2rgb(h + 1.0 / 3.0), hue2rgb(h), hue2rgb(h - 1.0 / 3.0))
    }

    private nonisolated static func gradeVelvetRGB(r: Double, g: Double, b: Double) -> (r: Double, g: Double, b: Double) {
        let hsl = rgbToHsl(r: r, g: g, b: b)
        // 对齐原版 Apple Music 色彩分级原则：
        // 1) 严格保护低彩度中性色（纯白/米白/浅灰封面不强拉饱和度，彻底杜绝发绿变泥巴）；
        // 2) 中高饱和度温和收敛，避免纯红/纯蓝刺眼溢色；
        // 3) 保留宽广亮度层次 (0.14..0.54)，亮封面保持清透感而非硬压成一坨暗色。
        let s: Double
        if hsl.s < 0.10 {
            s = hsl.s * 0.90
        } else {
            s = min(0.68, hsl.s * 0.88)
        }
        let l = min(0.54, max(0.14, hsl.l * 0.62 + 0.04))
        return hslToRgb(h: hsl.h, s: s, l: l)
    }

    private nonisolated static func gradeHighlightRGB(r: Double, g: Double, b: Double) -> (r: Double, g: Double, b: Double) {
        let hsl = rgbToHsl(r: r, g: g, b: b)
        let s = min(0.88, max(0.45, hsl.s))
        let l = min(0.76, max(0.56, hsl.l))
        return hslToRgb(h: hsl.h, s: s, l: l)
    }
}
