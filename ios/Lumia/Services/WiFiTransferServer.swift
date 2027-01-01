import Darwin
import Foundation
import Network
import Observation

struct WiFiTransferEvent: Identifiable, Sendable {
    let id = UUID()
    let timestamp: Date
    let title: String
    let detail: String
    let isHighlight: Bool
}

/// 轻量级局域网 Wi-Fi 传歌 HTTP 服务（纯 Swift `Network.framework`，零第三方依赖）：
/// - 电脑浏览器打开本机局域网地址即可拖入音频文件或整个文件夹（支持嵌套目录与同名 `.lrc`/`.ttml` 外挂歌词）
/// - 上传请求体以 256KB 分片流式直接写入临时磁盘文件，上传 100MB+ 无损 FLAC 也不会产生内存峰值
/// - 支持按上传的顶层文件夹名自动生成独立播放列表（或追加至同名播放列表）
@Observable
@MainActor
final class WiFiTransferServer {
    private(set) var isRunning: Bool = false
    private(set) var port: UInt16 = 8088
    private(set) var ipAddress: String = ""
    private(set) var errorMessage: String? = nil

    var autoCreatePlaylistsByFolder: Bool = true
    private(set) var receivedFileCount: Int = 0
    private(set) var importedTrackCount: Int = 0
    private(set) var createdPlaylistCount: Int = 0
    private(set) var recentEvents: [WiFiTransferEvent] = []

    var serverURLString: String {
        guard isRunning, !ipAddress.isEmpty else { return "" }
        return "http://\(ipAddress):\(port)"
    }

    @ObservationIgnored private var listener: NWListener?
    @ObservationIgnored private let networkQueue = DispatchQueue(label: "com.glowmusic.wifiTransfer.net", qos: .userInitiated)
    @ObservationIgnored private var activeConnections: [ObjectIdentifier: WiFiHTTPConnection] = [:]
    @ObservationIgnored private let stagingRoot: URL
    @ObservationIgnored private weak var localAudioStore: LocalAudioStore?
    @ObservationIgnored private weak var playlistStore: PlaylistStore?
    @ObservationIgnored private weak var playerStore: PlayerStore?

    private nonisolated static let lyricExtensions: Set<String> = ["lrc", "ttml", "qrc", "krc", "yrc", "txt"]

    init() {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("LumiaWiFiTransfer", isDirectory: true)
        self.stagingRoot = root
    }

    func start(
        localAudio: LocalAudioStore,
        playlists: PlaylistStore,
        player: PlayerStore,
        preferredPort: UInt16 = 8088
    ) {
        self.localAudioStore = localAudio
        self.playlistStore = playlists
        self.playerStore = player
        stop()

        errorMessage = nil
        try? FileManager.default.removeItem(at: stagingRoot)
        try? FileManager.default.createDirectory(at: stagingRoot, withIntermediateDirectories: true)

        ipAddress = Self.discoverLocalWiFiIPv4() ?? "127.0.0.1"

        var createdListener: NWListener?
        for candidate in [preferredPort, preferredPort + 1, preferredPort + 2, 0] {
            do {
                let params = NWParameters.tcp
                params.allowLocalEndpointReuse = true
                if candidate == 0 {
                    createdListener = try NWListener(using: params)
                } else if let nwPort = NWEndpoint.Port(rawValue: candidate) {
                    createdListener = try NWListener(using: params, on: nwPort)
                }
                if createdListener != nil { break }
            } catch {
                continue
            }
        }

        guard let nwListener = createdListener else {
            errorMessage = "无法启动本地 HTTP 端口，请检查局域网权限"
            return
        }

        self.listener = nwListener
        nwListener.stateUpdateHandler = { [weak self] state in
            Task { @MainActor [weak self] in
                guard let self else { return }
                switch state {
                case .ready:
                    if let assigned = nwListener.port?.rawValue {
                        self.port = assigned
                    }
                    self.ipAddress = Self.discoverLocalWiFiIPv4() ?? self.ipAddress
                    self.isRunning = true
                    self.errorMessage = nil
                    self.appendEvent(title: "Wi-Fi 传歌服务已就绪", detail: self.serverURLString, highlight: false)
                case .failed(let err):
                    self.isRunning = false
                    self.errorMessage = "服务启动失败：\(err.localizedDescription)"
                case .cancelled:
                    self.isRunning = false
                default:
                    break
                }
            }
        }

        let netQueue = self.networkQueue
        let rootURL = self.stagingRoot
        nwListener.newConnectionHandler = { [weak self] nwConn in
            guard let self else {
                nwConn.cancel()
                return
            }
            let handler = WiFiHTTPConnection(
                connection: nwConn,
                queue: netQueue,
                stagingRoot: rootURL,
                onStatusQuery: { [weak self] in
                    await MainActor.run { [weak self] in
                        let count = self?.localAudioStore?.tracks.count ?? 0
                        let autoPl = self?.autoCreatePlaylistsByFolder ?? true
                        return (count, autoPl)
                    }
                },
                onFileStaged: { [weak self] relativePath, byteCount in
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        self.receivedFileCount += 1
                        let name = (relativePath as NSString).lastPathComponent
                        self.appendEvent(
                            title: "已接收 \(name)",
                            detail: "\(DownloadsManagerView.formatBytes(byteCount))",
                            highlight: false
                        )
                    }
                },
                onFinalizeSession: { [weak self] sessionId, autoPlaylist in
                    guard let self else {
                        return WiFiFinalizeResponse(importedCount: 0, skippedCount: 0, failedCount: 0, createdPlaylists: [])
                    }
                    return await self.finalizeSession(sessionId: sessionId, autoCreatePlaylists: autoPlaylist)
                },
                onClose: { [weak self] connObj in
                    Task { @MainActor [weak self] in
                        self?.activeConnections.removeValue(forKey: ObjectIdentifier(connObj))
                    }
                }
            )
            Task { @MainActor [weak self] in
                self?.activeConnections[ObjectIdentifier(handler)] = handler
            }
            handler.start()
        }

        nwListener.start(queue: networkQueue)
    }

    func stop() {
        listener?.stateUpdateHandler = nil
        listener?.newConnectionHandler = nil
        listener?.cancel()
        listener = nil
        for (_, conn) in activeConnections {
            conn.cancel()
        }
        activeConnections.removeAll()
        isRunning = false
        try? FileManager.default.removeItem(at: stagingRoot)
    }

    func refreshIPAddress() {
        if let ip = Self.discoverLocalWiFiIPv4() {
            ipAddress = ip
        }
    }

    // MARK: - Finalize Uploaded Batch & Auto-Generate Folder Playlists

    private func finalizeSession(sessionId: String, autoCreatePlaylists: Bool) async -> WiFiFinalizeResponse {
        let safeSession = Self.sanitizeSegment(sessionId)
        let sessionDir = stagingRoot.appendingPathComponent(safeSession, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: sessionDir) }

        guard let localAudio = localAudioStore,
              FileManager.default.fileExists(atPath: sessionDir.path) else {
            return WiFiFinalizeResponse(importedCount: 0, skippedCount: 0, failedCount: 0, createdPlaylists: [])
        }

        let fm = FileManager.default
        let topItems = (try? fm.contentsOfDirectory(
            at: sessionDir,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ))?.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending } ?? []

        var totalImported = 0
        var totalSkipped = 0
        var totalFailed = 0
        var createdNames: [String] = []
        var looseFiles: [URL] = []

        for item in topItems {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: item.path, isDirectory: &isDir) else { continue }
            if isDir.boolValue {
                let folderName = item.lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines)
                let report = await localAudio.importURLs([item])
                totalImported += report.importedTracks.count
                totalSkipped += report.skippedDuplicates
                totalFailed += report.failedCount

                let shouldBuildPlaylist = autoCreatePlaylists && autoCreatePlaylistsByFolder
                if shouldBuildPlaylist,
                   !folderName.isEmpty,
                   !report.resolvedTracks.isEmpty,
                   let playlists = playlistStore {
                    if let existing = playlists.playlists.first(where: { $0.name == folderName }) {
                        let added = playlists.addTracks(report.resolvedTracks, to: existing.id, allowDuplicates: false)
                        playerStore?.syncQueueIfActivePlaylistChanged(existing.id)
                        createdNames.append(existing.name)
                        appendEvent(
                            title: "已更新歌单「\(existing.name)」",
                            detail: "新增 \(added) 首 · 共 \(existing.tracks.count + added) 首",
                            highlight: true
                        )
                    } else {
                        let created = playlists.createPlaylist(
                            name: folderName,
                            note: "由 Wi-Fi 文件夹导入自动生成",
                            kind: .music,
                            initialTracks: report.resolvedTracks
                        )
                        createdPlaylistCount += 1
                        createdNames.append(created.name)
                        appendEvent(
                            title: "已自动创建歌单「\(created.name)」",
                            detail: "共 \(created.tracks.count) 首本地音频",
                            highlight: true
                        )
                    }
                }
            } else if LocalAudioStore.supportedExtensions.contains(item.pathExtension.lowercased()) {
                looseFiles.append(item)
            }
        }

        if !looseFiles.isEmpty {
            let report = await localAudio.importURLs(looseFiles)
            totalImported += report.importedTracks.count
            totalSkipped += report.skippedDuplicates
            totalFailed += report.failedCount
        }

        importedTrackCount += totalImported
        if totalImported > 0 {
            let summary = createdNames.isEmpty
                ? "Wi-Fi 导入 \(totalImported) 首本地音乐"
                : "导入 \(totalImported) 首并生成歌单「\(createdNames.first!)」"
            playerStore?.showTransientBanner(summary)
            appendEvent(
                title: "批次入库完成",
                detail: "新增 \(totalImported) 首\(totalSkipped > 0 ? " · 去重 \(totalSkipped) 首" : "")",
                highlight: true
            )
        } else if totalSkipped > 0 {
            appendEvent(title: "所选文件已在本地曲库中", detail: "自动跳过重复 \(totalSkipped) 首", highlight: false)
        }

        return WiFiFinalizeResponse(
            importedCount: totalImported,
            skippedCount: totalSkipped,
            failedCount: totalFailed,
            createdPlaylists: createdNames
        )
    }

    private func appendEvent(title: String, detail: String, highlight: Bool) {
        recentEvents.insert(
            WiFiTransferEvent(timestamp: Date(), title: title, detail: detail, isHighlight: highlight),
            at: 0
        )
        if recentEvents.count > 40 {
            recentEvents = Array(recentEvents.prefix(40))
        }
    }

    nonisolated static func sanitizeSegment(_ raw: String) -> String {
        let cleaned = raw
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "\\", with: "_")
            .replacingOccurrences(of: "..", with: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "batch" : String(cleaned.prefix(80))
    }

    nonisolated static func sanitizeRelativePath(_ raw: String) -> [String] {
        let parts = raw
            .replacingOccurrences(of: "\\", with: "/")
            .split(separator: "/")
            .map(String.init)
            .filter { !$0.isEmpty && $0 != "." && $0 != ".." }
        return parts.map { segment in
            let safe = segment.trimmingCharacters(in: .whitespacesAndNewlines)
            return safe.isEmpty ? "file" : safe
        }
    }

    nonisolated static func isAcceptedTransferExtension(_ ext: String) -> Bool {
        let lower = ext.lowercased()
        return LocalAudioStore.supportedExtensions.contains(lower) || lyricExtensions.contains(lower)
    }

    /// 读取当前活跃 Wi-Fi 接口（优先 `en0` / `en1`）的 IPv4 地址
    nonisolated static func discoverLocalWiFiIPv4() -> String? {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let firstAddr = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }

        var preferred: String?
        var fallback: String?

        var ptr: UnsafeMutablePointer<ifaddrs>? = firstAddr
        while let current = ptr {
            let flags = Int32(current.pointee.ifa_flags)
            let isUp = (flags & (IFF_UP | IFF_RUNNING)) == (IFF_UP | IFF_RUNNING)
            let isLoopback = (flags & IFF_LOOPBACK) != 0
            if isUp && !isLoopback,
               let addr = current.pointee.ifa_addr,
               addr.pointee.sa_family == UInt8(AF_INET) {
                var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(
                    addr,
                    socklen_t(addr.pointee.sa_len),
                    &hostname,
                    socklen_t(hostname.count),
                    nil,
                    0,
                    NI_NUMERICHOST
                ) == 0 {
                    let ip = String(cString: hostname)
                    let iface = String(cString: current.pointee.ifa_name)
                    if iface == "en0" || iface == "en1" {
                        preferred = ip
                        break
                    } else if !ip.hasPrefix("169.254.") {
                        fallback = fallback ?? ip
                    }
                }
            }
            ptr = current.pointee.ifa_next
        }
        return preferred ?? fallback
    }
}

private struct WiFiFinalizeResponse: Codable, Sendable {
    var importedCount: Int
    var skippedCount: Int
    var failedCount: Int
    var createdPlaylists: [String]
}

// MARK: - Zero-OOM Streaming HTTP/1.1 Connection Handler

private final class WiFiHTTPConnection: @unchecked Sendable {
    private let connection: NWConnection
    private let queue: DispatchQueue
    private let stagingRoot: URL
    private let onStatusQuery: @Sendable () async -> (localCount: Int, autoCreatePlaylists: Bool)
    private let onFileStaged: @Sendable (String, Int64) -> Void
    private let onFinalizeSession: @Sendable (String, Bool) async -> WiFiFinalizeResponse
    private let onClose: @Sendable (WiFiHTTPConnection) -> Void

    private var headerBuffer = Data()
    private var headersParsed = false
    private var method = ""
    private var path = ""
    private var headers: [String: String] = [:]
    private var expectedBodyLength: Int64 = 0
    private var receivedBodyLength: Int64 = 0

    // 非上传小请求（如 JSON）缓冲于内存（上限 256KB）；音频上传流式直写磁盘 FileHandle
    private var smallBodyBuffer = Data()
    private var uploadFileURL: URL?
    private var uploadFileHandle: FileHandle?
    private var uploadRelativePath: String = ""
    private var finished = false

    init(
        connection: NWConnection,
        queue: DispatchQueue,
        stagingRoot: URL,
        onStatusQuery: @escaping @Sendable () async -> (localCount: Int, autoCreatePlaylists: Bool),
        onFileStaged: @escaping @Sendable (String, Int64) -> Void,
        onFinalizeSession: @escaping @Sendable (String, Bool) async -> WiFiFinalizeResponse,
        onClose: @escaping @Sendable (WiFiHTTPConnection) -> Void
    ) {
        self.connection = connection
        self.queue = queue
        self.stagingRoot = stagingRoot
        self.onStatusQuery = onStatusQuery
        self.onFileStaged = onFileStaged
        self.onFinalizeSession = onFinalizeSession
        self.onClose = onClose
    }

    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                self.receiveNextChunk()
            case .failed, .cancelled:
                self.cleanupAndClose()
            default:
                break
            }
        }
        connection.start(queue: queue)
    }

    func cancel() {
        cleanupAndClose()
    }

    private func receiveNextChunk() {
        guard !finished else { return }
        connection.receive(minimumIncompleteLength: 1, maximumLength: 262_144) { [weak self] data, _, isComplete, error in
            guard let self, !self.finished else { return }
            if let data, !data.isEmpty {
                self.consumeIncomingBytes(data)
            }
            if error != nil {
                self.cleanupAndClose()
                return
            }
            if isComplete && !self.finished {
                if self.headersParsed && self.receivedBodyLength >= self.expectedBodyLength {
                    self.completeRequest()
                } else {
                    self.cleanupAndClose()
                }
                return
            }
            if !self.finished {
                self.receiveNextChunk()
            }
        }
    }

    private func consumeIncomingBytes(_ chunk: Data) {
        if !headersParsed {
            headerBuffer.append(chunk)
            if headerBuffer.count > 65_536 {
                sendTextResponse(status: "431 Request Header Fields Too Large", body: "Headers too large")
                return
            }
            let delimiter = Data("\r\n\r\n".utf8)
            guard let range = headerBuffer.range(of: delimiter) else { return }
            let headerData = headerBuffer.subdata(in: 0..<range.lowerBound)
            let leftover = headerBuffer.subdata(in: range.upperBound..<headerBuffer.count)
            headerBuffer.removeAll(keepingCapacity: false)

            guard parseRequestHead(headerData) else {
                sendTextResponse(status: "400 Bad Request", body: "Malformed HTTP request")
                return
            }
            headersParsed = true

            if method == "POST" && path == "/api/upload" {
                guard prepareUploadStagingFile() else { return }
            }

            if !leftover.isEmpty {
                appendBodyBytes(leftover)
            }
            if receivedBodyLength >= expectedBodyLength {
                completeRequest()
            }
        } else {
            appendBodyBytes(chunk)
            if receivedBodyLength >= expectedBodyLength {
                completeRequest()
            }
        }
    }

    private func parseRequestHead(_ data: Data) -> Bool {
        guard let text = String(data: data, encoding: .utf8) else { return false }
        let lines = text.components(separatedBy: "\r\n")
        guard let first = lines.first else { return false }
        let reqParts = first.split(separator: " ", maxSplits: 2)
        guard reqParts.count >= 2 else { return false }
        method = String(reqParts[0]).uppercased()
        let rawTarget = String(reqParts[1])
        path = rawTarget.split(separator: "?", maxSplits: 1).first.map(String.init) ?? rawTarget

        var parsed: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let k = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let v = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            parsed[k] = v
        }
        headers = parsed
        expectedBodyLength = Int64(parsed["content-length"] ?? "0") ?? 0
        return true
    }

    private func prepareUploadStagingFile() -> Bool {
        let sessionRaw = headers["x-session-id"]?.removingPercentEncoding ?? "default"
        let relRaw = headers["x-relative-path"]?.removingPercentEncoding
            ?? headers["x-file-name"]?.removingPercentEncoding
            ?? "audio.mp3"
        let segments = WiFiTransferServer.sanitizeRelativePath(relRaw)
        guard let fileName = segments.last else {
            sendJSON(status: "400 Bad Request", payload: ["error": "Invalid filename"])
            return false
        }
        let ext = (fileName as NSString).pathExtension.lowercased()
        guard WiFiTransferServer.isAcceptedTransferExtension(ext) else {
            sendJSON(status: "415 Unsupported Media Type", payload: ["error": "Unsupported file type: .\(ext)"])
            return false
        }

        let safeSession = WiFiTransferServer.sanitizeSegment(sessionRaw)
        var targetURL = stagingRoot.appendingPathComponent(safeSession, isDirectory: true)
        for seg in segments.dropLast() {
            targetURL.appendPathComponent(seg, isDirectory: true)
        }
        do {
            try FileManager.default.createDirectory(at: targetURL, withIntermediateDirectories: true)
            let finalFileURL = targetURL.appendingPathComponent(fileName)
            if FileManager.default.fileExists(atPath: finalFileURL.path) {
                try? FileManager.default.removeItem(at: finalFileURL)
            }
            FileManager.default.createFile(atPath: finalFileURL.path, contents: nil)
            uploadFileHandle = try FileHandle(forWritingTo: finalFileURL)
            uploadFileURL = finalFileURL
            uploadRelativePath = segments.joined(separator: "/")
            return true
        } catch {
            sendJSON(status: "500 Internal Server Error", payload: ["error": error.localizedDescription])
            return false
        }
    }

    private func appendBodyBytes(_ data: Data) {
        let remaining = max(0, expectedBodyLength - receivedBodyLength)
        guard remaining > 0 else { return }
        let slice = Int64(data.count) > remaining ? data.prefix(Int(remaining)) : data

        if let handle = uploadFileHandle {
            do {
                try handle.write(contentsOf: slice)
                receivedBodyLength += Int64(slice.count)
            } catch {
                sendJSON(status: "500 Internal Server Error", payload: ["error": "Disk write failed"])
            }
        } else {
            if smallBodyBuffer.count + slice.count > 512_000 {
                sendTextResponse(status: "413 Payload Too Large", body: "Payload too large")
                return
            }
            smallBodyBuffer.append(slice)
            receivedBodyLength += Int64(slice.count)
        }
    }

    private func completeRequest() {
        guard !finished else { return }
        if let handle = uploadFileHandle {
            try? handle.close()
            uploadFileHandle = nil
        }

        if method == "OPTIONS" {
            sendRawResponse(status: "204 No Content", contentType: "text/plain", body: Data())
            return
        }

        switch (method, path) {
        case ("GET", "/"), ("GET", "/index.html"):
            sendRawResponse(
                status: "200 OK",
                contentType: "text/html; charset=utf-8",
                body: Data(Self.webUploadPageHTML.utf8)
            )

        case ("GET", "/api/status"):
            finished = true
            Task {
                let info = await onStatusQuery()
                let obj: [String: Any] = [
                    "ok": true,
                    "appName": "Lumia",
                    "localCount": info.localCount,
                    "autoCreatePlaylists": info.autoCreatePlaylists,
                ]
                let data = (try? JSONSerialization.data(withJSONObject: obj)) ?? Data("{}".utf8)
                self.queue.async {
                    self.writeHTTPAndClose(status: "200 OK", contentType: "application/json; charset=utf-8", body: data)
                }
            }

        case ("POST", "/api/upload"):
            let rel = uploadRelativePath
            let bytes = receivedBodyLength
            onFileStaged(rel, bytes)
            sendJSON(status: "200 OK", payload: [
                "ok": true,
                "path": rel,
                "bytes": bytes,
            ])

        case ("POST", "/api/finalize"):
            finished = true
            let bodyData = smallBodyBuffer
            Task {
                let parsed = (try? JSONSerialization.jsonObject(with: bodyData)) as? [String: Any]
                let sessionId = (parsed?["sessionId"] as? String) ?? "default"
                let autoPl = (parsed?["autoCreatePlaylists"] as? Bool) ?? true
                let result = await onFinalizeSession(sessionId, autoPl)
                let respData = (try? JSONEncoder().encode(result)) ?? Data("{}".utf8)
                self.queue.async {
                    self.writeHTTPAndClose(status: "200 OK", contentType: "application/json; charset=utf-8", body: respData)
                }
            }

        default:
            sendTextResponse(status: "404 Not Found", body: "Not Found")
        }
    }

    private func sendJSON(status: String, payload: [String: Any]) {
        let data = (try? JSONSerialization.data(withJSONObject: payload)) ?? Data("{}".utf8)
        sendRawResponse(status: status, contentType: "application/json; charset=utf-8", body: data)
    }

    private func sendTextResponse(status: String, body: String) {
        sendRawResponse(status: status, contentType: "text/plain; charset=utf-8", body: Data(body.utf8))
    }

    private func sendRawResponse(status: String, contentType: String, body: Data) {
        guard !finished else { return }
        finished = true
        writeHTTPAndClose(status: status, contentType: contentType, body: body)
    }

    private func writeHTTPAndClose(status: String, contentType: String, body: Data) {
        var head = "HTTP/1.1 \(status)\r\n"
        head += "Content-Type: \(contentType)\r\n"
        head += "Content-Length: \(body.count)\r\n"
        head += "Access-Control-Allow-Origin: *\r\n"
        head += "Access-Control-Allow-Methods: GET, POST, OPTIONS\r\n"
        head += "Access-Control-Allow-Headers: Content-Type, X-Session-Id, X-File-Name, X-Relative-Path\r\n"
        head += "Connection: close\r\n\r\n"
        var full = Data(head.utf8)
        full.append(body)
        connection.send(content: full, completion: .contentProcessed { [weak self] _ in
            self?.cleanupAndClose()
        })
    }

    private func cleanupAndClose() {
        finished = true
        if let handle = uploadFileHandle {
            try? handle.close()
            uploadFileHandle = nil
        }
        connection.stateUpdateHandler = nil
        connection.cancel()
        onClose(self)
    }

    // MARK: - Embedded Responsive HTML5 Drag-and-Drop Folder Upload UI

    private static let webUploadPageHTML: String = """
<!DOCTYPE html>
<html lang="zh-CN">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Lumia · Wi-Fi 传歌</title>
<style>
  :root {
    --bg: #0b0b0e;
    --card: #16161c;
    --border: rgba(255,255,255,0.1);
    --accent: #fa2d48;
    --accent-soft: rgba(250,45,72,0.16);
    --text: #f5f5f7;
    --sub: #9a9aa6;
    --ok: #30d158;
  }
  * { box-sizing: border-box; }
  body {
    margin: 0;
    font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "PingFang SC", sans-serif;
    background: radial-gradient(circle at top, #221118 0%, var(--bg) 52%);
    color: var(--text);
    min-height: 100vh;
    padding: 32px 18px 48px;
  }
  .wrap { max-width: 720px; margin: 0 auto; }
  header { display: flex; align-items: center; justify-content: space-between; gap: 12px; margin-bottom: 22px; }
  .brand { display: flex; align-items: center; gap: 12px; }
  .dot { width: 12px; height: 12px; border-radius: 50%; background: var(--ok); box-shadow: 0 0 12px var(--ok); }
  h1 { font-size: 22px; margin: 0; letter-spacing: -0.3px; }
  .badge { font-size: 13px; color: var(--sub); background: var(--card); border: 1px solid var(--border); padding: 6px 12px; border-radius: 999px; }
  .dropzone {
    border: 2px dashed rgba(250,45,72,0.45);
    background: linear-gradient(180deg, rgba(250,45,72,0.08), rgba(22,22,28,0.92));
    border-radius: 22px;
    padding: 40px 24px;
    text-align: center;
    transition: transform .18s ease, border-color .18s ease, background .18s ease;
    cursor: pointer;
  }
  .dropzone.dragover {
    transform: scale(1.01);
    border-color: var(--accent);
    background: rgba(250,45,72,0.18);
  }
  .drop-title { font-size: 18px; font-weight: 600; margin: 0 0 8px; }
  .drop-sub { font-size: 13px; color: var(--sub); margin: 0 0 22px; line-height: 1.6; }
  .actions { display: flex; flex-wrap: wrap; justify-content: center; gap: 12px; }
  button {
    border: none; border-radius: 999px; padding: 11px 20px; font-size: 14px; font-weight: 600;
    cursor: pointer; transition: opacity .15s ease;
  }
  button:hover { opacity: 0.88; }
  button:disabled { opacity: 0.45; cursor: not-allowed; }
  .btn-primary { background: var(--accent); color: #fff; }
  .btn-secondary { background: rgba(255,255,255,0.1); color: var(--text); border: 1px solid var(--border); }
  .opts {
    margin-top: 16px; padding: 14px 18px; border-radius: 16px;
    background: var(--card); border: 1px solid var(--border);
    display: flex; align-items: center; justify-content: space-between; gap: 12px;
  }
  .opts label { display: flex; align-items: center; gap: 10px; font-size: 14px; cursor: pointer; }
  .opts input[type=checkbox] { width: 18px; height: 18px; accent-color: var(--accent); }
  .progress-card {
    margin-top: 18px; padding: 18px; border-radius: 18px;
    background: var(--card); border: 1px solid var(--border); display: none;
  }
  .bar-bg { height: 8px; border-radius: 999px; background: rgba(255,255,255,0.1); overflow: hidden; margin: 10px 0; }
  .bar-fill { height: 100%; width: 0%; background: var(--accent); transition: width .12s linear; }
  .status-line { display: flex; justify-content: space-between; font-size: 13px; color: var(--sub); }
  .log { margin-top: 18px; display: flex; flex-direction: column; gap: 8px; }
  .log-item {
    background: var(--card); border: 1px solid var(--border); border-radius: 14px;
    padding: 12px 14px; display: flex; justify-content: space-between; align-items: center; gap: 12px; font-size: 13px;
  }
  .log-item.ok { border-color: rgba(48,209,88,0.38); }
  .log-item .meta { color: var(--sub); font-size: 12px; white-space: nowrap; }
  input[type=file] { display: none; }
</style>
</head>
<body>
<div class="wrap">
  <header>
    <div class="brand"><div class="dot"></div><h1>Lumia · Wi-Fi 传歌</h1></div>
    <div class="badge" id="libCount">连接中...</div>
  </header>

  <div class="dropzone" id="dropzone">
    <p class="drop-title">将音频文件或整个文件夹拖到这里</p>
    <p class="drop-sub">支持 MP3 / FLAC / M4A / WAV / AIFF / AAC 与同名 .lrc / .ttml 外挂歌词<br>流式直写手机存储，大体积无损整专也可放心传输</p>
    <div class="actions">
      <button class="btn-primary" id="btnFolder">选择整个文件夹</button>
      <button class="btn-secondary" id="btnFiles">选择音频文件</button>
    </div>
    <input type="file" id="inputFolder" webkitdirectory directory multiple>
    <input type="file" id="inputFiles" multiple accept="audio/*,.flac,.lrc,.ttml,.qrc,.krc,.yrc">
  </div>

  <div class="opts">
    <label>
      <input type="checkbox" id="chkAutoPlaylist" checked>
      <span>按上传的文件夹名自动生成播放列表</span>
    </label>
    <span style="font-size:12px;color:var(--sub)">同目录歌词自动匹配</span>
  </div>

  <div class="progress-card" id="progressCard">
    <div class="status-line">
      <span id="progressTitle">准备上传...</span>
      <span id="progressPct">0%</span>
    </div>
    <div class="bar-bg"><div class="bar-fill" id="barFill"></div></div>
    <div class="status-line">
      <span id="progressDetail"></span>
      <span id="progressCount"></span>
    </div>
  </div>

  <div class="log" id="log"></div>
</div>

<script>
const ACCEPT_EXT = new Set(['mp3','m4a','flac','wav','aiff','aif','aac','caf','alac','mp4','ogg','opus','lrc','ttml','qrc','krc','yrc','txt']);
const dropzone = document.getElementById('dropzone');
const inputFolder = document.getElementById('inputFolder');
const inputFiles = document.getElementById('inputFiles');
const chkAutoPlaylist = document.getElementById('chkAutoPlaylist');
const progressCard = document.getElementById('progressCard');
const progressTitle = document.getElementById('progressTitle');
const progressPct = document.getElementById('progressPct');
const barFill = document.getElementById('barFill');
const progressDetail = document.getElementById('progressDetail');
const progressCount = document.getElementById('progressCount');
const logBox = document.getElementById('log');
const libCount = document.getElementById('libCount');

let uploading = false;

async function refreshStatus() {
  try {
    const res = await fetch('/api/status');
    const data = await res.json();
    libCount.textContent = '本机曲库 ' + data.localCount + ' 首';
    if (typeof data.autoCreatePlaylists === 'boolean') {
      chkAutoPlaylist.checked = data.autoCreatePlaylists;
    }
  } catch (e) {
    libCount.textContent = '未连接';
  }
}
refreshStatus();

document.getElementById('btnFolder').onclick = (e) => { e.stopPropagation(); inputFolder.click(); };
document.getElementById('btnFiles').onclick = (e) => { e.stopPropagation(); inputFiles.click(); };

inputFolder.onchange = () => {
  const entries = Array.from(inputFolder.files).map(f => ({ file: f, relPath: f.webkitRelativePath || f.name }));
  inputFolder.value = '';
  startUpload(entries);
};
inputFiles.onchange = () => {
  const entries = Array.from(inputFiles.files).map(f => ({ file: f, relPath: f.name }));
  inputFiles.value = '';
  startUpload(entries);
};

dropzone.addEventListener('dragover', e => { e.preventDefault(); dropzone.classList.add('dragover'); });
dropzone.addEventListener('dragleave', () => dropzone.classList.remove('dragover'));
dropzone.addEventListener('drop', async e => {
  e.preventDefault();
  dropzone.classList.remove('dragover');
  if (uploading) return;
  const collected = [];
  const items = Array.from(e.dataTransfer.items || []);
  async function walkEntry(entry, prefix) {
    if (!entry) return;
    if (entry.isFile) {
      await new Promise(resolve => {
        entry.file(f => {
          collected.push({ file: f, relPath: prefix ? (prefix + '/' + f.name) : f.name });
          resolve();
        }, () => resolve());
      });
    } else if (entry.isDirectory) {
      const reader = entry.createReader();
      const nextPrefix = prefix ? (prefix + '/' + entry.name) : entry.name;
      while (true) {
        const batch = await new Promise(resolve => reader.readEntries(resolve, () => resolve([])));
        if (!batch.length) break;
        for (const child of batch) await walkEntry(child, nextPrefix);
      }
    }
  }
  const webEntries = items.map(it => it.webkitGetAsEntry ? it.webkitGetAsEntry() : null).filter(Boolean);
  if (webEntries.length) {
    for (const ent of webEntries) await walkEntry(ent, '');
  } else {
    for (const f of Array.from(e.dataTransfer.files || [])) {
      collected.push({ file: f, relPath: f.name });
    }
  }
  startUpload(collected);
});

function addLog(title, meta, ok) {
  const div = document.createElement('div');
  div.className = 'log-item' + (ok ? ' ok' : '');
  div.innerHTML = '<span>' + title.replace(/</g,'&lt;') + '</span><span class="meta">' + meta.replace(/</g,'&lt;') + '</span>';
  logBox.prepend(div);
}

function uploadSingle(file, relPath, sessionId, onProgress) {
  return new Promise((resolve, reject) => {
    const xhr = new XMLHttpRequest();
    xhr.open('POST', '/api/upload', true);
    xhr.setRequestHeader('X-Session-Id', encodeURIComponent(sessionId));
    xhr.setRequestHeader('X-File-Name', encodeURIComponent(file.name));
    xhr.setRequestHeader('X-Relative-Path', encodeURIComponent(relPath));
    xhr.upload.onprogress = e => {
      if (e.lengthComputable) onProgress(e.loaded, e.total);
    };
    xhr.onload = () => {
      if (xhr.status >= 200 && xhr.status < 300) resolve();
      else reject(new Error('HTTP ' + xhr.status));
    };
    xhr.onerror = () => reject(new Error('网络中断'));
    xhr.send(file);
  });
}

async function startUpload(rawEntries) {
  if (uploading) return;
  const entries = rawEntries.filter(it => {
    const ext = (it.file.name.split('.').pop() || '').toLowerCase();
    return ACCEPT_EXT.has(ext) && !it.file.name.startsWith('.');
  });
  if (!entries.length) {
    addLog('未检测到受支持的音频或歌词文件', '已忽略', false);
    return;
  }

  uploading = true;
  document.getElementById('btnFolder').disabled = true;
  document.getElementById('btnFiles').disabled = true;
  progressCard.style.display = 'block';

  const sessionId = 's_' + Date.now() + '_' + Math.random().toString(36).slice(2, 8);
  const totalBytes = entries.reduce((s, it) => s + (it.file.size || 0), 0) || 1;
  let uploadedBase = 0;
  let okFiles = 0;

  for (let i = 0; i < entries.length; i++) {
    const { file, relPath } = entries[i];
    progressTitle.textContent = '正在上传：' + file.name;
    progressCount.textContent = (i + 1) + ' / ' + entries.length;
    try {
      await uploadSingle(file, relPath, sessionId, (loaded) => {
        const pct = Math.min(99, Math.round(((uploadedBase + loaded) / totalBytes) * 100));
        barFill.style.width = pct + '%';
        progressPct.textContent = pct + '%';
        progressDetail.textContent = relPath;
      });
      uploadedBase += (file.size || 0);
      okFiles++;
    } catch (err) {
      addLog('上传失败：' + relPath, err.message, false);
    }
  }

  progressTitle.textContent = '正在手机端解析音频、封面与歌单...';
  barFill.style.width = '100%';
  progressPct.textContent = '100%';

  try {
    const fin = await fetch('/api/finalize', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ sessionId, autoCreatePlaylists: chkAutoPlaylist.checked })
    });
    const res = await fin.json();
    const plText = (res.createdPlaylists && res.createdPlaylists.length)
      ? ' · 歌单：' + res.createdPlaylists.join('、')
      : '';
    addLog(
      '传输完成：入库 ' + res.importedCount + ' 首' + (res.skippedCount ? ('（去重 ' + res.skippedCount + ' 首）') : '') + plText,
      okFiles + ' 个文件',
      true
    );
    progressTitle.textContent = '已完成入库';
  } catch (err) {
    addLog('入库请求失败', err.message, false);
  }

  uploading = false;
  document.getElementById('btnFolder').disabled = false;
  document.getElementById('btnFiles').disabled = false;
  refreshStatus();
}
</script>
</body>
</html>
"""
}
